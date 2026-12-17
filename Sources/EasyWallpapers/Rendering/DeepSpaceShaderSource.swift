import Foundation
import EasyWallpapersCore

@frozen public struct SpaceUniforms {
    public var time: Float; public var resolution: SIMD2<Float>; public var sliceRect: SIMD4<Float>
    public var unifiedResolution: SIMD2<Float>; public var sceneIndex: UInt32
    public var panSpeed, panAmplitude, driftSpeed, starDensity: Float
    public var nebulaIntensity, oledBlackFloor, brightness, colorTemperature: Float
    public var custom0, custom1, custom2, custom3: SIMD4<Float>

    public init(scene: BuiltinSceneID, parameters: SceneParameters, time: Float,
                resolution: SIMD2<Float>, sliceRect: SIMD4<Float>, unifiedResolution: SIMD2<Float>) {
        (self.time, self.resolution, self.sliceRect, self.unifiedResolution) = (time, resolution, sliceRect, unifiedResolution)
        sceneIndex = switch scene { case .deepSpaceProbe16K: 0; case .voidStarfieldOLED: 1; case .eventHorizonDrift: 2; case .orbitalAuroraDark: 3 }
        let p = parameters.clamped()
        (panSpeed, panAmplitude, driftSpeed, starDensity) = (Float(p.panSpeed), Float(p.panAmplitude), Float(p.driftSpeed), Float(p.starDensity))
        (nebulaIntensity, oledBlackFloor, brightness, colorTemperature) = (Float(p.nebulaIntensity), Float(p.oledBlackFloor), Float(p.brightness), Float(p.colorTemperature))
        var c = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero)
        for (i, pair) in p.customUniforms.sorted(by: { $0.key < $1.key }).prefix(16).enumerated() {
            let v = Float(pair.value)
            switch i / 4 { case 0: c.0[i % 4] = v; case 1: c.1[i % 4] = v; case 2: c.2[i % 4] = v; default: c.3[i % 4] = v }
        }
        (custom0, custom1, custom2, custom3) = c
    }

    init(scene: BuiltinSceneID, parameters: SceneParameters, time: Double, width: Int, height: Int, sliceRect: CGRect, canvas: CGSize) {
        self.init(scene: scene, parameters: parameters, time: Float(time), resolution: SIMD2(Float(width), Float(height)),
                  sliceRect: SIMD4(Float(sliceRect.minX), Float(sliceRect.minY), Float(sliceRect.width), Float(sliceRect.height)),
                  unifiedResolution: SIMD2(Float(canvas.width), Float(canvas.height)))
    }

    static let layoutMatchesMetal: Bool = {
        typealias L = MemoryLayout<SpaceUniforms>
        let f: [PartialKeyPath<SpaceUniforms>] = [\.time, \.resolution, \.sliceRect, \.unifiedResolution, \.sceneIndex, \.panSpeed, \.panAmplitude,
                                                  \.driftSpeed, \.starDensity, \.nebulaIntensity, \.oledBlackFloor, \.brightness, \.colorTemperature,
                                                  \.custom0, \.custom1, \.custom2, \.custom3]
        return L.stride == WallpaperShader.uniformStride && L.size == 144 && L.alignment == 16 &&
            f.compactMap { L.offset(of: $0) } == [0, 8, 16, 32, 40, 44, 48, 52, 56, 60, 64, 68, 72, 80, 96, 112, 128]
    }()
}

