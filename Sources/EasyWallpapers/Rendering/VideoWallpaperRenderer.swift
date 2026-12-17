import AppKit
import AVFoundation
import QuartzCore
import EasyWallpapersCore

/// Every layer showing a given movie samples one decoder and one audio timeline.
@MainActor
final class WallpaperMovie {
    let player = AVQueuePlayer()
    private let looper: AVPlayerLooper

    init(url: URL, isMuted: Bool, volume: Double) {
        player.isMuted = isMuted
        player.volume = Float(min(1, max(0, volume)))
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
    }

    deinit {
        player.pause()
        looper.disableLooping()
        player.removeAllItems()
    }
}

@MainActor
public final class VideoWallpaperRenderer: NSView {
    let movie: WallpaperMovie
    private let video: AVPlayerLayer
    private var slice: DisplaySlice
    private var fitMode: ImageFitMode
    private var readyObservation: NSKeyValueObservation?

    public var isMuted: Bool {
        get { movie.player.isMuted }
        set { movie.player.isMuted = newValue }
    }
    public var volume: Double {
        get { Double(movie.player.volume) }
        set { movie.player.volume = Float(min(1, max(0, newValue))) }
    }

    public convenience init(frame: CGRect, url: URL, slice: DisplaySlice, fitMode: ImageFitMode = .fill,
                            isMuted: Bool = true, volume: Double = 0) {
        self.init(frame: frame, movie: WallpaperMovie(url: url, isMuted: isMuted, volume: volume),
                  slice: slice, fitMode: fitMode)
        resume()
    }

    init(frame: CGRect, movie: WallpaperMovie, slice: DisplaySlice, fitMode: ImageFitMode) {
        self.movie = movie
        self.slice = slice
        self.fitMode = fitMode
        video = AVPlayerLayer(player: movie.player)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        video.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(video)
        readyObservation = video.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.placeVideo() }
        }
        placeVideo()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public func pause() { movie.player.pause() }
    public func resume() {
        if movie.player.timeControlStatus == .paused { movie.player.play() }
    }

    public func update(slice: DisplaySlice, fitMode: ImageFitMode) {
        self.slice = slice
        self.fitMode = fitMode
        placeVideo()
    }

    public override func layout() {
        super.layout()
        placeVideo()
    }

    private func placeVideo() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        switch fitMode {
        case .fill: video.videoGravity = .resizeAspectFill
        case .fit, .center: video.videoGravity = .resizeAspect
        case .stretch: video.videoGravity = .resize
        }
        let size = fitMode == .center ? movie.player.currentItem?.presentationSize : nil
        video.frame = Self.layerFrame(in: bounds, slice: slice, nativeSize: size)
    }

    /// Each masked window looks into the same virtual AVPlayerLayer.
    nonisolated static func layerFrame(in bounds: CGRect, slice: DisplaySlice, nativeSize: CGSize?) -> CGRect {
        let screen = slice.normalizedRectTopLeft
        guard !screen.isEmpty else { return .zero }
        var canvas = CGRect(x: -screen.minX / screen.width, y: -screen.minY / screen.height,
                            width: 1 / screen.width, height: 1 / screen.height)
        if let size = nativeSize, size.width > 0, size.height > 0,
           slice.unifiedPixelWidth > 0, slice.unifiedPixelHeight > 0 {
            let w = canvas.width * size.width / CGFloat(slice.unifiedPixelWidth)
            let h = canvas.height * size.height / CGFloat(slice.unifiedPixelHeight)
            canvas = CGRect(x: canvas.midX - w/2, y: canvas.midY - h/2, width: w, height: h)
        }
        return wallpaperFrame(canvas, in: bounds)
    }
}
