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
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true; hasShadow = false; isOpaque = true; backgroundColor = .black
        isReleasedWhenClosed = false; isExcludedFromWindowsMenu = true; hidesOnDeactivate = false; animationBehavior = .none; isRestorable = false
    }
    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
public final class DesktopWindowManager: NSObject {
    private static let ownPID = ProcessInfo.processInfo.processIdentifier
    private struct Asset: Hashable {
        let url: URL; let modified: Date?
        init(_ url: URL) { self.url = url; modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    }
    private struct Desktop { let window: DesktopWallpaperWindow; let display: DisplayDescriptor; let item: WallpaperItem; let asset: Asset? }

    private var desktops: [String: Desktop] = [:], pausedDisplays: [String: String] = [:]
    private var images: [Asset: CGImage] = [:], movies: [Asset: WallpaperMovie] = [:]
    private var config: AppConfig?, library: WallpaperLibrary?, displays: [DisplayDescriptor] = [], cachedWallpapers: [WallpaperItem]?
    private let displayProvider: @MainActor () -> [DisplayDescriptor], clock = WallpaperFrameClock()
    private var poll: Timer?, pollInterval: TimeInterval = 0, powerSource: CFRunLoopSource?
    private var cachedOnBattery = false, screensAsleep = false, sessionInactive = false, manualReason: String?
    public private(set) var currentPauseReason: String?, animatingDisplayCount = 0, lastRenderError: String?
    public var onPauseReasonChange: ((String?) -> Void)?, onPlaybackStateChange: (() -> Void)?, onDisplaysChanged: (([DisplayDescriptor]) -> Void)?
    public var activeDisplayCount: Int { desktops.count }
    var hasActivePollTimer: Bool { poll != nil }

    public override convenience init() { self.init(displayProvider: { AppKitDisplayProvider.displays() }) }

