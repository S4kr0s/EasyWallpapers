import AppKit
import ImageIO
import QuartzCore
import EasyWallpapersCore

/// Convert a top-left unit rectangle to an unflipped AppKit layer frame.
func wallpaperFrame(_ rect: CGRect, in bounds: CGRect) -> CGRect {
    CGRect(x: bounds.minX + rect.minX * bounds.width, y: bounds.maxY - rect.maxY * bounds.height,
           width: rect.width * bounds.width, height: rect.height * bounds.height)
}

@MainActor
public final class StaticImageRenderer: NSView {
    private let image: CGImage
    private let picture = CALayer()
    private var slice: DisplaySlice
    private var fitMode: ImageFitMode

    static func decode(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw WallpaperRenderError("Could not open \(url.lastPathComponent).")
        }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = info?[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation == 1 {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            // Apply EXIF rotations and reflections while retaining all source pixels.
            let longestEdge = max(info?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                                  info?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longestEdge
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let image else { throw WallpaperRenderError("Could not decode \(url.lastPathComponent).") }
        return image
    }

    public convenience init(frame: CGRect, url: URL, slice: DisplaySlice, fitMode: ImageFitMode) throws {
        try self.init(frame: frame, image: Self.decode(url), slice: slice, fitMode: fitMode)
    }

    init(frame: CGRect, image: CGImage, slice: DisplaySlice, fitMode: ImageFitMode) {
        self.image = image
        self.slice = slice
        self.fitMode = fitMode
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        picture.contentsGravity = .resize
        picture.minificationFilter = .trilinear
        picture.magnificationFilter = .trilinear
        layer?.addSublayer(picture)
        placeImage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public func update(slice: DisplaySlice, fitMode: ImageFitMode) {
        guard slice != self.slice || fitMode != self.fitMode else { return }
        self.slice = slice
        self.fitMode = fitMode
        placeImage()
    }

    public override func layout() {
        super.layout()
        placeImage()
    }

    private func placeImage() {
        let size = CGSize(width: image.width, height: image.height)
        let canvas = slice.unifiedSizePoints
        let placement = DesktopCanvasMath.imagePlacement(
            imageSize: size, canvasAspect: canvas.width / canvas.height, slice: slice, fitMode: fitMode)
        let src = placement.sourceRect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
        let dst = wallpaperFrame(placement.viewportRect, in: bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard !src.isEmpty, !dst.isEmpty else { picture.contents = nil; return }

        // Include neighboring texels at the bezel for filtering. Preserve the
        // fractional source edges in the layer frame after integral CGImage cropping.
        let crop = src.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(origin: .zero, size: size))
        let xScale = dst.width / src.width, yScale = dst.height / src.height
        picture.contents = image.cropping(to: crop)
        picture.contentsScale = slice.display.backingScaleFactor
        picture.frame = CGRect(x: dst.minX + (crop.minX - src.minX) * xScale,
                               y: dst.minY + (src.maxY - crop.maxY) * yScale,
                               width: crop.width * xScale, height: crop.height * yScale)
    }
}
