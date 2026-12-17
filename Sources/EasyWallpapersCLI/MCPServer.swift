import EasyWallpapersCore
import Foundation

struct Tool {
  let name: String
  let description: String
  let action: IPCRequest.Action
  let fields: [String]
  let required: [String]

  init(
    _ name: String, _ description: String, _ action: IPCRequest.Action, _ fields: [String] = [],
    _ required: [String] = []
  ) {
    self.name = name
    self.description = description
    self.action = action
    self.fields = fields
    self.required = required
  }

  static let imports = ["name", "path", "id", "tags", "author", "apply"]
  static let all: [Tool] = [
    Tool("get_status", "Read playback, selection and connection state.", .status),
    Tool(
      "list_displays", "Read connected displays, AppKit bounds and normalized canvas slices.",
      .displays),
    Tool("list_wallpapers", "List built-in and imported scenes with IDs and parameters.", .list),
    Tool(
      "set_wallpaper", "Select a wallpaper by ID. display_id accepts main, all or a display ID.",
      .set, ["wallpaper_id", "display_id", "layout_mode", "fit_mode"], ["wallpaper_id"]),
    Tool(
      "add_image_wallpaper",
      "Copy a local image into the library. span applies across all displays.", .addImage,
      imports + ["fit_mode", "span"], ["path", "name"]),
    Tool(
      "add_video_wallpaper", "Copy a local video. span applies across all displays.", .addVideo,
      imports + ["span"], ["path", "name"]),
    Tool(
      "add_shader_wallpaper",
      "Import Metal from a file or inline source. Read easywallpapers://shader-guide first.",
      .addShader, imports + ["metal_source", "parameters"], ["name"]),
    Tool(
      "add_web_wallpaper",
      "Import trusted inline HTML, an HTML file or a directory containing index.html.", .addWeb,
      imports + ["html_source"], ["name"]),
    Tool(
      "update_scene_parameters", "Merge numeric scene controls or custom uniforms by name.",
      .setParams, ["wallpaper_id", "parameters"], ["wallpaper_id", "parameters"]),
    Tool(
      "remove_wallpaper", "Delete an imported wallpaper and its stored assets.", .remove,
      ["wallpaper_id"], ["wallpaper_id"]),
    Tool(
      "set_playback", "Change only the provided playback settings. Volume ranges from 0 to 1.",
      .setPlayback,
      [
        "enabled", "is_paused", "target_fps", "motion_policy", "pause_on_fullscreen",
        "pause_on_battery", "video_muted", "video_volume",
      ]),
    Tool(
      "set_display_offset",
      "Adjust a display's virtual X/Y wallpaper offset in AppKit points (+x right, +y up) for Span mode, or omit offset_x/offset_y to reset.",
      .setDisplayOffset, ["display_id", "offset_x", "offset_y"], ["display_id"]),
    Tool(
      "export_snapshot",
      "Render a PNG with the running app. Defaults to active wallpaper at 3840 × 2160 and time zero.",
      .exportSnapshot, ["output_path", "wallpaper_id", "width", "height", "time"], ["output_path"]),
  ]
  var inline: String? { fields.first { $0.hasSuffix("_source") } }
  func property(_ key: String) -> Object {
    switch key {
    case "fit_mode": return ["type": "string", "enum": ImageFitMode.allCases.map(\.rawValue)]
    case "layout_mode": return ["type": "string", "enum": LayoutMode.allCases.map(\.rawValue)]
    case "motion_policy": return ["type": "string", "enum": MotionPolicy.allCases.map(\.rawValue)]
    case "parameters":
      return ["type": "object", "additionalProperties": ["type": "number"], "minProperties": 1]
    case "tags": return ["type": "array", "items": ["type": "string"]]
    case "target_fps": return ["type": "integer", "enum": FrameRateLimit.allCases.map(\.rawValue)]
    case "width", "height": return ["type": "integer", "minimum": 1]
    case "time", "offset_x", "offset_y": return ["type": "number"]
    case "video_volume": return ["type": "number", "minimum": 0, "maximum": 1]
    case "apply", "span", "enabled", "is_paused", "pause_on_fullscreen", "pause_on_battery",
      "video_muted":
      return ["type": "boolean"]
    default: return ["type": "string", "minLength": 1]
    }
  }
  var descriptor: Object {
    var schema: Object = [
      "type": "object",
      "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0, property($0)) }),
      "required": required, "additionalProperties": false,
    ]
    if let inline { schema["oneOf"] = [["required": ["path"]], ["required": [inline]]] }
    return ["name": name, "description": description, "inputSchema": schema]
  }

