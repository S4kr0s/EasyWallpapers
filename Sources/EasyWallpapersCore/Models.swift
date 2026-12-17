import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// The renderer and asset format associated with a library entry.
public enum WallpaperKind: String, Codable, CaseIterable, Sendable {
    case builtinScene, image, video, metalShader, webScene
}

/// Persistent IDs, ordered as they appear in the built-in collection.
public enum BuiltinSceneID: String, Codable, CaseIterable, Sendable {
    case deepSpaceProbe16K = "deep-space-probe-16k"
    case voidStarfieldOLED = "void-starfield-oled"
    case eventHorizonDrift = "event-horizon-drift"
    case orbitalAuroraDark = "orbital-aurora-dark"

    public var displayName: String {
        switch self {
        case .deepSpaceProbe16K: return "Deep Space Probe 16K"
        case .voidStarfieldOLED: return "OLED Void Starfield"
        case .eventHorizonDrift: return "Deep Cosmos Nebula"
        case .orbitalAuroraDark: return "Dark Orbital Horizon"
        }
    }
}

/// Span shares one canvas. Clone repeats the selection on each display.
public enum LayoutMode: String, Codable, CaseIterable, Sendable {
    case span, clone, perDisplay
}

public enum ImageFitMode: String, Codable, CaseIterable, Sendable {
    case fill, fit, stretch, center
}

public enum FrameRateLimit: Int, Codable, CaseIterable, Sendable {
    case fps30 = 30, fps60 = 60, fps120 = 120
}

/// Per-display background animation rule.
public enum MotionPolicy: String, Codable, CaseIterable, Sendable {
    /// Animate a display only when no app windows cover its desktop.
    case whenEmpty
    /// Animate whenever the display is on a desktop space (visible directly or behind Liquid Glass).
    case whenVisible
    /// Keep animating on every display even behind fullscreen spaces.
    case always
}

/// Renderer controls. Custom uniform names are case-sensitive and retain their original spelling.
public struct SceneParameters: Codable, Equatable, Sendable {
    public var panSpeed: Double
    public var panAmplitude: Double
    public var driftSpeed: Double
    public var starDensity: Double
    public var nebulaIntensity: Double
    public var oledBlackFloor: Double
    public var brightness: Double
    public var colorTemperature: Double
    public var customUniforms: [String: Double]

    public init(
        panSpeed: Double = 0.25, panAmplitude: Double = 0.45, driftSpeed: Double = 0.20,
        starDensity: Double = 1, nebulaIntensity: Double = 0.28, oledBlackFloor: Double = 0.92,
        brightness: Double = 1, colorTemperature: Double = 0, customUniforms: [String: Double] = [:]
    ) {
        self.panSpeed = panSpeed
        self.panAmplitude = panAmplitude
        self.driftSpeed = driftSpeed
        self.starDensity = starDensity
        self.nebulaIntensity = nebulaIntensity
        self.oledBlackFloor = oledBlackFloor
        self.brightness = brightness
        self.colorTemperature = colorTemperature
        self.customUniforms = customUniforms
    }

    public static func defaults(for scene: BuiltinSceneID) -> Self {
        switch scene {
        case .deepSpaceProbe16K: return Self()
        case .voidStarfieldOLED: return Self(nebulaIntensity: 0, oledBlackFloor: 1)
        case .eventHorizonDrift: return Self(nebulaIntensity: 0.72)
        case .orbitalAuroraDark: return Self(starDensity: 0.6, oledBlackFloor: 0.96)
        }
    }

    /// Accept either naming convention for standard controls. Reject empty keys and
    /// non-finite numbers, which cannot make a round trip through JSON.
    @discardableResult
    public mutating func apply(key: String, value: Double) -> Bool {
        guard value.isFinite, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        switch key {
        case "panSpeed", "pan_speed": panSpeed = value
        case "panAmplitude", "pan_amplitude": panAmplitude = value
        case "driftSpeed", "drift_speed": driftSpeed = value
        case "starDensity", "star_density": starDensity = value
        case "nebulaIntensity", "nebula_intensity": nebulaIntensity = value
        case "oledBlackFloor", "oled_black_floor": oledBlackFloor = value
        case "brightness": brightness = value
        case "colorTemperature", "color_temperature": colorTemperature = value
        default:
            // Custom controls are uploaded as Metal floats without a fixed range.
            guard Float(value).isFinite else { return false }
            customUniforms[key] = value
            return true
        }
        self = clamped()
        return true
    }

