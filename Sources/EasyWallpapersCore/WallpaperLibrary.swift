import Foundation
import ImageIO

public enum WallpaperLibraryError: LocalizedError, Sendable {
    case invalidID, duplicateID, builtIn, notFound, invalidSource, unsafePath, invalidManifest

    public var errorDescription: String? {
        switch self {
        case .invalidID: return "Use 1–64 ASCII letters, digits, dots, underscores or hyphens, starting with a letter or digit. Consecutive dots are forbidden."
        case .duplicateID: return "That wallpaper ID is already in use."
        case .builtIn: return "Built-in wallpapers cannot be removed."
        case .notFound: return "Wallpaper not found."
        case .invalidSource: return "The wallpaper source is missing, unreadable or has an unsupported format."
        case .unsafePath: return "The wallpaper contains an unsafe path or unsupported file type."
        case .invalidManifest: return "The wallpaper library contains invalid or duplicate entries."
        }
    }
}

/// A file-backed library shared by the app and offline CLI processes.
public struct WallpaperLibrary: Sendable {
    public let directories: AppDirectories
    private typealias Failure = WallpaperLibraryError

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    private func withLibraryLock<T>(_ body: () throws -> T) throws -> T {
        try directories.ensureDirectories()
        let root = directories.wallpapersDirectory
        guard Self.fileType(root) == .typeDirectory else { throw Failure.unsafePath }
        return try withDirectoryLock(root, body)
    }

    /// Reject unsafe identifiers without rewriting them into another item's ID.
    public static func isValidID(_ id: String) -> Bool {
        guard (1...64).contains(id.utf8.count), !id.contains("..") else { return false }
        for (index, byte) in id.utf8.enumerated() {
            switch byte {
            case 48...57, 65...90, 97...122: continue
            case 45, 46, 95: if index == 0 { return false }
            default: return false
            }
        }
        return true
    }

    /// Built-ins remain available if the manifest cannot be read. Mutations
    /// always require a successful read, so a damaged index is never overwritten.
    public func allWallpapers() -> [WallpaperItem] {
        WallpaperItem.builtInWallpapers + ((try? importedWallpapers()) ?? [])
    }

    public func wallpaper(id: String) -> WallpaperItem? {
        allWallpapers().first { $0.id == id }
    }

    /// Reads the current index from disk, reporting any decoding or validation failure.
    public func importedWallpapers() throws -> [WallpaperItem] {
        let items = try WallpaperJSON.load([WallpaperItem].self, from: directories.libraryIndexURL) ?? []
        var ids = Set(BuiltinSceneID.allCases.map { $0.rawValue.lowercased() })
        for item in items {
            guard validEntry(item), ids.insert(item.id.lowercased()).inserted else {
                throw Failure.invalidManifest
            }
        }
        return items
    }

