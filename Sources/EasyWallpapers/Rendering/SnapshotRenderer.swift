import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import EasyWallpapersCore

struct WallpaperRenderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension SpaceUniforms {
    init(scene: BuiltinSceneID, parameters: SceneParameters, time: Double,
         width: Int, height: Int, sliceRect: CGRect, canvas: CGSize) {
        self.init(scene: scene, parameters: parameters, time: Float(time),
                  resolution: SIMD2(Float(width), Float(height)),
                  sliceRect: SIMD4(Float(sliceRect.minX), Float(sliceRect.minY),
                                   Float(sliceRect.width), Float(sliceRect.height)),
                  unifiedResolution: SIMD2(Float(canvas.width), Float(canvas.height)))
    }
}

/// A compiled pipeline is immutable and shared between displays and snapshot jobs.
final class WallpaperPipeline {
    let sky: MTLRenderPipelineState
    let stars: MTLRenderPipelineState?

    init(device: MTLDevice, customSource: String?) throws {
        if let customSource {
            sky = try WallpaperShader.pipeline(source: customSource, device: device)
            stars = nil
            return
        }

        let library = try device.makeLibrary(source: DeepSpaceShaderSource.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.vertexFunction = library.makeFunction(name: "wallpaperVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "deepSpaceFragment")
        sky = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library.makeFunction(name: "starVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "starFragment")
        let attachment = descriptor.colorAttachments[0]!
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .one
        attachment.writeMask = [.red, .green, .blue]
        stars = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func encode(to target: MTLTexture, on command: MTLCommandBuffer, uniforms: SpaceUniforms) throws {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target
        color.loadAction = .clear
        color.storeAction = .store
        color.clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw WallpaperRenderError("Could not begin the Metal render pass.")
        }
        defer { encoder.endEncoding() }
        var u = uniforms
        let length = MemoryLayout<SpaceUniforms>.stride
        encoder.setVertexBytes(&u, length: length, index: 0)
        encoder.setFragmentBytes(&u, length: length, index: 0)
        encoder.setRenderPipelineState(sky)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        guard let stars else { return }
        encoder.setRenderPipelineState(stars)

        // Project a conservative bound on each layer onto its world grid. The
        // guard band accounts for roll, ±0.32 depth jitter, and diffraction tails.
        let aspect = u.unifiedResolution.x / u.unifiedResolution.y
        let extent = SIMD2(u.sliceRect.z * aspect, u.sliceRect.w)
        let center = SIMD2(abs(u.sliceRect.x + 0.5 * u.sliceRect.z - 0.5) * aspect,
                           abs(u.sliceRect.y + 0.5 * u.sliceRect.w - 0.5))
        let cover = 0.5 * (extent + 0.035 * SIMD2(extent.y, extent.x)) + 35 * extent / u.resolution
        let jitter = 0.32 * (center + 0.035 * SIMD2(center.y, center.x) + SIMD2(0.41, 0.16))
        for layer in 0..<8 {
            let tiles = ((cover * (Float(layer) + 1.32) + jitter) * (8.0 / 3.0)).rounded(.up)
            let w = Int(tiles.x) * 2 + 3, h = Int(tiles.y) * 2 + 3
            var grid = SIMD4<UInt32>(UInt32(w), UInt32(h), UInt32(layer), 0)
            encoder.setVertexBytes(&grid, length: MemoryLayout.size(ofValue: grid), index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: w * h * 9)
        }
    }
}

final class WallpaperGPU {
    static let shared = Result { try WallpaperGPU() }
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipelines = NSCache<NSString, WallpaperPipeline>()

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw WallpaperRenderError("A Metal-capable GPU is required to render this wallpaper.")
        }
        self.device = device
        self.queue = queue
        pipelines.countLimit = 12
    }

    func pipeline(customSource: String?) throws -> WallpaperPipeline {
        let key = (customSource.map { "custom:" + $0 } ?? "builtins") as NSString
        if let cached = pipelines.object(forKey: key) { return cached }
        let pipeline = try WallpaperPipeline(device: device, customSource: customSource)
        pipelines.setObject(pipeline, forKey: key)
        return pipeline
    }
}

public final class MetalSnapshotRenderer {
    private let gpu: WallpaperGPU

    public init() throws { gpu = try WallpaperGPU.shared.get() }

    public static func validateCustomShader(source: String) throws {
        try MetalSnapshotRenderer().validateCustomShader(source: source)
    }

    public func validateCustomShader(source: String) throws {
        _ = try gpu.pipeline(customSource: source)
    }

    public static func renderSnapshot(
        scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
        width: Int, height: Int, time: Double = 0,
        sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        unifiedResolution: CGSize? = nil, to url: URL
    ) throws {
        try MetalSnapshotRenderer().renderSnapshot(
            scene: scene, customShaderSource: customShaderSource, parameters: parameters,
            width: width, height: height, time: time, sliceRect: sliceRect,
            unifiedResolution: unifiedResolution, to: url)
    }

    /// Direct rendering up to a 16,384 pixel edge, including non-power-of-two panoramas.
    public func renderSnapshot(
        scene: BuiltinSceneID?, customShaderSource: String? = nil, parameters: SceneParameters? = nil,
        width: Int, height: Int, time: Double = 0,
        sliceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        unifiedResolution: CGSize? = nil, to url: URL
    ) throws {
        let canvas = unifiedResolution ?? CGSize(width: CGFloat(width) / sliceRect.width,
                                                height: CGFloat(height) / sliceRect.height)
        guard (1...16384).contains(width), (1...16384).contains(height),
              time.isFinite, abs(time) < 1e9,
              Float(sliceRect.size.width).isNormal, Float(sliceRect.size.height).isNormal,
              sliceRect.size.width > 0, sliceRect.size.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -1e-6, dy: -1e-6).contains(sliceRect),
              (0.001...1e8).contains(canvas.width), (0.001...1e8).contains(canvas.height),
              canvas.width / canvas.height <= 128 else {
            throw WallpaperRenderError("Use a valid canvas and slice, finite time, and 1–16384 pixels per edge.")
        }
        let pipeline = try gpu.pipeline(customSource: customShaderSource)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        let rowBytes = (width * 4 + 255) & ~255
        guard let texture = gpu.device.makeTexture(descriptor: descriptor),
              let pixels = gpu.device.makeBuffer(length: rowBytes * height, options: .storageModeShared),
              let command = gpu.queue.makeCommandBuffer() else {
            throw WallpaperRenderError("Insufficient GPU memory for a \(width) × \(height) snapshot.")
        }
        let id = scene ?? .deepSpaceProbe16K
        let uniforms = SpaceUniforms(scene: id, parameters: parameters ?? .defaults(for: id), time: time,
                                     width: width, height: height, sliceRect: sliceRect, canvas: canvas)
        try pipeline.encode(to: texture, on: command, uniforms: uniforms)
        guard let blit = command.makeBlitCommandEncoder() else {
            throw WallpaperRenderError("Could not read the Metal texture.")
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: pixels,
                  destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: pixels.length)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }

        // Hold the readback buffer until ImageIO finishes, avoiding a second 16K bitmap.
        let data = Data(bytesNoCopy: pixels.contents(), count: pixels.length,
                        deallocator: .custom { [pixels] _, _ in withExtendedLifetime(pixels) {} })
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
        guard let provider = CGDataProvider(data: data as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: info,
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw WallpaperRenderError("Cannot create the snapshot at \(url.path).") }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else {
            throw WallpaperRenderError("Could not save the PNG at \(url.path).")
        }
    }
}