    package func merging(_ changes: [String: Double]) throws -> Self {
        var result = self
        for (key, value) in changes {
            guard result.apply(key: key, value: value) else { throw ParameterError(key: key) }
        }
        return result
    }

    private struct ParameterError: LocalizedError {
        let key: String
        var errorDescription: String? { "Invalid parameter '\(key)'." }
    }

    /// Enforce rendering limits even for configurations edited outside the app.
    public func clamped() -> Self {
        func limit(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(range.lowerBound, value), range.upperBound)
        }
        return Self(
            panSpeed: limit(panSpeed, 0...2), panAmplitude: limit(panAmplitude, 0...1),
            driftSpeed: limit(driftSpeed, 0...2), starDensity: limit(starDensity, 0.1...2),
            nebulaIntensity: limit(nebulaIntensity, 0...1), oledBlackFloor: limit(oledBlackFloor, 0...1),
            brightness: limit(brightness, 0.2...2), colorTemperature: limit(colorTemperature, -1...1),
            customUniforms: customUniforms.filter { Float($0.value).isFinite }
        )
    }
}

/// A portable library entry. Imported paths are relative to the Wallpapers directory.
public struct WallpaperItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: WallpaperKind
    public var builtinScene: BuiltinSceneID?
    public var relativeAssetPath: String?
    public var fitMode: ImageFitMode
    public var sceneParameters: SceneParameters
    public var tags: [String]
    public var author: String?
    public var isBuiltIn: Bool
    public var createdAt: Date
    public var pixelWidth: Int?
    public var pixelHeight: Int?

    public init(
        id: String, name: String, kind: WallpaperKind, builtinScene: BuiltinSceneID? = nil,
        relativeAssetPath: String? = nil, fitMode: ImageFitMode = .fill,
        sceneParameters: SceneParameters = .init(), tags: [String] = [], author: String? = nil,
        isBuiltIn: Bool = false, createdAt: Date = Date(), pixelWidth: Int? = nil, pixelHeight: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.builtinScene = builtinScene
        self.relativeAssetPath = relativeAssetPath
        self.fitMode = fitMode
        self.sceneParameters = sceneParameters
        self.tags = tags
        self.author = author
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// A fixed date keeps built-in entries identical across loads and launches.
    public static var builtInWallpapers: [Self] {
        BuiltinSceneID.allCases.map { scene in
            Self(id: scene.rawValue, name: scene.displayName, kind: .builtinScene,
                 builtinScene: scene, sceneParameters: .defaults(for: scene),
                 isBuiltIn: true, createdAt: Date(timeIntervalSince1970: 0))
        }
    }
}

/// A snapshot of a screen. The frame uses global AppKit points and a bottom-left origin.
public struct DisplayDescriptor: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var cgDisplayID: UInt32
    public var name: String
    public var frame: CGRect
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var backingScaleFactor: Double
    public var refreshRateHz: Double
    public var isMain: Bool

    public init(
        id: String, cgDisplayID: UInt32, name: String, frame: CGRect, pixelWidth: Int,
        pixelHeight: Int, backingScaleFactor: Double, refreshRateHz: Double, isMain: Bool
    ) {
        self.id = id
        self.cgDisplayID = cgDisplayID
        self.name = name
        self.frame = frame
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.backingScaleFactor = backingScaleFactor
        self.refreshRateHz = refreshRateHz
        self.isMain = isMain
    }
}