@frozen package struct BuiltinFrame {
    var shift: SIMD2<Float>; var roll, cosRoll, sinRoll, travel: Float; var travelFloor: Int32; var travelFract: Float
    var span, pixelScale, globalPixelScale, center, origin: SIMD2<Float>; var density: Float; var _pad: Float = 0
    var g0, g1, g2, g3, g4, g5, g6, g7: SIMD4<UInt32>

    static let layoutMatchesMetal = MemoryLayout<BuiltinFrame>.size == 208 && MemoryLayout<BuiltinFrame>.stride == 208 && MemoryLayout<BuiltinFrame>.alignment == 16

    static func make(uniforms u: SpaceUniforms, cache: StarGridCache) -> Self {
        let time = u.time.isFinite ? u.time : 0, t = time * (u.panSpeed * 4.0), orbit = u.sceneIndex == 2
        let yaw = sinf(t * (orbit ? 0.039 : 0.060)) * 0.38 * u.panAmplitude
        let pitch = sinf(t * 0.037) * 0.09 * u.panAmplitude + (orbit ? 0.055 * u.panAmplitude * cosf(t * 0.039) : 0)
        let shift = SIMD2<Float>(tanf(yaw), tanf(pitch)), roll = sinf(t * 0.023) * 0.035 * u.panAmplitude
        let cosRoll = cosf(roll), sinRoll = sinf(roll), travel = time * 0.14 * u.driftSpeed
        let tf = floorf(travel)
        let travelFloor: Int32 = tf.isFinite ? Int32(min(max(tf, Float(Int32.min)), 2_147_483_520.0)) : 0
        let travelFract = travel.isFinite && tf.isFinite ? travel - tf : 0
        let aspect = (u.unifiedResolution.y > 0 && u.unifiedResolution.x.isFinite && u.unifiedResolution.y.isFinite) ? u.unifiedResolution.x / u.unifiedResolution.y : 1
        let span = SIMD2<Float>(aspect, 1), sw = SIMD2<Float>(u.sliceRect.z > 0 ? u.sliceRect.z : 1, u.sliceRect.w > 0 ? u.sliceRect.w : 1)
        let globalPixelScale = u.resolution / sw, pixelScale = u.resolution / (sw * span)
        let center = (SIMD2<Float>(u.sliceRect.x, u.sliceRect.y) + 0.5 * sw - 0.5) * span
        let origin = SIMD2<Float>(center.x * cosRoll - center.y * sinRoll, center.x * sinRoll + center.y * cosRoll) + shift
        let hr = (u.unifiedResolution.y.isFinite && u.unifiedResolution.y > 0) ? min(u.unifiedResolution.y / 1330.0, 1) : 0
        let density = u.starDensity * (hr * hr), g = cache.grids
        return Self(shift: shift, roll: roll, cosRoll: cosRoll, sinRoll: sinRoll, travel: travel, travelFloor: travelFloor, travelFract: travelFract,
                    span: span, pixelScale: pixelScale, globalPixelScale: globalPixelScale, center: center, origin: origin, density: density,
                    g0: g.0, g1: g.1, g2: g.2, g3: g.3, g4: g.4, g5: g.5, g6: g.6, g7: g.7)
    }
}

struct StarGridCache {
    typealias Grids = (SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>)
    let sliceRect: SIMD4<Float>; let resolution, unifiedResolution: SIMD2<Float>; let grids: Grids; let totalInstances: Int

    func matches(_ u: SpaceUniforms) -> Bool { sliceRect == u.sliceRect && resolution == u.resolution && unifiedResolution == u.unifiedResolution }

    static func compute(for u: SpaceUniforms) -> Self {
        let z = SIMD4<UInt32>(1, 1, 0, 0), empty: Grids = (z, z, z, z, z, z, z, z)
        guard u.unifiedResolution.x.isFinite, u.unifiedResolution.y.isFinite, u.unifiedResolution.y > 0,
              u.resolution.x.isFinite, u.resolution.y.isFinite, u.resolution.x > 0, u.resolution.y > 0,
              u.sliceRect.x.isFinite, u.sliceRect.y.isFinite, u.sliceRect.z.isFinite, u.sliceRect.w.isFinite,
              u.sliceRect.z > 0, u.sliceRect.w > 0, (u.unifiedResolution.x / u.unifiedResolution.y).isFinite,
              u.unifiedResolution.x / u.unifiedResolution.y > 0 else {
            return Self(sliceRect: u.sliceRect, resolution: u.resolution, unifiedResolution: u.unifiedResolution, grids: empty, totalInstances: 0)
        }
        let aspect = u.unifiedResolution.x / u.unifiedResolution.y, extent = SIMD2(u.sliceRect.z * aspect, u.sliceRect.w)
        let center = SIMD2(abs(u.sliceRect.x + 0.5 * u.sliceRect.z - 0.5) * aspect, abs(u.sliceRect.y + 0.5 * u.sliceRect.w - 0.5))
        let cover = 0.5 * (extent + 0.035 * SIMD2(extent.y, extent.x)) + 35 * extent / u.resolution
        let jitter = 0.32 * (center + 0.035 * SIMD2(center.y, center.x) + SIMD2(0.41, 0.16))
        var total: UInt64 = 0
        func layer(_ idx: Int) -> SIMD4<UInt32> {
            let tiles = ((cover * (Float(idx) + 1.32) + jitter) * (8.0 / 3.0)).rounded(.up)
            let tx = tiles.x.isFinite && tiles.x >= 0 ? min(Int(tiles.x), 8192) : 0
            let ty = tiles.y.isFinite && tiles.y >= 0 ? min(Int(tiles.y), 8192) : 0
            let w = max(1, tx * 2 + 3), h = max(1, ty * 2 + 3)
            total = min(total + UInt64(w) * UInt64(h) * 9, UInt64(UInt32.max))
            return SIMD4<UInt32>(UInt32(w), UInt32(h), UInt32(idx), UInt32(total))
        }
        let grids: Grids = (layer(0), layer(1), layer(2), layer(3), layer(4), layer(5), layer(6), layer(7))
        return Self(sliceRect: u.sliceRect, resolution: u.resolution, unifiedResolution: u.unifiedResolution,
                    grids: grids, totalInstances: Int(min(total, UInt64(Int.max))))
    }
}