  @MainActor func call(_ args: Object, backend: CommandBackend) throws -> Object {
    for key in required where args[key] == nil { throw Failure("Missing \(key)") }
    if let inline, (args[inline] == nil) == (args["path"] == nil) {
      throw Failure("Supply either path or \(inline)")
    }
    let aliases = [
      "id": "wallpaperID", "wallpaper_id": "wallpaperID", "display_id": "displayID",
      "layout_mode": "layoutMode", "fit_mode": "fitMode", "html_source": "source",
      "metal_source": "source", "output_path": "outputPath", "is_paused": "isPaused",
      "target_fps": "targetFPS", "motion_policy": "motionPolicy",
      "pause_on_fullscreen": "pauseOnFullscreen",
      "pause_on_battery": "pauseOnBattery", "video_muted": "videoMuted",
      "video_volume": "videoVolume", "offset_x": "offsetX", "offset_y": "offsetY",
    ]
    var payload: Object = ["action": action.rawValue]
    for (key, value) in args {
      guard fields.contains(key) else { throw Failure("Unexpected argument \(key)") }
      let invalid = Failure("Invalid \(key)")
      if value is NSNull { throw invalid }
      if let string = value as? String,
        string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        throw invalid
      }
      if ["apply", "span"].contains(key) {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
          throw invalid
        }
        continue
      }
      if ["path", "output_path"].contains(key), let path = value as? String {
        guard !path.utf8.contains(0) else { throw invalid }
        payload[aliases[key] ?? key] = fileURL(path).path
      } else {
        payload[aliases[key] ?? key] = value
      }
    }
    var request: IPCRequest
    do {
      request = try JSONDecoder().decode(
        IPCRequest.self, from: JSONSerialization.data(withJSONObject: payload))
    } catch {
      throw Failure("Invalid arguments for \(name). Check types and allowed values in tools/list.")
    }
    if let params = request.parameters,
      params.isEmpty
        || params.keys.contains(where: {
          $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
    {
      throw Failure("Expected named parameters")
    }
    if let volume = request.videoVolume, !(0...1).contains(volume) {
      throw Failure("Expected video_volume from 0 to 1")
    }
    if action == .exportSnapshot {
      request.width = request.width ?? 3840
      request.height = request.height ?? 2160
      request.time = request.time ?? 0
      guard (request.width ?? 0) > 0, (request.height ?? 0) > 0 else {
        throw Failure("Expected positive dimensions")
      }
    }
    return try backend.execute(
      request, apply: args["apply"] as? Bool ?? false, span: args["span"] as? Bool ?? false)
  }
}

@MainActor
struct MCPServer {
  let backend: CommandBackend
  let resources = [
    "status": "Playback and connection state", "displays": "Display canvas",
    "wallpapers": "Wallpaper catalog", "shader-guide": "Metal and HTML authoring",
  ]
  static let guide = """
    Supply fragment float4 wallpaperFragment(WallpaperUniforms u [[buffer(0)]], float2 uv [[stage_in]]) { return float4(wallpaperGlobalUV(u, uv), 0.2, 1.0); }
    Local UV starts at top left. Use wallpaperGlobalUV for spanning. u includes time, resolution, unifiedResolution, sliceRect, panSpeed, panAmplitude, driftSpeed, starDensity, nebulaIntensity, oledBlackFloor, brightness and colorTemperature. The first 16 sorted custom names map to custom0.x through custom3.w.
    For HTML5/WebGL supply self-contained html_source or a directory with index.html and relative assets. Read window.easyWallpapers (displayId, sliceRect with x/y/width/height, unifiedWidth, unifiedHeight, layoutMode, parameters). Define window.onEasyWallpapersUpdate = parameters => { ... } to react to changes. Use requestAnimationFrame for automatic pausing.
    """
  func run() throws {
    while let line = readLine() {
      if let reply = respond(line) {
        try FileHandle.standardOutput.write(contentsOf: Data((try json(reply) + "\n").utf8))
      }
    }
  }

  func respond(_ line: String) -> Object? {
    var id: Any = NSNull()
    func errorReply(_ code: Int, _ message: String) -> Object {
      ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
    guard
      let value = try? JSONSerialization.jsonObject(
        with: Data(line.utf8), options: .fragmentsAllowed)
    else { return errorReply(-32700, "Parse error") }
    guard let message = value as? Object, message["jsonrpc"] as? String == "2.0",
      let method = message["method"] as? String
    else { return errorReply(-32600, "Invalid request") }
    guard let requestID = message["id"] else { return nil }
    guard
      requestID is String
        || (requestID is NSNumber && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID())
    else { return errorReply(-32600, "Invalid id") }
    id = requestID
    guard let params = (message["params"] ?? Object()) as? Object else {
      return errorReply(-32602, "Invalid params")
    }
    var result: Object = [:]
    do {
      switch method {
      case "initialize":
        result = [
          "protocolVersion": "2024-11-05",
          "capabilities": ["tools": Object(), "resources": Object()],
          "serverInfo": ["name": "easywallpapers", "version": version],
        ]
      case "ping": break
      case "tools/list": result["tools"] = Tool.all.map(\.descriptor)
      case "tools/call":
        guard let tool = Tool.all.first(where: { $0.name == params["name"] as? String }),
          let args = (params["arguments"] ?? Object()) as? Object
        else { return errorReply(-32602, "Unknown tool or invalid arguments") }
        let text: String
        do {
          text = try json(tool.call(args, backend: backend))
          result["isError"] = false
        } catch {
          text = try json(["error": error.localizedDescription])
          result["isError"] = true
        }
        result["content"] = [["type": "text", "text": text]]
      case "resources/list":
        result["resources"] = resources.keys.sorted().map {
          [
            "uri": "easywallpapers://" + $0, "name": resources[$0] ?? $0,
            "mimeType": $0 == "shader-guide" ? "text/plain" : "application/json",
          ]
        }
      case "resources/read":
        guard let uri = params["uri"] as? String,
          let key = resources.keys.first(where: { uri == "easywallpapers://" + $0 })
        else { return errorReply(-32002, "Resource not found") }
        let action: IPCRequest.Action =
          key == "status" ? .status : key == "displays" ? .displays : .list
        let guide = key == "shader-guide"
        let text = guide ? Self.guide : try json(backend.execute(.init(action: action)))
        result["contents"] = [
          ["uri": uri, "mimeType": guide ? "text/plain" : "application/json", "text": text]
        ]
      default: return errorReply(-32601, "Method not found")
      }
    } catch { return errorReply(-32603, error.localizedDescription) }
    return ["jsonrpc": "2.0", "id": id, "result": result]
  }
}
