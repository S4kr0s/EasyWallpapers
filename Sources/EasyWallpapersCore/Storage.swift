import Darwin
import Foundation
import ImageIO

public struct AppDirectories: Equatable, Sendable {
    public static let productionBundleID = "de.sakros.EasyWallpapers"
    public static func defaultSupportDirectory(bundleID: String = Bundle.main.bundleIdentifier ?? productionBundleID) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent(bundleID == productionBundleID ? "EasyWallpapers" : bundleID, isDirectory: true)
    }
    public let baseDirectory: URL
    public var wallpapersDirectory: URL { baseDirectory.appendingPathComponent("Wallpapers", isDirectory: true) }
    public var configFileURL: URL { baseDirectory.appendingPathComponent("config.json") }
    public var libraryIndexURL: URL { baseDirectory.appendingPathComponent("library.json") }
    public var socketFileURL: URL { baseDirectory.appendingPathComponent("control.sock") }
    public init(baseDirectory: URL = defaultSupportDirectory()) { self.baseDirectory = baseDirectory }
    public func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: wallpapersDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_EXLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }; return try body()
}

enum WallpaperJSON {
    static func encode<T: Encodable>(_ value: T, pretty: Bool = false) throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        if pretty { e.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return try e.encode(value)
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return try d.decode(type, from: data)
    }
    static func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do { return try decode(type, from: Data(contentsOf: url)) } catch CocoaError.fileReadNoSuchFile { return nil }
    }
    static func save<T: Encodable>(_ value: T, to url: URL) throws { try encode(value, pretty: true).write(to: url, options: .atomic) }
}

public struct ConfigStore: Sendable {
    public let directories: AppDirectories
    public init(directories: AppDirectories = .init()) { self.directories = directories }
    package func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        try directories.ensureDirectories(); return try withDirectoryLock(directories.baseDirectory, body)
    }
    public func load() throws -> AppConfig { try WallpaperJSON.load(AppConfig.self, from: directories.configFileURL) ?? AppConfig() }
    public func save(_ config: AppConfig) throws { try directories.ensureDirectories(); try WallpaperJSON.save(config, to: directories.configFileURL) }
}

public enum WallpaperLibraryError: LocalizedError, Sendable {
    case invalidID, duplicateID, builtIn, notFound, invalidSource, unsafePath, invalidManifest
    public var errorDescription: String? {
        switch self {
        case .invalidID: "Use 1–64 ASCII letters, digits, dots, underscores or hyphens, starting with a letter or digit. Consecutive dots are forbidden."
        case .duplicateID: "That wallpaper ID is already in use."; case .builtIn: "Built-in wallpapers cannot be removed."
        case .notFound: "Wallpaper not found."; case .invalidSource: "The wallpaper source is missing, unreadable or has an unsupported format."
        case .unsafePath: "The wallpaper contains an unsafe path or unsupported file type."
        case .invalidManifest: "The wallpaper library contains invalid or duplicate entries."
        }
    }
}

public struct WallpaperLibrary: Sendable {
    public let directories: AppDirectories
    private typealias Failure = WallpaperLibraryError
    public init(directories: AppDirectories = .init()) { self.directories = directories }

    private func withLibraryLock<T>(_ body: () throws -> T) throws -> T {
        try directories.ensureDirectories(); let root = directories.wallpapersDirectory
        guard Self.fileType(root) == .typeDirectory else { throw Failure.unsafePath }
        return try withDirectoryLock(root, body)
    }

    public static func isValidID(_ id: String) -> Bool {
        guard (1...64).contains(id.utf8.count), !id.contains("..") else { return false }
        for (i, b) in id.utf8.enumerated() {
            switch b { case 48...57, 65...90, 97...122: continue; case 45, 46, 95: if i == 0 { return false }; default: return false }
        }
        return true
    }

    public func allWallpapers() -> [WallpaperItem] { WallpaperItem.builtInWallpapers + ((try? importedWallpapers()) ?? []) }
    public func wallpaper(id: String) -> WallpaperItem? { allWallpapers().first { $0.id == id } }

    public func importedWallpapers() throws -> [WallpaperItem] {
        let items = try WallpaperJSON.load([WallpaperItem].self, from: directories.libraryIndexURL) ?? []
        var ids = Set(BuiltinSceneID.allCases.map { $0.rawValue.lowercased() })
        for item in items { guard validEntry(item), ids.insert(item.id.lowercased()).inserted else { throw Failure.invalidManifest } }
        return items
    }