    private func validEntry(_ item: WallpaperItem) -> Bool {
        guard Self.isValidID(item.id), !item.isBuiltIn, item.builtinScene == nil,
              let path = item.relativeAssetPath, !path.utf8.contains(0) else { return false }
        // The filesystem splits on slash bytes even when a combining mark
        // makes the slash part of a larger Swift Character.
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].elementsEqual(item.id.utf8) else { return false }
        let filename = String(decoding: parts[1], as: UTF8.self)
        if item.kind == .webScene { return filename == "index.html" }
        return Self.extensions(for: item.kind).contains((filename as NSString).pathExtension.lowercased())
    }

    /// Treat the supplied entry as untrusted, even if it originally came from our index.
    public func resolveAssetURL(for item: WallpaperItem) -> URL? {
        guard validEntry(item), let path = item.relativeAssetPath else { return nil }
        let root = directories.wallpapersDirectory
        let url = root.appendingPathComponent(path)
        guard Self.fileType(root) == .typeDirectory,
              Self.fileType(url.deletingLastPathComponent()) == .typeDirectory,
              Self.fileType(url) == .typeRegular else { return nil }
        return url
    }

    /// Keep file validation, metadata, fit modes and inline-source semantics identical
    /// for the Studio importer, live IPC and the offline command-line helper.
    package func importWallpaper(_ request: IPCRequest, validateShader: (String) throws -> Void) throws -> WallpaperItem {
        guard (request.source == nil) != (request.path == nil) else { throw Failure.invalidSource }
        if let path = request.path, path.isEmpty || path.utf8.contains(0) { throw Failure.invalidSource }
        let file = request.path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let id = request.wallpaperID, tags = request.tags ?? [], author = request.author
        let fit = request.fitMode ?? .fill
        guard let name = request.name ?? file?.deletingPathExtension().lastPathComponent ?? id,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidSource }
        switch request.action {
        case .addImage:
            guard let file else { throw Failure.invalidSource }
            return try importImage(from: file, name: name, id: id, fitMode: fit, tags: tags, author: author)
        case .addVideo:
            guard let file else { throw Failure.invalidSource }
            return try importVideo(from: file, name: name, id: id, fitMode: fit, tags: tags, author: author)
        case .addShader:
            let source: String
            if let file {
                _ = try Self.checkedExtension(file, kind: .metalShader)
                source = try String(contentsOf: file, encoding: .utf8)
            } else if let inline = request.source { source = inline }
            else { throw Failure.invalidSource }
            let parameters = try SceneParameters().merging(request.parameters ?? [:])
            try validateShader(source)
            return try importMetalShaderSource(source, name: name, id: id, parameters: parameters,
                                               tags: tags, author: author)
        case .addWeb:
            if let file { return try importWebScene(from: file, name: name, id: id, tags: tags, author: author) }
            guard let html = request.source, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.invalidSource }
            return try importWebSceneHTML(html, name: name, id: id, tags: tags, author: author)
        default: throw Failure.invalidSource
        }
    }

    @discardableResult
    public func importImage(
        from sourceURL: URL, name: String, id: String? = nil, fitMode: ImageFitMode = .fill,
        tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        let ext = try Self.checkedExtension(sourceURL, kind: .image)
        return try install(id: id, name: name, kind: .image, filename: "image.\(ext)",
                           fitMode: fitMode, tags: tags, author: author) { url in
            try FileManager.default.copyItem(at: sourceURL, to: url)
        }
    }

    @discardableResult
    public func importVideo(
        from sourceURL: URL, name: String, id: String? = nil, fitMode: ImageFitMode = .fill,
        tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        let ext = try Self.checkedExtension(sourceURL, kind: .video)
        return try install(id: id, name: name, kind: .video, filename: "video.\(ext)",
                           fitMode: fitMode, tags: tags, author: author) { url in
            try FileManager.default.copyItem(at: sourceURL, to: url)
        }
    }

    @discardableResult
    public func importMetalShader(
        from sourceURL: URL, name: String, id: String? = nil, parameters: SceneParameters = .init(),
        tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        _ = try Self.checkedExtension(sourceURL, kind: .metalShader)
        return try install(id: id, name: name, kind: .metalShader, filename: "shader.metal",
                           parameters: parameters, tags: tags, author: author) { url in
            try FileManager.default.copyItem(at: sourceURL, to: url)
        }
    }

    @discardableResult
    public func importMetalShaderSource(
        _ source: String, name: String, id: String? = nil, parameters: SceneParameters = .init(),
        tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        try install(id: id, name: name, kind: .metalShader, filename: "shader.metal",
                    parameters: parameters, tags: tags, author: author) { url in
            try Data(source.utf8).write(to: url)
        }
    }

    /// Preserve relative references in a web directory. A single HTML file is
    /// installed alone under the same canonical entry point as a directory.
    @discardableResult
    public func importWebScene(
        from sourceURL: URL, name: String, id: String? = nil, tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        guard Self.fileType(sourceURL) == .typeDirectory else {
            _ = try Self.checkedExtension(sourceURL, kind: .webScene)
            return try install(id: id, name: name, kind: .webScene, filename: "index.html",
                               tags: tags, author: author) { url in
                try FileManager.default.copyItem(at: sourceURL, to: url)
            }
        }

        let root = sourceURL.resolvingSymlinksInPath()
        guard Self.fileType(root.appendingPathComponent("index.html")) != nil else {
            throw Failure.invalidSource
        }
        return try install(id: id, name: name, kind: .webScene, filename: "index.html",
                           tags: tags, author: author) { url in
            let destination = url.deletingLastPathComponent()
            guard !destination.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents)
            else { throw Failure.unsafePath }
            try Self.copyWebDirectory(root, to: destination, root: root)
        }
    }

    @discardableResult
    public func importWebSceneHTML(
        _ html: String, name: String, id: String? = nil, tags: [String] = [], author: String? = nil
    ) throws -> WallpaperItem {
        try install(id: id, name: name, kind: .webScene, filename: "index.html",
                    tags: tags, author: author) { url in
            try Data(html.utf8).write(to: url)
        }
    }

    /// Materialize links to in-bundle files. Never follow directory links (cycles),
    /// copy special devices, or leave links pointing back to the original bundle.
    private static func copyWebDirectory(_ source: URL, to destination: URL, root: URL) throws {
        let fm = FileManager.default
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let target = destination.appendingPathComponent(child.lastPathComponent)
            let resolved = child.resolvingSymlinksInPath()
            guard resolved.pathComponents.starts(with: root.pathComponents) else { throw Failure.unsafePath }
            switch fileType(resolved) {
            case .typeDirectory where fileType(child) == .typeDirectory:
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                try copyWebDirectory(resolved, to: target, root: root)
            case .typeRegular:
                try fm.copyItem(at: resolved, to: target)
                guard fileType(target) == .typeRegular else { throw Failure.unsafePath }
            default: throw Failure.unsafePath
            }
        }
    }

    private static func extensions(for kind: WallpaperKind) -> Set<String> {
        switch kind {
        case .image: return ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "bmp"]
        case .video: return ["mp4", "mov", "m4v"]
        case .metalShader: return ["metal"]
        case .webScene: return ["html"]
        case .builtinScene: return []
        }
    }

    private static func fileType(_ url: URL) -> FileAttributeType? {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
        return try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }

    private static func checkedExtension(_ url: URL, kind: WallpaperKind) throws -> String {
        let ext = url.pathExtension.lowercased()
        guard extensions(for: kind).contains(ext), fileType(url) == .typeRegular else {
            throw Failure.invalidSource
        }
        return ext
    }

    /// Only publish the index entry once the copy and metadata inspection succeed.
    private func install(
        id requestedID: String?, name: String, kind: WallpaperKind, filename: String,
        fitMode: ImageFitMode = .fill, parameters: SceneParameters = .init(),
        tags: [String], author: String?, write: (URL) throws -> Void
    ) throws -> WallpaperItem {
        let id = requestedID ?? UUID().uuidString.lowercased()
        guard Self.isValidID(id) else { throw Failure.invalidID }
        return try withLibraryLock {
            var items = try importedWallpapers()
            let reserved = BuiltinSceneID(rawValue: id.lowercased()) != nil
            guard !reserved, !items.contains(where: { $0.id.lowercased() == id.lowercased() }) else {
                throw Failure.duplicateID
            }
            let root = directories.wallpapersDirectory
            let folder = root.appendingPathComponent(id, isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                let url = folder.appendingPathComponent(filename)
                try write(url)
                guard Self.fileType(url) == .typeRegular else { throw Failure.invalidSource }
                var item = WallpaperItem(
                    id: id, name: name, kind: kind, relativeAssetPath: "\(id)/\(filename)",
                    fitMode: fitMode, sceneParameters: parameters.clamped(), tags: tags, author: author,
                    createdAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
                )
                if kind == .image {
                    // Query metadata without allocating a full-resolution bitmap.
                    let options = [kCGImageSourceShouldCache: false] as CFDictionary
                    guard let image = CGImageSourceCreateWithURL(url as CFURL, options),
                          let info = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any],
                          let width = info[kCGImagePropertyPixelWidth] as? Int,
                          let height = info[kCGImagePropertyPixelHeight] as? Int else { throw Failure.invalidSource }
                    item.pixelWidth = width
                    item.pixelHeight = height
                }
                items.append(item)
                try WallpaperJSON.save(items, to: directories.libraryIndexURL)
                return item
            } catch {
                try? fm.removeItem(at: folder)
                throw error
            }
        }
    }

    /// Allow removal of a stale entry even when its assets have already gone missing.
    public func removeWallpaper(id: String) throws {
        guard Self.isValidID(id) else { throw Failure.invalidID }
        guard BuiltinSceneID(rawValue: id.lowercased()) == nil else { throw Failure.builtIn }
        try withLibraryLock {
            var items = try importedWallpapers()
            guard let index = items.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
            let root = directories.wallpapersDirectory
            let folder = root.appendingPathComponent(id, isDirectory: true)
            let fm = FileManager.default
            let trash = root.appendingPathComponent(".remove-\(UUID())")
            let exists = Self.fileType(folder) != nil
            if exists { try fm.moveItem(at: folder, to: trash) }
            items.remove(at: index)
            do {
                try WallpaperJSON.save(items, to: directories.libraryIndexURL)
            } catch {
                if exists { try? fm.moveItem(at: trash, to: folder) }
                throw error
            }
            if exists { try fm.removeItem(at: trash) }
        }
    }
}
