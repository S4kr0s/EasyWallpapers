import Darwin
import Foundation

public struct IPCRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case status, displays, list, set, addImage, addVideo, addShader, addWeb
        case remove, setParams, setPlayback, setDisplayOffset, exportSnapshot, reload
    }
    public var action: Action
    public var wallpaperID, displayID, path, source, name, author, outputPath: String?
    public var layoutMode: LayoutMode?; public var fitMode: ImageFitMode?
    public var tags: [String]?; public var parameters: [String: Double]?
    public var enabled, isPaused, pauseOnFullscreen, pauseOnBattery, videoMuted: Bool?
    public var targetFPS: FrameRateLimit?; public var motionPolicy: MotionPolicy?
    public var videoVolume, time, offsetX, offsetY: Double?; public var width, height: Int?

    package var mutatesConfig: Bool {
        action == .set || action == .remove || action == .setPlayback || action == .setDisplayOffset || (action == .setParams && parameters != nil)
    }

    public init(action: Action, wallpaperID: String? = nil, displayID: String? = nil, layoutMode: LayoutMode? = nil,
                fitMode: ImageFitMode? = nil, path: String? = nil, source: String? = nil, name: String? = nil,
                tags: [String]? = nil, author: String? = nil, parameters: [String: Double]? = nil,
                enabled: Bool? = nil, isPaused: Bool? = nil, targetFPS: FrameRateLimit? = nil,
                motionPolicy: MotionPolicy? = nil, pauseOnFullscreen: Bool? = nil, pauseOnBattery: Bool? = nil,
                videoMuted: Bool? = nil, videoVolume: Double? = nil, outputPath: String? = nil,
                width: Int? = nil, height: Int? = nil, time: Double? = nil, offsetX: Double? = nil, offsetY: Double? = nil) {
        (self.action, self.wallpaperID, self.displayID, self.layoutMode, self.fitMode) = (action, wallpaperID, displayID, layoutMode, fitMode)
        (self.path, self.source, self.name, self.tags, self.author, self.parameters) = (path, source, name, tags, author, parameters)
        (self.enabled, self.isPaused, self.targetFPS, self.motionPolicy) = (enabled, isPaused, targetFPS, motionPolicy)
        (self.pauseOnFullscreen, self.pauseOnBattery, self.videoMuted, self.videoVolume) = (pauseOnFullscreen, pauseOnBattery, videoMuted, videoVolume)
        (self.outputPath, self.width, self.height, self.time, self.offsetX, self.offsetY) = (outputPath, width, height, time, offsetX, offsetY)
    }
}

public struct StatusPayload: Codable, Equatable, Sendable {
    public var appVersion, activeWallpaperID, socketPath: String; public var enabled, isPaused: Bool; public var pauseReason: String?
    public var layoutMode: LayoutMode; public var perDisplayWallpaperIDs: [String: String]
    public var displayCanvasOffsets: [String: DisplayCanvasOffset]; public var targetFPS, displayCount, animatingDisplayCount: Int
    public var motionPolicy: MotionPolicy

    public init(appVersion: String, enabled: Bool, isPaused: Bool, pauseReason: String? = nil, layoutMode: LayoutMode,
                activeWallpaperID: String, perDisplayWallpaperIDs: [String: String],
                displayCanvasOffsets: [String: DisplayCanvasOffset] = [:], targetFPS: Int,
                motionPolicy: MotionPolicy = .whenVisible, displayCount: Int, animatingDisplayCount: Int? = nil, socketPath: String) {
        (self.appVersion, self.enabled, self.isPaused, self.pauseReason, self.layoutMode) = (appVersion, enabled, isPaused, pauseReason, layoutMode)
        (self.activeWallpaperID, self.perDisplayWallpaperIDs, self.displayCanvasOffsets) = (activeWallpaperID, perDisplayWallpaperIDs, displayCanvasOffsets)
        (self.targetFPS, self.motionPolicy, self.displayCount, self.socketPath) = (targetFPS, motionPolicy, displayCount, socketPath)
        self.animatingDisplayCount = animatingDisplayCount ?? (pauseReason == nil && enabled && !isPaused ? displayCount : 0)
    }
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public var ok: Bool; public var error, snapshotPath: String?; public var status: StatusPayload?
    public var displays: [DisplayDescriptor]?; public var wallpapers: [WallpaperItem]?; public var wallpaper: WallpaperItem?
    public init(ok: Bool = true, error: String? = nil, status: StatusPayload? = nil, displays: [DisplayDescriptor]? = nil,
                wallpapers: [WallpaperItem]? = nil, wallpaper: WallpaperItem? = nil, snapshotPath: String? = nil) {
        (self.ok, self.error, self.status, self.displays, self.wallpapers, self.wallpaper, self.snapshotPath) =
            (ok, error, status, displays, wallpapers, wallpaper, snapshotPath)
    }
    public static func failure(_ message: String) -> Self { Self(ok: false, error: message) }
}

