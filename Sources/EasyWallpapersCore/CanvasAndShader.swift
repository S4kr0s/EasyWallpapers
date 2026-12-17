import Foundation
import Metal

public struct DisplaySlice: Equatable, Sendable {
    public let display: DisplayDescriptor; public let normalizedRectTopLeft, unifiedBoundsAppKit: CGRect
    public let unifiedSizePoints: CGSize; public let unifiedPixelWidth, unifiedPixelHeight: Int
    public init(display: DisplayDescriptor, normalizedRectTopLeft: CGRect, unifiedBoundsAppKit: CGRect,
                unifiedSizePoints: CGSize, unifiedPixelWidth: Int, unifiedPixelHeight: Int) {
        (self.display, self.normalizedRectTopLeft, self.unifiedBoundsAppKit, self.unifiedSizePoints,
         self.unifiedPixelWidth, self.unifiedPixelHeight) =
            (display, normalizedRectTopLeft, unifiedBoundsAppKit, unifiedSizePoints, unifiedPixelWidth, unifiedPixelHeight)
    }
}

public struct ImagePlacement: Equatable, Sendable { public let sourceRect, viewportRect: CGRect }

public enum DesktopCanvasMath {
    public static func computeSlices(for displays: [DisplayDescriptor],
                                     offsets: [String: DisplayCanvasOffset] = [:]) -> [DisplaySlice] {
        let frames = displays.map { d -> (DisplayDescriptor, CGRect) in
            let o = offsets[d.id]?.clamped() ?? .init(); return (d, d.frame.offsetBy(dx: o.x, dy: o.y))
        }
        let bounds = frames.reduce(CGRect.null) { $0.union($1.1) }, scale = displays.map(\.backingScaleFactor).max() ?? 1
        guard !bounds.isEmpty, scale > 0, let w = Int(exactly: (bounds.width * scale).rounded(.up)),
              let h = Int(exactly: (bounds.height * scale).rounded(.up)) else { return [] }
        return frames.map { d, f in
            let r = CGRect(x: (f.minX - bounds.minX) / bounds.width, y: (bounds.maxY - f.maxY) / bounds.height,
                           width: f.width / bounds.width, height: f.height / bounds.height)
            return DisplaySlice(display: d, normalizedRectTopLeft: r, unifiedBoundsAppKit: bounds,
                                unifiedSizePoints: bounds.size, unifiedPixelWidth: w, unifiedPixelHeight: h)
        }
    }

    public static func imageCropRect(imageSize: CGSize, canvasAspect: Double, slice: DisplaySlice, fitMode: ImageFitMode) -> CGRect {
        imagePlacement(imageSize: imageSize, canvasAspect: canvasAspect, slice: slice, fitMode: fitMode).sourceRect
    }

