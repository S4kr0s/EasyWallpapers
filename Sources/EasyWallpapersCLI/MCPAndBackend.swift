import EasyWallpapersCore
import Foundation
import Metal

typealias Object = [String: Any]
let version = "0.1.0"
struct Failure: LocalizedError { let errorDescription: String?; init(_ message: String) { errorDescription = message } }
func fileURL(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }
func json(_ value: Any, pretty: Bool = false) throws -> String {
    let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try JSONSerialization.data(withJSONObject: value, options: opts), as: UTF8.self)
}
func object<T: Encodable>(_ value: T) throws -> Any {
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return try JSONSerialization.jsonObject(with: e.encode(value))
}

@MainActor
struct CommandBackend {
    let directories: AppDirectories; let socket: URL

    func execute(_ request: IPCRequest, apply: Bool = false, span: Bool = false) throws -> Object {
        let response: IPCResponse; var running = true
        do {
            let slow: Set<IPCRequest.Action> = [.addImage, .addVideo, .addWeb, .addShader, .exportSnapshot]
            response = try IPCClient(socketURL: socket, timeout: slow.contains(request.action) ? 120 : 5).send(request)
        } catch let e as POSIXError where [.ENOENT, .ECONNREFUSED].contains(e.code) { running = false; response = try offline(request) }
        guard response.ok else { throw Failure(response.error ?? "App rejected request") }
        var result = try object(response) as? Object ?? [:]; result["running"] = running
        if let displays = response.displays {
            let offsets = (try? ConfigStore(directories: directories).load().displayCanvasOffsets) ?? [:]
            let slices = DesktopCanvasMath.computeSlices(for: displays, offsets: offsets)
            result["canvas"] = try object(slices.first?.unifiedBoundsAppKit ?? .zero)
            result["slices"] = try slices.map { s -> Object in
                ["displayID": s.display.id, "normalizedRectTopLeft": try object(s.normalizedRectTopLeft),
                 "unifiedPixelWidth": s.unifiedPixelWidth, "unifiedPixelHeight": s.unifiedPixelHeight]
            }
        }
        if apply || span {
            guard let id = response.wallpaper?.id ?? request.wallpaperID else { throw Failure("Imported but app returned no ID. Check list.") }
            do { result["selection"] = try execute(.init(action: .set, wallpaperID: id, displayID: "all", layoutMode: span ? .span : nil, fitMode: request.fitMode)) }
            catch { throw Failure("Imported \(id), but selection failed. \(error.localizedDescription)") }
        }
        return result
    }

    private func offline(_ r: IPCRequest) throws -> IPCResponse {
        let store = ConfigStore(directories: directories)
        return r.mutatesConfig ? try store.withExclusiveAccess { try offline(r, store: store) } : try offline(r, store: store)
    }