public enum DeepSpaceShaderSource {
    public static let customShaderTemplate = #"""
    fragment float4 wallpaperFragment(WallpaperUniforms u [[buffer(0)]], float2 uv [[stage_in]]) {
        float2 p = wallpaperGlobalUV(u, uv) - 0.5; p.x *= u.unifiedResolution.x / u.unifiedResolution.y;
        return float4(float3(0.06, 0.18, 0.35) * exp(-12.0 * dot(p,p)) * (0.7 + 0.3 * sin(u.time)) * u.brightness, 1);
    }
    """#
    public static func wrappedCustomSource(_ source: String) -> String { WallpaperShader.wrappedCustomSource(source) }

    public static let source = WallpaperShader.header + #"""
    struct BuiltinFrame {
        float2 shift; float roll, cosRoll, sinRoll, travel; int travelFloor; float travelFract;
        float2 span, pixelScale, globalPixelScale, center, origin; float density, _pad; uint4 grids[8];
    };
    static_assert(sizeof(BuiltinFrame) == 208 && alignof(BuiltinFrame) == 16, "BuiltinFrame layout mismatch");
    uint3 pcg(uint3 v) {
        v = v * 1664525u + 1013904223u; v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y; v ^= v >> 16u;
        v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y; return v;
    }
    float3 random3(int3 p) { return float3(pcg(uint3(p)) >> 8u) * (1.0/16777216.0); }
    float sq(float x) { return x*x; }
    float2 rotate2(float2 v, float a) { float c = cos(a), s = sin(a); return float2(v.x*c - v.y*s, v.x*s + v.y*c); }
    float3 spectrum(float r, float offset) {
        float t = saturate(r + offset * 0.28);
        float3 rgb = mix(float3(1,.51,.28), float3(1,.88,.71), smoothstep(.01,.21,t));
        return mix(mix(rgb, float3(.97,.98,1), smoothstep(.18,.48,t)), float3(.46,.69,1), smoothstep(.52,1.0,t));
    }
    float ign(float2 p) { return fract(52.982 * fract(dot(p, float2(.06711056,.00583715)))); }
    float3 finish(float3 rgb, float2 pixel) {
        if (dot(rgb, float3(.213,.715,.072)) > .002) { float2 p = floor(pixel); rgb += (ign(p) - ign(p.yx + 71.53)) * (0.5 / 255.0); }
        return max(rgb, 0.0);
    }
    float3 dustStars(float3 ray, float2 film, constant SpaceUniforms &u, constant BuiltinFrame &frame) {
        float2 q = ray.xy * (324.0 / (1.0 + ray.z)), f = fract(q); int2 base = int2(floor(q));
        float k = 162.0 * 2.0 * ray.z / (1.0 + ray.z), starThresh = .31 * frame.density;
        float2 pxScale = frame.pixelScale / k, limit = min(float2(.98), 2.0 / pxScale); float3 rgb = 0.0;
        for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
            float2 d = float2(i,j) - f; if (any(d > limit) || any(d + 1.0 < -limit)) continue;
            float3 seed = random3(int3(base + int2(i,j), 931)); if (seed.z > starThresh) continue;
            float2 delta = d + seed.xy; delta += film * (dot(delta,film) * ray.z / (1.0 + ray.z));
            float2 px = delta * pxScale; float r2 = dot(px,px); if (r2 > 4.0) continue;
            float3 s = random3(int3(base + int2(i,j), 6101));
            float sigma = .39 + .12 * s.x + min(.24, frame.pixelScale.y * .000035);
            float mag = (.028 + .29 * sq(sq(s.x))) * (1.0 + .045 * sin(u.time*(.37+s.z*.67) + s.x*32.0));
            rgb += spectrum(s.y, u.colorTemperature) * (mag * exp(-.5*r2 / sq(sigma)));
        }
        return rgb;
    }
    float4 corners(uint4 h) { h ^= h >> 16u; h *= 0x7feb352du; h ^= h >> 15u; h *= 0x846ca68bu; return float4((h ^ (h >> 16u)) >> 8u) * (1.0 / 16777216.0); }
    float noise3(float3 p) {
        uint3 c = uint3(int3(floor(p))); float3 f = fract(p); f = f*f*(3.0 - 2.0*f);
        uint4 keys = c.x + 15731u*c.y + 789221u*c.z + uint4(0,1,15731,15732);
        float4 v = mix(corners(keys), corners(keys+789221u), f.z); float2 a = mix(v.xz, v.yw, f.x); return mix(a.x,a.y,f.y);
    }
    float fbm(float3 p) {
        float sum = 0.0, weight = .52; const float3x3 basis(float3(0,.8,.6), float3(-.8,.36,-.48), float3(-.6,-.48,.64));
        for (int i = 0; i < 6; ++i) { sum += weight * noise3(p); p = basis * p * 2.07 + 8.19; weight *= .49; }
        return sum;
    }
    float3 nebula(float3 ray, float travel, constant SpaceUniforms &u) {
        bool rich = u.sceneIndex == 2; float sweep = ray.y + .31*ray.x - .065*sin(6.7*ray.x + 1.8*ray.z), width = rich ? .39 : .235;
        if (abs(sweep) > width) return 0.0;
        float3 p = ray * float3(4.5,7.8,5.3) + float3(1.7,7.9,2.1 + .012*travel);
        float warp = fbm(p*.85), falloff = 1.0 - smoothstep(.0, width, abs(sweep + (warp-.5)*.24)); if (falloff < .18) return 0.0;
        float cloud = fbm(p*1.9 + warp*3.4), lace = fbm(p*4.3 + float3(cloud*3.7,warp*4.1,1.3));
        float filament = exp(-abs(cloud + .21*lace - .61) * 24.0), field = falloff * (.56*warp + .46*cloud + .15*lace + .13*filament);
        float floor = mix(.22,.53,u.oledBlackFloor) - (rich ? .045 : .0), gate = smoothstep(floor, floor + .20, field);
        float3 blue = mix(float3(.035,.07,.174), float3(.12,.32,.49), smoothstep(.39,.73,cloud));
        float3 pigment = mix(blue, rich ? float3(.42,.18,.58) : float3(.25,.158,.41), smoothstep(.37,.69,warp));
        float3 rgb = pigment * (.35 + 1.6*filament + .75*cloud) * (.13 + .87*smoothstep(.26,.56, lace));
        if (rich) rgb += float3(1,.51,.20) * smoothstep(.59,.79,cloud + .14*(lace-.5)) * (1.2 + 1.6*filament);
        return gate * rgb * (1.0 - smoothstep(width*.78,width,abs(sweep)));
    }
    float3 galaxy(float2 p, float angle, float size) {
        float2 q = rotate2(p,angle) / size; q.y *= 2.65; float r2 = dot(q,q); if (r2 > 1.0) return 0;
        float r = sqrt(r2), arms = .5 + .5*cos(2.0*atan2(q.y,q.x) - 11.0*r);
        return (float3(.27,.40,.65)*exp(-4.2*r)*(.4+arms) + float3(1,.78,.53)*exp(-18.0*r)) * (1.0-smoothstep(.72,1.0,r));
    }
    float3 aurora(float2 p, float travel, constant SpaceUniforms &u) {
        float t = travel*.56; float3 sum = 0.0;
        for (int i=0; i<3; ++i) {
            float y = p.y - .12 + .092*float(i), x = p.x + 1.8*float(i) + .36*t + .24*y, fold = fbm(float3(x*3.4,1.3,t*.3));
            float arc = y + .09*sin(4.2*x + t) + .16*(fold-.5) + .043*sin(11.0*x+fold*5.2); if (arc > .045 || arc < -.43) continue;
            float ray = noise3(float3(285.0*x + 8.0*fold, 3.2*y, t*.6)), h = max(0.0,-arc);
            float v = (1.0 - smoothstep(-.003,.018,arc)) * exp(-h*(12.0 + 7.0*fold)) * (.31 + .92*ray) * (.21 + .79*smoothstep(.25,.68,fold));
            sum += mix(float3(.13,.96,.72),float3(.28,.29,.93),smoothstep(.0,.13,h)) * v * smoothstep(.012 + u.oledBlackFloor*.016,.085,v);
        }
        return sum;
    }
    fragment float4 deepSpaceFragment(WallpaperVertexOut in [[stage_in]], constant SpaceUniforms &uniforms [[buffer(0)]], constant BuiltinFrame &frame [[buffer(1)]]) {
        float2 globalUV = uniforms.sliceRect.xy + in.uv * uniforms.sliceRect.zw, screen = (globalUV - .5) * frame.span;
        float2 film = float2(screen.x * frame.cosRoll - screen.y * frame.sinRoll, screen.x * frame.sinRoll + screen.y * frame.cosRoll) + frame.shift;
        float3 ray = normalize(float3(film,1)), rgb = dustStars(ray,film,uniforms,frame);
        if (uniforms.sceneIndex != 1 && uniforms.nebulaIntensity > 0) {
            float3 clouds = uniforms.sceneIndex == 3 ? aurora(film,frame.travel,uniforms)
                : nebula(ray,frame.travel,uniforms) + galaxy(film-float2(-.52,-.217),.47,.038)
                  + galaxy(film-float2(.62,.27),-.81,.022) + galaxy(film-float2(1.48,-.31),.32,.045);
            rgb += clouds * uniforms.nebulaIntensity;
        }
        return float4(finish(rgb * uniforms.brightness, globalUV * frame.globalPixelScale), 1);
    }
    struct StarOut { float4 position [[position]]; float2 distance; float3 color [[flat]]; float2 optics [[flat]]; };
    vertex StarOut starVertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                              constant SpaceUniforms &u [[buffer(0)]], constant BuiltinFrame &frame [[buffer(1)]]) {
        uint base = 0; uint4 grid = frame.grids[7];
        for (uint l = 0; l < 8; ++l) { if (instance < frame.grids[l].w) { grid = frame.grids[l]; break; } base = frame.grids[l].w; }
        uint localInst = instance - base, block = localInst / 9;
        int plane = int(grid.z) + frame.travelFloor; float depth = 1.0 + float(grid.z) - frame.travelFract;
        int2 tile = int2(block % grid.x, block / grid.x) - int2(grid.xy / 2);
        int2 cell = (tile + int2(floor(frame.origin * (depth * 8.0 / 3.0)))) * 3 + int2(localInst % 3, (localInst / 3) % 3);
        int3 id = int3(cell,plane); float3 s = random3(id), property = random3(id + int3(151,213,41)); float z = depth + .64*(s.z-.5);
        StarOut out = {float4(2,2,0,1), float2(0), float3(0), float2(0)};
        if (property.x >= .39*frame.density || z <= .35 || z >= 7.65) return out;
        float2 rel = (float2(cell) + s.xy) * .125 / z - frame.shift;
        float2 projected = float2(rel.x * frame.cosRoll + rel.y * frame.sinRoll, -rel.x * frame.sinRoll + rel.y * frame.cosRoll);
        float2 uv = ((projected - frame.center) / frame.span) / u.sliceRect.zw + .5;
        float fade = smoothstep(.35,1.38,z) * (1.0-smoothstep(6.10,7.65,z)), power = pow(property.y, 5.2), hero = smoothstep(.98,1.0,property.y);
        float sigma = .40 + .32*power + .21*hero + .12/max(z,1.0) + min(.61,frame.globalPixelScale.y*.000059);
        float radius = sigma * (power < .16 ? 4.0 : (hero > 0.0 ? 20.0 : 9.0));
        float2 corner = float2(vertexID & 1, (vertexID >> 1) & 1) * 2.0 - 1.0, local = uv + radius * corner / u.resolution;
        out.distance = radius * corner / sigma; out.position = float4(local * float2(2,-2) + float2(-1,1),0,1);
        float mag = (.095 + 1.07*power + .49*hero) * min(1.48, .55 + 1.9/z) * (1.0 + .036*smoothstep(4.0,6.8,z)*sin(.81*u.time + s.x*38.0));
        out.color = spectrum(property.z,u.colorTemperature) * (fade * mag * u.brightness); out.optics = float2(power,hero);
        return out;
    }
    fragment float4 starFragment(StarOut in [[stage_in]], constant SpaceUniforms &u [[buffer(0)]], constant BuiltinFrame &frame [[buffer(1)]]) {
        float2 d = abs(in.distance); float r2 = dot(d,d), core = exp(-.5*r2), intensity = core + .22*sq(core);
        if (in.optics.x >= .16) intensity += .064*in.optics.x*exp(-.058*r2);
        if (in.optics.y > 0.0) intensity += in.optics.y * (.20*exp(-1.65*sq(min(d.x,d.y)) - .19*max(d.x,d.y)) + .037*exp(-.012*r2));
        return float4(finish(in.color * intensity, in.position.xy + u.sliceRect.xy * frame.globalPixelScale), 0);
    }
    """#
}
