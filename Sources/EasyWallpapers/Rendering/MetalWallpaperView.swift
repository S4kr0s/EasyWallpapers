import AppKit
import MetalKit
import QuartzCore
import EasyWallpapersCore

/// One display link samples the master clock once, then submits that exact
/// timestamp to every participating drawable, including mixed-refresh desktops.
@MainActor
final class WallpaperFrameClock {
    private final class Target: NSObject {
        weak var owner: WallpaperFrameClock?
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.draw(at: link.targetTimestamp)
        }
    }

    private let views = NSHashTable<DeepSpaceMetalView>.weakObjects()
    private var link: CADisplayLink?
    private var configuredDisplayID: CGDirectDisplayID?
    private var configuredFPS: Int = 0
    private var lastTimestamp: CFTimeInterval?
    private var paused = false
    private var activityToken: NSObjectProtocol?
    private(set) var frameTime: CFTimeInterval = 0

    init(epoch: CFTimeInterval = CACurrentMediaTime()) {
        _ = epoch
    }

    deinit {
        link?.invalidate()
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
        }
    }

    func attach(_ view: DeepSpaceMetalView) {
        views.add(view)
        updateActivity()
    }

    func configure(fps: Int) {
        let allViews = views.allObjects
        guard !allViews.isEmpty else {
            link?.invalidate()
            link = nil
            configuredDisplayID = nil
            configuredFPS = 0
            updateActivity()
            return
        }
        let animatingScreens = allViews.filter { !$0.isPaused }.compactMap { $0.window?.screen }
        let candidates = animatingScreens.isEmpty ? NSScreen.screens : animatingScreens
        guard let screen = candidates.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) else {
            link?.invalidate()
            link = nil
            configuredDisplayID = nil
            configuredFPS = 0
            updateActivity()
            return
        }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let maximum = screen.maximumFramesPerSecond
        let rate = Float(min(max(1, fps), maximum > 0 ? maximum : 60))
        let targetFPS = Int(rate)

        if link != nil, configuredDisplayID == displayID, configuredFPS == targetFPS {
            link?.isPaused = paused
            updateActivity()
            return
        }

        link?.invalidate()
        let target = Target()
        target.owner = self
        let driver = screen.displayLink(target: target, selector: #selector(Target.tick(_:)))
        driver.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        driver.isPaused = paused
        driver.add(to: .main, forMode: .common)
        link = driver
        configuredDisplayID = displayID
        configuredFPS = targetFPS
        lastTimestamp = nil
        updateActivity()
    }

    func setPaused(_ isPaused: Bool) {
        paused = isPaused
        lastTimestamp = nil
        link?.isPaused = isPaused
        updateActivity()
    }

    func stop() {
        link?.invalidate()
        link = nil
        configuredDisplayID = nil
        configuredFPS = 0
        views.removeAllObjects()
        paused = false
        lastTimestamp = nil
        frameTime = 0
        endActivity()
    }

    /// Accumulate clamped deltas so space transitions or brief stalls never jump the scene forward.
    func advance(to timestamp: CFTimeInterval) {
        guard !paused else { return }
        if let last = lastTimestamp {
            let dt = min(max(0, timestamp - last), 0.1)
            frameTime += dt
        }
        lastTimestamp = timestamp
    }

    private func updateActivity() {
        let needsActive = !paused && views.allObjects.contains(where: { !$0.isPaused })
        if needsActive {
            if activityToken == nil {
                // Prevent macOS App Nap from throttling background desktop animations.
                activityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "Animating live desktop wallpapers"
                )
            }
        } else {
            endActivity()
        }
    }

    private func endActivity() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func draw(at timestamp: CFTimeInterval) {
        guard !paused else { return }
        advance(to: timestamp)
        let active = views.allObjects
        guard !active.isEmpty else {
            link?.invalidate()
            link = nil
            endActivity()
            return
        }
        for view in active where !view.isPaused {
            view.drawFrame()
        }
    }
}

@MainActor
public final class DeepSpaceMetalView: NSView, MTKViewDelegate {
    private let gpu: WallpaperGPU
    private let surface: MTKView
    private let clock: WallpaperFrameClock
    private let standalone: Bool
    private var pipeline: WallpaperPipeline
    private var scene: BuiltinSceneID
    private var parameters: SceneParameters
    private var slice: DisplaySlice?
    private var cachedUniforms: SpaceUniforms?
    private let framesInFlight = DispatchSemaphore(value: 3)
    public private(set) var isPaused = false

