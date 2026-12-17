import Darwin
import Foundation
import XCTest
@testable import EasyWallpapersCore

final class IPCTests: XCTestCase {
    private let fm = FileManager.default

    func testAllActionsAndPayloadsRoundTripOverPrivateSocket() throws {
        let path = try temporaryDirectories().socketFileURL
        let photo = WallpaperItem(id: "photo", name: "星空\nNight", kind: .image,
                                  relativeAssetPath: "photo/image.png", tags: ["ä", "photo"],
                                  createdAt: Date(timeIntervalSince1970: 12345), pixelWidth: 42, pixelHeight: 24)
        let displays = [display("first", main: true), display("second", x: -2560, scale: 2)]
        let status = StatusPayload(appVersion: "1.0", enabled: true, isPaused: false, pauseReason: "On battery",
            layoutMode: .perDisplay, activeWallpaperID: "sky", perDisplayWallpaperIDs: ["second": photo.id],
            targetFPS: 120, displayCount: 2, socketPath: path.path)
        let examples: [(IPCRequest, IPCResponse)] = [
            (.init(action: .status), .init(status: status)),
            (.init(action: .displays), .init(displays: displays)),
            (.init(action: .list), .init(wallpapers: WallpaperItem.builtInWallpapers + [photo])),
            (.init(action: .set, wallpaperID: "sky", displayID: "main", layoutMode: .perDisplay, fitMode: .center),
             .init(status: status, wallpaper: photo)),
            (.init(action: .addImage, wallpaperID: "photo", fitMode: .fill, path: "/tmp/星.png",
                   name: photo.name, tags: photo.tags, author: "Étienne"), .init(wallpaper: photo)),
            (.init(action: .addVideo, path: "/tmp/movie.mov"), .init()),
            (.init(action: .addShader, source: "// shader\nline 2", parameters: ["speed": 0.125]), .init()),
            (.init(action: .addWeb, source: String(repeating: "☀\n", count: 40_000)), .init()),
            (.init(action: .remove, wallpaperID: "missing"), .failure("Missing\nwallpaper")),
            (.init(action: .setParams, wallpaperID: "sky"), .init(wallpaper: photo)),
            (.init(action: .setParams, wallpaperID: "sky", parameters: [:]), .init()),
            (.init(action: .setParams, wallpaperID: "sky", parameters: ["panSpeed": 0.2]), .init()),
            (.init(action: .setPlayback, enabled: true, isPaused: false, targetFPS: .fps120, motionPolicy: .whenVisible,
                   pauseOnFullscreen: true, pauseOnBattery: true, videoMuted: false, videoVolume: 0.25), .init(status: status)),
            (.init(action: .setDisplayOffset, displayID: "main", offsetX: 80, offsetY: -120), .init(status: status)),
            (.init(action: .exportSnapshot, outputPath: "/tmp/shot.png", width: 3840, height: 2160, time: 25.5),
             .init(snapshotPath: "/tmp/shot.png")),
            (.init(action: .reload), .init(status: status))
        ]
        XCTAssertEqual(Set(examples.map { $0.0.action }), Set(IPCRequest.Action.allCases))
        let server = IPCServer(socketURL: path) { request in
            examples.first { $0.0 == request }?.1 ?? .failure("Unexpected request")
        }
        try server.start()
        defer { server.stop() }
        try server.start()
        let attributes = try fm.attributesOfItem(atPath: path.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSocket)
        let client = IPCClient(socketURL: path, timeout: 2)
        for (request, response) in examples {
            XCTAssertEqual(try client.send(request), response, request.action.rawValue)
        }
        server.stop()
        server.stop()
        XCTAssertFalse(fm.fileExists(atPath: path.path))
        XCTAssertThrowsError(try client.send(.init(action: .status)))
        try server.start()
        XCTAssertEqual(try client.send(.init(action: .status)).status, status)
    }

    func testMalformedJSONUnknownActionsAndInvalidUTF8GetErrorAndServerSurvives() throws {
        let path = try temporaryDirectories().socketFileURL
        let server = IPCServer(socketURL: path) { _ in .init() }
        try server.start()
        defer { server.stop() }
        for data in [Data("{\n".utf8), Data("{\"action\":\"unknown\"}\n".utf8), Data([0xff, 0x0a])] {
            let socket = try IPCSocket()
            let deadline = DispatchTime.now() + .seconds(2)
            try socket.connect(to: path, by: deadline)
            let count = data.withUnsafeBytes { Darwin.send(socket.fd, $0.baseAddress, $0.count, 0) }
            XCTAssertEqual(count, data.count)
            let response = try socket.read(IPCResponse.self, by: deadline)
            XCTAssertFalse(response.ok)
            XCTAssertTrue(response.error?.contains("Invalid IPC request") == true)
        }
        XCTAssertTrue(try IPCClient(socketURL: path).send(.init(action: .status)).ok)
    }