public struct IPCClient: Sendable {
    public let socketURL: URL; public let timeout: TimeInterval
    public init(socketURL: URL = AppDirectories().socketFileURL, timeout: TimeInterval = 5) { (self.socketURL, self.timeout) = (socketURL, timeout) }
    public func send(_ request: IPCRequest) throws -> IPCResponse {
        let s = try IPCSocket(), dl = try IPCSocket.deadline(after: timeout)
        try s.connect(to: socketURL, by: dl); try s.write(request, by: dl); return try s.read(IPCResponse.self, by: dl)
    }
}

package final class IPCSocket: Sendable {
    let fd: Int32
    package static let maxMessageBytes = 8 * 1024 * 1024
    static func error(_ code: Int32 = errno) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    static func deadline(after seconds: TimeInterval) throws -> DispatchTime {
        guard seconds.isFinite, seconds > 0 else { throw error(EINVAL) }; return .now() + seconds
    }

    init(accepting descriptor: Int32? = nil) throws {
        let s = descriptor ?? Darwin.socket(AF_UNIX, SOCK_STREAM, 0); guard s >= 0 else { throw Self.error() }
        var yes: Int32 = 1
        guard fcntl(s, F_SETFD, FD_CLOEXEC) == 0, fcntl(s, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
            let err = Self.error(); Darwin.close(s); throw err
        }
        fd = s
    }
    deinit { Darwin.close(fd) }
    func shutdown() { Darwin.shutdown(fd, SHUT_RDWR) }

    static func withAddress<T>(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { throw error(EINVAL) }
        let bytes = Array(url.path.utf8) + [0]; var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX); addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw error(ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return try withUnsafePointer(to: &addr) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    func connect(to url: URL, by deadline: DispatchTime) throws {
        try Self.withAddress(url) { addr, len in
            if Darwin.connect(fd, addr, len) == 0 { return }
            guard errno == EINPROGRESS else { throw Self.error() }
            try wait(for: POLLOUT, by: deadline)
            var st: Int32 = 0, sz = socklen_t(MemoryLayout.size(ofValue: st))
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &st, &sz) == 0 else { throw Self.error() }
            guard st == 0 else { throw Self.error(st) }
        }
    }

    private func wait(for events: Int32, by deadline: DispatchTime) throws {
        var entry = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds; guard now < deadline.uptimeNanoseconds else { throw Self.error(ETIMEDOUT) }
            let r = poll(&entry, 1, Int32(clamping: (deadline.uptimeNanoseconds - now) / 1_000_000 + 1))
            if r > 0 { return }; if r == 0 { throw Self.error(ETIMEDOUT) }; if errno != EINTR { throw Self.error() }
        }
    }

    func read<T: Decodable>(_ type: T.Type, by deadline: DispatchTime) throws -> T {
        var msg = Data(), buf = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            try wait(for: POLLIN, by: deadline)
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; throw Self.error() }
            guard n > 0 else { throw Self.error(ECONNRESET) }
            let end = buf[..<n].firstIndex(of: 0x0A) ?? n
            guard msg.count + end <= Self.maxMessageBytes else { throw Self.error(EMSGSIZE) }
            msg.append(contentsOf: buf[..<end])
            if end < n {
                guard String(validating: msg, as: UTF8.self) != nil else { throw Self.error(EILSEQ) }
                return try WallpaperJSON.decode(type, from: msg)
            }
        }
    }

    func write<T: Encodable>(_ value: T, by deadline: DispatchTime) throws {
        var msg = try WallpaperJSON.encode(value); guard msg.count <= Self.maxMessageBytes else { throw Self.error(EMSGSIZE) }
        msg.append(0x0A)
        try msg.withUnsafeBytes { bytes in
            var off = 0
            while off < bytes.count {
                try wait(for: POLLOUT, by: deadline)
                let n = Darwin.send(fd, bytes.baseAddress?.advanced(by: off), bytes.count - off, 0)
                if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; throw Self.error() }
                guard n > 0 else { throw Self.error(EPIPE) }
                off += n
            }
        }
    }
}

