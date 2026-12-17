import Darwin
import Foundation

/// A synchronous, one-request client for command-line callers. Run off the main
/// actor when the handler needs to hop to the main actor in the same process.
public struct IPCClient: Sendable {
    public let socketURL: URL
    public let timeout: TimeInterval

    public init(socketURL: URL = AppDirectories().socketFileURL, timeout: TimeInterval = 5) {
        self.socketURL = socketURL
        self.timeout = timeout
    }

    /// The deadline covers connect, send and receive together, even for a slow peer.
    public func send(_ request: IPCRequest) throws -> IPCResponse {
        let socket = try IPCSocket()
        let deadline = try IPCSocket.deadline(after: timeout)
        try socket.connect(to: socketURL, by: deadline)
        try socket.write(request, by: deadline)
        return try socket.read(IPCResponse.self, by: deadline)
    }
}

/// A descriptor stays open for the lifetime of every outstanding I/O operation.
/// Shutdown wakes polling workers without racing descriptor reuse.
final class IPCSocket: Sendable {
    let fd: Int32
    static let maxMessageBytes = 8 * 1024 * 1024

    static func error(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func deadline(after seconds: TimeInterval) throws -> DispatchTime {
        guard seconds.isFinite, seconds > 0 else { throw error(EINVAL) }
        return .now() + seconds
    }

    init(accepting descriptor: Int32? = nil) throws {
        let socket = descriptor ?? Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Self.error() }
        var yes: Int32 = 1
        guard fcntl(socket, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0
        else {
            let failure = Self.error()
            Darwin.close(socket)
            throw failure
        }
        fd = socket
    }

    deinit { Darwin.close(fd) }

    func shutdown() {
        Darwin.shutdown(fd, SHUT_RDWR)
    }

    /// Darwin's sun_path is a fixed byte buffer. Reject truncation, including
    /// paths that fit in characters but exceed the limit in UTF-8 bytes.
    static func withAddress<T>(
        _ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T
    ) throws -> T {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { throw error(EINVAL) }
        let bytes = Array(url.path.utf8) + [0]
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw error(ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    func connect(to url: URL, by deadline: DispatchTime) throws {
        try Self.withAddress(url) { address, length in
            if Darwin.connect(fd, address, length) == 0 { return }
            guard errno == EINPROGRESS else { throw Self.error() }
            try wait(for: POLLOUT, by: deadline)
            var status: Int32 = 0
            var size = socklen_t(MemoryLayout.size(ofValue: status))
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &status, &size) == 0 else { throw Self.error() }
            guard status == 0 else { throw Self.error(status) }
        }
    }

    private func wait(for events: Int32, by deadline: DispatchTime) throws {
        var entry = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw Self.error(ETIMEDOUT) }
            let remaining = (deadline.uptimeNanoseconds - now) / 1_000_000
            let result = poll(&entry, 1, Int32(clamping: remaining + 1))
            if result > 0 { return } // recv/send or SO_ERROR reports the underlying failure.
            if result == 0 { throw Self.error(ETIMEDOUT) }
            if errno != EINTR { throw Self.error() }
        }
    }

    func read<T: Decodable>(_ type: T.Type, by deadline: DispatchTime) throws -> T {
        var message = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            try wait(for: POLLIN, by: deadline)
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw Self.error()
            }
            guard count > 0 else { throw Self.error(ECONNRESET) }
            let end = buffer[..<count].firstIndex(of: 0x0A) ?? count
            guard message.count + end <= Self.maxMessageBytes else { throw Self.error(EMSGSIZE) }
            message.append(contentsOf: buffer[..<end])
            if end < count {
                guard String(validating: message, as: UTF8.self) != nil else { throw Self.error(EILSEQ) }
                return try WallpaperJSON.decode(type, from: message)
            }
        }
    }

    func write<T: Encodable>(_ value: T, by deadline: DispatchTime) throws {
        var message = try WallpaperJSON.encode(value)
        guard message.count <= Self.maxMessageBytes else { throw Self.error(EMSGSIZE) }
        message.append(0x0A)
        try message.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(for: POLLOUT, by: deadline)
                let count = Darwin.send(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset, 0)
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw Self.error()
                }
                guard count > 0 else { throw Self.error(EPIPE) }
                offset += count
            }
        }
    }
}
