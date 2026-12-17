import Foundation

/// A display's share of the logical desktop and the resolution of a shared render target.
public struct DisplaySlice: Equatable, Sendable {
    public let display: DisplayDescriptor
    /// Unit coordinates, measured right and down from the upper-left corner of the desktop.
    public let normalizedRectTopLeft: CGRect
    public let unifiedBoundsAppKit: CGRect
    public let unifiedSizePoints: CGSize
    public let unifiedPixelWidth: Int
    public let unifiedPixelHeight: Int

    public init(
        display: DisplayDescriptor, normalizedRectTopLeft: CGRect, unifiedBoundsAppKit: CGRect,
        unifiedSizePoints: CGSize, unifiedPixelWidth: Int, unifiedPixelHeight: Int
    ) {
        self.display = display
        self.normalizedRectTopLeft = normalizedRectTopLeft
        self.unifiedBoundsAppKit = unifiedBoundsAppKit
        self.unifiedSizePoints = unifiedSizePoints
        self.unifiedPixelWidth = unifiedPixelWidth
        self.unifiedPixelHeight = unifiedPixelHeight
    }
}

/// Both rectangles use normalized top-left coordinates. Clear the rest of the
/// viewport to the letterbox color. An empty pair means no image is visible.
public struct ImagePlacement: Equatable, Sendable {
    /// Source UVs relative to the original image.
    public let sourceRect: CGRect
    /// Destination relative to this display, independent of its backing scale.
    public let viewportRect: CGRect
}

public enum DesktopCanvasMath {
    /// Use points for geometry, including gaps and offsets between displays. Render
    /// at the highest backing scale so the densest screen retains its full resolution.
    /// Optional per-display offsets adjust only the virtual wallpaper canvas without
    /// altering each display's physical macOS screen frame.
    public static func computeSlices(
        for displays: [DisplayDescriptor],
        offsets: [String: DisplayCanvasOffset] = [:]
    ) -> [DisplaySlice] {
        let frames: [(DisplayDescriptor, CGRect)] = displays.map { display in
            let offset = offsets[display.id]?.clamped() ?? DisplayCanvasOffset()
            return (display, display.frame.offsetBy(dx: offset.x, dy: offset.y))
        }
        let bounds = frames.reduce(CGRect.null) { $0.union($1.1) }
        let scale = displays.map(\.backingScaleFactor).max() ?? 1
        guard !bounds.isEmpty, scale > 0,
              let width = Int(exactly: (bounds.width * scale).rounded(.up)),
              let height = Int(exactly: (bounds.height * scale).rounded(.up)) else { return [] }

        return frames.map { display, frame in
            // Subtract the screen's *upper* edge from the desktop's upper edge.
            // Thus the top row starts at zero and the bottom row ends at one.
            let rect = CGRect(
                x: (frame.minX - bounds.minX) / bounds.width,
                y: (bounds.maxY - frame.maxY) / bounds.height,
                width: frame.width / bounds.width, height: frame.height / bounds.height
            )
            return DisplaySlice(
                display: display, normalizedRectTopLeft: rect, unifiedBoundsAppKit: bounds,
                unifiedSizePoints: bounds.size, unifiedPixelWidth: width, unifiedPixelHeight: height
            )
        }
    }

    /// The visible portion of the image. For letterboxing, use imagePlacement to
    /// obtain the corresponding destination as well.
    public static func imageCropRect(
        imageSize: CGSize, canvasAspect: Double, slice: DisplaySlice, fitMode: ImageFitMode
    ) -> CGRect {
        imagePlacement(imageSize: imageSize, canvasAspect: canvasAspect, slice: slice,
                       fitMode: fitMode).sourceRect
    }

    /// Place the image once on the unified canvas, then intersect with this screen.
    /// Center mode uses one source pixel per unified render pixel at native size.
    public static func imagePlacement(
        imageSize: CGSize, canvasAspect: Double, slice: DisplaySlice, fitMode: ImageFitMode
    ) -> ImagePlacement {
        let empty = ImagePlacement(sourceRect: .zero, viewportRect: .zero)
        let screen = slice.normalizedRectTopLeft
        guard !screen.isEmpty, imageSize.width > 0, imageSize.height > 0,
              imageSize.width.isFinite, imageSize.height.isFinite,
              canvasAspect.isFinite, canvasAspect > 0 else { return empty }

        let ratio = (imageSize.width / imageSize.height) / canvasAspect
        let size: CGSize
        switch fitMode {
        case .fill:
            size = CGSize(width: max(1, ratio), height: max(1, 1 / ratio))
        case .fit:
            size = CGSize(width: min(1, ratio), height: min(1, 1 / ratio))
        case .stretch:
            size = CGSize(width: 1, height: 1)
        case .center:
            guard slice.unifiedPixelWidth > 0, slice.unifiedPixelHeight > 0 else { return empty }
            size = CGSize(width: imageSize.width / CGFloat(slice.unifiedPixelWidth),
                          height: imageSize.height / CGFloat(slice.unifiedPixelHeight))
        }
        let image = CGRect(x: (1 - size.width) / 2, y: (1 - size.height) / 2,
                           width: size.width, height: size.height)
        let visible = image.intersection(screen)
        // Edges computed independently (e.g. a centered third and the right
        // display's 2/3 origin) can overlap by a rounding error at the bezel.
        let tolerance = 4 * CGFloat.ulpOfOne
        guard !visible.isEmpty, visible.width > tolerance, visible.height > tolerance else { return empty }

        func relative(to rect: CGRect) -> CGRect {
            CGRect(x: (visible.minX - rect.minX) / rect.width,
                   y: (visible.minY - rect.minY) / rect.height,
                   width: visible.width / rect.width, height: visible.height / rect.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return ImagePlacement(sourceRect: relative(to: image), viewportRect: relative(to: screen))
    }
}