    public convenience init(
        frame: CGRect, scene: BuiltinSceneID = .deepSpaceProbe16K, customShaderSource: String? = nil,
        parameters: SceneParameters? = nil, slice: DisplaySlice? = nil,
        preferredFramesPerSecond: Int = 60, epoch: CFTimeInterval = CACurrentMediaTime()
    ) throws {
        try self.init(frame: frame, scene: scene, customShaderSource: customShaderSource,
                      parameters: parameters ?? .defaults(for: scene), slice: slice,
                      fps: preferredFramesPerSecond, clock: nil, epoch: epoch)
    }

    init(frame: CGRect, scene: BuiltinSceneID, customShaderSource: String?, parameters: SceneParameters,
         slice: DisplaySlice?, fps: Int, clock: WallpaperFrameClock?, epoch: CFTimeInterval = CACurrentMediaTime()) throws {
        gpu = try WallpaperGPU.shared.get()
        pipeline = try gpu.pipeline(customSource: customShaderSource)
        self.scene = scene
        self.parameters = parameters
        self.slice = slice
        self.clock = clock ?? WallpaperFrameClock(epoch: epoch)
        standalone = clock == nil
        surface = MTKView(frame: CGRect(origin: .zero, size: frame.size), device: gpu.device)
        super.init(frame: frame)
        surface.autoresizingMask = [.width, .height]
        surface.framebufferOnly = true
        surface.colorPixelFormat = .bgra8Unorm
        surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        surface.clearColor = MTLClearColorMake(0, 0, 0, 1)
        surface.preferredFramesPerSecond = fps
        surface.autoResizeDrawable = false
        // Explicit draw() from the shared display link replaces per-view timers.
        surface.isPaused = true
        surface.enableSetNeedsDisplay = false
        surface.delegate = self
        if let metalLayer = surface.layer as? CAMetalLayer {
            metalLayer.maximumDrawableCount = 3
            // CADisplayLink already paces frame submission; disabling per-layer VSync avoids
            // a lower-refresh monitor blocking a higher-refresh monitor on the main thread.
            metalLayer.displaySyncEnabled = false
            metalLayer.allowsNextDrawableTimeout = true
        }
        addSubview(surface)
        self.clock.attach(self)
        if standalone { self.clock.configure(fps: fps) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func layout() {
        super.layout()
        updateSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSize()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSize()
        if window != nil { drawFrame() }
    }

    private func updateSize() {
        let scale = window?.backingScaleFactor ?? slice?.display.backingScaleFactor ?? 1
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size != surface.drawableSize, size.width > 0, size.height > 0 else { return }
        surface.drawableSize = size
        if isPaused { drawFrame() }
    }

    /// Build and validate the replacement before changing the displayed frame.
    public func setScene(_ scene: BuiltinSceneID, customShaderSource: String? = nil,
                         parameters: SceneParameters) throws {
        pipeline = try gpu.pipeline(customSource: customShaderSource)
        self.scene = scene
        updateParameters(parameters)
    }

    public func updateParameters(_ parameters: SceneParameters) {
        self.parameters = parameters
        cachedUniforms = nil
        if isPaused { drawFrame() }
    }

    func updateDisplay(_ slice: DisplaySlice, fps: Int) {
        self.slice = slice
        cachedUniforms = nil
        surface.preferredFramesPerSecond = fps
        updateSize()
        if isPaused { drawFrame() }
    }

    public func pause() {
        guard !isPaused else { return }
        isPaused = true
        if standalone { clock.setPaused(true) }
    }

    public func resume() {
        guard isPaused else { return }
        isPaused = false
        if standalone { clock.setPaused(false) }
    }

    fileprivate func drawFrame() {
        guard window != nil, !bounds.isEmpty else { return }
        surface.draw()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        cachedUniforms = nil
    }

    public func draw(in view: MTKView) {
        guard framesInFlight.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable, let command = gpu.queue.makeCommandBuffer() else {
            framesInFlight.signal()
            return
        }
        let tex = drawable.texture
        // Uniform packing sorts custom names. Do it only on a parameter or layout change.
        var uniforms = cachedUniforms ?? SpaceUniforms(
            scene: scene, parameters: parameters, time: clock.frameTime, width: tex.width, height: tex.height,
            sliceRect: slice?.normalizedRectTopLeft ?? CGRect(x: 0, y: 0, width: 1, height: 1),
            canvas: slice?.unifiedSizePoints ?? bounds.size)
        uniforms.resolution = SIMD2(Float(tex.width), Float(tex.height))
        uniforms.time = Float(clock.frameTime)
        cachedUniforms = uniforms
        do {
            try pipeline.encode(to: tex, on: command, uniforms: uniforms)
        } catch {
            framesInFlight.signal()
            NSLog("Wallpaper Metal encoding failed: %@", error.localizedDescription)
            return
        }
        command.addCompletedHandler { [framesInFlight] _ in framesInFlight.signal() }
        command.present(drawable)
        command.commit()
    }
}