    func testRecoversBoundSocketLeftByStoppedProcess() throws {
        let path = try temporaryDirectories().socketFileURL
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        let result = try IPCSocket.withAddress(path) { Darwin.bind(fd, $0, $1) }
        Darwin.close(fd)
        XCTAssertEqual(result, 0)
        XCTAssertTrue(fm.fileExists(atPath: path.path))
        let server = IPCServer(socketURL: path) { _ in .init(snapshotPath: "recovered") }
        try server.start()
        defer { server.stop() }
        let resultAfterRecovery = try IPCClient(socketURL: path).send(.init(action: .status))
        XCTAssertEqual(resultAfterRecovery.snapshotPath, "recovered")
    }

    func testLiveSocketCannotBeReplacedAndShutdownPreservesReplacementFile() throws {
        let path = try temporaryDirectories().socketFileURL
        let first = IPCServer(socketURL: path) { _ in .init(snapshotPath: "first") }
        let second = IPCServer(socketURL: path) { _ in .init(snapshotPath: "second") }
        try first.start()
        defer { first.stop(); second.stop() }
        XCTAssertThrowsError(try second.start()) { XCTAssertEqual(($0 as? POSIXError)?.code, .EADDRINUSE) }
        XCTAssertEqual(try IPCClient(socketURL: path).send(.init(action: .list)).snapshotPath, "first")
        try fm.removeItem(at: path)
        let sentinel = Data("keep this file".utf8)
        try sentinel.write(to: path)
        first.stop()
        XCTAssertThrowsError(try second.start())
        XCTAssertEqual(try Data(contentsOf: path), sentinel)
    }

    func testPartialClientDoesNotBlockAnotherClientOrShutdown() throws {
        let path = try temporaryDirectories().socketFileURL
        let server = IPCServer(socketURL: path) { _ in .init() }
        try server.start()
        let socket = try IPCSocket()
        try socket.connect(to: path, by: .now() + .seconds(2))
        XCTAssertTrue(try IPCClient(socketURL: path, timeout: 2).send(.init(action: .displays)).ok)
        server.stop()
        XCTAssertThrowsError(try socket.read(IPCResponse.self, by: .now() + .seconds(2))) {
            XCTAssertNotEqual(($0 as? POSIXError)?.code, .ETIMEDOUT)
        }
        XCTAssertFalse(fm.fileExists(atPath: path.path))
    }

    func testReleasingAnIdleServerUnlinksItsSocket() throws {
        let path = try temporaryDirectories().socketFileURL
        var server: IPCServer? = IPCServer(socketURL: path) { _ in .init() }
        let weakServer = { [weak server] in server }
        try server?.start()
        XCTAssertTrue(fm.fileExists(atPath: path.path))
        server = nil
        XCTAssertNil(weakServer())
        XCTAssertFalse(fm.fileExists(atPath: path.path))
    }

    func testRejectsOversizeMessagesAndInvalidAddressesAndTimeouts() throws {
        let path = try temporaryDirectories().socketFileURL
        let server = IPCServer(socketURL: path) { _ in .init(snapshotPath: String(repeating: "x", count: IPCSocket.maxMessageBytes)) }
        try server.start()
        defer { server.stop() }
        let client = IPCClient(socketURL: path)
        XCTAssertThrowsError(try client.send(.init(action: .addWeb, source: String(repeating: "x", count: IPCSocket.maxMessageBytes)))) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EMSGSIZE)
        }
        let largeResponse = try client.send(.init(action: .list))
        XCTAssertFalse(largeResponse.ok)
        XCTAssertTrue(largeResponse.error?.contains("8 MiB") == true)
        for timeout in [0, -1, Double.nan, Double.infinity] {
            XCTAssertThrowsError(try IPCClient(socketURL: path, timeout: timeout).send(.init(action: .status))) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EINVAL)
            }
        }
        let long = path.deletingLastPathComponent().appendingPathComponent(String(repeating: "あ", count: 40))
        XCTAssertThrowsError(try IPCSocket.withAddress(long) { _, _ in }) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .ENAMETOOLONG)
        }
        let nul = URL(fileURLWithPath: path.path + "\0extension")
        XCTAssertThrowsError(try IPCSocket.withAddress(nul) { _, _ in }) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EINVAL)
        }
    }
}