    private func offline(_ r: IPCRequest, store: ConfigStore) throws -> IPCResponse {
        if r.action == .exportSnapshot { throw Failure("Launch EasyWallpapers or run EasyWallpapers --render-snapshot ...") }
        if r.action == .displays { return .init(displays: AppKitDisplayProvider.displays()) }
        let library = WallpaperLibrary(directories: directories); var config = try store.load()
        let id = r.wallpaperID ?? (r.action == .setParams ? config.activeWallpaperID : "")
        func item() throws -> WallpaperItem { guard let v = library.wallpaper(id: id) else { throw Failure("Unknown wallpaper \(id)") }; return v }
        switch r.action {
        case .status:
            return .init(status: .init(appVersion: version, enabled: config.enabled, isPaused: config.isPaused, pauseReason: "app not running",
                                       layoutMode: config.layoutMode, activeWallpaperID: config.activeWallpaperID, perDisplayWallpaperIDs: config.perDisplayWallpaperIDs,
                                       displayCanvasOffsets: config.displayCanvasOffsets, targetFPS: config.targetFPS.rawValue, motionPolicy: config.motionPolicy,
                                       displayCount: AppKitDisplayProvider.displays().count, animatingDisplayCount: 0, socketPath: socket.path))
        case .list: return .init(wallpapers: (try WallpaperItem.builtInWallpapers + library.importedWallpapers()).map(config.resolved))
        case .set:
            let wp = try item()
            guard config.selectWallpaper(id, displayID: r.displayID, layout: r.layoutMode, fit: r.fitMode,
                                         displays: AppKitDisplayProvider.displays()) else { throw Failure("Invalid display.") }
            try store.save(config); return .init(wallpaper: config.resolved(wp))
        case .remove: try library.removeWallpaper(id: id); config.cleanupRemovedWallpaper(id)
        case .setParams:
            let wp = try item()
            if let updates = r.parameters {
                config.sceneParameterOverrides[id] = updates.isEmpty ? nil : try config.resolvedParameters(for: wp).merging(updates)
                try store.save(config)
            }
            return .init(wallpaper: config.resolved(wp))
        case .setPlayback: try config.applyPlayback(r)
        case .setDisplayOffset: try config.applyDisplayOffset(r, displays: AppKitDisplayProvider.displays())
        case .addImage, .addVideo, .addWeb, .addShader:
            return .init(wallpaper: try library.importWallpaper(r) { src in
                guard let device = MTLCreateSystemDefaultDevice() else { throw Failure("Metal device required for shader validation") }
                _ = try WallpaperShader.pipeline(source: src, device: device)
            })
        default: throw Failure("Action requires the running app")
        }
        try store.save(config); return .init()
    }
}

struct Tool {
    let name, description: String; let action: IPCRequest.Action; let fields, required: [String]
    init(_ n: String, _ d: String, _ a: IPCRequest.Action, _ f: [String] = [], _ r: [String] = []) {
        (name, description, action, fields, required) = (n, d, a, f, r)
    }
    static let imports = ["name", "path", "id", "tags", "author", "apply"]
    static let all: [Tool] = [
        Tool("get_status", "Read playback, selection and connection state.", .status),
        Tool("list_displays", "Read connected displays, AppKit bounds and normalized canvas slices.", .displays),
        Tool("list_wallpapers", "List built-in and imported scenes with IDs and parameters.", .list),
        Tool("set_wallpaper", "Select a wallpaper by ID. display_id accepts main, all or a display ID.", .set, ["wallpaper_id", "display_id", "layout_mode", "fit_mode"], ["wallpaper_id"]),
        Tool("add_image_wallpaper", "Copy a local image into the library. span applies across all displays.", .addImage, imports + ["fit_mode", "span"], ["path", "name"]),
        Tool("add_video_wallpaper", "Copy a local video. span applies across all displays.", .addVideo, imports + ["span"], ["path", "name"]),
        Tool("add_shader_wallpaper", "Import Metal from a file or inline source. Read easywallpapers://shader-guide first.", .addShader, imports + ["metal_source", "parameters"], ["name"]),
        Tool("add_web_wallpaper", "Import trusted inline HTML, an HTML file or a directory containing index.html.", .addWeb, imports + ["html_source"], ["name"]),
        Tool("update_scene_parameters", "Merge numeric scene controls or custom uniforms by name.", .setParams, ["wallpaper_id", "parameters"], ["wallpaper_id", "parameters"]),
        Tool("remove_wallpaper", "Delete an imported wallpaper and its stored assets.", .remove, ["wallpaper_id"], ["wallpaper_id"]),
        Tool("set_playback", "Change only the provided playback settings. Volume ranges from 0 to 1.", .setPlayback,
             ["enabled", "is_paused", "target_fps", "motion_policy", "pause_on_fullscreen", "pause_on_battery", "video_muted", "video_volume"]),
        Tool("set_display_offset", "Adjust a display's virtual X/Y wallpaper offset in AppKit points (+x right, +y up) for Span mode, or omit offset_x/offset_y to reset.",
             .setDisplayOffset, ["display_id", "offset_x", "offset_y"], ["display_id"]),
        Tool("export_snapshot", "Render a PNG with the running app. Defaults to active wallpaper at 3840 × 2160 and time zero.",
             .exportSnapshot, ["output_path", "wallpaper_id", "width", "height", "time"], ["output_path"]),
    ]

