import EasyWallpapersCore
import Foundation
import Metal

typealias Object = [String: Any]
let version = "0.1.0"
struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

func fileURL(_ path: String) -> URL {
  URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}

func json(_ value: Any, pretty: Bool = false) throws -> String {
  let data = try JSONSerialization.data(
    withJSONObject: value,
    options: pretty
      ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      : [.sortedKeys, .withoutEscapingSlashes])
  return String(decoding: data, as: UTF8.self)
}

func object<T: Encodable>(_ value: T) throws -> Any {
  let encoder = JSONEncoder()
  encoder.dateEncodingStrategy = .iso8601
  return try JSONSerialization.jsonObject(with: encoder.encode(value))
}

@MainActor
struct CommandBackend {
  let directories: AppDirectories
  let socket: URL

  func execute(_ request: IPCRequest, apply: Bool = false, span: Bool = false) throws -> Object {
    let response: IPCResponse
    var running = true
    do {
      let longOperation: Set<IPCRequest.Action> = [.addImage, .addVideo, .addWeb, .addShader, .exportSnapshot]
      response = try IPCClient(socketURL: socket, timeout: longOperation.contains(request.action) ? 120 : 5).send(request)
    } catch let error as POSIXError where [.ENOENT, .ECONNREFUSED].contains(error.code) {
      running = false
      response = try offline(request)
    }
    guard response.ok else { throw Failure(response.error ?? "App rejected request") }
    var result = try object(response) as? Object ?? [:]
    result["running"] = running
    if let displays = response.displays {
      let config = try? ConfigStore(directories: directories).load()
      let slices = DesktopCanvasMath.computeSlices(for: displays, offsets: config?.displayCanvasOffsets ?? [:])
      result["canvas"] = try object(slices.first?.unifiedBoundsAppKit ?? .zero)
      result["slices"] = try slices.map { slice -> Object in
        [
          "displayID": slice.display.id,
          "normalizedRectTopLeft": try object(slice.normalizedRectTopLeft),
          "unifiedPixelWidth": slice.unifiedPixelWidth,
          "unifiedPixelHeight": slice.unifiedPixelHeight,
        ]
      }
    }
    if apply || span {
      guard let id = response.wallpaper?.id ?? request.wallpaperID else {
        throw Failure("Imported but app returned no ID. Check list.")
      }
      do {
        result["selection"] = try execute(
          .init(
            action: .set, wallpaperID: id, displayID: "all", layoutMode: span ? .span : nil,
            fitMode: request.fitMode))
      } catch {
        throw Failure("Imported \(id), but selection failed. \(error.localizedDescription)")
      }
    }
    return result
  }

  private func offline(_ r: IPCRequest) throws -> IPCResponse {
    let store = ConfigStore(directories: directories)
    if r.action == .set || r.action == .remove || r.action == .setPlayback
      || (r.action == .setParams && r.parameters != nil) {
      return try store.withExclusiveAccess { try offline(r, store: store) }
    }
    return try offline(r, store: store)
  }

