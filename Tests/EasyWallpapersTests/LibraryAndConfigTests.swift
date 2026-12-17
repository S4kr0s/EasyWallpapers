import Foundation
import XCTest
@testable import EasyWallpapersCore

final class LibraryAndConfigTests: XCTestCase {
    private let fm = FileManager.default

    func testMissingConfigUsesDefaultsWithoutWriting() throws {
        let dirs = try temporaryDirectories()
        let config = try ConfigStore(directories: dirs).load()
        XCTAssertEqual(config, AppConfig())
        XCTAssertTrue(config.enabled && config.ipcEnabled && config.pauseOnFullscreen && config.videoMuted)
        XCTAssertFalse(config.isPaused || config.pauseOnBattery)
        XCTAssertEqual(config.layoutMode, .span)
        XCTAssertEqual(config.targetFPS, .fps60)
        XCTAssertEqual(config.activeWallpaperID, BuiltinSceneID.deepSpaceProbe16K.rawValue)
        XCTAssertFalse(fm.fileExists(atPath: dirs.configFileURL.path))
    }

    func testConfigRoundTripAndAtomicReplacement() throws {
        let dirs = try temporaryDirectories()
        let store = ConfigStore(directories: dirs)
        let config = AppConfig(enabled: false, isPaused: true, layoutMode: .perDisplay, activeWallpaperID: "sky",
            perDisplayWallpaperIDs: ["second": "photo"],
            sceneParameterOverrides: ["sky": SceneParameters(panSpeed: 0.9, customUniforms: ["wave": 0.4])],
            fitModeOverrides: ["photo": .center], targetFPS: .fps120, pauseOnFullscreen: false,
            pauseOnBattery: true, ipcEnabled: false, videoMuted: false, videoVolume: 0.5)
        try store.save(config)
        let loaded = try ConfigStore(directories: dirs).load()
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(loaded.resolvedWallpaperID(for: "second"), "photo")
        XCTAssertEqual(loaded.resolvedWallpaperID(for: "fallback"), "sky")

        // A reader holding the old inode must still see complete original data.
        let reader = try FileHandle(forReadingFrom: dirs.configFileURL)
        defer { try? reader.close() }
        try store.save(.init())
        let old = try XCTUnwrap(reader.readToEnd())
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: old), config)
        XCTAssertEqual(try store.load(), AppConfig())
        var bad = config
        bad.videoVolume = .nan
        XCTAssertThrowsError(try store.save(bad))
        XCTAssertEqual(try store.load(), AppConfig())
    }

    func testCorruptConfigIsReportedAndPreserved() throws {
        let dirs = try temporaryDirectories()
        for data in [Data("{".utf8), Data("{}".utf8), Data([0xff, 0x00])] {
            try data.write(to: dirs.configFileURL)
            XCTAssertThrowsError(try ConfigStore(directories: dirs).load())
            XCTAssertEqual(try Data(contentsOf: dirs.configFileURL), data)
        }
    }

    func testBuiltInParameterDefaults() {
        let expected: [BuiltinSceneID: SceneParameters] = [
            .deepSpaceProbe16K: .init(panSpeed: 0.25, panAmplitude: 0.45, driftSpeed: 0.2, starDensity: 1,
                                     nebulaIntensity: 0.28, oledBlackFloor: 0.92, brightness: 1, colorTemperature: 0),
            .voidStarfieldOLED: .init(nebulaIntensity: 0, oledBlackFloor: 1),
            .eventHorizonDrift: .init(nebulaIntensity: 0.72),
            .orbitalAuroraDark: .init(starDensity: 0.6, oledBlackFloor: 0.96)
        ]
        XCTAssertEqual(expected.count, BuiltinSceneID.allCases.count)
        for scene in BuiltinSceneID.allCases {
            XCTAssertEqual(SceneParameters.defaults(for: scene), expected[scene])
            let item = WallpaperItem.builtInWallpapers.first { $0.builtinScene == scene }
            XCTAssertEqual(item?.sceneParameters, expected[scene])
            XCTAssertEqual(item?.id, scene.rawValue)
        }
    }

    func testStandardParametersBothSpellingsAndClamping() {
        let controls: [(String, String, KeyPath<SceneParameters, Double>, ClosedRange<Double>)] = [
            ("panSpeed", "pan_speed", \.panSpeed, 0...2), ("panAmplitude", "pan_amplitude", \.panAmplitude, 0...1),
            ("driftSpeed", "drift_speed", \.driftSpeed, 0...2), ("starDensity", "star_density", \.starDensity, 0.1...2),
            ("nebulaIntensity", "nebula_intensity", \.nebulaIntensity, 0...1),
            ("oledBlackFloor", "oled_black_floor", \.oledBlackFloor, 0...1),
            ("brightness", "brightness", \.brightness, 0.2...2),
            ("colorTemperature", "color_temperature", \.colorTemperature, -1...1)
        ]
        var parameters = SceneParameters()
        for (camel, snake, key, range) in controls {
            for name in [camel, snake] {
                for (value, wanted) in [(-20.0, range.lowerBound), (0.75, 0.75), (20, range.upperBound)] {
                    XCTAssertTrue(parameters.apply(key: name, value: value))
                    XCTAssertEqual(parameters[keyPath: key], wanted, name)
                }
            }
        }
        XCTAssertEqual(parameters.customUniforms, [:])
    }

    func testCustomUniformsAreCaseSensitiveAndInvalidUpdatesAreAtomic() {
        var p = SceneParameters()
        XCTAssertTrue(p.apply(key: "Wave", value: -7))
        XCTAssertTrue(p.apply(key: "wave", value: 42))
        XCTAssertEqual(p.customUniforms, ["Wave": -7, "wave": 42])
        let original = p
        for value in [Double.nan, .infinity, -.infinity] {
            for name in ["wave", "brightness"] { XCTAssertFalse(p.apply(key: name, value: value)) }
        }
        for name in ["", " \t\n"] { XCTAssertFalse(p.apply(key: name, value: 3)) }
        XCTAssertFalse(p.apply(key: "wave", value: .greatestFiniteMagnitude))
        XCTAssertEqual(p, original)
        p.customUniforms["overflow"] = .greatestFiniteMagnitude
        p.customUniforms["bad"] = .infinity
        p.brightness = 123
        XCTAssertEqual(p.clamped().customUniforms, original.customUniforms)
        XCTAssertEqual(p.clamped().brightness, 2)
    }

    func testReservedIDsAndCaseInsensitiveCollisions() throws {
        let library = WallpaperLibrary(directories: try temporaryDirectories())
        XCTAssertEqual(library.allWallpapers(), WallpaperItem.builtInWallpapers)
        for item in WallpaperItem.builtInWallpapers {
            for id in [item.id, item.id.uppercased()] {
                XCTAssertThrowsError(try library.removeWallpaper(id: id)) {
                    XCTAssertEqual($0 as? WallpaperLibraryError, .builtIn)
                }
                XCTAssertThrowsError(try library.importWebSceneHTML("x", name: "test", id: id)) {
                    XCTAssertEqual($0 as? WallpaperLibraryError, .duplicateID)
                }
            }
        }
        let installed = try library.importWebSceneHTML("ok", name: "Scene", id: "My.Scene_1")
        for id in ["My.Scene_1", "my.SCENE_1"] {
            XCTAssertThrowsError(try library.importMetalShaderSource("x", name: "test", id: id)) {
                XCTAssertEqual($0 as? WallpaperLibraryError, .duplicateID)
            }
        }
        XCTAssertEqual(try library.importedWallpapers(), [installed])
    }

    func testInvalidIDsPathsAndNullBytes() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        for id in ["", ".", "..", ".hidden", "-dash", "_id", "a..b", "../x", "a/b", "/absolute",
                   "a\\b", "id\0x", "a b", "a\n", "a%2fb", "é", String(repeating: "a", count: 65)] {
            XCTAssertFalse(WallpaperLibrary.isValidID(id))
            XCTAssertThrowsError(try library.importWebSceneHTML("x", name: "test", id: id)) {
                XCTAssertEqual($0 as? WallpaperLibraryError, .invalidID)
            }
            XCTAssertThrowsError(try library.removeWallpaper(id: id))
        }
        XCTAssertTrue(WallpaperLibrary.isValidID(String(repeating: "0", count: 64)))
        let png = try makePNG(in: dirs.baseDirectory)
        let bad = URL(fileURLWithPath: png.path + "\0.png")
        XCTAssertThrowsError(try library.importImage(from: bad, name: "bad"))
        XCTAssertTrue(try library.importedWallpapers().isEmpty)
    }

    func testPNGMetadataIndependentCopyAndCleanRemoval() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let png = try makePNG(in: dirs.baseDirectory)
        let item = try library.importImage(from: png, name: "Photo", id: "photo", fitMode: .fit,
                                           tags: ["red", "blue"], author: "Artist")
        XCTAssertEqual(item.pixelWidth, 37)
        XCTAssertEqual(item.pixelHeight, 22)
        XCTAssertEqual(item.fitMode, .fit)
        XCTAssertEqual(item.kind, .image)
        XCTAssertEqual(item.tags, ["red", "blue"])
        XCTAssertEqual(item.author, "Artist")
        XCTAssertEqual(item.relativeAssetPath, "photo/image.png")
        let copied = try XCTUnwrap(library.resolveAssetURL(for: item))
        XCTAssertEqual(try Data(contentsOf: copied), try Data(contentsOf: png))
        XCTAssertEqual(WallpaperLibrary(directories: dirs).wallpaper(id: item.id), item)
        try library.removeWallpaper(id: item.id)
        XCTAssertTrue(fm.fileExists(atPath: png.path))
        XCTAssertNil(library.resolveAssetURL(for: item))
        XCTAssertTrue(try library.importedWallpapers().isEmpty)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dirs.wallpapersDirectory.path).isEmpty)
        XCTAssertThrowsError(try library.removeWallpaper(id: item.id))
    }

    func testShaderFileAndInlineImports() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let file = dirs.baseDirectory.appendingPathComponent("source.metal")
        let code = "float4 wallpaperFragment(WallpaperUniforms u, float2 uv) { return float4(uv, 0, 1); }"
        try Data(code.utf8).write(to: file)
        let params = SceneParameters(brightness: 5, customUniforms: ["Haze": 0.25])
        let copied = try library.importMetalShader(from: file, name: "File", parameters: params)
        let inline = try library.importMetalShaderSource(code, name: "Inline", parameters: params)
        try fm.removeItem(at: file)
        XCTAssertNotEqual(copied.id, inline.id)
        for item in [copied, inline] {
            XCTAssertEqual(item.kind, .metalShader)
            XCTAssertEqual(item.sceneParameters, params.clamped())
            let url = try XCTUnwrap(library.resolveAssetURL(for: item))
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), code)
        }
        XCTAssertEqual(try library.importedWallpapers(), [copied, inline])
    }

    private func webFolder(in dirs: AppDirectories) throws -> URL {
        let root = dirs.baseDirectory.appendingPathComponent("website", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try Data("<body>Stars</body>".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("draw()".utf8).write(to: root.appendingPathComponent("scripts/app.js"))
        return root
    }

    func testWebFileDirectoryAndSafeInternalLinkAreIndependentCopies() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let root = try webFolder(in: dirs)
        let page = root.appendingPathComponent("index.html")
        let single = try library.importWebScene(from: page, name: "File")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("alias.js").path, withDestinationPath: "scripts/app.js")
        let site = try library.importWebScene(from: root, name: "Site")
        try fm.removeItem(at: root)
        for item in [single, site] {
            let url = try XCTUnwrap(library.resolveAssetURL(for: item))
            XCTAssertEqual(url.lastPathComponent, "index.html")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "<body>Stars</body>")
            let directory = url.deletingLastPathComponent()
            if item == single {
                XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), ["index.html"])
            } else {
                for file in ["scripts/app.js", "alias.js"] {
                    let script = directory.appendingPathComponent(file)
                    XCTAssertEqual(try fm.attributesOfItem(atPath: script.path)[.type] as? FileAttributeType, .typeRegular)
                    XCTAssertEqual(try String(contentsOf: script, encoding: .utf8), "draw()")
                }
            }
        }
    }

    func testWebExternalLinksDirectoryCyclesAndMissingIndexRollback() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let root = try webFolder(in: dirs)
        let sibling = dirs.baseDirectory.appendingPathComponent("website-private")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
        let outside = sibling.appendingPathComponent("secret")
        try Data("outside".utf8).write(to: outside)
        let link = root.appendingPathComponent("scripts/link")
        for target in [outside, root, sibling, sibling.appendingPathComponent("missing")] {
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertThrowsError(try library.importWebScene(from: root, name: "test", id: "reject"))
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: dirs.wallpapersDirectory.path).isEmpty)
            try fm.removeItem(at: link)
        }
        try fm.removeItem(at: root.appendingPathComponent("index.html"))
        XCTAssertThrowsError(try library.importWebScene(from: root, name: "missing"))
        XCTAssertTrue(try library.importedWallpapers().isEmpty)
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside")
    }

    func testAssetAndParentSymlinkSubstitutionCannotEscapeLibrary() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let item = try library.importWebSceneHTML("html", name: "page", id: "page")
        let url = try XCTUnwrap(library.resolveAssetURL(for: item))
        let outside = try webFolder(in: dirs)
        let file = outside.appendingPathComponent("index.html")
        try fm.removeItem(at: url)
        try fm.createSymbolicLink(at: url, withDestinationURL: file)
        XCTAssertNil(library.resolveAssetURL(for: item))
        let folder = url.deletingLastPathComponent()
        try fm.removeItem(at: folder)
        try fm.createSymbolicLink(at: folder, withDestinationURL: outside)
        XCTAssertNil(library.resolveAssetURL(for: item))
        try library.removeWallpaper(id: item.id)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testCorruptAndUntrustedManifestsCannotBeMutated() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let item = try library.importWebSceneHTML("ok", name: "Original", id: "original")
        let outside = dirs.wallpapersDirectory.appendingPathComponent("\u{301}file.png")
        try Data("outside".utf8).write(to: outside)
        var data = [Data("[{".utf8), try WallpaperJSON.encode([item, item])]
        for path in ["../other/index.html", "other/index.html", "original/../index.html",
                     "original/index.html\0ignored", "/tmp/index.html", "original/../\u{301}file.png"] {
            var bad = item
            bad.relativeAssetPath = path
            if path.hasSuffix(".png") { bad.kind = .image }
            XCTAssertNil(library.resolveAssetURL(for: bad))
            data.append(try WallpaperJSON.encode([bad]))
        }
        for bytes in data {
            try bytes.write(to: dirs.libraryIndexURL, options: .atomic)
            XCTAssertThrowsError(try library.importedWallpapers())
            XCTAssertEqual(library.allWallpapers(), WallpaperItem.builtInWallpapers)
            XCTAssertThrowsError(try library.importWebSceneHTML("new", name: "new"))
            XCTAssertThrowsError(try library.removeWallpaper(id: item.id))
            XCTAssertEqual(try Data(contentsOf: dirs.libraryIndexURL), bytes)
        }
    }

    func testFailedIndexWriteRestoresRemovedFolderAndRollsBackNewImport() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let item = try library.importWebSceneHTML("original", name: "Original", id: "original")
        let bytes = try Data(contentsOf: dirs.libraryIndexURL)
        // The asset directory is still writable, but the atomic index rename must fail.
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dirs.baseDirectory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirs.baseDirectory.path) }
        XCTAssertThrowsError(try library.removeWallpaper(id: item.id))
        XCTAssertThrowsError(try library.importWebSceneHTML("new", name: "New", id: "new"))
        let asset = try XCTUnwrap(library.resolveAssetURL(for: item))
        XCTAssertEqual(try String(contentsOf: asset, encoding: .utf8), "original")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dirs.wallpapersDirectory.path), [item.id])
        XCTAssertEqual(try Data(contentsOf: dirs.libraryIndexURL), bytes)
    }

    func testInvalidImageRollsBackAndIDCanBeReused() throws {
        let dirs = try temporaryDirectories()
        let library = WallpaperLibrary(directories: dirs)
        let file = dirs.baseDirectory.appendingPathComponent("bad.png")
        try Data("not an image".utf8).write(to: file)
        XCTAssertThrowsError(try library.importImage(from: file, name: "bad", id: "candidate"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: dirs.wallpapersDirectory.path).isEmpty)
        XCTAssertTrue(try library.importedWallpapers().isEmpty)
        let item = try library.importWebSceneHTML("ok", name: "new", id: "candidate")
        try fm.removeItem(at: dirs.wallpapersDirectory.appendingPathComponent(item.id))
        try library.removeWallpaper(id: item.id)
        XCTAssertTrue(try library.importedWallpapers().isEmpty)
    }

    func testConcurrentLibraryTransactionsKeepEverySuccessfulImport() throws {
        let dirs = try temporaryDirectories()
        let ids = (0..<12).map { "site-\($0)" }
        DispatchQueue.concurrentPerform(iterations: ids.count) { i in
            let library = WallpaperLibrary(directories: dirs)
            do { try library.importWebSceneHTML("hello", name: ids[i], id: ids[i]) }
            catch { XCTFail("Import \(i) failed with \(error)") }
        }
        let library = WallpaperLibrary(directories: dirs)
        XCTAssertEqual(try library.importedWallpapers().map(\.id).sorted(), ids.sorted())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dirs.wallpapersDirectory.path).sorted(), ids.sorted())
    }
}
