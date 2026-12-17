import AppKit
import CoreGraphics
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers
import EasyWallpapersCore

struct WallpaperRenderError: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }
@MainActor protocol PausableWallpaperView: AnyObject { func pause(); func resume() }
func runOnMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async { MainActor.assumeIsolated(body) } }
}

final class WallpaperPipeline {
    let sky: MTLRenderPipelineState; let stars: MTLRenderPipelineState?
    init(device: MTLDevice, customSource: String?) throws {
        if let customSource { sky = try WallpaperShader.pipeline(source: customSource, device: device); stars = nil; return }
        let lib = try device.makeLibrary(source: DeepSpaceShaderSource.source, options: nil), desc = MTLRenderPipelineDescriptor()
        desc.colorAttachments[0]?.pixelFormat = .bgra8Unorm
        desc.vertexFunction = lib.makeFunction(name: "wallpaperVertex"); desc.fragmentFunction = lib.makeFunction(name: "deepSpaceFragment")
        sky = try device.makeRenderPipelineState(descriptor: desc)
        desc.vertexFunction = lib.makeFunction(name: "starVertex"); desc.fragmentFunction = lib.makeFunction(name: "starFragment")
        if let att = desc.colorAttachments[0] {
            att.isBlendingEnabled = true; att.sourceRGBBlendFactor = .one; att.destinationRGBBlendFactor = .one; att.writeMask = [.red, .green, .blue]
        }
        stars = try device.makeRenderPipelineState(descriptor: desc)
    }

    func encode(to target: MTLTexture, on command: MTLCommandBuffer, uniforms: SpaceUniforms,
                pass: MTLRenderPassDescriptor? = nil, gridCache: inout StarGridCache?) throws {
        let desc = pass ?? MTLRenderPassDescriptor()
        guard let color = desc.colorAttachments[0] else { throw WallpaperRenderError("Could not configure the Metal render pass.") }
        color.texture = target; color.loadAction = stars != nil ? .dontCare : .clear
        color.storeAction = .store; color.clearColor = MTLClearColorMake(0, 0, 0, 1)
        defer { color.texture = nil }
        guard let enc = command.makeRenderCommandEncoder(descriptor: desc) else { throw WallpaperRenderError("Could not begin the Metal render pass.") }
        defer { enc.endEncoding() }
        var u = uniforms
        enc.setVertexBytes(&u, length: MemoryLayout<SpaceUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<SpaceUniforms>.stride, index: 0)
        if let stars {
            let cache = (gridCache?.matches(u) == true ? gridCache : nil) ?? StarGridCache.compute(for: u); gridCache = cache
            var frame = BuiltinFrame.make(uniforms: u, cache: cache)
            enc.setVertexBytes(&frame, length: MemoryLayout<BuiltinFrame>.stride, index: 1)
            enc.setFragmentBytes(&frame, length: MemoryLayout<BuiltinFrame>.stride, index: 1)
            enc.setRenderPipelineState(sky); enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            if cache.totalInstances > 0 {
                enc.setRenderPipelineState(stars); enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: cache.totalInstances)
            }
        } else { enc.setRenderPipelineState(sky); enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
    }
}

final class WallpaperGPU {
    static let shared = Result { try WallpaperGPU() }
    let device: MTLDevice; let queue: MTLCommandQueue
    private let pipelines = NSCache<NSString, WallpaperPipeline>()
    private init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else {
            throw WallpaperRenderError("A Metal-capable GPU is required to render this wallpaper.")
        }
        (device, queue) = (d, q); pipelines.countLimit = 12
    }
    func pipeline(customSource: String?) throws -> WallpaperPipeline {
        let key = (customSource.map { "custom:" + $0 } ?? "builtins") as NSString
        if let cached = pipelines.object(forKey: key) { return cached }
        let p = try WallpaperPipeline(device: device, customSource: customSource); pipelines.setObject(p, forKey: key); return p
    }
}

@MainActor
final class WallpaperFrameClock {
    private final class Target: NSObject {
        weak var owner: WallpaperFrameClock?
        @MainActor @objc func tick(_ link: CADisplayLink) { guard let owner else { link.invalidate(); return }; owner.draw(at: link.targetTimestamp) }
    }

    private let views = NSHashTable<DeepSpaceMetalView>.weakObjects(), framesInFlight = DispatchSemaphore(value: 2)
    private var link: CADisplayLink?, configuredDisplayID: CGDirectDisplayID?, configuredFPS = 0
    private var lastTimestamp: CFTimeInterval?, paused = false, activityToken: NSObjectProtocol?
    private(set) var frameTime: CFTimeInterval = 0

