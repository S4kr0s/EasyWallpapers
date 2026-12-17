import AppKit
import CoreGraphics
import IOKit.ps
import QuartzCore
import EasyWallpapersCore

@MainActor
public final class DesktopWallpaperWindow: NSWindow {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    init(display: DisplayDescriptor) {
        super.init(contentRect: display.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        // Stay on every desktop space without joining native fullscreen spaces, so
        // isOnActiveSpace accurately distinguishes desktop spaces from fullscreen spaces per display.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isRestorable = false
    }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // A wallpaper includes the areas behind the menu bar and Dock.
        frameRect
    }
}

@MainActor
public final class DesktopWindowManager: NSObject {
    private struct Asset: Hashable {
        let url: URL
        let modified: Date?
        init(_ url: URL) {
            self.url = url
            modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
    }

    private struct Desktop {
        let window: DesktopWallpaperWindow
        let display: DisplayDescriptor
        let wallpaperID: String
        let asset: Asset?
    }

    private var desktops: [String: Desktop] = [:]
    private var pausedDisplays: [String: String] = [:]
    private var images: [Asset: CGImage] = [:]
    private var movies: [Asset: WallpaperMovie] = [:]
    private var config: AppConfig?
    private var library: WallpaperLibrary?
    private var displays: [DisplayDescriptor] = []
    private let displayProvider: @MainActor () -> [DisplayDescriptor]
    private let clock = WallpaperFrameClock()
    private var poll: Timer?
    private var screensAsleep = false
    private var sessionInactive = false
    private var manualReason: String?
    public private(set) var currentPauseReason: String?
    public private(set) var animatingDisplayCount: Int = 0
    public private(set) var lastRenderError: String?
    public var onPauseReasonChange: ((String?) -> Void)?
    public var onPlaybackStateChange: (() -> Void)?
    public var onDisplaysChanged: (([DisplayDescriptor]) -> Void)?
    public var activeDisplayCount: Int { desktops.count }

    public override convenience init() {
        self.init(displayProvider: { AppKitDisplayProvider.displays() })
    }

    init(displayProvider: @escaping @MainActor () -> [DisplayDescriptor]) {
        self.displayProvider = displayProvider
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
    }

    deinit { poll?.invalidate() }

    public func apply(config: AppConfig, library: WallpaperLibrary, displays: [DisplayDescriptor]) {
        guard config.enabled else { stopAll(); return }
        if !config.isPaused { manualReason = nil }
        self.config = config
        self.library = library
        self.displays = displays
        lastRenderError = nil

        let slices = config.layoutMode == .span
            ? DesktopCanvasMath.computeSlices(for: displays, offsets: config.displayCanvasOffsets)
            : displays.flatMap { DesktopCanvasMath.computeSlices(for: [$0]) }
        let connected = Set(slices.map(\.display.id))
        for id in desktops.keys where !connected.contains(id) {
            removeDesktop(id)
        }

        let items = library.allWallpapers()
        let fallback = WallpaperItem.builtInWallpapers[0]
        for slice in slices {
            let display = slice.display
            let previous = desktops[display.id]
            let window = previous?.window ?? DesktopWallpaperWindow(display: display)
            if window.frame != display.frame { window.setFrame(display.frame, display: false) }
            let selected = config.resolvedWallpaperID(for: display.id)
            let item = items.first { $0.id == selected } ?? fallback
            do {
                try install(item: item, slice: slice, window: window, config: config, library: library)
            } catch {
                lastRenderError = error.localizedDescription
                NSLog("Cannot render wallpaper %@: %@", item.id, error.localizedDescription)
                // Preserve a working pipeline when a shader is edited on disk.
                if previous == nil {
                    do {
                        try install(item: fallback, slice: slice, window: window, config: config, library: library)
                    } catch {
                        window.close()
                        continue
                    }
                }
            }
            if !window.isVisible { window.orderBack(nil) }
        }

        let active = Set(desktops.values.compactMap(\.asset))
        images = images.filter { active.contains($0.key) }
        movies = movies.filter { active.contains($0.key) }
        updatePolling()
        refreshPlayback(force: true)
        clock.configure(fps: config.targetFPS.rawValue)
    }