    var inline: String? { fields.first { $0.hasSuffix("_source") } }
    func property(_ key: String) -> Object {
        switch key {
        case "fit_mode": ["type": "string", "enum": ImageFitMode.allCases.map(\.rawValue)]
        case "layout_mode": ["type": "string", "enum": LayoutMode.allCases.map(\.rawValue)]
        case "motion_policy": ["type": "string", "enum": MotionPolicy.allCases.map(\.rawValue)]
        case "parameters": ["type": "object", "additionalProperties": ["type": "number"], "minProperties": 1]
        case "tags": ["type": "array", "items": ["type": "string"]]
        case "target_fps": ["type": "integer", "enum": FrameRateLimit.allCases.map(\.rawValue)]
        case "width", "height": ["type": "integer", "minimum": 1]; case "time", "offset_x", "offset_y": ["type": "number"]
        case "video_volume": ["type": "number", "minimum": 0, "maximum": 1]
        case "apply", "span", "enabled", "is_paused", "pause_on_fullscreen", "pause_on_battery", "video_muted": ["type": "boolean"]
        default: ["type": "string", "minLength": 1]
        }
    }
    var descriptor: Object {
        var schema: Object = ["type": "object", "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0, property($0)) }), "required": required, "additionalProperties": false]
        if let inline { schema["oneOf"] = [["required": ["path"]], ["required": [inline]]] }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    @MainActor func call(_ args: Object, backend: CommandBackend) throws -> Object {
        for key in required where args[key] == nil { throw Failure("Missing \(key)") }
        if let inline, (args[inline] == nil) == (args["path"] == nil) { throw Failure("Supply either path or \(inline)") }
        let aliases = ["id": "wallpaperID", "wallpaper_id": "wallpaperID", "display_id": "displayID", "layout_mode": "layoutMode", "fit_mode": "fitMode",
                       "html_source": "source", "metal_source": "source", "output_path": "outputPath", "is_paused": "isPaused", "target_fps": "targetFPS",
                       "motion_policy": "motionPolicy", "pause_on_fullscreen": "pauseOnFullscreen", "pause_on_battery": "pauseOnBattery",
                       "video_muted": "videoMuted", "video_volume": "videoVolume", "offset_x": "offsetX", "offset_y": "offsetY"]
        var payload: Object = ["action": action.rawValue]
        for (key, value) in args {
            guard fields.contains(key) else { throw Failure("Unexpected argument \(key)") }
            let invalid = Failure("Invalid \(key)")
            if value is NSNull { throw invalid }
            if let s = value as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw invalid }
            if key == "apply" || key == "span" { guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw invalid }; continue }
            if (key == "path" || key == "output_path"), let p = value as? String {
                guard !p.utf8.contains(0) else { throw invalid }; payload[aliases[key] ?? key] = fileURL(p).path
            } else { payload[aliases[key] ?? key] = value }
        }
        var req: IPCRequest
        do { req = try JSONDecoder().decode(IPCRequest.self, from: JSONSerialization.data(withJSONObject: payload)) }
        catch { throw Failure("Invalid arguments for \(name). Check types and allowed values in tools/list.") }
        if let p = req.parameters, p.isEmpty || p.keys.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { throw Failure("Expected named parameters") }
        if let v = req.videoVolume, !(0...1).contains(v) { throw Failure("Expected video_volume from 0 to 1") }
        if action == .exportSnapshot {
            (req.width, req.height, req.time) = (req.width ?? 3840, req.height ?? 2160, req.time ?? 0)
            guard (req.width ?? 0) > 0, (req.height ?? 0) > 0 else { throw Failure("Expected positive dimensions") }
        }
        return try backend.execute(req, apply: args["apply"] as? Bool ?? false, span: args["span"] as? Bool ?? false)
    }
}

