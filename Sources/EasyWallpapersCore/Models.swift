import Foundation
#if canImport(AppKit)
import AppKit
#endif

public enum WallpaperKind: String, Codable, CaseIterable, Sendable { case builtinScene, image, video, metalShader, webScene }
public enum LayoutMode: String, Codable, CaseIterable, Sendable { case span, clone, perDisplay }
public enum ImageFitMode: String, Codable, CaseIterable, Sendable { case fill, fit, stretch, center }
public enum FrameRateLimit: Int, Codable, CaseIterable, Sendable { case fps30 = 30, fps60 = 60, fps120 = 120 }
public enum MotionPolicy: String, Codable, CaseIterable, Sendable { case whenEmpty, whenVisible, always }

public enum BuiltinSceneID: String, Codable, CaseIterable, Sendable {
    case deepSpaceProbe16K = "deep-space-probe-16k", voidStarfieldOLED = "void-starfield-oled"
    case eventHorizonDrift = "event-horizon-drift", orbitalAuroraDark = "orbital-aurora-dark"
    public var displayName: String {
        switch self {
        case .deepSpaceProbe16K: "Deep Space Probe 16K"; case .voidStarfieldOLED: "OLED Void Starfield"
        case .eventHorizonDrift: "Deep Cosmos Nebula"; case .orbitalAuroraDark: "Dark Orbital Horizon"
        }
    }
}