    init(epoch: CFTimeInterval = CACurrentMediaTime()) { _ = epoch }
    deinit { link?.invalidate(); if let t = activityToken { ProcessInfo.processInfo.endActivity(t) } }
    func attach(_ view: DeepSpaceMetalView) { views.add(view); updateActivity() }

    func configure(fps: Int) {
        let all = views.allObjects
        let animating = all.filter { !$0.isPaused }.compactMap { $0.window?.screen }
        guard !all.isEmpty, let screen = (animating.isEmpty ? NSScreen.screens : animating).max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) else {
            resetLink(); updateActivity(); return
        }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let maxFPS = screen.maximumFramesPerSecond, rate = Float(min(max(1, fps), maxFPS > 0 ? maxFPS : 60)), targetFPS = Int(rate)
        if link != nil, configuredDisplayID == displayID, configuredFPS == targetFPS { link?.isPaused = paused; updateActivity(); return }
        link?.invalidate()
        let target = Target(); target.owner = self
        let driver = screen.displayLink(target: target, selector: #selector(Target.tick(_:)))
        driver.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        driver.isPaused = paused; driver.add(to: .main, forMode: .common)
        (link, configuredDisplayID, configuredFPS, lastTimestamp) = (driver, displayID, targetFPS, nil); updateActivity()
    }

    func setPaused(_ isPaused: Bool) { paused = isPaused; lastTimestamp = nil; link?.isPaused = isPaused; updateActivity() }
    func stop() { resetLink(); views.removeAllObjects(); paused = false; lastTimestamp = nil; frameTime = 0; endActivity() }
    func advance(to timestamp: CFTimeInterval) {
        guard !paused else { return }
        if let last = lastTimestamp { frameTime += min(max(0, timestamp - last), 0.1) }
        lastTimestamp = timestamp
    }

    private func resetLink() { link?.invalidate(); link = nil; configuredDisplayID = nil; configuredFPS = 0 }
    private func endActivity() { if let t = activityToken { ProcessInfo.processInfo.endActivity(t); activityToken = nil } }
    private func updateActivity() {
        if !paused && views.allObjects.contains(where: { !$0.isPaused }) {
            if activityToken == nil {
                activityToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Animating live desktop wallpapers")
            }
        } else { endActivity() }
    }

    private func draw(at timestamp: CFTimeInterval) {
        guard !paused else { return }; advance(to: timestamp)
        let active = views.allObjects; guard !active.isEmpty else { resetLink(); endActivity(); return }
        submit(active.filter { !$0.isPaused && $0.canRender })
    }

    func drawSingle(_ view: DeepSpaceMetalView) { if view.canRender { submit([view]) } }
    private func submit(_ runnable: [DeepSpaceMetalView]) {
        guard let first = runnable.first, framesInFlight.wait(timeout: .now()) == .success else { return }
        autoreleasepool {
            guard let cmd = first.gpu.queue.makeCommandBuffer() else { framesInFlight.signal(); return }
            var encoded = false
            for view in runnable where view.encodeFrame(into: cmd, time: frameTime) { encoded = true }
            if encoded { cmd.addCompletedHandler { [framesInFlight] _ in framesInFlight.signal() }; cmd.commit() }
            else { framesInFlight.signal() }
        }
    }
}

@MainActor
public final class DeepSpaceMetalView: NSView, PausableWallpaperView {
    let gpu: WallpaperGPU; private let clock: WallpaperFrameClock, standalone: Bool, renderPass = MTLRenderPassDescriptor()
    private var pipeline: WallpaperPipeline, customShaderSource: String?, scene: BuiltinSceneID
    private var parameters: SceneParameters, slice: DisplaySlice?, cachedUniforms: SpaceUniforms?, gridCache: StarGridCache?
    public private(set) var isPaused = false
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
    var canRender: Bool { window != nil && !bounds.isEmpty && metalLayer != nil }

    public convenience init(frame: CGRect, scene: BuiltinSceneID = .deepSpaceProbe16K, customShaderSource: String? = nil,
                            parameters: SceneParameters? = nil, slice: DisplaySlice? = nil,
                            preferredFramesPerSecond: Int = 60, epoch: CFTimeInterval = CACurrentMediaTime()) throws {
        try self.init(frame: frame, scene: scene, customShaderSource: customShaderSource, parameters: parameters ?? .defaults(for: scene),
                      slice: slice, fps: preferredFramesPerSecond, clock: nil, epoch: epoch)
    }