    private func install(item: WallpaperItem, slice: DisplaySlice, window: DesktopWallpaperWindow,
                         config: AppConfig, library: WallpaperLibrary) throws {
        let previous = desktops[slice.display.id]
        let frame = CGRect(origin: .zero, size: slice.display.frame.size)
        let params = config.resolvedParameters(for: item)
        let fit = config.fitModeOverrides[item.id] ?? item.fitMode
        let fps = config.targetFPS.rawValue
        let asset = library.resolveAssetURL(for: item).map(Asset.init)
        let reusable = previous?.asset == asset ? window.contentView : nil
        let view: NSView

        switch item.kind {
        case .builtinScene, .metalShader:
            let source: String?
            if item.kind == .metalShader {
                guard let asset else { throw WallpaperLibraryError.invalidSource }
                source = try String(contentsOf: asset.url, encoding: .utf8)
            } else {
                source = nil
            }
            let scene = item.builtinScene ?? .deepSpaceProbe16K
            if let metal = window.contentView as? DeepSpaceMetalView {
                try metal.setScene(scene, customShaderSource: source, parameters: params)
                metal.updateDisplay(slice, fps: fps)
                view = metal
            } else {
                view = try DeepSpaceMetalView(frame: frame, scene: scene, customShaderSource: source,
                                             parameters: params, slice: slice, fps: fps, clock: clock)
            }
        case .image:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            if let still = reusable as? StaticImageRenderer {
                still.update(slice: slice, fitMode: fit)
                view = still
            } else {
                let image = try images[asset] ?? StaticImageRenderer.decode(asset.url)
                images[asset] = image
                view = StaticImageRenderer(frame: frame, image: image, slice: slice, fitMode: fit)
            }
        case .video:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            let movie = movies[asset] ?? WallpaperMovie(url: asset.url, isMuted: config.videoMuted,
                                                        volume: config.videoVolume)
            movies[asset] = movie
            let video = reusable as? VideoWallpaperRenderer ??
                VideoWallpaperRenderer(frame: frame, movie: movie, slice: slice, fitMode: fit)
            video.isMuted = config.videoMuted
            video.volume = config.videoVolume
            video.update(slice: slice, fitMode: fit)
            view = video
        case .webScene:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            if let web = reusable as? WebSceneRenderer {
                web.update(slice: slice, layoutMode: config.layoutMode, parameters: params)
                view = web
            } else {
                view = WebSceneRenderer(frame: frame, url: asset.url, slice: slice,
                                        layoutMode: config.layoutMode, parameters: params)
            }
        }
        if window.contentView !== view {
            view.autoresizingMask = [.width, .height]
            window.contentView = view
        }
        desktops[slice.display.id] = Desktop(window: window, display: slice.display, wallpaperID: item.id, asset: asset)
    }

    public func updateLiveParameters(_ params: SceneParameters, for wallpaperID: String) {
        config?.sceneParameterOverrides[wallpaperID] = params
        for desktop in desktops.values where desktop.wallpaperID == wallpaperID {
            let view = desktop.window.contentView
            (view as? DeepSpaceMetalView)?.updateParameters(params)
            (view as? WebSceneRenderer)?.updateParameters(params)
        }
    }

    /// Updates virtual spanning slices in real time while dragging display positions without rebuilding windows.
    public func updateCanvasOffsets(_ offsets: [String: DisplayCanvasOffset]) {
        guard var current = config else { return }
        current.displayCanvasOffsets = offsets
        config = current
        guard current.layoutMode == .span else { return }
        let slices = DesktopCanvasMath.computeSlices(for: displays, offsets: offsets)
        let items = library?.allWallpapers() ?? WallpaperItem.builtInWallpapers
        let fps = current.targetFPS.rawValue
        for slice in slices {
            guard let desktop = desktops[slice.display.id] else { continue }
            let item = items.first { $0.id == desktop.wallpaperID }
            let fit = current.fitModeOverrides[desktop.wallpaperID] ?? item?.fitMode ?? .fill
            switch desktop.window.contentView {
            case let view as DeepSpaceMetalView:
                view.updateDisplay(slice, fps: fps)
            case let view as StaticImageRenderer:
                view.update(slice: slice, fitMode: fit)
            case let view as VideoWallpaperRenderer:
                view.update(slice: slice, fitMode: fit)
            case let view as WebSceneRenderer:
                let params = item.map { current.resolvedParameters(for: $0) } ?? SceneParameters()
                view.update(slice: slice, layoutMode: current.layoutMode, parameters: params)
            default:
                break
            }
        }
    }

    func updateVideoVolume(_ volume: Double) {
        config?.videoVolume = volume
        for movie in movies.values { movie.player.volume = Float(volume) }
    }

    public func setPaused(_ paused: Bool, reason: String? = nil) {
        config?.isPaused = paused
        manualReason = paused ? reason : nil
        refreshPlayback()
    }

    private func removeDesktop(_ id: String) {
        guard let desktop = desktops.removeValue(forKey: id) else { return }
        desktop.window.orderOut(nil)
        desktop.window.contentView = nil
        desktop.window.close()
    }

    public func stopAll() {
        poll?.invalidate()
        poll = nil
        clock.stop()
        for id in Array(desktops.keys) { removeDesktop(id) }
        pausedDisplays.removeAll()
        movies.removeAll()
        images.removeAll()
        config = nil
        library = nil
        displays = []
        currentPauseReason = nil
        animatingDisplayCount = 0
        manualReason = nil
        lastRenderError = nil
    }

    @objc private func screensChanged(_ notification: Notification) {
        let updated = displayProvider()
        onDisplaysChanged?(updated)
        guard let config, let library else { return }
        apply(config: config, library: library, displays: updated)
    }