package struct ConfigValidationError: LocalizedError, Sendable {
    public let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

public struct SceneParameters: Codable, Equatable, Sendable {
    public var panSpeed, panAmplitude, driftSpeed, starDensity: Double
    public var nebulaIntensity, oledBlackFloor, brightness, colorTemperature: Double
    public var customUniforms: [String: Double]

    private static let controls: [(String, String, WritableKeyPath<Self, Double>, ClosedRange<Double>)] = [
        ("panSpeed", "pan_speed", \.panSpeed, 0...2), ("panAmplitude", "pan_amplitude", \.panAmplitude, 0...1),
        ("driftSpeed", "drift_speed", \.driftSpeed, 0...2), ("starDensity", "star_density", \.starDensity, 0.1...2),
        ("nebulaIntensity", "nebula_intensity", \.nebulaIntensity, 0...1), ("oledBlackFloor", "oled_black_floor", \.oledBlackFloor, 0...1),
        ("brightness", "brightness", \.brightness, 0.2...2), ("colorTemperature", "color_temperature", \.colorTemperature, -1...1),
    ]

    public init(panSpeed: Double = 0.25, panAmplitude: Double = 0.45, driftSpeed: Double = 0.20,
                starDensity: Double = 1, nebulaIntensity: Double = 0.28, oledBlackFloor: Double = 0.92,
                brightness: Double = 1, colorTemperature: Double = 0, customUniforms: [String: Double] = [:]) {
        (self.panSpeed, self.panAmplitude, self.driftSpeed, self.starDensity) = (panSpeed, panAmplitude, driftSpeed, starDensity)
        (self.nebulaIntensity, self.oledBlackFloor, self.brightness, self.colorTemperature) = (nebulaIntensity, oledBlackFloor, brightness, colorTemperature)
        self.customUniforms = customUniforms
    }

    public static func defaults(for scene: BuiltinSceneID) -> Self {
        switch scene {
        case .deepSpaceProbe16K: Self(); case .voidStarfieldOLED: Self(nebulaIntensity: 0, oledBlackFloor: 1)
        case .eventHorizonDrift: Self(nebulaIntensity: 0.72); case .orbitalAuroraDark: Self(starDensity: 0.6, oledBlackFloor: 0.96)
        }
    }

    @discardableResult
    public mutating func apply(key: String, value: Double) -> Bool {
        guard value.isFinite, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let (_, _, kp, _) = Self.controls.first(where: { $0.0 == key || $0.1 == key }) {
            self[keyPath: kp] = value; self = clamped(); return true
        }
        guard Float(value).isFinite else { return false }
        customUniforms[key] = value; return true
    }

    package func merging(_ changes: [String: Double]) throws -> Self {
        var r = self
        for (k, v) in changes { guard r.apply(key: k, value: v) else { throw ConfigValidationError("Invalid parameter '\(k)'.") } }
        return r
    }

    public func clamped() -> Self {
        var r = self
        for (_, _, kp, range) in Self.controls { r[keyPath: kp] = min(max(range.lowerBound, r[keyPath: kp]), range.upperBound) }
        r.customUniforms = customUniforms.filter { Float($0.value).isFinite }
        return r
    }
}

public struct WallpaperItem: Codable, Identifiable, Equatable, Sendable {
    public var id, name: String; public var kind: WallpaperKind; public var builtinScene: BuiltinSceneID?
    public var relativeAssetPath, author: String?; public var fitMode: ImageFitMode
    public var sceneParameters: SceneParameters; public var tags: [String]; public var isBuiltIn: Bool
    public var createdAt: Date; public var pixelWidth, pixelHeight: Int?

    public init(id: String, name: String, kind: WallpaperKind, builtinScene: BuiltinSceneID? = nil,
                relativeAssetPath: String? = nil, fitMode: ImageFitMode = .fill,
                sceneParameters: SceneParameters = .init(), tags: [String] = [], author: String? = nil,
                isBuiltIn: Bool = false, createdAt: Date = Date(), pixelWidth: Int? = nil, pixelHeight: Int? = nil) {
        (self.id, self.name, self.kind, self.builtinScene, self.relativeAssetPath, self.fitMode) = (id, name, kind, builtinScene, relativeAssetPath, fitMode)
        (self.sceneParameters, self.tags, self.author, self.isBuiltIn, self.createdAt, self.pixelWidth, self.pixelHeight) =
            (sceneParameters, tags, author, isBuiltIn, createdAt, pixelWidth, pixelHeight)
    }

    private static func builtIn(_ s: BuiltinSceneID) -> Self {
        Self(id: s.rawValue, name: s.displayName, kind: .builtinScene, builtinScene: s,
             sceneParameters: .defaults(for: s), isBuiltIn: true, createdAt: Date(timeIntervalSince1970: 0))
    }
    public static let defaultBuiltIn = builtIn(.deepSpaceProbe16K)
    public static let builtInWallpapers: [Self] = BuiltinSceneID.allCases.map(builtIn)
}

public struct DisplayDescriptor: Codable, Identifiable, Equatable, Sendable {
    public var id, name: String; public var cgDisplayID: UInt32; public var frame: CGRect
    public var pixelWidth, pixelHeight: Int; public var backingScaleFactor, refreshRateHz: Double; public var isMain: Bool

    public init(id: String, cgDisplayID: UInt32, name: String, frame: CGRect, pixelWidth: Int,
                pixelHeight: Int, backingScaleFactor: Double, refreshRateHz: Double, isMain: Bool) {
        (self.id, self.cgDisplayID, self.name, self.frame, self.pixelWidth, self.pixelHeight,
         self.backingScaleFactor, self.refreshRateHz, self.isMain) =
            (id, cgDisplayID, name, frame, pixelWidth, pixelHeight, backingScaleFactor, refreshRateHz, isMain)
    }
}

#if canImport(AppKit)
@MainActor
public enum AppKitDisplayProvider {
    public static func displays() -> [DisplayDescriptor] {
        let screens = NSScreen.screens.compactMap { s -> (NSScreen, CGDirectDisplayID)? in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { (s, $0.uint32Value) }
        }
        func key(_ id: CGDirectDisplayID) -> String { "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))" }
        let groups = Dictionary(grouping: screens.map(\.1), by: key)
        return screens.map { s, id in
            let k = key(id), group = groups[k, default: []].sorted(), sc = s.backingScaleFactor
            let hz = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
            let uid = CGDisplaySerialNumber(id) == 0 || group.count > 1 ? "\(k)-\(group.firstIndex(of: id) ?? 0)" : k
            return DisplayDescriptor(id: uid, cgDisplayID: id, name: s.localizedName, frame: s.frame,
                                     pixelWidth: Int((s.frame.width * sc).rounded()), pixelHeight: Int((s.frame.height * sc).rounded()),
                                     backingScaleFactor: sc, refreshRateHz: hz > 0 ? hz : Double(s.maximumFramesPerSecond),
                                     isMain: id == CGMainDisplayID())
        }
    }
}
#endif

public struct DisplayCanvasOffset: Codable, Equatable, Sendable {
    public var x, y: Double
    public init(x: Double = 0, y: Double = 0) { self.x = x.isFinite ? x : 0; self.y = y.isFinite ? y : 0 }
    public var isZero: Bool { abs(x) < 0.01 && abs(y) < 0.01 }
    public func clamped() -> Self { Self(x: x.isFinite ? min(max(-8000, x), 8000) : 0, y: y.isFinite ? min(max(-8000, y), 8000) : 0) }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var enabled, isPaused, pauseOnBattery, ipcEnabled, videoMuted: Bool
    public var layoutMode: LayoutMode; public var activeWallpaperID: String
    public var perDisplayWallpaperIDs: [String: String]; public var displayCanvasOffsets: [String: DisplayCanvasOffset]
    public var sceneParameterOverrides: [String: SceneParameters]; public var fitModeOverrides: [String: ImageFitMode]
    public var targetFPS: FrameRateLimit; public var motionPolicy: MotionPolicy; public var videoVolume: Double

    public var pauseOnFullscreen: Bool { get { motionPolicy != .always } set { motionPolicy = newValue ? .whenVisible : .always } }

    private enum CodingKeys: String, CodingKey {
        case enabled, isPaused, layoutMode, activeWallpaperID, perDisplayWallpaperIDs, displayCanvasOffsets
        case sceneParameterOverrides, fitModeOverrides, targetFPS, motionPolicy, pauseOnBattery, ipcEnabled, videoMuted, videoVolume
    }
    private enum LegacyKeys: String, CodingKey { case pauseOnFullscreen }

    public init(enabled: Bool = true, isPaused: Bool = false, layoutMode: LayoutMode = .span,
                activeWallpaperID: String = BuiltinSceneID.deepSpaceProbe16K.rawValue,
                perDisplayWallpaperIDs: [String: String] = [:], displayCanvasOffsets: [String: DisplayCanvasOffset] = [:],
                sceneParameterOverrides: [String: SceneParameters] = [:], fitModeOverrides: [String: ImageFitMode] = [:],
                targetFPS: FrameRateLimit = .fps60, motionPolicy: MotionPolicy? = nil, pauseOnFullscreen: Bool = true,
                pauseOnBattery: Bool = false, ipcEnabled: Bool = true, videoMuted: Bool = true, videoVolume: Double = 0) {
        (self.enabled, self.isPaused, self.layoutMode, self.activeWallpaperID, self.perDisplayWallpaperIDs) =
            (enabled, isPaused, layoutMode, activeWallpaperID, perDisplayWallpaperIDs)
        (self.displayCanvasOffsets, self.sceneParameterOverrides, self.fitModeOverrides, self.targetFPS) =
            (displayCanvasOffsets, sceneParameterOverrides, fitModeOverrides, targetFPS)
        self.motionPolicy = motionPolicy ?? (pauseOnFullscreen ? .whenVisible : .always)
        (self.pauseOnBattery, self.ipcEnabled, self.videoMuted, self.videoVolume) = (pauseOnBattery, ipcEnabled, videoMuted, videoVolume)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), legacy = try decoder.container(keyedBy: LegacyKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled); isPaused = try c.decode(Bool.self, forKey: .isPaused)
        layoutMode = try c.decode(LayoutMode.self, forKey: .layoutMode); activeWallpaperID = try c.decode(String.self, forKey: .activeWallpaperID)
        perDisplayWallpaperIDs = try c.decode([String: String].self, forKey: .perDisplayWallpaperIDs)
        displayCanvasOffsets = try c.decodeIfPresent([String: DisplayCanvasOffset].self, forKey: .displayCanvasOffsets) ?? [:]
        sceneParameterOverrides = try c.decode([String: SceneParameters].self, forKey: .sceneParameterOverrides)
        fitModeOverrides = try c.decode([String: ImageFitMode].self, forKey: .fitModeOverrides)
        targetFPS = try c.decode(FrameRateLimit.self, forKey: .targetFPS)
        motionPolicy = try c.decodeIfPresent(MotionPolicy.self, forKey: .motionPolicy)
            ?? ((try legacy.decodeIfPresent(Bool.self, forKey: .pauseOnFullscreen) ?? true) ? .whenVisible : .always)
        pauseOnBattery = try c.decode(Bool.self, forKey: .pauseOnBattery); ipcEnabled = try c.decode(Bool.self, forKey: .ipcEnabled)
        videoMuted = try c.decode(Bool.self, forKey: .videoMuted); videoVolume = try c.decode(Double.self, forKey: .videoVolume)
    }

    package mutating func selectWallpaper(_ id: String, displayID: String?, layout: LayoutMode?,
                                          fit: ImageFitMode?, displays: [DisplayDescriptor]) -> Bool {
        if let displayID, displayID != "all" {
            let d = displays.first { displayID == "main" ? $0.isMain : $0.id == displayID }
            guard let d, layout == nil || layout == .perDisplay else { return false }
            perDisplayWallpaperIDs[d.id] = id; layoutMode = .perDisplay
        } else {
            activeWallpaperID = id
            if displayID == "all" { perDisplayWallpaperIDs.removeAll() }
            if let layout { layoutMode = layout }
        }
        if let fit { fitModeOverrides[id] = fit }
        return true
    }

    package mutating func applyPlayback(_ r: IPCRequest) throws {
        if let v = r.videoVolume, !(0...1).contains(v) { throw ConfigValidationError("Invalid volume.") }
        if let v = r.enabled { enabled = v }; if let v = r.isPaused { isPaused = v }; if let v = r.targetFPS { targetFPS = v }
        if let v = r.motionPolicy { motionPolicy = v } else if let v = r.pauseOnFullscreen { pauseOnFullscreen = v }
        if let v = r.pauseOnBattery { pauseOnBattery = v }; if let v = r.videoMuted { videoMuted = v }; if let v = r.videoVolume { videoVolume = v }
    }

    package mutating func applyDisplayOffset(_ r: IPCRequest, displays: [DisplayDescriptor]) throws {
        if let x = r.offsetX, !x.isFinite { throw ConfigValidationError("Invalid offset.") }
        if let y = r.offsetY, !y.isFinite { throw ConfigValidationError("Invalid offset.") }
        if r.displayID == nil || r.displayID == "all" {
            guard r.offsetX == nil && r.offsetY == nil else { throw ConfigValidationError("Specify a display ID to set an offset.") }
            displayCanvasOffsets.removeAll(); return
        }
        let target = r.displayID == "main" ? displays.first(where: \.isMain)?.id : displays.first(where: { $0.id == r.displayID })?.id
        guard let target else { throw ConfigValidationError("Invalid display.") }
        if r.offsetX == nil && r.offsetY == nil { displayCanvasOffsets[target] = nil; return }
        let cur = displayCanvasOffsets[target] ?? .init()
        let next = DisplayCanvasOffset(x: r.offsetX ?? cur.x, y: r.offsetY ?? cur.y).clamped()
        displayCanvasOffsets[target] = next.isZero ? nil : next
    }

    package mutating func cleanupRemovedWallpaper(_ id: String) {
        if activeWallpaperID == id { activeWallpaperID = BuiltinSceneID.deepSpaceProbe16K.rawValue }
        perDisplayWallpaperIDs = perDisplayWallpaperIDs.filter { $0.value != id }
        sceneParameterOverrides[id] = nil; fitModeOverrides[id] = nil
    }

    package func resolved(_ item: WallpaperItem) -> WallpaperItem {
        var r = item; r.sceneParameters = resolvedParameters(for: item); r.fitMode = fitModeOverrides[item.id] ?? item.fitMode; return r
    }
    public func resolvedWallpaperID(for displayID: String) -> String {
        layoutMode == .perDisplay ? (perDisplayWallpaperIDs[displayID] ?? activeWallpaperID) : activeWallpaperID
    }
    public func resolvedParameters(for item: WallpaperItem) -> SceneParameters { (sceneParameterOverrides[item.id] ?? item.sceneParameters).clamped() }
}