    init(frame: CGRect, scene: BuiltinSceneID, customShaderSource: String?, parameters: SceneParameters,
         slice: DisplaySlice?, fps: Int, clock: WallpaperFrameClock?, epoch: CFTimeInterval = CACurrentMediaTime()) throws {
        gpu = try WallpaperGPU.shared.get(); pipeline = try gpu.pipeline(customSource: customShaderSource)
        (self.customShaderSource, self.scene, self.parameters, self.slice) = (customShaderSource, scene, parameters, slice)
        self.clock = clock ?? WallpaperFrameClock(epoch: epoch); standalone = clock == nil
        super.init(frame: frame)
        wantsLayer = true; layerContentsRedrawPolicy = .never; configureLayer(metalLayer); updateSize()
        self.clock.attach(self); if standalone { self.clock.configure(fps: fps) }
    }

    deinit { if standalone { let c = clock; runOnMain { c.stop() } } }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    public override func makeBackingLayer() -> CALayer { let ml = CAMetalLayer(); configureLayer(ml); return ml }
    private func configureLayer(_ ml: CAMetalLayer?) {
        guard let ml else { return }
        ml.device = gpu.device; ml.pixelFormat = .bgra8Unorm; ml.framebufferOnly = true; ml.isOpaque = true
        ml.colorspace = CGColorSpace(name: CGColorSpace.sRGB); ml.maximumDrawableCount = 2
        ml.displaySyncEnabled = false; ml.allowsNextDrawableTimeout = true; ml.backgroundColor = CGColor.black
    }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func layout() { super.layout(); updateSize() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateSize() }
    public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateSize(); if window != nil { clock.drawSingle(self) } }

    private func updateSize() {
        guard let ml = metalLayer else { return }
        let scale = window?.backingScaleFactor ?? slice?.display.backingScaleFactor ?? 1; ml.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size != ml.drawableSize, size.width > 0, size.height > 0 else { return }
        ml.drawableSize = size; cachedUniforms = nil; gridCache = nil; if isPaused { clock.drawSingle(self) }
    }

    public func setScene(_ scene: BuiltinSceneID, customShaderSource: String? = nil, parameters: SceneParameters) throws {
        if customShaderSource != self.customShaderSource {
            pipeline = try gpu.pipeline(customSource: customShaderSource); self.customShaderSource = customShaderSource; cachedUniforms = nil
        }
        if scene != self.scene { self.scene = scene; cachedUniforms = nil }
        if parameters != self.parameters { self.parameters = parameters; cachedUniforms = nil }
        if isPaused && cachedUniforms == nil { clock.drawSingle(self) }
    }

    public func updateParameters(_ parameters: SceneParameters) {
        guard parameters != self.parameters else { return }; self.parameters = parameters; cachedUniforms = nil; if isPaused { clock.drawSingle(self) }
    }

    func updateDisplay(_ slice: DisplaySlice, fps: Int) {
        let changed = slice != self.slice; self.slice = slice; if changed { cachedUniforms = nil; gridCache = nil }
        updateSize(); if standalone { clock.configure(fps: fps) }; if changed && isPaused { clock.drawSingle(self) }
    }

    public func pause() { guard !isPaused else { return }; isPaused = true; if standalone { clock.setPaused(true) } }
    public func resume() { guard isPaused else { return }; isPaused = false; if standalone { clock.setPaused(false) } }

    fileprivate func encodeFrame(into command: MTLCommandBuffer, time: CFTimeInterval) -> Bool {
        guard canRender, let ml = metalLayer else { return false }
        if ml.drawableSize.width <= 0 || ml.drawableSize.height <= 0 { updateSize() }
        guard ml.drawableSize.width > 0, ml.drawableSize.height > 0, let drawable = ml.nextDrawable() else { return false }
        let tex = drawable.texture
        var u = cachedUniforms ?? SpaceUniforms(
            scene: scene, parameters: parameters, time: time, width: tex.width, height: tex.height,
            sliceRect: slice?.normalizedRectTopLeft ?? CGRect(x: 0, y: 0, width: 1, height: 1), canvas: slice?.unifiedSizePoints ?? bounds.size)
        u.resolution = SIMD2(Float(tex.width), Float(tex.height)); u.time = Float(time); cachedUniforms = u
        do { try pipeline.encode(to: tex, on: command, uniforms: u, pass: renderPass, gridCache: &gridCache) }
        catch { NSLog("Wallpaper Metal encoding failed: %@", error.localizedDescription); return false }
        command.present(drawable); return true
    }
}

