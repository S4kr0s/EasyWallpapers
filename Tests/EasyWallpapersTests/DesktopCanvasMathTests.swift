import EasyWallpapersCore
import XCTest
@testable import EasyWallpapers

final class DesktopCanvasMathTests: XCTestCase {
    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var triple: [DisplaySlice] {
        DesktopCanvasMath.computeSlices(for: [
            display("left", x: -2560), display("main", main: true), display("right", x: 2560)
        ])
    }

    private func assertRect(_ actual: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.origin.x, expected.origin.x, accuracy: 1e-10, file: file, line: line)
        XCTAssertEqual(actual.origin.y, expected.origin.y, accuracy: 1e-10, file: file, line: line)
        XCTAssertEqual(actual.size.width, expected.size.width, accuracy: 1e-10, file: file, line: line)
        XCTAssertEqual(actual.size.height, expected.size.height, accuracy: 1e-10, file: file, line: line)
    }

    func testEmptyAndSingleDisplayWithNonzeroOrigin() throws {
        XCTAssertTrue(DesktopCanvasMath.computeSlices(for: []).isEmpty)
        let panel = display("retina", x: -2560, y: -1440, scale: 2)
        let slice = try XCTUnwrap(DesktopCanvasMath.computeSlices(for: [panel]).first)
        XCTAssertEqual(slice.display, panel)
        XCTAssertEqual(slice.normalizedRectTopLeft, unit)
        XCTAssertEqual(slice.unifiedBoundsAppKit, panel.frame)
        XCTAssertEqual(slice.unifiedSizePoints, panel.frame.size)
        XCTAssertEqual(slice.unifiedPixelWidth, 5120)
        XCTAssertEqual(slice.unifiedPixelHeight, 2880)
    }

    func testMixedDPIUsesLogicalPositionsAndHighestBackingScale() {
        let screens = [display("oled", main: true), display("5k", x: 2560, scale: 2)]
        let slices = DesktopCanvasMath.computeSlices(for: screens)
        XCTAssertEqual(slices.map(\.display.pixelWidth), [2560, 5120])
        XCTAssertEqual(slices.map(\.display.pixelHeight), [1440, 2880])
        for (i, slice) in slices.enumerated() {
            assertRect(slice.normalizedRectTopLeft, CGRect(x: CGFloat(i) / 2, y: 0, width: 0.5, height: 1))
            XCTAssertEqual(slice.unifiedSizePoints, CGSize(width: 5120, height: 1440))
            XCTAssertEqual(slice.unifiedPixelWidth, 10240)
            XCTAssertEqual(slice.unifiedPixelHeight, 2880)
            let placement = DesktopCanvasMath.imagePlacement(imageSize: CGSize(width: 10240, height: 2880),
                canvasAspect: 5120.0 / 1440, slice: slice, fitMode: .center)
            assertRect(placement.sourceRect, slice.normalizedRectTopLeft)
            assertRect(placement.viewportRect, unit)
        }
        XCTAssertEqual(DesktopCanvasMath.computeSlices(for: screens.reversed()), slices.reversed())
    }

    func testThreeHorizontalScreensWithNegativeX() {
        let slices = triple
        XCTAssertEqual(slices.count, 3)
        for (i, slice) in slices.enumerated() {
            XCTAssertEqual(slice.unifiedBoundsAppKit, CGRect(x: -2560, y: 0, width: 7680, height: 1440))
            assertRect(slice.normalizedRectTopLeft, CGRect(x: CGFloat(i) / 3, y: 0, width: 1.0 / 3, height: 1))
        }
        XCTAssertEqual(slices.first?.normalizedRectTopLeft.minX, 0)
        XCTAssertEqual(slices.last?.normalizedRectTopLeft.maxX, 1)
    }

    func testVerticalStackInvertsAppKitYExactlyOnce() throws {
        let slices = DesktopCanvasMath.computeSlices(for: [
            display("top", y: 1440), display("middle", scale: 2), display("bottom", y: -1440)
        ])
        XCTAssertEqual(slices.count, 3)
        XCTAssertEqual(slices.first?.normalizedRectTopLeft.minY, 0)
        XCTAssertEqual(slices.last?.normalizedRectTopLeft.maxY, 1)
        for (i, slice) in slices.enumerated() {
            let expected = CGRect(x: 0, y: CGFloat(i) / 3, width: 1, height: 1.0 / 3)
            assertRect(slice.normalizedRectTopLeft, expected)
            assertRect(wallpaperFrame(expected, in: slice.unifiedBoundsAppKit), slice.display.frame)
            assertRect(DesktopCanvasMath.imageCropRect(imageSize: CGSize(width: 5120, height: 8640),
                canvasAspect: 2560.0 / 4320, slice: slice, fitMode: .fill), expected)
        }
    }

    func testPortraitAndLShapedMixedDPILayoutPreservesGaps() throws {
        let screens = [
            display("left", x: -1080, y: -480, width: 1080, height: 1920),
            display("bottom", main: true), display("top", y: 1440, scale: 2)
        ]
        let slices = DesktopCanvasMath.computeSlices(for: screens)
        XCTAssertEqual(slices.count, 3)
        let bounds = CGRect(x: -1080, y: -480, width: 3640, height: 3360)
        for slice in slices {
            XCTAssertEqual(slice.unifiedBoundsAppKit, bounds)
            XCTAssertEqual(slice.unifiedPixelWidth, 7280)
            XCTAssertEqual(slice.unifiedPixelHeight, 6720)
            assertRect(wallpaperFrame(slice.normalizedRectTopLeft, in: bounds), slice.display.frame)
        }
        let portrait = try XCTUnwrap(slices.first?.normalizedRectTopLeft)
        assertRect(portrait, CGRect(x: 0, y: 1440.0 / 3360, width: 1080.0 / 3640, height: 1920.0 / 3360))
        XCTAssertEqual(portrait.maxY, 1)
        XCTAssertEqual(slices.last?.normalizedRectTopLeft.minY, 0)
        XCTAssertFalse(slices.contains { $0.normalizedRectTopLeft.contains(CGPoint(x: 0.1, y: 0.1)) })
    }

    private func checkPlacement(_ size: CGSize, _ mode: ImageFitMode, expected: [(CGRect, CGRect)],
                                file: StaticString = #filePath, line: UInt = #line) {
        let slices = triple
        XCTAssertEqual(slices.count, expected.count, file: file, line: line)
        var previous: CGRect?
        for (slice, pair) in zip(slices, expected) {
            let placement = DesktopCanvasMath.imagePlacement(imageSize: size, canvasAspect: 7680.0 / 1440,
                                                            slice: slice, fitMode: mode)
            let crop = DesktopCanvasMath.imageCropRect(imageSize: size, canvasAspect: 7680.0 / 1440,
                                                      slice: slice, fitMode: mode)
            XCTAssertEqual(crop, placement.sourceRect, file: file, line: line)
            assertRect(crop, pair.0, file: file, line: line)
            assertRect(placement.viewportRect, pair.1, file: file, line: line)
            if pair.0.isEmpty { XCTAssertTrue(crop.isEmpty, file: file, line: line) }
            if let previous, !previous.isEmpty, !crop.isEmpty {
                XCTAssertEqual(previous.maxX, crop.minX, accuracy: 1e-10, file: file, line: line)
                XCTAssertEqual(previous.minY, crop.minY, accuracy: 1e-10, file: file, line: line)
                XCTAssertEqual(previous.maxY, crop.maxY, accuracy: 1e-10, file: file, line: line)
            }
            previous = crop
        }
    }

    func testNativePanoramaIsContinuousInEveryFitMode() {
        for mode in ImageFitMode.allCases {
            checkPlacement(CGSize(width: 7680, height: 1440), mode, expected: (0..<3).map {
                (CGRect(x: CGFloat($0) / 3, y: 0, width: 1.0 / 3, height: 1), unit)
            })
        }
    }

    func testSixteenByNineAcrossThreeDisplays() {
        let size = CGSize(width: 1920, height: 1080)
        checkPlacement(size, .fill, expected: (0..<3).map {
            (CGRect(x: CGFloat($0) / 3, y: 1.0 / 3, width: 1.0 / 3, height: 1.0 / 3), unit)
        })
        checkPlacement(size, .stretch, expected: (0..<3).map {
            (CGRect(x: CGFloat($0) / 3, y: 0, width: 1.0 / 3, height: 1), unit)
        })
        checkPlacement(size, .fit, expected: [(.zero, .zero), (unit, unit), (.zero, .zero)])
        let native = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
        checkPlacement(size, .center, expected: [(.zero, .zero), (unit, native), (.zero, .zero)])
    }

    func testInvalidImageSizesAndAspectsHaveNoPlacement() throws {
        let slice = try XCTUnwrap(triple.first)
        for mode in ImageFitMode.allCases {
            for (size, aspect) in [(CGSize.zero, 1.0), (CGSize(width: -1, height: 1), 1),
                                   (CGSize(width: CGFloat.infinity, height: 72), 2), (unit.size, .nan), (unit.size, 0)] {
                let p = DesktopCanvasMath.imagePlacement(imageSize: size, canvasAspect: aspect, slice: slice, fitMode: mode)
                XCTAssertEqual(p.sourceRect, .zero)
                XCTAssertEqual(p.viewportRect, .zero)
            }
        }
    }

    func testVideoWindowsLookIntoSameLayerWithTopLeftCoordinates() {
        let screens = [display("portrait", x: -1080, y: -480, width: 1080, height: 1920),
                       display("main", main: true), display("top", y: 1440, scale: 2)]
        let slices = DesktopCanvasMath.computeSlices(for: screens)
        XCTAssertEqual(slices.count, 3)
        for slice in slices {
            let frame = slice.display.frame
            let bounds = CGRect(origin: .zero, size: frame.size)
            let layer = VideoWallpaperRenderer.layerFrame(in: bounds, slice: slice, nativeSize: nil)
            assertRect(layer.offsetBy(dx: frame.minX, dy: frame.minY), slice.unifiedBoundsAppKit)
            let centered = VideoWallpaperRenderer.layerFrame(in: bounds, slice: slice,
                                                              nativeSize: CGSize(width: 1920, height: 1080))
            let canvas = slice.unifiedBoundsAppKit
            assertRect(centered.offsetBy(dx: frame.minX, dy: frame.minY),
                       CGRect(x: canvas.midX - 480, y: canvas.midY - 270, width: 960, height: 540))
        }
    }

    @MainActor
    func testStaticRendererCropsCGImageFromTheTopAndPreservesFilteringMargins() throws {
        let url = try makePNG(in: temporaryDirectories().baseDirectory, width: 40, height: 40)
        let slices = DesktopCanvasMath.computeSlices(for: [
            display("top", y: 20, width: 40, height: 20), display("bottom", width: 40, height: 20)
        ])
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 20)
        let view = try StaticImageRenderer(frame: bounds, url: url, slice: XCTUnwrap(slices.first), fitMode: .fill)
        let layer = try XCTUnwrap(view.layer?.sublayers?.first)
        let top = try Bitmap(XCTUnwrap(layer.contents) as! CGImage)
        XCTAssertGreaterThan(top[20, 10].x, 245)
        XCTAssertLessThan(top[20, 10].z, 10)
        XCTAssertEqual(layer.frame.maxY, bounds.maxY)
        XCTAssertLessThan(layer.frame.minY, bounds.minY)
        view.update(slice: try XCTUnwrap(slices.last), fitMode: .fill)
        let bottom = try Bitmap(XCTUnwrap(layer.contents) as! CGImage)
        XCTAssertGreaterThan(bottom[20, 10].z, 245)
        XCTAssertLessThan(bottom[20, 10].x, 10)
        XCTAssertEqual(layer.frame.minY, bounds.minY)
        XCTAssertGreaterThan(layer.frame.maxY, bounds.maxY)
    }

    func testCustomCanvasOffsetsAdjustVirtualSlicesWithoutMovingPhysicalFrames() throws {
        let left = display("left", x: 0, y: 0, width: 2560, height: 1440, main: true)
        let right = display("right", x: 2560, y: 0, width: 2560, height: 1440, scale: 2)
        // Simulate right monitor sitting 200pt higher and 120pt further right (bezel gap) in real life.
        let offsets = ["right": DisplayCanvasOffset(x: 120, y: 200)]
        let slices = DesktopCanvasMath.computeSlices(for: [left, right], offsets: offsets)
        XCTAssertEqual(slices.count, 2)
        // Physical frames remain untouched so windows stay pinned to real screens.
        XCTAssertEqual(slices[0].display.frame, left.frame)
        XCTAssertEqual(slices[1].display.frame, right.frame)
        // Unified virtual canvas spans 0..5240 in X and 0..1640 in Y.
        XCTAssertEqual(slices[0].unifiedSizePoints.width, 5240, accuracy: 1e-6)
        XCTAssertEqual(slices[0].unifiedSizePoints.height, 1640, accuracy: 1e-6)
        // Right monitor is higher (+200y in AppKit) so its top-left Y is 0.0; left monitor sits lower down.
        XCTAssertEqual(slices[1].normalizedRectTopLeft.minY, 0.0, accuracy: 1e-6)
        XCTAssertEqual(slices[0].normalizedRectTopLeft.minY, 200.0 / 1640.0, accuracy: 1e-6)
        // Bezel gap of 120pt separates left.maxX from right.minX on the canvas.
        XCTAssertEqual(slices[1].normalizedRectTopLeft.minX - slices[0].normalizedRectTopLeft.maxX,
                       120.0 / 5240.0, accuracy: 1e-6)
    }
}