#if canImport(AppKit)
/// Capture AppKit state on the main actor before passing descriptors to render workers.
@MainActor
public enum AppKitDisplayProvider {
    public static func displays() -> [DisplayDescriptor] {
        let screens = NSScreen.screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return (screen, number.uint32Value)
        }
        // Keep real serials stable across reconnects. Rank otherwise indistinguishable
        // panels by CG ID so that changing which screen is primary won't renumber them.
        func identity(_ id: CGDirectDisplayID) -> String {
            "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
        }
        let groups = Dictionary(grouping: screens.map(\.1), by: identity)
        return screens.map { screen, id in
            let key = identity(id)
            let group = groups[key, default: []].sorted()
            let index = group.firstIndex(of: id) ?? 0
            let needsIndex = CGDisplaySerialNumber(id) == 0 || group.count > 1
            let scale = screen.backingScaleFactor
            let refresh = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
            return DisplayDescriptor(
                id: needsIndex ? "\(key)-\(index)" : key, cgDisplayID: id, name: screen.localizedName,
                frame: screen.frame, pixelWidth: Int((screen.frame.width * scale).rounded()),
                pixelHeight: Int((screen.frame.height * scale).rounded()), backingScaleFactor: scale,
                refreshRateHz: refresh > 0 ? refresh : Double(screen.maximumFramesPerSecond),
                isMain: id == CGMainDisplayID()
            )
        }
    }
}
#endif

/// Per-display virtual canvas offset in AppKit points (+x right, +y up) applied on
/// top of macOS Display Settings frames when spanning wallpapers across displays.
public struct DisplayCanvasOffset: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double = 0, y: Double = 0) {
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
    }

    public var isZero: Bool { abs(x) < 0.01 && abs(y) < 0.01 }

    public func clamped() -> Self {
        func limit(_ value: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(-8000, value), 8000)
        }
        return Self(x: limit(x), y: limit(y))
    }
}

