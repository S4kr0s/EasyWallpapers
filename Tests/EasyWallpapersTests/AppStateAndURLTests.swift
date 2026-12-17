import AppKit
import AVFoundation
import EasyWallpapersCore
import XCTest
@testable import EasyWallpapers
@testable import EasyWallpapersCLI

@MainActor
final class AppStateAndURLTests: XCTestCase {
    private let probe = BuiltinSceneID.deepSpaceProbe16K.rawValue
    private let void = BuiltinSceneID.voidStarfieldOLED.rawValue
    private let nebula = BuiltinSceneID.eventHorizonDrift.rawValue
    private let screens = [display("external", x: -2560), display("primary", scale: 2, main: true)]

    private func fixture() throws -> AppState {
        AppState(directories: try temporaryDirectories(), displayProvider: { [screens] in screens })
    }

    @discardableResult
    private func send(_ request: IPCRequest, to state: AppState, ok: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) async -> IPCResponse {
        let response = await state.handleIPC(request)
        XCTAssertEqual(response.ok, ok, "\(request.action) \(response.error ?? "")", file: file, line: line)
        XCTAssertEqual(response.error == nil, ok, file: file, line: line)
        return response
    }

    func testStatusDisplaysAndListDescribeTheIsolatedInstance() async throws {
        let state = try fixture()
        let status = await send(.init(action: .status), to: state)
        XCTAssertEqual(status.status?.activeWallpaperID, probe)
        XCTAssertEqual(status.status?.socketPath, state.directories.socketFileURL.path)
        XCTAssertEqual(status.status?.displayCount, 2)
        XCTAssertEqual(status.status?.targetFPS, 60)
        let displays = await send(.init(action: .displays), to: state)
        XCTAssertEqual(displays.displays, screens)
        let list = await send(.init(action: .list), to: state)
        XCTAssertEqual(list.wallpapers, WallpaperItem.builtInWallpapers)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.directories.configFileURL.path))
    }

    func testSetMainSpecificAllAndGlobalFallback() async throws {
        let state = try fixture()
        let main = await send(.init(action: .set, wallpaperID: void, displayID: "main", fitMode: .center), to: state)
        XCTAssertEqual(main.status?.layoutMode, .perDisplay)
        XCTAssertEqual(main.status?.perDisplayWallpaperIDs, ["primary": void])
        XCTAssertEqual(main.wallpaper?.fitMode, .center)
        XCTAssertEqual(state.config.activeWallpaperID, probe)
        XCTAssertEqual(state.config.resolvedWallpaperID(for: "external"), probe)

        await send(.init(action: .set, wallpaperID: nebula, displayID: "external"), to: state)
        XCTAssertEqual(state.config.perDisplayWallpaperIDs, ["primary": void, "external": nebula])
        XCTAssertFalse(state.isActive(probe))
        XCTAssertTrue(state.isActive(nebula))
        await send(.init(action: .set, wallpaperID: nebula, layoutMode: .clone), to: state)
        XCTAssertEqual(state.config.resolvedWallpaperID(for: "primary"), nebula)
        XCTAssertEqual(state.config.perDisplayWallpaperIDs["primary"], void)

        let all = await send(.init(action: .set, wallpaperID: void, displayID: "all", layoutMode: .span), to: state)
        XCTAssertEqual(all.status?.perDisplayWallpaperIDs, [:])
        XCTAssertEqual(all.status?.layoutMode, .span)
        XCTAssertEqual(state.config.activeWallpaperID, void)
        XCTAssertEqual(state.selectedWallpaperID, void)
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), state.config)
    }

    func testInvalidSelectionDoesNotPartiallyEditState() async throws {
        let state = try fixture()
        for request in [IPCRequest(action: .set), .init(action: .set, wallpaperID: "unknown"),
                        .init(action: .set, wallpaperID: void, displayID: ""),
                        .init(action: .set, wallpaperID: void, displayID: "unknown"),
                        .init(action: .set, wallpaperID: void, displayID: "primary", layoutMode: .span)] {
            await send(request, to: state, ok: false)
        }
        XCTAssertEqual(state.config, AppConfig())
        XCTAssertEqual(state.selectedWallpaperID, probe)
        let headless = AppState(directories: try temporaryDirectories(), displayProvider: { [] })
        await send(.init(action: .set, wallpaperID: void, displayID: "main"), to: headless, ok: false)
        XCTAssertEqual(headless.config, AppConfig())
    }

    func testParameterReadMergeResetAndInvalidUpdateRollback() async throws {
        let state = try fixture()
        let read = IPCRequest(action: .setParams, wallpaperID: nebula)
        let defaults = SceneParameters.defaults(for: .eventHorizonDrift)
        let first = await send(read, to: state)
        XCTAssertEqual(first.wallpaper?.sceneParameters, defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.directories.configFileURL.path))
        await send(.init(action: .setParams, wallpaperID: nebula, parameters: ["pan_speed": 5, "Tint": -4]), to: state)
        await send(.init(action: .setParams, wallpaperID: nebula, parameters: ["brightness": 0.6]), to: state)
        let merged = await send(read, to: state)
        var expected = defaults
        expected.panSpeed = 2
        expected.customUniforms = ["Tint": -4]
        expected.brightness = 0.6
        XCTAssertEqual(merged.wallpaper?.sceneParameters, expected)
        let list = await send(.init(action: .list), to: state)
        XCTAssertEqual(list.wallpapers?.first { $0.id == nebula }?.sceneParameters, expected)
        for changes in [["brightness": 1.0, "": 9], ["panSpeed": .nan], ["Tint": .infinity]] {
            await send(.init(action: .setParams, wallpaperID: nebula, parameters: changes), to: state, ok: false)
        }
        XCTAssertEqual(state.config.sceneParameterOverrides, [nebula: expected])
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), state.config)
        let reset = await send(.init(action: .setParams, wallpaperID: nebula, parameters: [:]), to: state)
        XCTAssertEqual(reset.wallpaper?.sceneParameters, defaults)
        XCTAssertNil(state.config.sceneParameterOverrides[nebula])
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), state.config)
    }

    func testPartialPlaybackUpdatesPersistAndRejectBadVolume() async throws {
        let state = try fixture()
        await send(.init(action: .setPlayback, enabled: false, isPaused: true, targetFPS: .fps30,
                         pauseOnFullscreen: false, pauseOnBattery: true, videoMuted: false, videoVolume: 0.25), to: state)
        let enabled = await send(.init(action: .setPlayback, enabled: true), to: state)
        XCTAssertEqual(enabled.status?.pauseReason, "Paused")
        XCTAssertEqual(enabled.status?.targetFPS, 30)
        let expected = AppConfig(isPaused: true, targetFPS: .fps30, pauseOnFullscreen: false, pauseOnBattery: true,
                                 videoMuted: false, videoVolume: 0.25)
        for volume in [-0.1, 1.1, Double.nan, .infinity] {
            await send(.init(action: .setPlayback, isPaused: false, videoVolume: volume), to: state, ok: false)
        }
        XCTAssertEqual(state.config, expected)
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), expected)
    }

    func testShaderImportRejectsBrokenAndUnboundSourcesThenCleansUpSelectionOnRemove() async throws {
        let state = try fixture()
        for source in ["invalid Metal", "fragment float4 wallpaperFragment(constant float4 &c [[buffer(2)]]) { return c; }"] {
            await send(.init(action: .addShader, wallpaperID: "wave", source: source, name: "Wave"), to: state, ok: false)
            XCTAssertTrue(try state.library.importedWallpapers().isEmpty)
        }
        let imported = await send(.init(action: .addShader, wallpaperID: "wave",
            source: DeepSpaceShaderSource.customShaderTemplate, name: "Wave", tags: ["ocean"], author: "Artist",
            parameters: ["speed": 0.4, "pan_speed": 0.8]), to: state)
        let item = try XCTUnwrap(imported.wallpaper)
        XCTAssertEqual(item.kind, .metalShader)
        XCTAssertEqual(item.sceneParameters.panSpeed, 0.8)
        XCTAssertEqual(item.sceneParameters.customUniforms, ["speed": 0.4])
        XCTAssertEqual(try state.library.shaderSource(for: item), DeepSpaceShaderSource.customShaderTemplate)
        await send(.init(action: .set, wallpaperID: "wave", displayID: "all", fitMode: .fit), to: state)
        await send(.init(action: .set, wallpaperID: "wave", displayID: "main"), to: state)
        await send(.init(action: .setParams, wallpaperID: "wave", parameters: ["speed": 0.9]), to: state)
        let reset = await send(.init(action: .setParams, wallpaperID: "wave", parameters: [:]), to: state)
        XCTAssertEqual(reset.wallpaper?.sceneParameters, item.sceneParameters)
        await send(.init(action: .setParams, wallpaperID: "wave", parameters: ["speed": 1]), to: state)
        await send(.init(action: .remove, wallpaperID: "wave"), to: state)
        XCTAssertNil(state.wallpaper("wave"))
        XCTAssertNil(state.library.resolveAssetURL(for: item))
        XCTAssertEqual(state.config.activeWallpaperID, probe)
        XCTAssertEqual(state.selectedWallpaperID, probe)
        XCTAssertTrue(state.config.perDisplayWallpaperIDs.isEmpty)
        XCTAssertTrue(state.config.fitModeOverrides.isEmpty)
        XCTAssertTrue(state.config.sceneParameterOverrides.isEmpty)
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), state.config)
        await send(.init(action: .remove, wallpaperID: probe), to: state, ok: false)
    }

    func testSnapshotWritesSelectedShaderAndRejectsBadDestinationsAndNonMetal() async throws {
        let state = try fixture()
        let file = state.directories.baseDirectory.appendingPathComponent("shader.metal")
        let code = """
            float4 wallpaperFragment(WallpaperUniforms u, float2 uv) { return float4(u.custom0.x, u.time, 0, 1); }
            """
        try Data(code.utf8).write(to: file)
        await send(.init(action: .addShader, wallpaperID: "color", path: file.path, name: "Color"), to: state)
        await send(.init(action: .set, wallpaperID: "color"), to: state)
        await send(.init(action: .setParams, parameters: ["red": 0.5]), to: state)
        let output = state.directories.baseDirectory.appendingPathComponent("color.png")
        let response = await send(.init(action: .exportSnapshot, outputPath: output.path,
                                        width: 77, height: 33, time: 0.25), to: state)
        XCTAssertEqual(response.snapshotPath, output.path)
        let bitmap = try Bitmap(png: output)
        XCTAssertEqual(bitmap.width, 77)
        XCTAssertEqual(bitmap.height, 33)
        XCTAssertEqual(Int(bitmap[0, 0].x), 128, accuracy: 1)
        XCTAssertEqual(Int(bitmap[0, 0].y), 64, accuracy: 1)
        await send(.init(action: .addWeb, wallpaperID: "web", source: "<html></html>", name: "HTML"), to: state)
        for request in [IPCRequest(action: .exportSnapshot), .init(action: .exportSnapshot, outputPath: "\0broken"),
                        .init(action: .exportSnapshot, wallpaperID: "missing", outputPath: output.path),
                        .init(action: .exportSnapshot, wallpaperID: "web", outputPath: output.path),
                        .init(action: .exportSnapshot, outputPath: output.path, width: 0)] {
            await send(request, to: state, ok: false)
        }
    }

    func testURLCommandsAndBothPerDisplaySpellings() throws {
        let state = try fixture()
        var opens = 0
        state.openStudio = { opens += 1 }
        func open(_ route: String) throws {
            state.handleURL(try XCTUnwrap(URL(string: "easywallpapers://" + route)))
        }
        try open("PAUSE")
        XCTAssertTrue(state.config.isPaused)
        try open("resume/")
        XCTAssertFalse(state.config.isPaused)
        try open("open")
        XCTAssertEqual(opens, 1)
        try open("set?id=\(void)&layout=per-display&display=main")
        XCTAssertEqual(state.config.perDisplayWallpaperIDs, ["primary": void])
        try open("set?layout=perDisplay&display=external&id=\(nebula)")
        XCTAssertEqual(state.config.perDisplayWallpaperIDs, ["primary": void, "external": nebula])
        try open("set?id=void%2Dstarfield%2Doled&display=all&layout=clone")
        XCTAssertEqual(state.config.activeWallpaperID, void)
        XCTAssertEqual(state.config.layoutMode, .clone)
        XCTAssertTrue(state.config.perDisplayWallpaperIDs.isEmpty)
        XCTAssertEqual(try ConfigStore(directories: state.directories).load(), state.config)
    }

    func testMalformedAndAmbiguousURLsCannotMutateState() throws {
        let state = try fixture()
        state.openStudio = { XCTFail("Unexpected open") }
        let routes = [
            "https://pause", "easywallpapers:pause", "easywallpapers://remove?id=\(probe)",
            "easywallpapers://pause/other", "easywallpapers://name@pause", "easywallpapers://pause:9000",
            "easywallpapers://open?url=file:///tmp", "easywallpapers://pause#fragment", "easywallpapers://set",
            "easywallpapers://set?id=unknown", "easywallpapers://set?id=..%2Fx", "easywallpapers://set?id=\(void)%00"
        ] + ["layout=none", "display", "layout", "display=", "layout=", "invalid=x", "id=\(probe)",
             "display=main&display=all", "layout=span&layout=clone", "display=wrong", "display=%00",
             "display=main&layout=clone"].map { "easywallpapers://set?id=\(void)&\($0)" }
        for route in routes {
            state.handleURL(try XCTUnwrap(URL(string: route)))
            XCTAssertEqual(state.config, AppConfig(), route)
            XCTAssertEqual(state.selectedWallpaperID, probe, route)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.directories.configFileURL.path))
    }

    func testReloadIsAtomicAndRecoversAfterConfigRepair() async throws {
        let dirs = try temporaryDirectories()
        let corrupt = Data("{".utf8)
        try corrupt.write(to: dirs.configFileURL)
        let state = AppState(directories: dirs, displayProvider: { [screens] in screens })
        XCTAssertNotNil(state.lastError)
        XCTAssertFalse(state.config.enabled || state.config.ipcEnabled)
        await send(.init(action: .setPlayback, isPaused: true), to: state, ok: false)
        XCTAssertFalse(state.config.isPaused)
        XCTAssertEqual(try Data(contentsOf: dirs.configFileURL), corrupt)
        let replacement = AppConfig(activeWallpaperID: nebula, targetFPS: .fps30)
        let store = ConfigStore(directories: dirs)
        try store.save(replacement)
        await send(.init(action: .reload), to: state)
        XCTAssertEqual(state.config, replacement)
        XCTAssertEqual(state.selectedWallpaperID, nebula)
        try store.save(.init(activeWallpaperID: void))
        try corrupt.write(to: dirs.libraryIndexURL)
        await send(.init(action: .reload), to: state, ok: false)
        XCTAssertEqual(state.config, replacement)
        XCTAssertEqual(state.selectedWallpaperID, nebula)
    }

    func testReloadCanDisableTheLiveSocketAndStillAcknowledgeTheClient() async throws {
        let dirs = try temporaryDirectories()
        let store = ConfigStore(directories: dirs)
        try store.save(.init(enabled: false))
        let state = AppState(directories: dirs, displayProvider: { [] })
        state.start()
        defer { state.shutdown() }
        XCTAssertTrue(state.ipcRunning)
        let client = IPCClient(socketURL: dirs.socketFileURL, timeout: 2)
        let status = try await Task.detached { try client.send(.init(action: .status)) }.value
        XCTAssertEqual(status.status?.enabled, false)
        try store.save(.init(enabled: false, ipcEnabled: false))
        let reply = try await Task.detached { try client.send(.init(action: .reload)) }.value
        XCTAssertTrue(reply.ok)
        XCTAssertFalse(state.ipcRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.socketFileURL.path))
    }

    func testOfflineCLIAndAppUseSameParameterAndShaderContract() async throws {
        let dirs = try temporaryDirectories()
        let backend = CommandBackend(directories: dirs, socket: dirs.socketFileURL)
        func execute(_ request: IPCRequest) throws -> IPCResponse {
            let result = try backend.execute(request)
            XCTAssertEqual(result["running"] as? Bool, false)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(IPCResponse.self, from: JSONSerialization.data(withJSONObject: result))
        }
        let shader = DeepSpaceShaderSource.customShaderTemplate
        let bad = "fragment float4 wallpaperFragment(constant float4 &c [[buffer(1)]]) { return c; }"
        XCTAssertThrowsError(try execute(.init(action: .addShader, wallpaperID: "bad", source: bad, name: "Bad")))
        let wrongExtension = dirs.baseDirectory.appendingPathComponent("shader.txt")
        try Data(shader.utf8).write(to: wrongExtension)
        XCTAssertThrowsError(try execute(.init(action: .addShader, path: wrongExtension.path, name: "Wrong extension")))
        let added = try execute(.init(action: .addShader, wallpaperID: "wave", source: shader, name: "Wave",
                                      parameters: ["speed": 0.4]))
        XCTAssertEqual(added.wallpaper?.id, "wave")
        _ = try execute(.init(action: .set, wallpaperID: "wave", displayID: "all", layoutMode: .clone, fitMode: .fit))
        let read = IPCRequest(action: .setParams, wallpaperID: "wave")
        XCTAssertEqual(try execute(read).wallpaper?.sceneParameters.customUniforms, ["speed": 0.4])
        _ = try execute(.init(action: .setParams, wallpaperID: "wave", parameters: ["speed": 0.7]))
        let state = AppState(directories: dirs, displayProvider: { [screens] in screens })
        let live = await send(read, to: state)
        XCTAssertEqual(try execute(read).wallpaper, live.wallpaper)
        XCTAssertEqual(live.wallpaper?.sceneParameters.customUniforms, ["speed": 0.7])
        let reset = try execute(.init(action: .setParams, wallpaperID: "wave", parameters: [:]))
        XCTAssertEqual(reset.wallpaper?.sceneParameters.customUniforms, ["speed": 0.4])
        XCTAssertEqual(try ConfigStore(directories: dirs).load().sceneParameterOverrides, [:])
        XCTAssertThrowsError(try execute(.init(action: .exportSnapshot, outputPath: dirs.baseDirectory.path)))
    }

    /// A tiny, self-contained QuickTime movie keeps the import test independent of user media.
    private func makeMovie(in directory: URL) async throws -> URL {
        let file = directory.appendingPathComponent("clip.mov")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let frame = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        memset(CVPixelBufferGetBaseAddress(frame), 255, CVPixelBufferGetDataSize(frame))
        CVPixelBufferUnlockBaseAddress(frame, [])
        XCTAssertTrue(adaptor.append(frame, withPresentationTime: .zero))
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        XCTAssertEqual(writer.status, .completed)
        return file
    }

    func testMediaAndWebImportsFromIPCAndStudio() async throws {
        let state = try fixture()
        let dir = state.directories.baseDirectory
        let png = try makePNG(in: dir)
        let image = await send(.init(action: .addImage, wallpaperID: "red", fitMode: .fit, path: png.path,
                                     name: "Image", tags: ["red"], author: "Artist"), to: state)
        XCTAssertEqual(image.wallpaper?.pixelWidth, 37)
        XCTAssertEqual(image.wallpaper?.fitMode, .fit)
        let movie = try await makeMovie(in: dir)
        let result = await send(.init(action: .addVideo, wallpaperID: "video", fitMode: .center, path: movie.path,
                                      name: "Video"), to: state)
        let video = try XCTUnwrap(result.wallpaper)
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.fitMode, .center)
        XCTAssertEqual(state.library.wallpaper(id: video.id), video)
        let asset = try XCTUnwrap(state.library.resolveAssetURL(for: video))
        XCTAssertEqual(try Data(contentsOf: asset), try Data(contentsOf: movie))

        let folder = dir.appendingPathComponent("Site")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let html = folder.appendingPathComponent("index.html")
        try Data("<body>hello</body>".utf8).write(to: html)
        let site = await send(.init(action: .addWeb, path: folder.path, name: "Directory"), to: state)
        XCTAssertEqual(site.wallpaper?.kind, .webScene)
        let single = try await state.importFile(url: html, span: true)
        XCTAssertEqual(single.kind, .webScene)
        XCTAssertEqual(state.config.layoutMode, .span)
        XCTAssertEqual(state.config.activeWallpaperID, single.id)
        let imported = try state.library.importedWallpapers()
        XCTAssertEqual(imported.count, 4)
        for request in [IPCRequest(action: .addWeb, path: html.path, source: "ambiguous", name: "Both"),
                        .init(action: .addWeb, source: "   ", name: "Empty"),
                        .init(action: .addShader, path: png.path, source: DeepSpaceShaderSource.customShaderTemplate, name: "Both"),
                        .init(action: .addImage, path: png.path + "\0.png", name: "NUL"),
                        .init(action: .addVideo, path: png.path, name: "Image"),
                        .init(action: .addShader, path: html.path, name: "HTML")] {
            await send(request, to: state, ok: false)
        }
        XCTAssertEqual(try state.library.importedWallpapers(), imported)
    }

    func testMotionPoliciesEvaluateIndependentlyPerDisplayAndHandleLiquidGlass() {
        let left = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let right = CGRect(x: 2560, y: 0, width: 2560, height: 1440)
        let own = ProcessInfo.processInfo.processIdentifier
        func window(_ rect: CGRect, pid: Int32 = -1, alpha: Double = 1, layer: Int = 0) -> [String: Any] {
            [kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowOwnerPID as String: NSNumber(value: pid),
             kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha]
        }

        // Maximized normal app (e.g. Liquid Glass window) on right display only; left display is empty.
        let rightMaximized = [window(right), window(left, pid: own)]

        // whenEmpty: left animates, right pauses independently!
        XCTAssertNil(DesktopWindowManager.displayPauseReason(
            policy: .whenEmpty, isOnActiveSpace: true, windows: rightMaximized, displayBounds: left))
        XCTAssertEqual(DesktopWindowManager.displayPauseReason(
            policy: .whenEmpty, isOnActiveSpace: true, windows: rightMaximized, displayBounds: right), "Desktop covered")

        // Tiny sliver (<32pt) bleeding onto left monitor doesn't count as covering it.
        let tinySliver = [window(CGRect(x: 2550, y: 0, width: 2570, height: 1440))]
        XCTAssertNil(DesktopWindowManager.displayPauseReason(
            policy: .whenEmpty, isOnActiveSpace: true, windows: tinySliver, displayBounds: left))

        // whenVisible: normal/Liquid Glass maximized windows on desktop space KEEP animating;
        // only native fullscreen space (isOnActiveSpace == false) or elevated opaque overlay pauses that display.
        XCTAssertNil(DesktopWindowManager.displayPauseReason(
            policy: .whenVisible, isOnActiveSpace: true, windows: rightMaximized, displayBounds: right))
        XCTAssertEqual(DesktopWindowManager.displayPauseReason(
            policy: .whenVisible, isOnActiveSpace: false, windows: rightMaximized, displayBounds: right), "Fullscreen space")
        XCTAssertEqual(DesktopWindowManager.displayPauseReason(
            policy: .whenVisible, isOnActiveSpace: true, windows: [window(right, layer: 1000)], displayBounds: right), "Fullscreen app")

        // always: animates even when native fullscreen space or elevated overlay is active.
        XCTAssertNil(DesktopWindowManager.displayPauseReason(
            policy: .always, isOnActiveSpace: false, windows: [window(right, layer: 1000)], displayBounds: right))
    }

    func testFrameClockClampsHitchesAndDoesNotJumpAfterPause() {
        let clock = WallpaperFrameClock()
        clock.advance(to: 100.0)
        XCTAssertEqual(clock.frameTime, 0, accuracy: 1e-6)
        clock.advance(to: 100.016)
        XCTAssertEqual(clock.frameTime, 0.016, accuracy: 1e-6)
        // A 5-second system stall must clamp to <= 0.1s instead of leaping forward.
        clock.advance(to: 105.016)
        XCTAssertEqual(clock.frameTime, 0.116, accuracy: 1e-6)
        // Pausing and resuming later must not jump time forward.
        clock.setPaused(true)
        clock.advance(to: 120.0)
        XCTAssertEqual(clock.frameTime, 0.116, accuracy: 1e-6)
        clock.setPaused(false)
        clock.advance(to: 130.0)
        XCTAssertEqual(clock.frameTime, 0.116, accuracy: 1e-6)
        clock.advance(to: 130.016)
        XCTAssertEqual(clock.frameTime, 0.132, accuracy: 1e-6)
    }

    func testLegacyPauseOnFullscreenConfigDecodesToMotionPolicy() throws {
        let legacyFalse = """
        {"enabled":true,"isPaused":false,"layoutMode":"span","activeWallpaperID":"deep-space-probe-16k",
         "perDisplayWallpaperIDs":{},"sceneParameterOverrides":{},"fitModeOverrides":{},"targetFPS":60,
         "pauseOnFullscreen":false,"pauseOnBattery":false,"ipcEnabled":true,"videoMuted":true,"videoVolume":0}
        """
        let decodedFalse = try JSONDecoder().decode(AppConfig.self, from: Data(legacyFalse.utf8))
        XCTAssertEqual(decodedFalse.motionPolicy, .always)
        XCTAssertFalse(decodedFalse.pauseOnFullscreen)

        let legacyTrue = legacyFalse.replacingOccurrences(of: "\"pauseOnFullscreen\":false", with: "\"pauseOnFullscreen\":true")
        let decodedTrue = try JSONDecoder().decode(AppConfig.self, from: Data(legacyTrue.utf8))
        XCTAssertEqual(decodedTrue.motionPolicy, .whenVisible)
        XCTAssertTrue(decodedTrue.pauseOnFullscreen)
    }

    func testSleepSessionSwitchAndManualPauseAreIndependent() throws {
        let manager = DesktopWindowManager(displayProvider: { [] })
        defer { manager.stopAll() }
        let library = WallpaperLibrary(directories: try temporaryDirectories())
        manager.apply(config: .init(pauseOnFullscreen: false), library: library, displays: [])
        let workspace = NSWorkspace.shared.notificationCenter
        manager.setPaused(true, reason: "Manual")
        XCTAssertEqual(manager.currentPauseReason, "Manual")
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertEqual(manager.currentPauseReason, "Display asleep")
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertEqual(manager.currentPauseReason, "Session inactive")
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(manager.currentPauseReason, "Manual")
        manager.setPaused(false)
        XCTAssertNil(manager.currentPauseReason)
    }

    func testHotPlugReusesAndClosesOffscreenWindowsAndReleasesManager() throws {
        _ = NSApplication.shared
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let image = try library.importImage(from: makePNG(in: dirs.baseDirectory), name: "test")
        let config = AppConfig(activeWallpaperID: image.id, pauseOnFullscreen: false, pauseOnBattery: true)
        // Keep these windows well outside any physical screen.
        let left = display("left", x: -30000, y: -30000, width: 160, height: 90)
        let right = display("right", x: -29840, y: -30000, width: 160, height: 90, scale: 2)
        var connected = [left]
        var manager: DesktopWindowManager? = DesktopWindowManager(displayProvider: { connected })
        let weakManager = { [weak manager] in manager }
        defer { manager?.stopAll() }
        var changes: [[DisplayDescriptor]] = []
        manager?.onDisplaysChanged = { changes.append($0) }
        manager?.apply(config: config, library: library, displays: connected)
        XCTAssertEqual(manager?.activeDisplayCount, 1)
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? DesktopWallpaperWindow }.first { $0.frame == left.frame })
        XCTAssertFalse(window.canBecomeMain || window.canBecomeKey || window.hasShadow)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.contentView is StaticImageRenderer)
        connected = [left, right]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(manager?.activeDisplayCount, 2)
        XCTAssertEqual(changes.last, connected)
        XCTAssertTrue(window.contentView is StaticImageRenderer)
        connected = [right]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(manager?.activeDisplayCount, 1)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(window.contentView)
        manager?.stopAll()
        XCTAssertEqual(manager?.activeDisplayCount, 0)
        manager = nil
        XCTAssertNil(weakManager())
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertEqual(changes.count, 2)
    }

    func testVolumeAndSceneSliderChangesFlushTogetherOnShutdown() throws {
        let state = try fixture()
        state.updateVideoVolume(0.75)
        state.updateVideoVolume(.nan)
        state.updateSceneParameters(.init(panSpeed: 0.6), for: probe)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.directories.configFileURL.path))
        state.shutdown()
        let saved = try ConfigStore(directories: state.directories).load()
        XCTAssertEqual(saved.videoVolume, 0.75)
        XCTAssertEqual(saved.sceneParameterOverrides[probe]?.panSpeed, 0.6)
    }

    func testCorruptLibraryReportsErrorInsteadOfSuccessfulEmptyCatalog() async throws {
        let dirs = try temporaryDirectories()
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: dirs.libraryIndexURL)
        let state = AppState(directories: dirs, displayProvider: { [] })
        XCTAssertNotNil(state.lastError)
        XCTAssertEqual(state.wallpapers, WallpaperItem.builtInWallpapers)
        await send(.init(action: .list), to: state, ok: false)
        await send(.init(action: .addWeb, source: "<html></html>", name: "test"), to: state, ok: false)
        XCTAssertEqual(try Data(contentsOf: dirs.libraryIndexURL), corrupt)
        try Data("[]".utf8).write(to: dirs.libraryIndexURL)
        await send(.init(action: .reload), to: state)
        XCTAssertNil(state.lastError)
        let list = await send(.init(action: .list), to: state)
        XCTAssertEqual(list.wallpapers, WallpaperItem.builtInWallpapers)
    }

    func testCLIAndMCPForwardParametersAndValidateImportArguments() throws {
        let dirs = try temporaryDirectories()
        let base = ["--support-dir", dirs.baseDirectory.path, "--socket", dirs.socketFileURL.path]
        _ = try CLIApp.run(base + ["params", probe, "--set", "pan_speed=0.8", "tint=0.5"])
        let store = ConfigStore(directories: dirs)
        XCTAssertEqual(try store.load().sceneParameterOverrides[probe]?.customUniforms, ["tint": 0.5])
        _ = try CLIApp.run(base + ["params", probe])
        XCTAssertEqual(try store.load().sceneParameterOverrides[probe]?.panSpeed, 0.8)
        _ = try CLIApp.run(base + ["params", probe, "--reset"])
        XCTAssertTrue(try store.load().sceneParameterOverrides.isEmpty)
        let backend = CommandBackend(directories: dirs, socket: dirs.socketFileURL)
        let mcp = MCPServer(backend: backend)
        func call(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                          "params": ["name": name, "arguments": arguments] as [String: Any]]
            let line = try JSONSerialization.data(withJSONObject: request)
            let response = try XCTUnwrap(mcp.respond(String(decoding: line, as: UTF8.self)))
            XCTAssertEqual(response["id"] as? Int, 3)
            return try XCTUnwrap(response["result"] as? [String: Any])
        }
        let rejected = try call("add_web_wallpaper", ["path": "/tmp", "html_source": "a", "name": "Both"])
        XCTAssertEqual(rejected["isError"] as? Bool, true)
        let success = try call("add_web_wallpaper", ["html_source": "hello", "name": "Site", "id": "site", "apply": true])
        XCTAssertEqual(success["isError"] as? Bool, false)
        XCTAssertEqual(try store.load().activeWallpaperID, "site")
        let invalid = try call("set_playback", ["video_volume": 1.5])
        XCTAssertEqual(invalid["isError"] as? Bool, true)
        let updated = try call("set_playback", ["video_volume": 0.5, "video_muted": false, "target_fps": 120])
        XCTAssertEqual(updated["isError"] as? Bool, false)
        XCTAssertEqual(try store.load().targetFPS, .fps120)
        XCTAssertEqual(try store.load().videoVolume, 0.5)
    }
}