    @objc private func workspaceChanged(_ note: Notification) {
        switch note.name {
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification: screensAsleep = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
        default: guard config?.motionPolicy != .always else { return }
        }
        refreshPlayback()
    }

    private func updatePolling() {
        let needed = config?.motionPolicy != .always || config?.pauseOnBattery == true
        guard needed, !desktops.isEmpty else { poll?.invalidate(); poll = nil; return }
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPlayback() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func refreshPlayback(force: Bool = false) {
        guard let config else { return }
        let globalReason: String?
        if screensAsleep { globalReason = "Display asleep" }
        else if sessionInactive { globalReason = "Session inactive" }
        else if config.isPaused { globalReason = manualReason ?? "Paused" }
        else if config.pauseOnBattery && onBattery() { globalReason = "On battery" }
        else { globalReason = nil }

        let windows: [[String: Any]]
        if globalReason == nil && config.motionPolicy != .always {
            windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        } else {
            windows = []
        }

        var nextPaused: [String: String] = [:]
        for (id, desktop) in desktops {
            let reason: String?
            if let globalReason {
                reason = globalReason
            } else {
                let bounds = CGDisplayBounds(desktop.display.cgDisplayID)
                let quartzBounds = bounds.isEmpty ? desktop.display.frame : bounds
                reason = Self.displayPauseReason(
                    policy: config.motionPolicy,
                    isOnActiveSpace: desktop.window.isOnActiveSpace,
                    windows: windows,
                    displayBounds: quartzBounds
                )
            }
            if let reason { nextPaused[id] = reason }
        }

        let nextAnimating = max(0, desktops.count - nextPaused.count)
        let summaryReason: String?
        if let globalReason {
            summaryReason = globalReason
        } else if !desktops.isEmpty && nextAnimating == 0 {
            summaryReason = nextPaused.values.first
        } else {
            summaryReason = nil
        }

        guard force || summaryReason != currentPauseReason || nextPaused != pausedDisplays
                || nextAnimating != animatingDisplayCount else { return }
        pausedDisplays = nextPaused
        currentPauseReason = summaryReason
        animatingDisplayCount = nextAnimating

        for (id, desktop) in desktops {
            let displayPaused = nextPaused[id] != nil
            switch desktop.window.contentView {
            case let view as DeepSpaceMetalView: displayPaused ? view.pause() : view.resume()
            case let view as VideoWallpaperRenderer: displayPaused ? view.pause() : view.resume()
            case let view as WebSceneRenderer: displayPaused ? view.pause() : view.resume()
            default: break
            }
        }

        let allPaused = globalReason != nil || (desktops.count > 0 && nextAnimating == 0)
        clock.setPaused(allPaused)
        if !allPaused {
            clock.configure(fps: config.targetFPS.rawValue)
        }
        onPauseReasonChange?(summaryReason)
        onPlaybackStateChange?()
    }

    private func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }

    /// Per-display visibility rule. Accurate and deterministic without guessing
    /// which normal windows use Liquid Glass vibrancy.
    static func displayPauseReason(
        policy: MotionPolicy,
        isOnActiveSpace: Bool,
        windows: [[String: Any]],
        displayBounds: CGRect
    ) -> String? {
        switch policy {
        case .always:
            return nil
        case .whenVisible:
            if !isOnActiveSpace { return "Fullscreen space" }
            if hasElevatedFullscreenOverlay(windows, covering: displayBounds) { return "Fullscreen app" }
            return nil
        case .whenEmpty:
            if !isOnActiveSpace { return "Fullscreen space" }
            if hasElevatedFullscreenOverlay(windows, covering: displayBounds) { return "Fullscreen app" }
            if hasNormalWindow(windows, intersecting: displayBounds) { return "Desktop covered" }
            return nil
        }
    }

    /// True if a foreign normal-layer app window substantially occupies this display.
    static func hasNormalWindow(_ windows: [[String: Any]], intersecting bounds: CGRect) -> Bool {
        guard !bounds.isEmpty else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in windows {
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let owner = info[kCGWindowOwnerPID as String] as? Int32, owner != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { continue }
            let overlap = rect.intersection(bounds)
            if !overlap.isNull && overlap.width >= 32 && overlap.height >= 32 { return true }
        }
        return false
    }

    /// True if an opaque foreign window above the normal layer (e.g. screensaver or exclusive
    /// fullscreen game) covers this entire display.
    static func hasElevatedFullscreenOverlay(_ windows: [[String: Any]], covering bounds: CGRect) -> Bool {
        guard !bounds.isEmpty else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in windows {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer > 0, layer <= 1000,
                  let owner = info[kCGWindowOwnerPID as String] as? Int32, owner != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.95,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { continue }
            if rect.contains(bounds.insetBy(dx: 1, dy: 1)) { return true }
        }
        return false
    }
}
