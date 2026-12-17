import Darwin
import Foundation

/// A local, owner-only socket with one newline-delimited JSON exchange per connection.
/// The lock protects listener and client lifetimes. No lock is held during client
/// reads, writes or application callbacks, so handlers may safely call stop().
public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse

    public let socketURL: URL
    private let handler: Handler
    @TaskLocal private static var respondingSocket: IPCSocket?
    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "EasyWallpapers.IPC.accept")
    private let workers = DispatchQueue(label: "EasyWallpapers.IPC.io", attributes: .concurrent)
    private var listener: (socket: IPCSocket, source: DispatchSourceRead, file: SocketFile)?
    private var clients: [Int32: (socket: IPCSocket, task: Task<Void, Never>)] = [:]

    public init(socketURL: URL = AppDirectories().socketFileURL, handler: @escaping Handler) {
        self.socketURL = socketURL
        self.handler = handler
    }

    deinit { stop() }

    /// Repeated starts are harmless. Never replace a live server or a non-socket file.
    public func start() throws {
        try lock.withLock {
            guard listener == nil else { return }
            let socket = try IPCSocket()
            let url = socketURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try IPCSocket.withAddress(url) { address, length in
                if let existing = try SocketFile(url) {
                    let probe = try IPCSocket()
                    do {
                        try probe.connect(to: url, by: .now() + .milliseconds(250))
                        throw IPCSocket.error(EADDRINUSE)
                    } catch let failure as POSIXError where failure.code == .ECONNREFUSED {
                        try existing.unlinkIfUnchanged(url)
                    }
                }
                guard bind(socket.fd, address, length) == 0 else { throw IPCSocket.error() }
            }
            guard let file = try SocketFile(url) else { throw IPCSocket.error(ENOENT) }
            guard chmod(url.path, 0o600) == 0, listen(socket.fd, 16) == 0 else {
                let error = IPCSocket.error()
                try? file.unlinkIfUnchanged(url)
                throw error
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: acceptQueue)
            source.setEventHandler { [weak self] in self?.acceptPending(on: socket) }
            // Dispatch must relinquish the descriptor before its final close.
            source.setCancelHandler { withExtendedLifetime(socket) {} }
            listener = (socket, source, file)
            source.resume()
        }
    }

    /// Stop accepting immediately, wake pending I/O and cancel outstanding handlers.
    public func stop() {
        let pending: [Task<Void, Never>] = lock.withLock {
            guard let current = listener else { return [] }
            listener = nil
            current.source.cancel()
            try? current.file.unlinkIfUnchanged(socketURL)
            // Reload may disable IPC from inside its own handler. Keep just
            // that exchange alive long enough to acknowledge the change.
            let pending = clients.values.compactMap { client -> Task<Void, Never>? in
                guard client.socket !== Self.respondingSocket else { return nil }
                client.socket.shutdown()
                return client.task
            }
            clients.removeAll()
            return pending
        }
        // Cancellation callbacks are application code and may take the lock again.
        for task in pending { task.cancel() }
    }

    private func acceptPending(on socket: IPCSocket) {
        // Bound both admission work per dispatch and total outstanding requests.
        for _ in 0..<16 {
            let fd = accept(socket.fd, nil, nil)
            guard fd >= 0 else { return }
            guard let client = try? IPCSocket(accepting: fd) else { continue }
            var user: uid_t = 0
            var group: gid_t = 0
            guard getpeereid(fd, &user, &group) == 0, user == geteuid() else { continue }
            lock.withLock {
                guard listener?.socket === socket, clients.count < 16 else { return }
                let task = Task.detached { [weak self, handler, workers] in
                    await Self.serve(client, handler: handler, workers: workers)
                    self?.finish(fd)
                }
                clients[fd] = (client, task)
            }
        }
    }

    private func finish(_ fd: Int32) {
        lock.withLock { clients[fd] = nil }
    }

    /// Keep bounded poll waits off the cooperative Swift executor. The handler
    /// itself runs asynchronously, without occupying a worker while suspended.
    private static func serve(_ socket: IPCSocket, handler: Handler, workers: DispatchQueue) async {
        let response: IPCResponse
        do {
            let request: IPCRequest = try await withCheckedThrowingContinuation { continuation in
                workers.async {
                    continuation.resume(with: Result {
                        try socket.read(IPCRequest.self, by: .now() + .seconds(5))
                    })
                }
            }
            guard !Task.isCancelled else { return }
            response = await $respondingSocket.withValue(socket) { await handler(request) }
        } catch {
            response = .failure("Invalid IPC request. \(error.localizedDescription)")
        }
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            workers.async {
                defer { continuation.resume() }
                let deadline = DispatchTime.now() + .seconds(5)
                do {
                    try socket.write(response, by: deadline)
                } catch let error as POSIXError where error.code == .EMSGSIZE {
                    try? socket.write(IPCResponse.failure("Response exceeds 8 MiB."), by: deadline)
                } catch {
                    // A client may have disconnected after sending its request.
                }
            }
        }
    }

    /// Remember the filesystem identity so shutdown won't unlink a replacement.
    private struct SocketFile: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw IPCSocket.error()
            }
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
                throw IPCSocket.error(EADDRINUSE)
            }
            device = info.st_dev
            inode = info.st_ino
        }

        func unlinkIfUnchanged(_ url: URL) throws {
            if try SocketFile(url) == self, unlink(url.path) != 0 { throw IPCSocket.error() }
        }
    }
}