@MainActor
struct MCPServer {
    let backend: CommandBackend
    let resources = ["status": "Playback and connection state", "displays": "Display canvas", "wallpapers": "Wallpaper catalog", "shader-guide": "Metal and HTML authoring"]
    static let guide = """
        Supply fragment float4 wallpaperFragment(WallpaperUniforms u [[buffer(0)]], float2 uv [[stage_in]]) { return float4(wallpaperGlobalUV(u, uv), 0.2, 1.0); }
        Local UV starts at top left. Use wallpaperGlobalUV for spanning. u includes time, resolution, unifiedResolution, sliceRect, panSpeed, panAmplitude, driftSpeed, starDensity, nebulaIntensity, oledBlackFloor, brightness and colorTemperature. The first 16 sorted custom names map to custom0.x through custom3.w.
        For HTML5/WebGL supply self-contained html_source or a directory with index.html and relative assets. Read window.easyWallpapers (displayId, sliceRect with x/y/width/height, unifiedWidth, unifiedHeight, layoutMode, parameters). Define window.onEasyWallpapersUpdate = parameters => { ... } to react to changes. Use requestAnimationFrame for automatic pausing.
        """
    func run() throws {
        while let line = readLine() { if let reply = respond(line) { try FileHandle.standardOutput.write(contentsOf: Data((try json(reply) + "\n").utf8)) } }
    }
    func respond(_ line: String) -> Object? {
        var id: Any = NSNull()
        func err(_ code: Int, _ msg: String) -> Object { ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]] }
        guard let value = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else { return err(-32700, "Parse error") }
        guard let msg = value as? Object, msg["jsonrpc"] as? String == "2.0", let method = msg["method"] as? String else { return err(-32600, "Invalid request") }
        guard let reqID = msg["id"] else { return nil }
        guard reqID is String || (reqID is NSNumber && CFGetTypeID(reqID as CFTypeRef) != CFBooleanGetTypeID()) else { return err(-32600, "Invalid id") }
        id = reqID
        guard let params = (msg["params"] ?? Object()) as? Object else { return err(-32602, "Invalid params") }
        var result: Object = [:]
        do {
            switch method {
            case "initialize": result = ["protocolVersion": "2024-11-05", "capabilities": ["tools": Object(), "resources": Object()], "serverInfo": ["name": "easywallpapers", "version": version]]
            case "ping": break
            case "tools/list": result["tools"] = Tool.all.map(\.descriptor)
            case "tools/call":
                guard let tool = Tool.all.first(where: { $0.name == params["name"] as? String }), let args = (params["arguments"] ?? Object()) as? Object else {
                    return err(-32602, "Unknown tool or invalid arguments")
                }
                let text: String
                do { text = try json(tool.call(args, backend: backend)); result["isError"] = false }
                catch { text = try json(["error": error.localizedDescription]); result["isError"] = true }
                result["content"] = [["type": "text", "text": text]]
            case "resources/list":
                result["resources"] = resources.keys.sorted().map { ["uri": "easywallpapers://" + $0, "name": resources[$0] ?? $0, "mimeType": $0 == "shader-guide" ? "text/plain" : "application/json"] }
            case "resources/read":
                guard let uri = params["uri"] as? String, let key = resources.keys.first(where: { uri == "easywallpapers://" + $0 }) else { return err(-32002, "Resource not found") }
                let guide = key == "shader-guide", act: IPCRequest.Action = key == "status" ? .status : key == "displays" ? .displays : .list
                let text = guide ? Self.guide : try json(backend.execute(.init(action: act)))
                result["contents"] = [["uri": uri, "mimeType": guide ? "text/plain" : "application/json", "text": text]]
            default: return err(-32601, "Method not found")
            }
        } catch { return err(-32603, error.localizedDescription) }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