    private func validEntry(_ item: WallpaperItem) -> Bool {
        guard Self.isValidID(item.id), !item.isBuiltIn, item.builtinScene == nil,
              let path = item.relativeAssetPath, !path.utf8.contains(0) else { return false }
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].elementsEqual(item.id.utf8) else { return false }
        let file = String(decoding: parts[1], as: UTF8.self)
        return item.kind == .webScene ? file == "index.html" : Self.extensions(for: item.kind).contains((file as NSString).pathExtension.lowercased())
    }

    public func resolveAssetURL(for item: WallpaperItem) -> URL? {
        guard validEntry(item), let path = item.relativeAssetPath else { return nil }
        let root = directories.wallpapersDirectory, url = root.appendingPathComponent(path)
        guard Self.fileType(root) == .typeDirectory, Self.fileType(url.deletingLastPathComponent()) == .typeDirectory,
              Self.fileType(url) == .typeRegular else { return nil }
        return url
    }

    package func importWallpaper(_ r: IPCRequest, validateShader: (String) throws -> Void) throws -> WallpaperItem {
        guard (r.source == nil) != (r.path == nil) else { throw Failure.invalidSource }
        if let p = r.path, p.isEmpty || p.utf8.contains(0) { throw Failure.invalidSource }
        let file = r.path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let (id, tags, author, fit) = (r.wallpaperID, r.tags ?? [], r.author, r.fitMode ?? .fill)
        guard let name = r.name ?? file?.deletingPathExtension().lastPathComponent ?? id,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidSource }
        switch r.action {
        case .addImage:
            guard let file else { throw Failure.invalidSource }
            return try importImage(from: file, name: name, id: id, fitMode: fit, tags: tags, author: author)
        case .addVideo:
            guard let file else { throw Failure.invalidSource }
            return try importVideo(from: file, name: name, id: id, fitMode: fit, tags: tags, author: author)
        case .addShader:
            let src = try file.map { _ = try Self.checkedExtension($0, kind: .metalShader); return try String(contentsOf: $0, encoding: .utf8) } ?? r.source
            guard let src else { throw Failure.invalidSource }
            let params = try SceneParameters().merging(r.parameters ?? [:]); try validateShader(src)
            return try importMetalShaderSource(src, name: name, id: id, parameters: params, tags: tags, author: author)
        case .addWeb:
            if let file { return try importWebScene(from: file, name: name, id: id, tags: tags, author: author) }
            guard let html = r.source, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidSource }
            return try importWebSceneHTML(html, name: name, id: id, tags: tags, author: author)
        default: throw Failure.invalidSource
        }
    }

    @discardableResult public func importImage(from sourceURL: URL, name: String, id: String? = nil, fitMode: ImageFitMode = .fill, tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        try copyAsset(sourceURL, kind: .image, prefix: "image", name: name, id: id, fitMode: fitMode, tags: tags, author: author)
    }
    @discardableResult public func importVideo(from sourceURL: URL, name: String, id: String? = nil, fitMode: ImageFitMode = .fill, tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        try copyAsset(sourceURL, kind: .video, prefix: "video", name: name, id: id, fitMode: fitMode, tags: tags, author: author)
    }
    @discardableResult public func importMetalShader(from sourceURL: URL, name: String, id: String? = nil, parameters: SceneParameters = .init(), tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        try copyAsset(sourceURL, kind: .metalShader, fixedName: "shader.metal", name: name, id: id, parameters: parameters, tags: tags, author: author)
    }
    @discardableResult public func importMetalShaderSource(_ source: String, name: String, id: String? = nil, parameters: SceneParameters = .init(), tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        try install(id: id, name: name, kind: .metalShader, filename: "shader.metal", parameters: parameters, tags: tags, author: author) { try Data(source.utf8).write(to: $0) }
    }
    @discardableResult public func importWebScene(from sourceURL: URL, name: String, id: String? = nil, tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        guard Self.fileType(sourceURL) == .typeDirectory else {
            return try copyAsset(sourceURL, kind: .webScene, fixedName: "index.html", name: name, id: id, tags: tags, author: author)
        }
        let root = sourceURL.resolvingSymlinksInPath()
        guard Self.fileType(root.appendingPathComponent("index.html")) != nil else { throw Failure.invalidSource }
        return try install(id: id, name: name, kind: .webScene, filename: "index.html", tags: tags, author: author) { url in
            let dst = url.deletingLastPathComponent()
            guard !dst.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents) else { throw Failure.unsafePath }
            try Self.copyWebDirectory(root, to: dst, root: root)
        }
    }
    @discardableResult public func importWebSceneHTML(_ html: String, name: String, id: String? = nil, tags: [String] = [], author: String? = nil) throws -> WallpaperItem {
        try install(id: id, name: name, kind: .webScene, filename: "index.html", tags: tags, author: author) { try Data(html.utf8).write(to: $0) }
    }

    private func copyAsset(_ url: URL, kind: WallpaperKind, prefix: String? = nil, fixedName: String? = nil, name: String,
                           id: String?, fitMode: ImageFitMode = .fill, parameters: SceneParameters = .init(),
                           tags: [String], author: String?) throws -> WallpaperItem {
        let ext = try Self.checkedExtension(url, kind: kind)
        return try install(id: id, name: name, kind: kind, filename: fixedName ?? "\(prefix ?? "asset").\(ext)",
                           fitMode: fitMode, parameters: parameters, tags: tags, author: author) { try FileManager.default.copyItem(at: url, to: $0) }
    }

    private static func copyWebDirectory(_ source: URL, to destination: URL, root: URL) throws {
        let fm = FileManager.default
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let target = destination.appendingPathComponent(child.lastPathComponent), resolved = child.resolvingSymlinksInPath()
            guard resolved.pathComponents.starts(with: root.pathComponents) else { throw Failure.unsafePath }
            switch fileType(resolved) {
            case .typeDirectory where fileType(child) == .typeDirectory:
                try fm.createDirectory(at: target, withIntermediateDirectories: false); try copyWebDirectory(resolved, to: target, root: root)
            case .typeRegular:
                try fm.copyItem(at: resolved, to: target); guard fileType(target) == .typeRegular else { throw Failure.unsafePath }
            default: throw Failure.unsafePath
            }
        }
    }

    private static func extensions(for kind: WallpaperKind) -> Set<String> {
        switch kind { case .image: ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "bmp"]; case .video: ["mp4", "mov", "m4v"]
                      case .metalShader: ["metal"]; case .webScene: ["html"]; case .builtinScene: [] }
    }
    private static func fileType(_ url: URL) -> FileAttributeType? {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
        return try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }
    private static func checkedExtension(_ url: URL, kind: WallpaperKind) throws -> String {
        let ext = url.pathExtension.lowercased()
        guard extensions(for: kind).contains(ext), fileType(url) == .typeRegular else { throw Failure.invalidSource }
        return ext
    }

    private func install(id requestedID: String?, name: String, kind: WallpaperKind, filename: String, fitMode: ImageFitMode = .fill,
                         parameters: SceneParameters = .init(), tags: [String], author: String?, write: (URL) throws -> Void) throws -> WallpaperItem {
        let id = requestedID ?? UUID().uuidString.lowercased()
        guard Self.isValidID(id) else { throw Failure.invalidID }
        return try withLibraryLock {
            var items = try importedWallpapers()
            guard BuiltinSceneID(rawValue: id.lowercased()) == nil, !items.contains(where: { $0.id.lowercased() == id.lowercased() }) else { throw Failure.duplicateID }
            let folder = directories.wallpapersDirectory.appendingPathComponent(id, isDirectory: true), fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                let url = folder.appendingPathComponent(filename); try write(url)
                guard Self.fileType(url) == .typeRegular else { throw Failure.invalidSource }
                var item = WallpaperItem(id: id, name: name, kind: kind, relativeAssetPath: "\(id)/\(filename)", fitMode: fitMode,
                                         sceneParameters: parameters.clamped(), tags: tags, author: author,
                                         createdAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)))
                if kind == .image {
                    let opts = [kCGImageSourceShouldCache: false] as CFDictionary
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, opts),
                          let info = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any],
                          let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int else { throw Failure.invalidSource }
                    (item.pixelWidth, item.pixelHeight) = (w, h)
                }
                items.append(item); try WallpaperJSON.save(items, to: directories.libraryIndexURL); return item
            } catch { try? fm.removeItem(at: folder); throw error }
        }
    }

    public func removeWallpaper(id: String) throws {
        guard Self.isValidID(id) else { throw Failure.invalidID }
        guard BuiltinSceneID(rawValue: id.lowercased()) == nil else { throw Failure.builtIn }
        try withLibraryLock {
            var items = try importedWallpapers()
            guard let idx = items.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
            let root = directories.wallpapersDirectory, fm = FileManager.default
            let folder = root.appendingPathComponent(id, isDirectory: true), trash = root.appendingPathComponent(".remove-\(UUID())")
            let exists = Self.fileType(folder) != nil
            if exists { try fm.moveItem(at: folder, to: trash) }
            items.remove(at: idx)
            do { try WallpaperJSON.save(items, to: directories.libraryIndexURL) }
            catch { if exists { try? fm.moveItem(at: trash, to: folder) }; throw error }
            if exists { try fm.removeItem(at: trash) }
        }
    }
}