/// Persisted selections and playback policy, independent of currently attached screens.
public struct AppConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var isPaused: Bool
    public var layoutMode: LayoutMode
    public var activeWallpaperID: String
    public var perDisplayWallpaperIDs: [String: String]
    public var displayCanvasOffsets: [String: DisplayCanvasOffset]
    public var sceneParameterOverrides: [String: SceneParameters]
    public var fitModeOverrides: [String: ImageFitMode]
    public var targetFPS: FrameRateLimit
    public var motionPolicy: MotionPolicy
    public var pauseOnBattery: Bool
    public var ipcEnabled: Bool
    public var videoMuted: Bool
    public var videoVolume: Double

    /// Backward-compatible view of `motionPolicy` for older callers and tests.
    public var pauseOnFullscreen: Bool {
        get { motionPolicy != .always }
        set { motionPolicy = newValue ? .whenVisible : .always }
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, isPaused, layoutMode, activeWallpaperID, perDisplayWallpaperIDs
        case displayCanvasOffsets
        case sceneParameterOverrides, fitModeOverrides, targetFPS, motionPolicy
        case pauseOnFullscreen, pauseOnBattery, ipcEnabled, videoMuted, videoVolume
    }

    public init(
        enabled: Bool = true, isPaused: Bool = false, layoutMode: LayoutMode = .span,
        activeWallpaperID: String = BuiltinSceneID.deepSpaceProbe16K.rawValue,
        perDisplayWallpaperIDs: [String: String] = [:],
        displayCanvasOffsets: [String: DisplayCanvasOffset] = [:],
        sceneParameterOverrides: [String: SceneParameters] = [:],
        fitModeOverrides: [String: ImageFitMode] = [:], targetFPS: FrameRateLimit = .fps60,
        motionPolicy: MotionPolicy? = nil, pauseOnFullscreen: Bool = true,
        pauseOnBattery: Bool = false, ipcEnabled: Bool = true,
        videoMuted: Bool = true, videoVolume: Double = 0
    ) {
        self.enabled = enabled
        self.isPaused = isPaused
        self.layoutMode = layoutMode
        self.activeWallpaperID = activeWallpaperID
        self.perDisplayWallpaperIDs = perDisplayWallpaperIDs
        self.displayCanvasOffsets = displayCanvasOffsets
        self.sceneParameterOverrides = sceneParameterOverrides
        self.fitModeOverrides = fitModeOverrides
        self.targetFPS = targetFPS
        self.motionPolicy = motionPolicy ?? (pauseOnFullscreen ? .whenVisible : .always)
        self.pauseOnBattery = pauseOnBattery
        self.ipcEnabled = ipcEnabled
        self.videoMuted = videoMuted
        self.videoVolume = videoVolume
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        isPaused = try c.decode(Bool.self, forKey: .isPaused)
        layoutMode = try c.decode(LayoutMode.self, forKey: .layoutMode)
        activeWallpaperID = try c.decode(String.self, forKey: .activeWallpaperID)
        perDisplayWallpaperIDs = try c.decode([String: String].self, forKey: .perDisplayWallpaperIDs)
        displayCanvasOffsets = try c.decodeIfPresent([String: DisplayCanvasOffset].self, forKey: .displayCanvasOffsets) ?? [:]
        sceneParameterOverrides = try c.decode([String: SceneParameters].self, forKey: .sceneParameterOverrides)
        fitModeOverrides = try c.decode([String: ImageFitMode].self, forKey: .fitModeOverrides)
        targetFPS = try c.decode(FrameRateLimit.self, forKey: .targetFPS)
        if let policy = try c.decodeIfPresent(MotionPolicy.self, forKey: .motionPolicy) {
            motionPolicy = policy
        } else {
            let legacy = try c.decodeIfPresent(Bool.self, forKey: .pauseOnFullscreen) ?? true
            motionPolicy = legacy ? .whenVisible : .always
        }
        pauseOnBattery = try c.decode(Bool.self, forKey: .pauseOnBattery)
        ipcEnabled = try c.decode(Bool.self, forKey: .ipcEnabled)
        videoMuted = try c.decode(Bool.self, forKey: .videoMuted)
        videoVolume = try c.decode(Double.self, forKey: .videoVolume)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(isPaused, forKey: .isPaused)
        try c.encode(layoutMode, forKey: .layoutMode)
        try c.encode(activeWallpaperID, forKey: .activeWallpaperID)
        try c.encode(perDisplayWallpaperIDs, forKey: .perDisplayWallpaperIDs)
        try c.encode(displayCanvasOffsets, forKey: .displayCanvasOffsets)
        try c.encode(sceneParameterOverrides, forKey: .sceneParameterOverrides)
        try c.encode(fitModeOverrides, forKey: .fitModeOverrides)
        try c.encode(targetFPS, forKey: .targetFPS)
        try c.encode(motionPolicy, forKey: .motionPolicy)
        try c.encode(pauseOnBattery, forKey: .pauseOnBattery)
        try c.encode(ipcEnabled, forKey: .ipcEnabled)
        try c.encode(videoMuted, forKey: .videoMuted)
        try c.encode(videoVolume, forKey: .videoVolume)
    }

    /// One display requires a per-display layout. Resolve aliases before mutating
    /// any saved assignments so a typo cannot silently create an unused mapping.
    package mutating func selectWallpaper(_ id: String, displayID: String?, layout: LayoutMode?,
                                          fit: ImageFitMode?, displays: [DisplayDescriptor]) -> Bool {
        if let displayID, displayID != "all" {
            let display = displays.first { displayID == "main" ? $0.isMain : $0.id == displayID }
            guard let display, layout == nil || layout == .perDisplay else { return false }
            perDisplayWallpaperIDs[display.id] = id
            layoutMode = .perDisplay
        } else {
            activeWallpaperID = id
            if displayID == "all" { perDisplayWallpaperIDs.removeAll() }
            if let layout { layoutMode = layout }
        }
        if let fit { fitModeOverrides[id] = fit }
        return true
    }

    package func resolved(_ item: WallpaperItem) -> WallpaperItem {
        var result = item
        result.sceneParameters = resolvedParameters(for: item)
        result.fitMode = fitModeOverrides[item.id] ?? item.fitMode
        return result
    }

    public func resolvedWallpaperID(for displayID: String) -> String {
        guard layoutMode == .perDisplay else { return activeWallpaperID }
        return perDisplayWallpaperIDs[displayID] ?? activeWallpaperID
    }

    public func resolvedParameters(for item: WallpaperItem) -> SceneParameters {
        (sceneParameterOverrides[item.id] ?? item.sceneParameters).clamped()
    }
}
