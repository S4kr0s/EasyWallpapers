import AppKit
import AVFoundation
import ImageIO
import QuartzCore
import WebKit
import EasyWallpapersCore

func wallpaperFrame(_ rect: CGRect, in bounds: CGRect) -> CGRect {
    CGRect(x: bounds.minX + rect.minX * bounds.width, y: bounds.maxY - rect.maxY * bounds.height,
           width: rect.width * bounds.width, height: rect.height * bounds.height)
}

@MainActor
public final class StaticImageRenderer: NSView {
    private let image: CGImage, picture = CALayer()
    private var slice: DisplaySlice, fitMode: ImageFitMode

    static func decode(_ url: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw WallpaperRenderError("Could not open \(url.lastPathComponent).") }
        let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let img: CGImage? = (info?[kCGImagePropertyOrientation] as? Int ?? 1) == 1 ? CGImageSourceCreateImageAtIndex(src, 0, nil)
            : CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(info?[kCGImagePropertyPixelWidth] as? Int ?? 0, info?[kCGImagePropertyPixelHeight] as? Int ?? 0),
            ] as CFDictionary)
        guard let img else { throw WallpaperRenderError("Could not decode \(url.lastPathComponent).") }
        return img
    }

    public convenience init(frame: CGRect, url: URL, slice: DisplaySlice, fitMode: ImageFitMode) throws {
        try self.init(frame: frame, image: Self.decode(url), slice: slice, fitMode: fitMode)
    }

    init(frame: CGRect, image: CGImage, slice: DisplaySlice, fitMode: ImageFitMode) {
        (self.image, self.slice, self.fitMode) = (image, slice, fitMode)
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor; layer?.masksToBounds = true
        picture.contentsGravity = .resize; picture.minificationFilter = .trilinear; picture.magnificationFilter = .trilinear
        layer?.addSublayer(picture); placeImage()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func layout() { super.layout(); placeImage() }
    public func update(slice: DisplaySlice, fitMode: ImageFitMode) {
        guard slice != self.slice || fitMode != self.fitMode else { return }; (self.slice, self.fitMode) = (slice, fitMode); placeImage()
    }

    private func placeImage() {
        let size = CGSize(width: image.width, height: image.height), canvas = slice.unifiedSizePoints
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        guard canvas.width > 0, canvas.height > 0 else { picture.contents = nil; return }
        let p = DesktopCanvasMath.imagePlacement(imageSize: size, canvasAspect: canvas.width / canvas.height, slice: slice, fitMode: fitMode)
        let src = p.sourceRect.applying(CGAffineTransform(scaleX: size.width, y: size.height)), dst = wallpaperFrame(p.viewportRect, in: bounds)
        guard !src.isEmpty, !dst.isEmpty else { picture.contents = nil; return }
        let crop = src.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(origin: .zero, size: size))
        let xs = dst.width / src.width, ys = dst.height / src.height
        picture.contents = image.cropping(to: crop); picture.contentsScale = slice.display.backingScaleFactor
        picture.frame = CGRect(x: dst.minX + (crop.minX - src.minX) * xs, y: dst.minY + (src.maxY - crop.maxY) * ys,
                               width: crop.width * xs, height: crop.height * ys)
    }
}

@MainActor
final class WallpaperMovie {
    let player = AVQueuePlayer(); private let looper: AVPlayerLooper
    init(url: URL, isMuted: Bool, volume: Double) {
        player.isMuted = isMuted; player.volume = Float(min(1, max(0, volume))); player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
    }
    deinit { player.pause(); looper.disableLooping(); player.removeAllItems() }
}

@MainActor
public final class VideoWallpaperRenderer: NSView, PausableWallpaperView {
    let movie: WallpaperMovie; private let video: AVPlayerLayer
    private var slice: DisplaySlice, fitMode: ImageFitMode, readyObservation: NSKeyValueObservation?
    public var isMuted: Bool { get { movie.player.isMuted } set { movie.player.isMuted = newValue } }
    public var volume: Double { get { Double(movie.player.volume) } set { movie.player.volume = Float(min(1, max(0, newValue))) } }

    public convenience init(frame: CGRect, url: URL, slice: DisplaySlice, fitMode: ImageFitMode = .fill, isMuted: Bool = true, volume: Double = 0) {
        self.init(frame: frame, movie: WallpaperMovie(url: url, isMuted: isMuted, volume: volume), slice: slice, fitMode: fitMode); resume()
    }

    init(frame: CGRect, movie: WallpaperMovie, slice: DisplaySlice, fitMode: ImageFitMode) {
        (self.movie, self.slice, self.fitMode) = (movie, slice, fitMode); video = AVPlayerLayer(player: movie.player)
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor; layer?.masksToBounds = true
        video.backgroundColor = NSColor.black.cgColor; layer?.addSublayer(video)
        readyObservation = video.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.placeVideo() } }
        placeVideo()
    }

    deinit { readyObservation?.invalidate() }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public func pause() { movie.player.pause() }
    public func resume() { if movie.player.timeControlStatus == .paused { movie.player.play() } }
    public override func layout() { super.layout(); placeVideo() }
    public func update(slice: DisplaySlice, fitMode: ImageFitMode) { (self.slice, self.fitMode) = (slice, fitMode); placeVideo() }

    private func placeVideo() {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        video.videoGravity = switch fitMode { case .fill: .resizeAspectFill; case .fit, .center: .resizeAspect; case .stretch: .resize }
        video.frame = Self.layerFrame(in: bounds, slice: slice, nativeSize: fitMode == .center ? movie.player.currentItem?.presentationSize : nil)
    }

    nonisolated static func layerFrame(in bounds: CGRect, slice: DisplaySlice, nativeSize: CGSize?) -> CGRect {
        let s = slice.normalizedRectTopLeft; guard !s.isEmpty else { return .zero }
        var canvas = CGRect(x: -s.minX / s.width, y: -s.minY / s.height, width: 1 / s.width, height: 1 / s.height)
        if let sz = nativeSize, sz.width > 0, sz.height > 0, slice.unifiedPixelWidth > 0, slice.unifiedPixelHeight > 0 {
            let w = canvas.width * sz.width / CGFloat(slice.unifiedPixelWidth), h = canvas.height * sz.height / CGFloat(slice.unifiedPixelHeight)
            canvas = CGRect(x: canvas.midX - w / 2, y: canvas.midY - h / 2, width: w, height: h)
        }
        return wallpaperFrame(canvas, in: bounds)
    }
}

