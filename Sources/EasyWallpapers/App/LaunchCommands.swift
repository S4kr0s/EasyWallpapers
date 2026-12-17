import EasyKit
import EasyWallpapersCore
import Foundation
import Metal

@MainActor
enum LaunchCommands {
    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        if arguments.contains("--localization") {
            print(localizationReport())
            return true
        }
        if arguments.contains("--diagnose") {
            print(report())
            return true
        }
        guard let index = arguments.firstIndex(of: "--render-snapshot") else { return false }
        do {
            let job = try snapshot(arguments.suffix(from: index + 1))
            try job.render()
            print(job.output.path)
            return true
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func localizationReport() -> String {
        let copyright = Bundle.main.localizedInfoDictionary?["NSHumanReadableCopyright"] as? String
        return [("language", Bundle.main.preferredLocalizations.first ?? "?"), ("easykit", EasyLanguage.current),
                ("copyright", copyright ?? "?"), ("Library", String(localized: "Library")),
                ("Displays", String(localized: "Displays")), ("Settings…", String(localized: "Settings…")),
                ("Check for Updates…", String(localized: "Check for Updates…"))]
            .map { "\($0.0)\t\($0.1)" }.joined(separator: "\n")
    }

    static func report() -> String {
        let directories = AppDirectories()
        let displays = AppKitDisplayProvider.displays()
        let slices = DesktopCanvasMath.computeSlices(for: displays)
        var lines = [AppVersion.current.nameAndVersion, "Metal GPU: \(MTLCreateSystemDefaultDevice()?.name ?? "unavailable")",
                     "Displays: \(displays.count)"]
        if let canvas = slices.first {
            lines.append("Canvas: \(canvas.unifiedPixelWidth) × \(canvas.unifiedPixelHeight) px")
        }
        for slice in slices {
            let d = slice.display
            lines.append("\(d.name): \(d.pixelWidth) × \(d.pixelHeight) @ \(d.backingScaleFactor)x, \(d.refreshRateHz) Hz, slice: \(slice.normalizedRectTopLeft)")
        }
        do {
            let config = try ConfigStore(directories: directories).load()
            lines.append("Config: enabled=\(config.enabled) paused=\(config.isPaused) layout=\(config.layoutMode.rawValue) wallpaper=\(config.activeWallpaperID) fps=\(config.targetFPS.rawValue) ipc=\(config.ipcEnabled)")
        } catch { lines.append("Config: \(error.localizedDescription)") }
        lines.append("Wallpapers: \(WallpaperLibrary(directories: directories).allWallpapers().count)")
        lines.append("Socket: \(directories.socketFileURL.path)")
        return lines.joined(separator: "\n")
    }

    private static func snapshot(_ arguments: ArraySlice<String>) throws -> SnapshotJob {
        var args = arguments
        let invalid = WallpaperRenderError("Expected --render-snapshot OUTPUT [--wallpaper ID] [--width W] [--height H] [--time T] [--slice x,y,w,h] [--canvas-w W] [--canvas-h H]")
        guard let path = args.popFirst(), !path.hasPrefix("--") else { throw invalid }
        var request = IPCRequest(action: .exportSnapshot, outputPath: path)
        var slice = CGRect(x: 0, y: 0, width: 1, height: 1)
        var canvasWidth: Double?, canvasHeight: Double?
        while let key = args.popFirst() {
            guard let value = args.popFirst(), !value.hasPrefix("--") else { throw invalid }
            func number<T: LosslessStringConvertible>() throws -> T {
                guard let number = T(value) else { throw invalid }
                return number
            }
            switch key {
            case "--wallpaper": request.wallpaperID = value
            case "--width": request.width = try number() as Int
            case "--height": request.height = try number() as Int
            case "--time": request.time = try number() as Double
            case "--canvas-w": canvasWidth = try number() as Double
            case "--canvas-h": canvasHeight = try number() as Double
            case "--slice":
                let parts = try value.components(separatedBy: ",").map { part -> Double in
                    guard let n = Double(part), n.isFinite else { throw invalid }
                    return n
                }
                guard parts.count == 4, parts[2] > 0, parts[3] > 0 else { throw invalid }
                slice = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            default: throw invalid
            }
        }
        let config = try ConfigStore().load()
        let library = WallpaperLibrary()
        guard let item = library.wallpaper(id: request.wallpaperID ?? config.activeWallpaperID) else {
            throw WallpaperLibraryError.notFound
        }
        var job = try SnapshotJob(request, item: item, config: config, library: library)
        job.slice = slice
        job.canvas = CGSize(width: canvasWidth ?? Double(job.width) / slice.width,
                            height: canvasHeight ?? Double(job.height) / slice.height)
        return job
    }
}

/// Capture the selection before moving the GPU readback and PNG encoding off the UI thread.
struct SnapshotJob: Sendable {
    let output: URL
    let item: WallpaperItem
    let library: WallpaperLibrary
    let parameters: SceneParameters
    let width: Int, height: Int
    let time: Double
    var slice = CGRect(x: 0, y: 0, width: 1, height: 1)
    var canvas: CGSize?

    init(_ request: IPCRequest, item: WallpaperItem, config: AppConfig, library: WallpaperLibrary) throws {
        guard let path = request.outputPath, !path.isEmpty, !path.utf8.contains(0) else {
            throw WallpaperRenderError("Missing PNG output path.")
        }
        output = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        self.item = item
        self.library = library
        parameters = config.resolvedParameters(for: item)
        width = request.width ?? 3840
        height = request.height ?? 2160
        time = request.time ?? 0
    }

    func render() throws {
        guard item.kind == .builtinScene || item.kind == .metalShader else {
            throw WallpaperRenderError("Snapshots require a built-in scene or Metal shader.")
        }
        try MetalSnapshotRenderer.renderSnapshot(scene: item.builtinScene, customShaderSource: library.shaderSource(for: item),
            parameters: parameters, width: width, height: height, time: time, sliceRect: slice,
            unifiedResolution: canvas, to: output)
    }
}

extension WallpaperLibrary {
    func shaderSource(for item: WallpaperItem) throws -> String? {
        guard item.kind == .metalShader else { return nil }
        guard let url = resolveAssetURL(for: item) else { throw WallpaperLibraryError.invalidSource }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