public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse
    public let socketURL: URL; private let handler: Handler
    @TaskLocal private static var respondingSocket: IPCSocket?
    private let lock = NSLock(), acceptQueue = DispatchQueue(label: "EasyWallpapers.IPC.accept")
    private let workers = DispatchQueue(label: "EasyWallpapers.IPC.io", attributes: .concurrent)
    private var listener: (socket: IPCSocket, source: DispatchSourceRead, file: SocketFile)?
    private var clients: [Int32: (socket: IPCSocket, task: Task<Void, Never>)] = [:]

    public init(socketURL: URL = AppDirectories().socketFileURL, handler: @escaping Handler) { (self.socketURL, self.handler) = (socketURL, handler) }
    deinit { stop() }

    public func start() throws {
        try lock.withLock {
            guard listener == nil else { return }
            let socket = try IPCSocket()
            try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try IPCSocket.withAddress(socketURL) { addr, len in
                if let existing = try SocketFile(socketURL) {
                    do { try IPCSocket().connect(to: socketURL, by: .now() + .milliseconds(250)); throw IPCSocket.error(EADDRINUSE) }
                    catch let err as POSIXError where err.code == .ECONNREFUSED { try existing.unlinkIfUnchanged(socketURL) }
                }
                guard bind(socket.fd, addr, len) == 0 else { throw IPCSocket.error() }
            }
            guard let file = try SocketFile(socketURL) else { throw IPCSocket.error(ENOENT) }
            guard chmod(socketURL.path, 0o600) == 0, listen(socket.fd, 16) == 0 else {
                let err = IPCSocket.error(); try? file.unlinkIfUnchanged(socketURL); throw err
            }
            let src = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: acceptQueue)
            src.setEventHandler { [weak self] in self?.acceptPending(on: socket) }
            src.setCancelHandler { withExtendedLifetime(socket) {} }
            listener = (socket, src, file); src.resume()
        }
    }

    public func stop() {
        let pending: [Task<Void, Never>] = lock.withLock {
            guard let cur = listener else { return [] }
            listener = nil; cur.source.cancel(); try? cur.file.unlinkIfUnchanged(socketURL)
            let tasks = clients.values.compactMap { c -> Task<Void, Never>? in
                guard c.socket !== Self.respondingSocket else { return nil }; c.socket.shutdown(); return c.task
            }
            clients.removeAll(); return tasks
        }
        pending.forEach { $0.cancel() }
    }

    private func acceptPending(on socket: IPCSocket) {
        for _ in 0..<16 {
            let fd = accept(socket.fd, nil, nil); guard fd >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard let client = try? IPCSocket(accepting: fd), getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { continue }
            lock.withLock {
                guard listener?.socket === socket, clients.count < 16 else { return }
                clients[fd] = (client, Task.detached { [weak self, handler, workers] in
                    await Self.serve(client, handler: handler, workers: workers)
                    self?.lock.withLock { self?.clients[fd] = nil }
                })
            }
        }
    }

    private static func serve(_ socket: IPCSocket, handler: Handler, workers: DispatchQueue) async {
        let response: IPCResponse
        do {
            let req: IPCRequest = try await withCheckedThrowingContinuation { c in
                workers.async { c.resume(with: Result { try socket.read(IPCRequest.self, by: .now() + .seconds(5)) }) }
            }
            guard !Task.isCancelled else { return }
            response = await $respondingSocket.withValue(socket) { await handler(req) }
        } catch { response = .failure("Invalid IPC request. \(error.localizedDescription)") }
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            workers.async {
                defer { c.resume() }
                let dl = DispatchTime.now() + .seconds(5)
                do { try socket.write(response, by: dl) }
                catch let err as POSIXError where err.code == .EMSGSIZE { try? socket.write(IPCResponse.failure("Response exceeds 8 MiB."), by: dl) }
                catch {}
            }
        }
    }

    private struct SocketFile: Equatable {
        let device: dev_t, inode: ino_t
        init?(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { if errno == ENOENT { return nil }; throw IPCSocket.error() }
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else { throw IPCSocket.error(EADDRINUSE) }
            (device, inode) = (info.st_dev, info.st_ino)
        }
        func unlinkIfUnchanged(_ url: URL) throws { if try SocketFile(url) == self, unlink(url.path) != 0 { throw IPCSocket.error() } }
    }
}
