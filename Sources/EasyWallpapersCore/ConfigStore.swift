import Darwin
import Foundation

/// Shared paths for the app, CLI and tests. An injected base is the support
/// directory itself, so no production files are touched when using a fixture.
public struct AppDirectories: Equatable, Sendable {
    public static let productionBundleID = "de.sakros.EasyWallpapers"

    public static func defaultSupportDirectory(
        bundleID: String = Bundle.main.bundleIdentifier ?? productionBundleID
    ) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent(
            bundleID == productionBundleID ? "EasyWallpapers" : bundleID, isDirectory: true
        )
    }

    public let baseDirectory: URL
    public var wallpapersDirectory: URL { baseDirectory.appendingPathComponent("Wallpapers", isDirectory: true) }
    public var configFileURL: URL { baseDirectory.appendingPathComponent("config.json") }
    public var libraryIndexURL: URL { baseDirectory.appendingPathComponent("library.json") }
    public var socketFileURL: URL { baseDirectory.appendingPathComponent("control.sock") }

    public init(baseDirectory: URL = defaultSupportDirectory()) {
        self.baseDirectory = baseDirectory
    }

    public func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: wallpapersDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
}

/// Lock a stable directory inode. Atomic JSON replacement changes the inode of
/// the file itself, and an in-process lock cannot coordinate separate CLI runs.
func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    return try body()
}

/// Keep IPC and disk dates interoperable. Pretty printing is only used on disk
/// because a literal newline terminates a socket message.
enum WallpaperJSON {
    static func encode<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do { return try decode(type, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try encode(value, pretty: true).write(to: url, options: .atomic)
    }
}

/// Atomic replacement keeps readers from observing partial JSON. Missing
/// settings use first-run defaults. A malformed file is preserved and reported.
public struct ConfigStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    /// Serialize offline CLI edits from the initial read through the final save.
    package func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        try directories.ensureDirectories()
        return try withDirectoryLock(directories.baseDirectory, body)
    }

    public func load() throws -> AppConfig {
        try WallpaperJSON.load(AppConfig.self, from: directories.configFileURL) ?? AppConfig()
    }

    public func save(_ config: AppConfig) throws {
        try directories.ensureDirectories()
        try WallpaperJSON.save(config, to: directories.configFileURL)
    }
}
