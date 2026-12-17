import Foundation
import Metal

/// The app and offline CLI must accept exactly the same shader sources and bindings.
package enum WallpaperShader {
    package static let uniformStride = 144

    package static let header = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct SpaceUniforms {
        float time;
        float2 resolution;
        float4 sliceRect;
        float2 unifiedResolution;
        uint sceneIndex;
        float panSpeed, panAmplitude, driftSpeed, starDensity;
        float nebulaIntensity, oledBlackFloor, brightness, colorTemperature;
        float4 custom0, custom1, custom2, custom3;
    };
    static_assert(sizeof(SpaceUniforms) == 144 && alignof(SpaceUniforms) == 16, "Uniform layout mismatch");
    typedef SpaceUniforms WallpaperUniforms;
    struct WallpaperVertexOut {
        float4 position [[position]];
        float2 uv;
    };
    vertex WallpaperVertexOut wallpaperVertex(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2, id & 2);
        return {float4(uv * float2(2,-2) + float2(-1,1), 0, 1), uv};
    }
    float2 wallpaperGlobalUV(constant WallpaperUniforms &u, float2 uv) {
        return u.sliceRect.xy + uv * u.sliceRect.zw;
    }

    """#

    /// MSL requires a stage-in struct and an address space on the buffer.
    /// Adapt the shorthand at its declaration, preserving line numbers for diagnostics.
    package static func wrappedCustomSource(_ source: String) -> String {
        // A vertex signature inside documentation does not supply a vertex stage.
        let code = source.replacingOccurrences(of: #"//[^\n]*|(?s:/\*.*?\*/)"#, with: " ", options: .regularExpression)
        if code.range(of: #"\bvertex\s+\w+\s+\w+\s*\("#, options: .regularExpression) != nil {
            return source
        }
        let pattern = #"(?:fragment\s+)?float4\s+wallpaperFragment\s*\(\s*(?:constant\s+)?WallpaperUniforms\s*&?\s*(\w+)\s*(?:\[\[\s*buffer\s*\(\s*0\s*\)\s*\]\])?\s*,\s*float2\s+(\w+)\s*(?:\[\[\s*stage_in\s*\]\])?\s*\)"#
        let body = source.replacingOccurrences(
            of: pattern,
            with: "float4 ewShade(constant WallpaperUniforms &$1, float2 $2)",
            options: .regularExpression
        )
        let bridge = #"""

        fragment float4 wallpaperFragment(WallpaperVertexOut input [[stage_in]],
                                           constant WallpaperUniforms &u [[buffer(0)]]) {
            return ewShade(u, input.uv);
        }
        """#
        return header + "#line 1 \"Wallpaper.metal\"\n" + body + (body == source ? "" : bridge)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    package static func pipeline(source: String, device: MTLDevice) throws -> MTLRenderPipelineState {
        guard !source.utf8.contains(0) else { throw Failure("Invalid Metal source.") }
        let library = try device.makeLibrary(source: wrappedCustomSource(source), options: nil)
        guard let vertex = library.makeFunction(name: "wallpaperVertex"), vertex.functionType == .vertex,
              let fragment = library.makeFunction(name: "wallpaperFragment"), fragment.functionType == .fragment else {
            throw Failure("Expected wallpaperVertex and wallpaperFragment.")
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        var reflection: MTLRenderPipelineReflection?
        let state = try device.makeRenderPipelineState(descriptor: descriptor, options: [.bindingInfo],
                                                       reflection: &reflection)
        guard let reflection else { throw Failure("Cannot inspect the Metal resource bindings.") }
        for arg in reflection.vertexBindings + reflection.fragmentBindings where arg.isUsed {
            guard let buffer = arg as? MTLBufferBinding, buffer.index == 0,
                  buffer.access == .readOnly, buffer.bufferDataSize <= uniformStride else {
                throw Failure("Unsupported Metal resource '\(arg.name)'. Only read-only WallpaperUniforms at buffer(0) is supplied.")
            }
        }
        return state
    }
}