    public static func imagePlacement(imageSize: CGSize, canvasAspect: Double, slice: DisplaySlice,
                                      fitMode: ImageFitMode) -> ImagePlacement {
        let empty = ImagePlacement(sourceRect: .zero, viewportRect: .zero), screen = slice.normalizedRectTopLeft
        guard !screen.isEmpty, imageSize.width > 0, imageSize.height > 0, imageSize.width.isFinite,
              imageSize.height.isFinite, canvasAspect.isFinite, canvasAspect > 0 else { return empty }
        let ratio = (imageSize.width / imageSize.height) / canvasAspect, size: CGSize
        switch fitMode {
        case .fill: size = CGSize(width: max(1, ratio), height: max(1, 1 / ratio))
        case .fit: size = CGSize(width: min(1, ratio), height: min(1, 1 / ratio))
        case .stretch: size = CGSize(width: 1, height: 1)
        case .center:
            guard slice.unifiedPixelWidth > 0, slice.unifiedPixelHeight > 0 else { return empty }
            size = CGSize(width: imageSize.width / CGFloat(slice.unifiedPixelWidth), height: imageSize.height / CGFloat(slice.unifiedPixelHeight))
        }
        let image = CGRect(x: (1 - size.width) / 2, y: (1 - size.height) / 2, width: size.width, height: size.height)
        let vis = image.intersection(screen), tol = 4 * CGFloat.ulpOfOne
        guard !vis.isEmpty, vis.width > tol, vis.height > tol else { return empty }
        func rel(_ r: CGRect) -> CGRect {
            CGRect(x: (vis.minX - r.minX) / r.width, y: (vis.minY - r.minY) / r.height,
                   width: vis.width / r.width, height: vis.height / r.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return ImagePlacement(sourceRect: rel(image), viewportRect: rel(screen))
    }
}

package enum WallpaperShader {
    package static let uniformStride = 144
    package static let header = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct SpaceUniforms {
        float time; float2 resolution; float4 sliceRect; float2 unifiedResolution; uint sceneIndex;
        float panSpeed, panAmplitude, driftSpeed, starDensity, nebulaIntensity, oledBlackFloor, brightness, colorTemperature;
        float4 custom0, custom1, custom2, custom3;
    };
    static_assert(sizeof(SpaceUniforms) == 144 && alignof(SpaceUniforms) == 16, "Uniform layout mismatch");
    typedef SpaceUniforms WallpaperUniforms;
    struct WallpaperVertexOut { float4 position [[position]]; float2 uv; };
    vertex WallpaperVertexOut wallpaperVertex(uint id [[vertex_id]]) { float2 uv = float2((id<<1)&2, id&2); return {float4(uv*float2(2,-2)+float2(-1,1),0,1), uv}; }
    float2 wallpaperGlobalUV(constant WallpaperUniforms &u, float2 uv) { return u.sliceRect.xy + uv * u.sliceRect.zw; }

    """#

    package static func wrappedCustomSource(_ source: String) -> String {
        let code = source.replacingOccurrences(of: #"//[^\n]*|(?s:/\*.*?\*/)"#, with: " ", options: .regularExpression)
        if code.range(of: #"\bvertex\s+\w+\s+\w+\s*\("#, options: .regularExpression) != nil { return source }
        let pat = #"(?:fragment\s+)?float4\s+wallpaperFragment\s*\(\s*(?:constant\s+)?WallpaperUniforms\s*&?\s*(\w+)\s*(?:\[\[\s*buffer\s*\(\s*0\s*\)\s*\]\])?\s*,\s*float2\s+(\w+)\s*(?:\[\[\s*stage_in\s*\]\])?\s*\)"#
        let body = source.replacingOccurrences(of: pat, with: "float4 ewShade(constant WallpaperUniforms &$1, float2 $2)", options: .regularExpression)
        let bridge = "\nfragment float4 wallpaperFragment(WallpaperVertexOut input [[stage_in]], constant WallpaperUniforms &u [[buffer(0)]]) { return ewShade(u, input.uv); }\n"
        return header + "#line 1 \"Wallpaper.metal\"\n" + body + (body == source ? "" : bridge)
    }

    package static func pipeline(source: String, device: MTLDevice) throws -> MTLRenderPipelineState {
        guard !source.utf8.contains(0) else { throw ConfigValidationError("Invalid Metal source.") }
        let lib = try device.makeLibrary(source: wrappedCustomSource(source), options: nil)
        guard let v = lib.makeFunction(name: "wallpaperVertex"), v.functionType == .vertex,
              let f = lib.makeFunction(name: "wallpaperFragment"), f.functionType == .fragment else {
            throw ConfigValidationError("Expected wallpaperVertex and wallpaperFragment.")
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v; desc.fragmentFunction = f; desc.colorAttachments[0]?.pixelFormat = .bgra8Unorm
        var reflection: MTLRenderPipelineReflection?
        let state = try device.makeRenderPipelineState(descriptor: desc, options: [.bindingInfo], reflection: &reflection)
        guard let reflection else { throw ConfigValidationError("Cannot inspect the Metal resource bindings.") }
        for arg in reflection.vertexBindings + reflection.fragmentBindings where arg.isUsed {
            guard let buf = arg as? MTLBufferBinding, buf.index == 0, buf.access == .readOnly, buf.bufferDataSize <= uniformStride else {
                throw ConfigValidationError("Unsupported Metal resource '\(arg.name)'. Only read-only WallpaperUniforms at buffer(0) is supplied.")
            }
        }
        return state
    }
}