public final class MetalSnapshotRenderer {
    private let gpu: WallpaperGPU
    public init() throws { gpu = try WallpaperGPU.shared.get() }
    public static func validateCustomShader(source: String) throws { try MetalSnapshotRenderer().validateCustomShader(source: source) }
    public func validateCustomShader(source: String) throws { _ = try gpu.pipeline(customSource: source) }

    public static func renderImage(scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
                                   width: Int, height: Int, time: Double = 0, sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                                   unifiedResolution: CGSize? = nil) throws -> CGImage {
        try MetalSnapshotRenderer().renderImage(scene: scene, customShaderSource: customShaderSource, parameters: parameters,
                                                width: width, height: height, time: time, sliceRect: sliceRect, unifiedResolution: unifiedResolution)
    }

    public func renderImage(scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
                            width: Int, height: Int, time: Double = 0, sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                            unifiedResolution: CGSize? = nil) throws -> CGImage {
        let invalid = WallpaperRenderError("Use a valid canvas and slice, finite time, and 1–16384 pixels per edge.")
        guard (1...16384).contains(width), (1...16384).contains(height), time.isFinite, abs(time) < 1e9,
              Float(sliceRect.size.width).isNormal, Float(sliceRect.size.height).isNormal, sliceRect.size.width > 0, sliceRect.size.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-6, dy: -1e-6).contains(sliceRect) else { throw invalid }
        let canvas = unifiedResolution ?? CGSize(width: CGFloat(width) / sliceRect.width, height: CGFloat(height) / sliceRect.height)
        guard canvas.width.isFinite, canvas.height.isFinite, (0.001...1e8).contains(canvas.width),
              (0.001...1e8).contains(canvas.height), canvas.width / canvas.height <= 128 else { throw invalid }
        let pipeline = try gpu.pipeline(customSource: customShaderSource)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = .renderTarget; desc.storageMode = .private; let rowBytes = (width * 4 + 255) & ~255
        guard let tex = gpu.device.makeTexture(descriptor: desc), let pixels = gpu.device.makeBuffer(length: rowBytes * height, options: .storageModeShared),
              let cmd = gpu.queue.makeCommandBuffer() else { throw WallpaperRenderError("Insufficient GPU memory for a \(width) × \(height) snapshot.") }
        let id = scene ?? .deepSpaceProbe16K; var cache: StarGridCache?
        let u = SpaceUniforms(scene: id, parameters: parameters ?? .defaults(for: id), time: time, width: width, height: height, sliceRect: sliceRect, canvas: canvas)
        try pipeline.encode(to: tex, on: cmd, uniforms: u, gridCache: &cache)
        guard let blit = cmd.makeBlitCommandEncoder() else { throw WallpaperRenderError("Could not read the Metal texture.") }
        blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: pixels, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: pixels.length)
        blit.endEncoding(); cmd.commit(); cmd.waitUntilCompleted(); if let err = cmd.error { throw err }
        let data = Data(bytesNoCopy: pixels.contents(), count: pixels.length, deallocator: .custom { [pixels] _, _ in withExtendedLifetime(pixels) {} })
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
        guard let provider = CGDataProvider(data: data as CFData), let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                space: cs, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw WallpaperRenderError("Could not build the snapshot image.") }
        return img
    }

    public static func renderSnapshot(scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
                                      width: Int, height: Int, time: Double = 0, sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                                      unifiedResolution: CGSize? = nil, to url: URL) throws {
        try MetalSnapshotRenderer().renderSnapshot(scene: scene, customShaderSource: customShaderSource, parameters: parameters,
                                                   width: width, height: height, time: time, sliceRect: sliceRect, unifiedResolution: unifiedResolution, to: url)
    }

    public func renderSnapshot(scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
                               width: Int, height: Int, time: Double = 0, sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                               unifiedResolution: CGSize? = nil, to url: URL) throws {
        let img = try renderImage(scene: scene, customShaderSource: customShaderSource, parameters: parameters,
                                  width: width, height: height, time: time, sliceRect: sliceRect, unifiedResolution: unifiedResolution)
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw WallpaperRenderError("Cannot create the snapshot at \(url.path).")
        }
        CGImageDestinationAddImage(out, img, nil)
        guard CGImageDestinationFinalize(out) else { throw WallpaperRenderError("Could not save the PNG at \(url.path).") }
    }
}