@MainActor
public final class WebSceneRenderer: NSView, WKNavigationDelegate, PausableWallpaperView {
    private struct Context: Encodable {
        struct Rect: Encodable { let x, y, width, height: CGFloat }
        let displayId: String; let sliceRect: Rect; let unifiedWidth, unifiedHeight: CGFloat
        let layoutMode: LayoutMode; let parameters: SceneParameters
    }

    private let webView: WKWebView, directory: URL
    private var parameters: SceneParameters, slice: DisplaySlice, layoutMode: LayoutMode, paused = false, loaded = false

    public init(frame: CGRect, url: URL, slice: DisplaySlice, layoutMode: LayoutMode, parameters: SceneParameters) {
        (self.slice, self.parameters, self.layoutMode) = (slice, parameters, layoutMode)
        directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .nonPersistent(); cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: CGRect(origin: .zero, size: frame.size), configuration: cfg)
        super.init(frame: frame)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor
        webView.underPageBackgroundColor = .black; webView.autoresizingMask = [.width, .height]; webView.navigationDelegate = self
        addSubview(webView)
        let uc = cfg.userContentController
        uc.addUserScript(WKUserScript(source: "window.easyWallpapers = \(contextJSON);\n" + Self.playbackScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        uc.addUserScript(WKUserScript(source: "const s=document.createElement('style');s.textContent='html,body{overflow:hidden!important;scrollbar-width:none!important}html{background-color:black}::-webkit-scrollbar{display:none!important}';document.head.prepend(s);",
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView.loadFileURL(url, allowingReadAccessTo: directory)
    }

    deinit {
        let wv = webView
        runOnMain { wv.navigationDelegate = nil; wv.stopLoading(); wv.configuration.userContentController.removeAllUserScripts() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public func pause() { setPaused(true) }
    public func resume() { setPaused(false) }
    public func updateParameters(_ parameters: SceneParameters) { update(slice: slice, layoutMode: layoutMode, parameters: parameters) }
    public func update(slice: DisplaySlice, layoutMode: LayoutMode, parameters: SceneParameters) {
        guard slice != self.slice || layoutMode != self.layoutMode || parameters != self.parameters else { return }
        (self.slice, self.layoutMode, self.parameters) = (slice, layoutMode, parameters); publish()
    }

    private var contextJSON: String {
        let r = slice.normalizedRectTopLeft
        let ctx = Context(displayId: slice.display.id, sliceRect: .init(x: r.minX, y: r.minY, width: r.width, height: r.height),
                          unifiedWidth: slice.unifiedSizePoints.width, unifiedHeight: slice.unifiedSizePoints.height,
                          layoutMode: layoutMode, parameters: parameters.clamped())
        return (try? JSONEncoder().encode(ctx)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private func publish() {
        guard loaded else { return }
        webView.evaluateJavaScript("Object.assign(window.easyWallpapers,\(contextJSON));window.onEasyWallpapersUpdate?.(window.easyWallpapers.parameters);", completionHandler: nil)
    }
    private func setPaused(_ value: Bool) {
        guard value != paused else { return }; paused = value
        webView.setAllMediaPlaybackSuspended(value, completionHandler: nil); if loaded { publishPause() }
    }
    private func publishPause() { webView.evaluateJavaScript("window.__easyWallpapersPause?.(\(paused));", completionHandler: nil) }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) { loaded = true; publish(); publishPause() }
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let ok = action.request.url.map { $0.isFileURL && $0.resolvingSymlinksInPath().pathComponents.starts(with: directory.pathComponents) } ?? false
        decisionHandler(ok ? .allow : .cancel)
    }

    private static let playbackScript = #"""
    (()=>{const req=requestAnimationFrame.bind(window),can=cancelAnimationFrame.bind(window),p=new Map();let z=false,q=0,a=[];
    const s=(i,f)=>{f.h=req(t=>{if(z)return;p.delete(i);f.c(t);});};
    window.requestAnimationFrame=c=>{const i=++q,f={c};p.set(i,f);if(!z)s(i,f);return i;};
    window.cancelAnimationFrame=i=>{const f=p.get(i);if(f?.h!=null)can(f.h);p.delete(i);};
    window.__easyWallpapersPause=v=>{if(z!==v){z=v;if(z){for(const f of p.values())can(f.h);a=document.getAnimations().filter(x=>x.playState==='running');a.forEach(x=>x.pause());}else{a.forEach(x=>x.play());a=[];for(const[i,f]of p)s(i,f);}}window.onEasyWallpapersPause?.(v);};})();
    """#
}
