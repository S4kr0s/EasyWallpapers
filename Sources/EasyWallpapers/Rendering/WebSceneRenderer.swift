import AppKit
import WebKit
import EasyWallpapersCore

@MainActor
public final class WebSceneRenderer: NSView, WKNavigationDelegate {
    private struct Context: Encodable {
        struct Rect: Encodable {
            let x, y, width, height: CGFloat
        }
        let displayId: String
        let sliceRect: Rect
        let unifiedWidth, unifiedHeight: CGFloat
        let layoutMode: LayoutMode
        let parameters: SceneParameters
    }

    private let webView: WKWebView
    private let directory: URL
    private var parameters: SceneParameters
    private var slice: DisplaySlice
    private var layoutMode: LayoutMode
    private var paused = false
    private var loaded = false

    public init(frame: CGRect, url: URL, slice: DisplaySlice, layoutMode: LayoutMode, parameters: SceneParameters) {
        self.slice = slice
        self.parameters = parameters
        self.layoutMode = layoutMode
        directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: CGRect(origin: .zero, size: frame.size), configuration: config)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        webView.underPageBackgroundColor = .black
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        addSubview(webView)

        let controller = config.userContentController
        controller.addUserScript(WKUserScript(
            source: "window.easyWallpapers = \(contextJSON);\n" + Self.playbackScript,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: #"""
            const style = document.createElement('style');
            style.textContent = 'html,body{overflow:hidden!important;scrollbar-width:none!important}html{background-color:black}::-webkit-scrollbar{display:none!important}';
            document.head.prepend(style);
            """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView.loadFileURL(url, allowingReadAccessTo: directory)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public func update(slice: DisplaySlice, layoutMode: LayoutMode, parameters: SceneParameters) {
        guard slice != self.slice || layoutMode != self.layoutMode || parameters != self.parameters else { return }
        self.slice = slice
        self.layoutMode = layoutMode
        self.parameters = parameters
        publish()
    }

    public func updateParameters(_ parameters: SceneParameters) {
        update(slice: slice, layoutMode: layoutMode, parameters: parameters)
    }

    public func pause() { setPaused(true) }
    public func resume() { setPaused(false) }

    private var contextJSON: String {
        let r = slice.normalizedRectTopLeft
        let context = Context(displayId: slice.display.id,
                              sliceRect: Context.Rect(x: r.minX, y: r.minY, width: r.width, height: r.height),
                              unifiedWidth: slice.unifiedSizePoints.width, unifiedHeight: slice.unifiedSizePoints.height,
                              layoutMode: layoutMode, parameters: parameters.clamped())
        guard let data = try? JSONEncoder().encode(context) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func publish() {
        guard loaded else { return }
        webView.evaluateJavaScript("""
            Object.assign(window.easyWallpapers, \(contextJSON));
            window.onEasyWallpapersUpdate?.(window.easyWallpapers.parameters);
            """, completionHandler: nil)
    }

    private func setPaused(_ value: Bool) {
        guard value != paused else { return }
        paused = value
        webView.setAllMediaPlaybackSuspended(value, completionHandler: nil)
        if loaded { publishPause() }
    }

    private func publishPause() {
        webView.evaluateJavaScript("window.__easyWallpapersPause?.(\(paused));", completionHandler: nil)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        publish()
        publishPause()
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Keep the main document and its access to local files inside the imported scene.
        guard let url = action.request.url, url.isFileURL,
              url.resolvingSymlinksInPath().pathComponents.starts(with: directory.pathComponents) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // Suspend animation loops even if a scene does not implement the optional
    // callback. Keep cancellation handles valid while frames are parked.
    private static let playbackScript = #"""
    (() => {
        const request = window.requestAnimationFrame.bind(window);
        const cancel = window.cancelAnimationFrame.bind(window);
        const pending = new Map();
        let paused = false, sequence = 0, animations = [];
        function schedule(id, frame) {
            frame.handle = request(time => {
                if (paused) return;
                pending.delete(id);
                frame.callback(time);
            });
        }
        window.requestAnimationFrame = callback => {
            const id = ++sequence, frame = {callback};
            pending.set(id, frame);
            if (!paused) schedule(id, frame);
            return id;
        };
        window.cancelAnimationFrame = id => {
            const frame = pending.get(id);
            if (frame?.handle != null) cancel(frame.handle);
            pending.delete(id);
        };
        window.__easyWallpapersPause = value => {
            if (paused !== value) {
                paused = value;
                if (paused) {
                    for (const frame of pending.values()) cancel(frame.handle);
                    animations = document.getAnimations().filter(a => a.playState === 'running');
                    animations.forEach(a => a.pause());
                } else {
                    animations.forEach(a => a.play());
                    animations = [];
                    for (const [id, frame] of pending) schedule(id, frame);
                }
            }
            window.onEasyWallpapersPause?.(value);
        };
    })();
    """#
}