    init(displayProvider: @escaping @MainActor () -> [DisplayDescriptor]) {
        self.displayProvider = displayProvider; super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self); NSWorkspace.shared.notificationCenter.removeObserver(self); poll?.invalidate()
        if let src = powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes); CFRunLoopSourceInvalidate(src) }
    }

    public func apply(config: AppConfig, library: WallpaperLibrary, displays: [DisplayDescriptor], wallpapers: [WallpaperItem]? = nil) {
        guard config.enabled else { stopAll(); return }
        if !config.isPaused { manualReason = nil }
        (self.config, self.library, self.displays, lastRenderError) = (config, library, displays, nil)
        let slices = config.layoutMode == .span
            ? DesktopCanvasMath.computeSlices(for: displays, offsets: config.displayCanvasOffsets)
            : displays.flatMap { DesktopCanvasMath.computeSlices(for: [$0]) }
        let connected = Set(slices.map(\.display.id))
        for id in desktops.keys where !connected.contains(id) { removeDesktop(id) }

        let items = wallpapers ?? library.allWallpapers(), fallback = WallpaperItem.defaultBuiltIn
        cachedWallpapers = items
        for slice in slices {
            let d = slice.display, prev = desktops[d.id], window = prev?.window ?? DesktopWallpaperWindow(display: d)
            if window.frame != d.frame { window.setFrame(d.frame, display: false) }
            let item = items.first { $0.id == config.resolvedWallpaperID(for: d.id) } ?? fallback
            do { try install(item: item, slice: slice, window: window, config: config, library: library) }
            catch {
                lastRenderError = error.localizedDescription; NSLog("Cannot render wallpaper %@: %@", item.id, error.localizedDescription)
                if prev == nil {
                    do { try install(item: fallback, slice: slice, window: window, config: config, library: library) }
                    catch { window.close(); continue }
                }
            }
            if !window.isVisible { window.orderBack(nil) }
        }
        let active = Set(desktops.values.compactMap(\.asset))
        images = images.filter { active.contains($0.key) }; movies = movies.filter { active.contains($0.key) }
        updatePowerMonitor(); updatePolling(); refreshPlayback(force: true); clock.configure(fps: config.targetFPS.rawValue)
    }

    private func install(item: WallpaperItem, slice: DisplaySlice, window: DesktopWallpaperWindow, config: AppConfig, library: WallpaperLibrary) throws {
        let prev = desktops[slice.display.id], frame = CGRect(origin: .zero, size: slice.display.frame.size)
        let params = config.resolvedParameters(for: item), fit = config.fitModeOverrides[item.id] ?? item.fitMode
        let fps = config.targetFPS.rawValue, asset = library.resolveAssetURL(for: item).map(Asset.init)
        let unchanged = prev?.item.id == item.id && prev?.asset == asset, reusable = prev?.asset == asset ? window.contentView : nil, view: NSView

        switch item.kind {
        case .builtinScene, .metalShader:
            if let metal = window.contentView as? DeepSpaceMetalView, unchanged {
                metal.updateParameters(params); metal.updateDisplay(slice, fps: fps); view = metal
            } else {
                let source = item.kind == .metalShader ? try asset.map { try String(contentsOf: $0.url, encoding: .utf8) } : nil
                if item.kind == .metalShader, source == nil { throw WallpaperLibraryError.invalidSource }
                let scene = item.builtinScene ?? .deepSpaceProbe16K
                if let metal = window.contentView as? DeepSpaceMetalView {
                    try metal.setScene(scene, customShaderSource: source, parameters: params); metal.updateDisplay(slice, fps: fps); view = metal
                } else {
                    view = try DeepSpaceMetalView(frame: frame, scene: scene, customShaderSource: source, parameters: params, slice: slice, fps: fps, clock: clock)
                }
            }
        case .image:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            if let still = reusable as? StaticImageRenderer { still.update(slice: slice, fitMode: fit); view = still }
            else { let img = try images[asset] ?? StaticImageRenderer.decode(asset.url); images[asset] = img; view = StaticImageRenderer(frame: frame, image: img, slice: slice, fitMode: fit) }
        case .video:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            let movie = movies[asset] ?? WallpaperMovie(url: asset.url, isMuted: config.videoMuted, volume: config.videoVolume); movies[asset] = movie
            let video = reusable as? VideoWallpaperRenderer ?? VideoWallpaperRenderer(frame: frame, movie: movie, slice: slice, fitMode: fit)
            video.isMuted = config.videoMuted; video.volume = config.videoVolume; video.update(slice: slice, fitMode: fit); view = video
        case .webScene:
            guard let asset else { throw WallpaperLibraryError.invalidSource }
            if let web = reusable as? WebSceneRenderer { web.update(slice: slice, layoutMode: config.layoutMode, parameters: params); view = web }
            else { view = WebSceneRenderer(frame: frame, url: asset.url, slice: slice, layoutMode: config.layoutMode, parameters: params) }
        }
        if window.contentView !== view { view.autoresizingMask = [.width, .height]; window.contentView = view }
        desktops[slice.display.id] = Desktop(window: window, display: slice.display, item: item, asset: asset)
    }

    public func updateLiveParameters(_ params: SceneParameters, for wallpaperID: String) {
        config?.sceneParameterOverrides[wallpaperID] = params
        for d in desktops.values where d.item.id == wallpaperID {
            (d.window.contentView as? DeepSpaceMetalView)?.updateParameters(params)
            (d.window.contentView as? WebSceneRenderer)?.updateParameters(params)
        }
    }

    public func updateCanvasOffsets(_ offsets: [String: DisplayCanvasOffset]) {
        guard var current = config else { return }
        current.displayCanvasOffsets = offsets; config = current; guard current.layoutMode == .span else { return }
        let fps = current.targetFPS.rawValue
        for slice in DesktopCanvasMath.computeSlices(for: displays, offsets: offsets) {
            guard let d = desktops[slice.display.id] else { continue }
            let fit = current.fitModeOverrides[d.item.id] ?? d.item.fitMode
            switch d.window.contentView {
            case let v as DeepSpaceMetalView: v.updateDisplay(slice, fps: fps)
            case let v as StaticImageRenderer: v.update(slice: slice, fitMode: fit)
            case let v as VideoWallpaperRenderer: v.update(slice: slice, fitMode: fit)
            case let v as WebSceneRenderer: v.update(slice: slice, layoutMode: current.layoutMode, parameters: current.resolvedParameters(for: d.item))
            default: break
            }
        }
    }

    func updateVideoVolume(_ volume: Double) { config?.videoVolume = volume; movies.values.forEach { $0.player.volume = Float(volume) } }
    public func setPaused(_ paused: Bool, reason: String? = nil) { config?.isPaused = paused; manualReason = paused ? reason : nil; refreshPlayback() }
    private func removeDesktop(_ id: String) { guard let d = desktops.removeValue(forKey: id) else { return }; d.window.orderOut(nil); d.window.contentView = nil; d.window.close() }

    public func stopAll() {
        stopPolling(); stopPowerMonitor(); clock.stop(); Array(desktops.keys).forEach(removeDesktop)
        pausedDisplays.removeAll(); movies.removeAll(); images.removeAll()
        (config, library, displays, cachedWallpapers, currentPauseReason, animatingDisplayCount, manualReason, lastRenderError) = (nil, nil, [], nil, nil, 0, nil, nil)
    }

    @objc private func screensChanged(_ notification: Notification) {
        let updated = displayProvider(); onDisplaysChanged?(updated)
        if let config, let library { apply(config: config, library: library, displays: updated, wallpapers: cachedWallpapers) }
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

    private static let powerCallback: IOPowerSourceCallbackType = { ctx in
        guard let ctx else { return }
        let manager = Unmanaged<DesktopWindowManager>.fromOpaque(ctx).takeUnretainedValue()
        MainActor.assumeIsolated { manager.handlePowerSourceChange() }
    }

    private func updatePowerMonitor() {
        guard config?.pauseOnBattery == true else { stopPowerMonitor(); return }
        cachedOnBattery = Self.readOnBattery()
        guard powerSource == nil, let src = IOPSNotificationCreateRunLoopSource(Self.powerCallback, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes); powerSource = src
    }

    private func stopPowerMonitor() {
        if let src = powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes); CFRunLoopSourceInvalidate(src); powerSource = nil }
        cachedOnBattery = false
    }

    private func handlePowerSourceChange() { let b = Self.readOnBattery(); guard b != cachedOnBattery else { return }; cachedOnBattery = b; refreshPlayback() }
    private static func readOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return src as String == kIOPSBatteryPowerValue
    }

    private func stopPolling() { poll?.invalidate(); poll = nil; pollInterval = 0 }
    private func updatePolling() {
        guard let policy = config?.motionPolicy, policy != .always, !desktops.isEmpty else { stopPolling(); return }
        let interval: TimeInterval = policy == .whenVisible ? 4.0 : 2.0
        guard poll == nil || pollInterval != interval else { return }
        stopPolling()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshPlayback() } }
        timer.tolerance = policy == .whenVisible ? 1.0 : 0.4; RunLoop.main.add(timer, forMode: .common); (poll, pollInterval) = (timer, interval)
    }

    private func refreshPlayback(force: Bool = false) {
        guard let config else { return }
        let globalReason: String? = screensAsleep ? "Display asleep" : sessionInactive ? "Session inactive"
            : config.isPaused ? (manualReason ?? "Paused") : (config.pauseOnBattery && cachedOnBattery) ? "On battery" : nil
        let windows: [[String: Any]] = (globalReason == nil && config.motionPolicy != .always)
            ? (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []) : []

        var nextPaused: [String: String] = [:]
        for (id, d) in desktops {
            let b = CGDisplayBounds(d.display.cgDisplayID)
            if let reason = globalReason ?? Self.displayPauseReason(policy: config.motionPolicy, isOnActiveSpace: d.window.isOnActiveSpace,
                                                                    windows: windows, displayBounds: b.isEmpty ? d.display.frame : b) {
                nextPaused[id] = reason
            }
        }
        let nextAnimating = max(0, desktops.count - nextPaused.count)
        let summaryReason = globalReason ?? ((!desktops.isEmpty && nextAnimating == 0) ? nextPaused.values.first : nil)
        guard force || summaryReason != currentPauseReason || nextPaused != pausedDisplays || nextAnimating != animatingDisplayCount else { return }
        (pausedDisplays, currentPauseReason, animatingDisplayCount) = (nextPaused, summaryReason, nextAnimating)
        for (id, d) in desktops { if let v = d.window.contentView as? PausableWallpaperView { nextPaused[id] != nil ? v.pause() : v.resume() } }
        let allPaused = globalReason != nil || (desktops.count > 0 && nextAnimating == 0)
        clock.setPaused(allPaused); if !allPaused { clock.configure(fps: config.targetFPS.rawValue) }
        onPauseReasonChange?(summaryReason); onPlaybackStateChange?()
    }

    static func displayPauseReason(policy: MotionPolicy, isOnActiveSpace: Bool, windows: [[String: Any]], displayBounds: CGRect) -> String? {
        guard policy != .always else { return nil }
        if !isOnActiveSpace { return "Fullscreen space" }
        if hasElevatedFullscreenOverlay(windows, covering: displayBounds) { return "Fullscreen app" }
        return policy == .whenEmpty && hasNormalWindow(windows, intersecting: displayBounds) ? "Desktop covered" : nil
    }

    private static func hasWindow(_ windows: [[String: Any]], in bounds: CGRect, where match: (Int, Double, CGRect) -> Bool) -> Bool {
        guard !bounds.isEmpty else { return false }
        return windows.contains { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, let owner = info[kCGWindowOwnerPID as String] as? Int32, owner != ownPID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            return match(layer, info[kCGWindowAlpha as String] as? Double ?? 1, rect)
        }
    }
    static func hasNormalWindow(_ windows: [[String: Any]], intersecting bounds: CGRect) -> Bool {
        hasWindow(windows, in: bounds) { layer, alpha, rect in
            guard layer == 0, alpha > 0.05 else { return false }
            let o = rect.intersection(bounds); return !o.isNull && o.width >= 32 && o.height >= 32
        }
    }
    static func hasElevatedFullscreenOverlay(_ windows: [[String: Any]], covering bounds: CGRect) -> Bool {
        hasWindow(windows, in: bounds) { $0 > 0 && $0 <= 1000 && $1 > 0.95 && $2.contains(bounds.insetBy(dx: 1, dy: 1)) }
    }
}
