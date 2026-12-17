import Foundation

/// One action per connection. Only fields relevant to the selected action need
/// to be present. Omitted playback and parameter values leave existing settings intact.
public struct IPCRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case status, displays, list, set, addImage, addVideo, addShader, addWeb
        case remove, setParams, setPlayback, setDisplayOffset, exportSnapshot, reload
    }

    public var action: Action
    public var wallpaperID: String?
    public var displayID: String?
    public var layoutMode: LayoutMode?
    public var fitMode: ImageFitMode?
    /// Local import path, or inline Metal/HTML via source instead.
    public var path: String?
    public var source: String?
    public var name: String?
    public var tags: [String]?
    public var author: String?
    /// Partial updates, including arbitrary shader uniforms.
    public var parameters: [String: Double]?
    public var enabled: Bool?
    public var isPaused: Bool?
    public var targetFPS: FrameRateLimit?
    public var motionPolicy: MotionPolicy?
    public var pauseOnFullscreen: Bool?
    public var pauseOnBattery: Bool?
    public var videoMuted: Bool?
    public var videoVolume: Double?
    public var outputPath: String?
    public var width: Int?
    public var height: Int?
    public var time: Double?
    public var offsetX: Double?
    public var offsetY: Double?

    public init(
        action: Action, wallpaperID: String? = nil, displayID: String? = nil,
        layoutMode: LayoutMode? = nil, fitMode: ImageFitMode? = nil,
        path: String? = nil, source: String? = nil, name: String? = nil,
        tags: [String]? = nil, author: String? = nil, parameters: [String: Double]? = nil,
        enabled: Bool? = nil, isPaused: Bool? = nil, targetFPS: FrameRateLimit? = nil,
        motionPolicy: MotionPolicy? = nil, pauseOnFullscreen: Bool? = nil, pauseOnBattery: Bool? = nil,
        videoMuted: Bool? = nil, videoVolume: Double? = nil, outputPath: String? = nil,
        width: Int? = nil, height: Int? = nil, time: Double? = nil,
        offsetX: Double? = nil, offsetY: Double? = nil
    ) {
        self.action = action
        self.wallpaperID = wallpaperID
        self.displayID = displayID
        self.layoutMode = layoutMode
        self.fitMode = fitMode
        self.path = path
        self.source = source
        self.name = name
        self.tags = tags
        self.author = author
        self.parameters = parameters
        self.enabled = enabled
        self.isPaused = isPaused
        self.targetFPS = targetFPS
        self.motionPolicy = motionPolicy
        self.pauseOnFullscreen = pauseOnFullscreen
        self.pauseOnBattery = pauseOnBattery
        self.videoMuted = videoMuted
        self.videoVolume = videoVolume
        self.outputPath = outputPath
        self.width = width
        self.height = height
        self.time = time
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// A snapshot of the running app, including transient playback decisions.
public struct StatusPayload: Codable, Equatable, Sendable {
    public var appVersion: String
    public var enabled: Bool
    public var isPaused: Bool
    public var pauseReason: String?
    public var layoutMode: LayoutMode
    public var activeWallpaperID: String
    public var perDisplayWallpaperIDs: [String: String]
    public var displayCanvasOffsets: [String: DisplayCanvasOffset]
    public var targetFPS: Int
    public var motionPolicy: MotionPolicy
    public var displayCount: Int
    public var animatingDisplayCount: Int
    public var socketPath: String

    public init(
        appVersion: String, enabled: Bool, isPaused: Bool, pauseReason: String? = nil,
        layoutMode: LayoutMode, activeWallpaperID: String, perDisplayWallpaperIDs: [String: String],
        displayCanvasOffsets: [String: DisplayCanvasOffset] = [:],
        targetFPS: Int, motionPolicy: MotionPolicy = .whenVisible,
        displayCount: Int, animatingDisplayCount: Int? = nil, socketPath: String
    ) {
        self.appVersion = appVersion
        self.enabled = enabled
        self.isPaused = isPaused
        self.pauseReason = pauseReason
        self.layoutMode = layoutMode
        self.activeWallpaperID = activeWallpaperID
        self.perDisplayWallpaperIDs = perDisplayWallpaperIDs
        self.displayCanvasOffsets = displayCanvasOffsets
        self.targetFPS = targetFPS
        self.motionPolicy = motionPolicy
        self.displayCount = displayCount
        self.animatingDisplayCount = animatingDisplayCount ?? (pauseReason == nil && enabled && !isPaused ? displayCount : 0)
        self.socketPath = socketPath
    }
}

/// A successful action may return a payload or simply acknowledge completion.
public struct IPCResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: StatusPayload?
    public var displays: [DisplayDescriptor]?
    public var wallpapers: [WallpaperItem]?
    public var wallpaper: WallpaperItem?
    public var snapshotPath: String?

    public init(
        ok: Bool = true, error: String? = nil, status: StatusPayload? = nil,
        displays: [DisplayDescriptor]? = nil, wallpapers: [WallpaperItem]? = nil,
        wallpaper: WallpaperItem? = nil, snapshotPath: String? = nil
    ) {
        self.ok = ok
        self.error = error
        self.status = status
        self.displays = displays
        self.wallpapers = wallpapers
        self.wallpaper = wallpaper
        self.snapshotPath = snapshotPath
    }

    public static func failure(_ message: String) -> Self {
        Self(ok: false, error: message)
    }
}
