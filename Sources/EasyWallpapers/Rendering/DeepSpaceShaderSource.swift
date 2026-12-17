import Foundation
import EasyWallpapersCore

/// Buffer zero, shared by every vertex and fragment entry point. The two gaps
/// before resolution and custom0 are implicit in both Swift and Metal.
@frozen public struct SpaceUniforms {
    public var time: Float
    public var resolution: SIMD2<Float>
    public var sliceRect: SIMD4<Float>
    public var unifiedResolution: SIMD2<Float>
    public var sceneIndex: UInt32
    public var panSpeed, panAmplitude, driftSpeed, starDensity: Float
    public var nebulaIntensity, oledBlackFloor, brightness, colorTemperature: Float
    public var custom0, custom1, custom2, custom3: SIMD4<Float>

    public init(scene: BuiltinSceneID, parameters: SceneParameters, time: Float,
                resolution: SIMD2<Float>, sliceRect: SIMD4<Float>, unifiedResolution: SIMD2<Float>) {
        precondition(Self.layoutMatchesMetal)
        self.time = time
        self.resolution = resolution
        self.sliceRect = sliceRect
        self.unifiedResolution = unifiedResolution
        switch scene {
        case .deepSpaceProbe16K: sceneIndex = 0
        case .voidStarfieldOLED: sceneIndex = 1
        case .eventHorizonDrift: sceneIndex = 2
        case .orbitalAuroraDark: sceneIndex = 3
        }
        let p = parameters.clamped()
        panSpeed = Float(p.panSpeed)
        panAmplitude = Float(p.panAmplitude)
        driftSpeed = Float(p.driftSpeed)
        starDensity = Float(p.starDensity)
        nebulaIntensity = Float(p.nebulaIntensity)
        oledBlackFloor = Float(p.oledBlackFloor)
        brightness = Float(p.brightness)
        colorTemperature = Float(p.colorTemperature)
        // The first sixteen names in lexicographic order occupy custom0.x ... custom3.w.
        var values = [Float](repeating: 0, count: 16)
        for (i, pair) in p.customUniforms.sorted(by: { $0.key < $1.key }).prefix(16).enumerated() {
            values[i] = Float(pair.value)
        }
        custom0 = SIMD4(values[0..<4])
        custom1 = SIMD4(values[4..<8])
        custom2 = SIMD4(values[8..<12])
        custom3 = SIMD4(values[12..<16])
    }

    private static let layoutMatchesMetal: Bool = {
        typealias Layout = MemoryLayout<SpaceUniforms>
        let fields: [PartialKeyPath<SpaceUniforms>] = [
            \.time, \.resolution, \.sliceRect, \.unifiedResolution, \.sceneIndex, \.panSpeed,
            \.panAmplitude, \.driftSpeed, \.starDensity, \.nebulaIntensity, \.oledBlackFloor,
            \.brightness, \.colorTemperature, \.custom0, \.custom1, \.custom2, \.custom3
        ]
        return Layout.stride == WallpaperShader.uniformStride && Layout.size == 144 && Layout.alignment == 16 &&
            fields.compactMap { Layout.offset(of: $0) } ==
            [0, 8, 16, 32, 40, 44, 48, 52, 56, 60, 64, 68, 72, 80, 96, 112, 128]
    }()
}

public enum DeepSpaceShaderSource {
    /// A custom shader receives local, top-left UV. Use wallpaperGlobalUV for spanning.
    public static let customShaderTemplate = #"""
    fragment float4 wallpaperFragment(WallpaperUniforms u [[buffer(0)]], float2 uv [[stage_in]]) {
        float2 p = wallpaperGlobalUV(u, uv) - 0.5;
        p.x *= u.unifiedResolution.x / u.unifiedResolution.y;
        float light = exp(-12.0 * dot(p,p)) * (0.7 + 0.3 * sin(u.time));
        return float4(float3(0.06, 0.18, 0.35) * light * u.brightness, 1);
    }
    """#

    public static func wrappedCustomSource(_ source: String) -> String {
        WallpaperShader.wrappedCustomSource(source)
    }

    public static let source = WallpaperShader.header + #"""
    // PCG3D, all arithmetic in uint so negative coordinates wrap identically on every display.
    uint3 pcg(uint3 v) {
        v = v * 1664525u + 1013904223u;
        v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y;
        v ^= v >> 16u;
        v.x += v.y*v.z; v.y += v.z*v.x; v.z += v.x*v.y;
        return v;
    }
    float3 random3(int3 p) { return float3(pcg(uint3(p)) >> 8u) * (1.0/16777216.0); }
    float sq(float x) { return x*x; }
    float2 rotate2(float2 v, float a) {
        float c = cos(a), s = sin(a);
        return float2(v.x*c - v.y*s, v.x*s + v.y*c);
    }

