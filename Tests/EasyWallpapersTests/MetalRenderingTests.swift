import EasyWallpapersCore
import Metal
import XCTest
@testable import EasyWallpapers

final class MetalRenderingTests: XCTestCase {
    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let gradient = """
        fragment float4 wallpaperFragment(WallpaperUniforms data [[buffer(0)]], float2 uv [[stage_in]]) {
            return float4(wallpaperGlobalUV(data, uv), data.custom0.x, 1);
        }
        """

    func testUniformStrideAlignmentOffsetsAndSortedCustomSlots() {
        typealias Layout = MemoryLayout<SpaceUniforms>
        XCTAssertEqual(Layout.size, 144)
        XCTAssertEqual(Layout.stride, 144)
        XCTAssertEqual(Layout.alignment, 16)
        let fields: [PartialKeyPath<SpaceUniforms>] = [
            \.time, \.resolution, \.sliceRect, \.unifiedResolution, \.sceneIndex, \.panSpeed,
            \.panAmplitude, \.driftSpeed, \.starDensity, \.nebulaIntensity, \.oledBlackFloor,
            \.brightness, \.colorTemperature, \.custom0, \.custom1, \.custom2, \.custom3
        ]
        XCTAssertEqual(fields.compactMap { Layout.offset(of: $0) },
                       [0, 8, 16, 32, 40, 44, 48, 52, 56, 60, 64, 68, 72, 80, 96, 112, 128])
        let values = Dictionary(uniqueKeysWithValues: (1...18).reversed().map { ("v\(100 + $0)", Double($0)) })
        let uniforms = SpaceUniforms(scene: .orbitalAuroraDark, parameters: .init(customUniforms: values),
            time: 12.5, width: 640, height: 360, sliceRect: CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.5),
            canvas: CGSize(width: 2560, height: 720))
        XCTAssertEqual(uniforms.sceneIndex, 3)
        XCTAssertEqual(uniforms.time, 12.5)
        XCTAssertEqual(uniforms.resolution, [640, 360])
        XCTAssertEqual(uniforms.sliceRect, [0.25, 0.5, 0.25, 0.5])
        XCTAssertEqual(uniforms.unifiedResolution, [2560, 720])
        XCTAssertEqual(uniforms.custom0, [1, 2, 3, 4])
        XCTAssertEqual(uniforms.custom1, [5, 6, 7, 8])
        XCTAssertEqual(uniforms.custom2, [9, 10, 11, 12])
        XCTAssertEqual(uniforms.custom3, [13, 14, 15, 16])
    }

    private func render(_ scene: BuiltinSceneID = .deepSpaceProbe16K, source: String? = nil,
                        parameters: SceneParameters? = nil, width: Int = 640, height: Int = 360,
                        time: Double = 0, slice: CGRect? = nil, canvas: CGSize? = nil) throws -> Bitmap {
        let png = try temporaryDirectories().baseDirectory.appendingPathComponent("snapshot.png")
        try MetalSnapshotRenderer.renderSnapshot(scene: scene, customShaderSource: source, parameters: parameters,
            width: width, height: height, time: time, sliceRect: slice ?? unit, unifiedResolution: canvas, to: png)
        let bitmap = try Bitmap(png: png)
        XCTAssertEqual(bitmap.width, width)
        XCTAssertEqual(bitmap.height, height)
        return bitmap
    }

    func testCompileAndRenderAllBuiltInScenes() throws {
        XCTAssertEqual(BuiltinSceneID.allCases.count, 4)
        var frames: [[SIMD4<UInt8>]] = []
        for scene in BuiltinSceneID.allCases {
            let frame = try render(scene, width: 321, height: 180, time: 9)
            XCTAssertTrue(frame.pixels.contains { $0.x > 0 || $0.y > 0 || $0.z > 0 }, scene.rawValue)
            XCTAssertFalse(frames.contains(frame.pixels), scene.rawValue)
            frames.append(frame.pixels)
        }
    }

    func testShorthandAndFullSourceCompileAndMapTopLeftUVs() throws {
        try MetalSnapshotRenderer.validateCustomShader(source: DeepSpaceShaderSource.customShaderTemplate)
        try MetalSnapshotRenderer.validateCustomShader(source: gradient)
        try MetalSnapshotRenderer.validateCustomShader(source: "// vertex float4 example()\n" + gradient)
        XCTAssertThrowsError(try MetalSnapshotRenderer.validateCustomShader(source: gradient + "\0"))
        let wrapped = DeepSpaceShaderSource.wrappedCustomSource(gradient)
        XCTAssertEqual(DeepSpaceShaderSource.wrappedCustomSource(wrapped), wrapped)
        try MetalSnapshotRenderer.validateCustomShader(source: wrapped)
        let bitmap = try render(source: gradient, parameters: .init(customUniforms: ["blue": 0.25]),
                                width: 64, height: 32, slice: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(Int(bitmap[0, 0].x), 128, accuracy: 2)
        XCTAssertEqual(Int(bitmap[0, 0].y), 2, accuracy: 1)
        XCTAssertEqual(Int(bitmap[63, 31].x), 254, accuracy: 1)
        XCTAssertEqual(Int(bitmap[63, 31].y), 126, accuracy: 1)
        XCTAssertEqual(Int(bitmap[0, 0].z), 64, accuracy: 1)
    }

    func testInvalidShaderAndUnsupportedResourceBindingsFailBeforeDrawing() throws {
        for source in ["", "invalid Metal", "float4 ordinary() { return 1; }"] {
            XCTAssertThrowsError(try MetalSnapshotRenderer.validateCustomShader(source: source))
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        for source in [
            "fragment float4 wallpaperFragment(texture2d<float, access::read> tex [[texture(0)]]) { return tex.read(uint2(0)); }",
            "fragment float4 wallpaperFragment(constant float4 &extra [[buffer(1)]]) { return extra; }",
            "fragment float4 wallpaperFragment(device float4 *out [[buffer(0)]]) { out[0] = 1; return out[0]; }",
            "struct TooBig { float4 v[10]; }; fragment float4 wallpaperFragment(constant TooBig &u [[buffer(0)]]) { return u.v[9]; }"
        ] {
            // Prove these are legal MSL, so a syntax error cannot make the rejection test pass.
            _ = try device.makeLibrary(source: DeepSpaceShaderSource.wrappedCustomSource(source), options: nil)
            XCTAssertThrowsError(try MetalSnapshotRenderer.validateCustomShader(source: source)) { error in
                XCTAssertTrue(error.localizedDescription.contains("buffer(0)"), error.localizedDescription)
            }
        }
    }

    func testDeepSpaceProbeOLEDBlackStarsAndMotion() throws {
        let first = try render(time: 0)
        let last = try render(time: 25)
        let black = SIMD4<UInt8>(0, 0, 0, 255)
        for image in [first, last] {
            let dark = image.pixels.count { $0 == black }
            let stars = image.pixels.count { max($0.x, $0.y, $0.z) > 96 }
            XCTAssertGreaterThanOrEqual(Double(dark) / Double(image.pixels.count), 0.70)
            XCTAssertGreaterThan(stars, 10)
        }
        // Count displaced highlights. Slight twinkle or quantization alone cannot pass.
        let displaced = zip(first.pixels, last.pixels).count { a, b in
            max(a.x, a.y, a.z) > 96 && b == black
        }
        XCTAssertGreaterThan(displaced, 10)
    }

    func testThreeSpannedSlicesMatchUnifiedPanoramaIncludingBezelPixels() throws {
        let w = 320, h = 180
        let canvas = CGSize(width: 3 * w, height: h)
        let whole = try render(width: 3 * w, height: h, time: 25, canvas: canvas)
        let slices = DesktopCanvasMath.computeSlices(for: (-1...1).map {
            display("screen\($0)", x: CGFloat(w * $0), width: CGFloat(w), height: CGFloat(h))
        })
        XCTAssertEqual(slices.count, 3)
        for (index, slice) in slices.enumerated() {
            let part = try render(width: w, height: h, time: 25, slice: slice.normalizedRectTopLeft, canvas: canvas)
            var peak = 0, seamPeak = 0, changed = 0, lit = 0
            for y in 0..<h {
                for x in 0..<w {
                    let a = whole[index * w + x, y], b = part[x, y]
                    let difference = max(abs(Int(a.x) - Int(b.x)), abs(Int(a.y) - Int(b.y)), abs(Int(a.z) - Int(b.z)))
                    peak = max(peak, difference)
                    if difference > 0 { changed += 1 }
                    if x < 3 || x >= w - 3 {
                        seamPeak = max(seamPeak, difference)
                        if max(a.x, a.y, a.z) > 0 { lit += 1 }
                    }
                }
            }
            // A separate rasterization can round interpolated values by a few 8-bit levels.
            XCTAssertGreaterThan(lit, 0)
            XCTAssertLessThanOrEqual(seamPeak, 2)
            XCTAssertLessThanOrEqual(peak, 3)
            XCTAssertLessThan(changed, w * h / 100)
        }
    }

    func testInvalidSnapshotDimensionsTimeAndSliceLeaveNoOutput() throws {
        let png = try temporaryDirectories().baseDirectory.appendingPathComponent("invalid.png")
        for (w, h, time, slice) in [(0, 64, Double(0), unit), (64, 16385, 0, unit), (64, 64, .nan, unit),
                                    (64, 64, 0, CGRect.zero), (64, 64, 0, unit.offsetBy(dx: 0, dy: 0.1)),
                                    (64, 64, 0, CGRect(x: 1, y: 0, width: -1, height: 1))] {
            XCTAssertThrowsError(try MetalSnapshotRenderer.renderSnapshot(scene: .deepSpaceProbe16K, width: w,
                height: h, time: time, sliceRect: slice, to: png))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: png.path))
    }
}
