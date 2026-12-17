import AppKit
import EasyWallpapersCore
import QuartzCore
import XCTest
@testable import EasyWallpapers
@testable import EasyWallpapersCLI

@MainActor
final class HardeningAndPerfTests: XCTestCase {
    func testBuiltinFrameAndUniformLayoutsMatchMetal() {
        XCTAssertTrue(SpaceUniforms.layoutMatchesMetal)
        XCTAssertTrue(BuiltinFrame.layoutMatchesMetal)
    }

    func testDegenerateUniformsNeverTrapStarGridOrFrameComputation() {
        let cases: [(SIMD2<Float>, SIMD4<Float>, SIMD2<Float>, Float)] = [
            (.zero, .zero, .zero, .nan),
            (SIMD2(-10, 0), SIMD4(0, 0, -1, 0), SIMD2(0, -5), .infinity),
            (SIMD2(.nan, .infinity), SIMD4(.nan, 0, .infinity, 1), SIMD2(.infinity, .nan), -.infinity),
            (SIMD2(1920, 1080), SIMD4(0, 0, 1, 1), SIMD2(1920, 0), 1e30),
        ]
        for (res, slice, unified, t) in cases {
            let u = SpaceUniforms(scene: .eventHorizonDrift, parameters: .init(), time: t,
                                  resolution: res, sliceRect: slice, unifiedResolution: unified)
            let cache = StarGridCache.compute(for: u)
            XCTAssertEqual(cache.totalInstances, 0)
            let frame = BuiltinFrame.make(uniforms: u, cache: cache)
            XCTAssertTrue(frame.shift.x.isFinite && frame.shift.y.isFinite)
            XCTAssertTrue(frame.density.isFinite)
        }
    }

    func testInMemoryRenderImageProducesNonEmptyCGImagesWithoutDiskIO() throws {
        for scene in BuiltinSceneID.allCases {
            let img = try MetalSnapshotRenderer.renderImage(scene: scene, width: 128, height: 72, time: 12)
            XCTAssertEqual(img.width, 128)
            XCTAssertEqual(img.height, 72)
            let bmp = try Bitmap(img)
            XCTAssertTrue(bmp.pixels.contains { $0.x > 0 || $0.y > 0 || $0.z > 0 }, scene.rawValue)
        }
    }

    func testDirectCAMetalLayerEliminatesMTKViewWrapperAndUsesDoubleBuffering() throws {
        let view = try DeepSpaceMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 180),
                                          scene: .eventHorizonDrift, preferredFramesPerSecond: 60)
        defer { view.pause() }
        XCTAssertTrue(view.subviews.isEmpty)
        let metalLayer = try XCTUnwrap(view.layer as? CAMetalLayer)
        XCTAssertEqual(metalLayer.maximumDrawableCount, 2)
        XCTAssertTrue(metalLayer.framebufferOnly)
        XCTAssertTrue(metalLayer.isOpaque)
        XCTAssertFalse(metalLayer.displaySyncEnabled)
    }

    func testContinuousDragEditsCoalesceToSingleDiskWrite() throws {
        let dirs = try temporaryDirectories()
        let screens = [display("a", x: 0, main: true), display("b", x: 2560, scale: 2)]
        let state = AppState(directories: dirs, displayProvider: { screens })
        let id = BuiltinSceneID.eventHorizonDrift.rawValue
        for i in 1...500 {
            state.updateSceneParameters(.init(panSpeed: Double(i) / 500.0), for: id)
            state.updateVideoVolume(Double(i) / 500.0)
            state.updateDisplayOffset(.init(x: Double(i), y: -Double(i)), for: "b")
        }
        // Zero synchronous writes during the burst; flushed once on shutdown/flush.
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.configFileURL.path))
        state.flushConfig()
        let saved = try ConfigStore(directories: dirs).load()
        XCTAssertEqual(saved.sceneParameterOverrides[id]?.panSpeed ?? 0, 1.0, accuracy: 1e-6)
        XCTAssertEqual(saved.videoVolume, 1.0, accuracy: 1e-6)
        XCTAssertEqual(saved.displayCanvasOffsets["b"], DisplayCanvasOffset(x: 500, y: -500))
    }

    func testAlwaysMotionPolicyRunsZeroPollTimersEvenWithPauseOnBattery() throws {
        _ = NSApplication.shared
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let image = try library.importImage(from: makePNG(in: dirs.baseDirectory), name: "bg")
        let offscreen = [display("off", x: -30000, y: -30000, width: 160, height: 90)]
        var manager: DesktopWindowManager? = DesktopWindowManager(displayProvider: { offscreen })
        let weakRef = { [weak manager] in manager }
        defer { manager?.stopAll() }

        manager?.apply(config: .init(activeWallpaperID: image.id, motionPolicy: .always, pauseOnBattery: true),
                       library: library, displays: offscreen)
        XCTAssertEqual(manager?.hasActivePollTimer, false)

        manager?.apply(config: .init(activeWallpaperID: image.id, motionPolicy: .whenVisible, pauseOnBattery: false),
                       library: library, displays: offscreen)
        XCTAssertEqual(manager?.hasActivePollTimer, true)

        manager?.apply(config: .init(activeWallpaperID: image.id, motionPolicy: .always, pauseOnBattery: true),
                       library: library, displays: offscreen)
        XCTAssertEqual(manager?.hasActivePollTimer, false)

        manager?.stopAll()
        manager = nil
        XCTAssertNil(weakRef())
    }
}