    // The sensor shifts on a common image plane. Keeping its normal fixed during
    // yaw prevents even the outermost display crossing the projection's horizon.
    struct Probe { float2 shift; float roll; float travel; };
    Probe camera(constant SpaceUniforms &u) {
        float t = u.time * (u.panSpeed * 4.0);
        bool orbit = u.sceneIndex == 2;
        float yaw = sin(t * (orbit ? 0.039 : 0.060)) * 0.38 * u.panAmplitude;
        float pitch = sin(t * 0.037) * 0.09 * u.panAmplitude;
        if (orbit) pitch += 0.055 * u.panAmplitude * cos(t * 0.039);
        return {float2(tan(yaw), tan(pitch)), sin(t * 0.023) * 0.035 * u.panAmplitude,
                u.time * 0.14 * u.driftSpeed};
    }

    // Approximate spectral classes in display space, from M/K to O/B.
    float3 spectrum(float r, float offset) {
        float t = saturate(r + offset * 0.28);
        float3 rgb = mix(float3(1,.51,.28), float3(1,.88,.71), smoothstep(.01,.21,t));
        rgb = mix(rgb, float3(.97,.98,1), smoothstep(.18,.48,t));
        return mix(rgb, float3(.46,.69,1), smoothstep(.52,1.0,t));
    }

    // Two decorrelated interleaved gradients give triangular noise in [-0.5, 0.5] LSB.
    float ign(float2 p) { return fract(52.982 * fract(dot(p, float2(.06711056,.00583715)))); }
    float3 finish(float3 rgb, float2 pixel) {
        if (dot(rgb, float3(.213,.715,.072)) > .002) {
            float2 p = floor(pixel);
            rgb += (ign(p) - ign(p.yx + 71.53)) * (0.5 / 255.0);
        }
        return max(rgb, 0.0);
    }

    // Thin out unresolved stars on small canvases. Use the common logical
    // height so the same stars survive on either side of a mixed-DPI seam.
    float density(constant SpaceUniforms &u) {
        return u.starDensity * saturate(sq(u.unifiedResolution.y / 1330.0));
    }