  private func offline(_ r: IPCRequest, store: ConfigStore) throws -> IPCResponse {
    let library = WallpaperLibrary(directories: directories)
    if r.action == .exportSnapshot {
      throw Failure("Launch EasyWallpapers or run EasyWallpapers --render-snapshot ...")
    }
    if r.action == .displays { return .init(displays: AppKitDisplayProvider.displays()) }
    var config = try store.load()
    let id = r.wallpaperID ?? (r.action == .setParams ? config.activeWallpaperID : "")
    func item() throws -> WallpaperItem {
      guard let value = library.wallpaper(id: id) else { throw Failure("Unknown wallpaper \(id)") }
      return value
    }
    switch r.action {
    case .status:
      return .init(
        status: .init(
          appVersion: version, enabled: config.enabled, isPaused: config.isPaused,
          pauseReason: "app not running", layoutMode: config.layoutMode,
          activeWallpaperID: config.activeWallpaperID,
          perDisplayWallpaperIDs: config.perDisplayWallpaperIDs,
          displayCanvasOffsets: config.displayCanvasOffsets,
          targetFPS: config.targetFPS.rawValue,
          motionPolicy: config.motionPolicy,
          displayCount: AppKitDisplayProvider.displays().count, animatingDisplayCount: 0,
          socketPath: socket.path))
    case .list:
      let catalog = try WallpaperItem.builtInWallpapers + library.importedWallpapers()
      return .init(wallpapers: catalog.map(config.resolved))
    case .set:
      let wallpaper = try item()
      guard config.selectWallpaper(id, displayID: r.displayID, layout: r.layoutMode,
                                   fit: r.fitMode, displays: AppKitDisplayProvider.displays()) else {
        throw Failure("Invalid display.")
      }
      try store.save(config)
      return .init(wallpaper: config.resolved(wallpaper))
    case .remove:
      try library.removeWallpaper(id: id)
      if config.activeWallpaperID == id { config.activeWallpaperID = AppConfig().activeWallpaperID }
      config.perDisplayWallpaperIDs = config.perDisplayWallpaperIDs.filter { $0.value != id }
      config.sceneParameterOverrides[id] = nil
      config.fitModeOverrides[id] = nil
    case .setParams:
      let wallpaper = try item()
      if let updates = r.parameters {
        config.sceneParameterOverrides[id] =
          updates.isEmpty ? nil : try config.resolvedParameters(for: wallpaper).merging(updates)
        try store.save(config)
      }
      return .init(wallpaper: config.resolved(wallpaper))
    case .setPlayback:
      if let v = r.enabled { config.enabled = v }
      if let v = r.isPaused { config.isPaused = v }
      if let v = r.targetFPS { config.targetFPS = v }
      if let v = r.motionPolicy { config.motionPolicy = v }
      else if let v = r.pauseOnFullscreen { config.pauseOnFullscreen = v }
      if let v = r.pauseOnBattery { config.pauseOnBattery = v }
      if let v = r.videoMuted { config.videoMuted = v }
      if let v = r.videoVolume {
        guard (0...1).contains(v) else { throw Failure("Invalid volume.") }
        config.videoVolume = v
      }
    case .setDisplayOffset:
      if let x = r.offsetX, !x.isFinite { throw Failure("Invalid offset") }
      if let y = r.offsetY, !y.isFinite { throw Failure("Invalid offset") }
      if r.displayID == nil || r.displayID == "all" {
        guard r.offsetX == nil && r.offsetY == nil else {
          throw Failure("Specify a display ID to set an offset")
        }
        config.displayCanvasOffsets.removeAll()
      } else {
        let displays = AppKitDisplayProvider.displays()
        let target: String
        if r.displayID == "main" {
          guard let main = displays.first(where: \.isMain) else { throw Failure("No main display") }
          target = main.id
        } else if let requested = r.displayID, displays.contains(where: { $0.id == requested }) {
          target = requested
        } else {
          throw Failure("Unknown display \(r.displayID ?? "")")
        }
        if r.offsetX == nil && r.offsetY == nil {
          config.displayCanvasOffsets[target] = nil
        } else {
          let current = config.displayCanvasOffsets[target] ?? DisplayCanvasOffset()
          let updated = DisplayCanvasOffset(x: r.offsetX ?? current.x, y: r.offsetY ?? current.y).clamped()
          config.displayCanvasOffsets[target] = updated.isZero ? nil : updated
        }
      }
    case .addImage, .addVideo, .addWeb, .addShader:
      return .init(wallpaper: try library.importWallpaper(r, validateShader: validateShader))
    default: throw Failure("Action requires the running app")
    }
    try store.save(config)
    return .init()
  }
}

private func validateShader(_ source: String) throws {
  guard let device = MTLCreateSystemDefaultDevice() else {
    throw Failure("Metal device required for shader validation")
  }
  _ = try WallpaperShader.pipeline(source: source, device: device)
}
