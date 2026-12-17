import EasyWallpapersCore
import ImageIO
import UniformTypeIdentifiers
import XCTest

extension XCTestCase {
    func temporaryDirectories() throws -> AppDirectories {
        // Keep the address well below Darwin's 104-byte sun_path, even on CI.
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("ew-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return AppDirectories(baseDirectory: root)
    }
}

func display(_ id: String, x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 2560, height: CGFloat = 1440,
             scale: CGFloat = 1, main: Bool = false) -> DisplayDescriptor {
    DisplayDescriptor(id: id, cgDisplayID: main ? 1 : 2, name: id,
                      frame: CGRect(x: x, y: y, width: width, height: height),
                      pixelWidth: Int(width * scale), pixelHeight: Int(height * scale),
                      backingScaleFactor: scale, refreshRateHz: 60, isMain: main)
}

/// Red at the top and blue at the bottom, so a flipped crop is observable.
@discardableResult
func makePNG(in directory: URL, width: Int = 37, height: Int = 22) throws -> URL {
    let url = directory.appendingPathComponent("test.PNG")
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for (row, color) in [CGColor(red: 0, green: 0, blue: 1, alpha: 1),
                         CGColor(red: 1, green: 0, blue: 0, alpha: 1)].enumerated() {
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: row * height / 2, width: width, height: height / 2))
    }
    let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(output))
    return url
}

struct Bitmap {
    let width: Int
    let height: Int
    let pixels: [SIMD4<UInt8>]

    init(png url: URL) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        try self.init(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
    }

    init(_ image: CGImage) throws {
        let w = image.width, h = image.height
        width = w
        height = h
        var rgba = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: 4 * w, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        pixels = rgba
    }

    subscript(x: Int, y: Int) -> SIMD4<UInt8> { pixels[y * width + x] }
}