    // Sparse infinite-depth chart. Use a stereographic projection of the unit
    // sky and invert its local Jacobian for a circular, pixel-sized footprint.
    float3 dustStars(float3 ray, float2 film, float2 pixelScale, constant SpaceUniforms &u) {
        float2 q = ray.xy * (324.0 / (1.0 + ray.z));
        int2 base = int2(floor(q));
        float2 f = fract(q);
        float k = 162.0 * 2.0 * ray.z / (1.0 + ray.z);
        float2 limit = min(float2(.98), 2.0 * k / pixelScale);
        float3 rgb = 0.0;
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                float2 d = float2(i,j) - f;
                if (any(d > limit) || any(d + 1.0 < -limit)) continue;
                float3 seed = random3(int3(base + int2(i,j), 931));
                if (seed.z > .31 * density(u)) continue;
                float2 delta = d + seed.xy;
                // Inverse derivative of p / (sqrt(1 + p.p) + 1).
                delta += film * (dot(delta,film) * ray.z / (1.0 + ray.z));
                float2 px = delta * (pixelScale / k);
                float r2 = dot(px,px);
                if (r2 > 4.0) continue;
                float3 s = random3(int3(base + int2(i,j), 6101));
                float sigma = .39 + .12 * s.x + min(.24, pixelScale.y * .000035);
                float twinkle = 1.0 + .045 * sin(u.time*(.37+s.z*.67) + s.x*32.0);
                float mag = (.028 + .29 * sq(sq(s.x))) * twinkle;
                rgb += spectrum(s.y, u.colorTemperature) * (mag * exp(-.5*r2 / sq(sigma)));
            }
        }
        return rgb;
    }

    // Trilinear 3D value noise. Hash four lattice corners at once.
    float4 corners(uint4 h) {
        h ^= h >> 16u; h *= 0x7feb352du;
        h ^= h >> 15u; h *= 0x846ca68bu;
        return float4((h ^ (h >> 16u)) >> 8u) * (1.0 / 16777216.0);
    }
    float noise3(float3 p) {
        uint3 c = uint3(int3(floor(p)));
        float3 f = fract(p);
        f = f*f*(3.0 - 2.0*f);
        uint4 keys = c.x + 15731u*c.y + 789221u*c.z + uint4(0,1,15731,15732);
        float4 v = mix(corners(keys), corners(keys+789221u), f.z);
        float2 a = mix(v.xz, v.yw, f.x);
        return mix(a.x,a.y,f.y);
    }
    float fbm(float3 p) {
        float sum = 0.0, weight = .52;
        const float3x3 basis(float3(0,.8,.6), float3(-.8,.36,-.48), float3(-.6,-.48,.64));
        for (int i = 0; i < 6; ++i) {
            sum += weight * noise3(p);
            p = basis * p * 2.07 + 8.19;
            weight *= .49;
        }
        return sum;
    }

    float3 nebula(float3 ray, Probe probe, constant SpaceUniforms &u) {
        bool rich = u.sceneIndex == 2;
        float sweep = ray.y + .31*ray.x - .065*sin(6.7*ray.x + 1.8*ray.z);
        float width = rich ? .39 : .235;
        if (abs(sweep) > width) return 0.0;

        float3 p = ray * float3(4.5,7.8,5.3) + float3(1.7,7.9,2.1 + .012*probe.travel);
        float warp = fbm(p*.85);
        float band = abs(sweep + (warp-.5)*.24);
        float falloff = 1.0 - smoothstep(.0, width, band);
        if (falloff < .18) return 0.0;
        float cloud = fbm(p*1.9 + warp*3.4);
        float lace = fbm(p*4.3 + float3(cloud*3.7,warp*4.1,1.3));
        float contour = abs(cloud + .21*lace - .61);
        float filament = exp(-contour * 24.0);
        float field = falloff * (.56*warp + .46*cloud + .15*lace + .13*filament);
        float floor = mix(.22,.53,u.oledBlackFloor) - (rich ? .045 : .0);
        float gate = smoothstep(floor, floor + .20, field);
        float extinction = smoothstep(.26,.56, lace);
        float3 blue = mix(float3(.035,.07,.174), float3(.12,.32,.49), smoothstep(.39,.73,cloud));
        float3 violet = rich ? float3(.42,.18,.58) : float3(.25,.158,.41);
        float3 pigment = mix(blue, violet, smoothstep(.37,.69,warp));
        float3 rgb = pigment * (.35 + 1.6*filament + .75*cloud) * (.13 + .87*extinction);
        if (rich) {
            float knots = smoothstep(.59,.79,cloud + .14*(lace-.5));
            rgb += float3(1,.51,.20) * knots * (1.2 + 1.6*filament);
        }
        return gate * rgb * (1.0 - smoothstep(width*.78,width,abs(sweep)));
    }

    // A tilted stellar disc, central bulge, and two dim spiral arms.
    float3 galaxy(float2 p, float angle, float size) {
        float2 q = rotate2(p,angle) / size;
        q.y *= 2.65;
        float r2 = dot(q,q);
        if (r2 > 1.0) return 0;
        float r = sqrt(r2);
        float arms = .5 + .5*cos(2.0*atan2(q.y,q.x) - 11.0*r);
        float disk = exp(-4.2*r) * (.4 + arms);
        float core = exp(-18.0*r);
        return (float3(.27,.40,.65)*disk + float3(1,.78,.53)*core) * (1.0-smoothstep(.72,1.0,r));
    }

    float3 aurora(float2 p, Probe probe, constant SpaceUniforms &u) {
        float t = probe.travel*.56;
        float3 sum = 0.0;
        for (int i=0; i<3; ++i) {
            float x = p.x + 1.8*float(i) + .36*t;
            float y = p.y - .12 + .092*float(i);
            x += .24*y;
            float fold = fbm(float3(x*3.4,1.3,t*.3));
            float arc = y + .09*sin(4.2*x + t) + .16*(fold-.5) + .043*sin(11.0*x+fold*5.2);
            if (arc > .045 || arc < -.43) continue;
            float ray = noise3(float3(285.0*x + 8.0*fold, 3.2*y, t*.6));
            float edge = 1.0 - smoothstep(-.003,.018,arc);
            float h = max(0.0,-arc);
            float v = edge * exp(-h*(12.0 + 7.0*fold)) * (.31 + .92*ray);
            v *= .21 + .79*smoothstep(.25,.68,fold);
            float3 color = mix(float3(.13,.96,.72),float3(.28,.29,.93),smoothstep(.0,.13,h));
            sum += color * v * smoothstep(.012 + u.oledBlackFloor*.016,.085,v);
        }
        return sum;
    }

    fragment float4 deepSpaceFragment(WallpaperVertexOut in [[stage_in]],
                                      constant SpaceUniforms &uniforms [[buffer(0)]]) {
        float2 localUV = in.uv;
        float2 globalUV = uniforms.sliceRect.xy + localUV * uniforms.sliceRect.zw;
        float unifiedAspect = uniforms.unifiedResolution.x / uniforms.unifiedResolution.y;
        float2 span = float2(unifiedAspect,1.0);
        float2 screen = (globalUV - .5) * span;
        Probe probe = camera(uniforms);
        float2 film = rotate2(screen,probe.roll) + probe.shift;
        float3 ray = normalize(float3(film,1));
        float2 pixelScale = uniforms.resolution / (uniforms.sliceRect.zw * span);
        float3 rgb = dustStars(ray,film,pixelScale,uniforms);
        if (uniforms.sceneIndex != 1 && uniforms.nebulaIntensity > 0) {
            float3 clouds = 0;
            if (uniforms.sceneIndex == 3) {
                clouds = aurora(film,probe,uniforms);
            } else {
                clouds = nebula(ray,probe,uniforms);
                clouds += galaxy(film-float2(-.52,-.217), .47, .038);
                clouds += galaxy(film-float2(.62,.27), -.81, .022);
                clouds += galaxy(film-float2(1.48,-.31), .32, .045);
            }
            rgb += clouds * uniforms.nebulaIntensity;
        }
        float2 pixel = globalUV * (uniforms.resolution / uniforms.sliceRect.zw);
        return float4(finish(rgb * uniforms.brightness, pixel),1);
    }

    // Each group of nine instances covers a 3x3 cell neighborhood. Rasterize
    // full star footprints once, including across cell and display boundaries,
    // instead of doing 72 neighbor lookups for every empty pixel of a 16K sky.
    struct StarOut {
        float4 position [[position]];
        float2 distance;
        float3 color [[flat]];
        float2 optics [[flat]];
    };
    vertex StarOut starVertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                              constant SpaceUniforms &u [[buffer(0)]],
                              constant uint4 &grid [[buffer(1)]]) {
        Probe probe = camera(u);
        int plane = int(grid.z) + int(floor(probe.travel));
        float depth = 1.0 + float(grid.z) - fract(probe.travel);
        float2 span = float2(u.unifiedResolution.x / u.unifiedResolution.y, 1);
        float2 center = (u.sliceRect.xy + .5*u.sliceRect.zw - .5) * span;
        float2 origin = rotate2(center, probe.roll) + probe.shift;
        uint block = instance / 9;
        int2 tile = int2(block % grid.x, block / grid.x) - int2(grid.xy / 2);
        int2 cell = (tile + int2(floor(origin * (depth * 8.0 / 3.0)))) * 3;
        cell += int2(instance % 3, (instance / 3) % 3);
        int3 id = int3(cell,plane);
        float3 s = random3(id);
        float3 property = random3(id + int3(151,213,41));
        float z = depth + .64*(s.z-.5);
        StarOut out = {float4(2,2,0,1), float2(0), float3(0), float2(0)};
        if (property.x >= .39*density(u) || z <= .35 || z >= 7.65) return out;
        float2 world = (float2(cell) + s.xy) * .125;
        float2 projected = rotate2(world/z - probe.shift, -probe.roll);
        float2 uv = ((projected-center) / span) / u.sliceRect.zw + .5;
        float fade = smoothstep(.35,1.38,z) * (1.0-smoothstep(6.10,7.65,z));
        float power = pow(property.y, 5.2);
        float hero = smoothstep(.98,1.0,property.y);
        float scale = u.resolution.y / u.sliceRect.w;
        float sigma = .40 + .32*power + .21*hero + .12/max(z,1.0) + min(.61,scale*.000059);
        float radius = sigma * (power < .16 ? 4.0 : (hero > 0.0 ? 20.0 : 9.0));
        float2 corner = float2(vertexID & 1, (vertexID >> 1) & 1) * 2.0 - 1.0;
        out.distance = radius * corner / sigma;
        float2 local = uv + radius * corner / u.resolution;
        out.position = float4(local * float2(2,-2) + float2(-1,1),0,1);
        float mag = (.095 + 1.07*power + .49*hero) * min(1.48, .55 + 1.9/z);
        mag *= 1.0 + .036*smoothstep(4.0,6.8,z)*sin(.81*u.time + s.x*38.0);
        out.color = spectrum(property.z,u.colorTemperature) * (fade * mag * u.brightness);
        out.optics = float2(power,hero);
        return out;
    }
    fragment float4 starFragment(StarOut in [[stage_in]], constant SpaceUniforms &u [[buffer(0)]]) {
        float2 d = abs(in.distance);
        float r2 = dot(d,d);
        float core = exp(-.5*r2);
        float intensity = core + .22*sq(core);
        if (in.optics.x >= .16) intensity += .064*in.optics.x*exp(-.058*r2);
        if (in.optics.y > 0.0) {
            float spike = exp(-1.65*sq(min(d.x,d.y)) - .19*max(d.x,d.y));
            intensity += in.optics.y * (.20*spike + .037*exp(-.012*r2));
        }
        float2 pixel = in.position.xy + u.sliceRect.xy * u.resolution / u.sliceRect.zw;
        return float4(finish(in.color * intensity, pixel),0);
    }
    """#
}
