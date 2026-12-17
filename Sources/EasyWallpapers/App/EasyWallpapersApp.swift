import AppKit
import EasyKit
import EasyUpdater
import EasyWallpapersCore
import Metal
import SwiftUI

@main
struct EasyWallpapersApp: App {
    @NSApplicationDelegateAdaptor(StatusItemController.self) private var controller
    @Environment(\.openSettings) private var openSettings
    init() { if LaunchCommands.runIfRequested() { exit(EXIT_SUCCESS) } }

    var body: some Scene {
        controller.showSettings = { [openSettings] in NSApp.activate(); openSettings() }
        return Settings {
            SettingsView().navigationTitle("EasyWallpapers Settings")
                .environmentObject(AppState.shared).environment(\.locale, MetricFormat.appLocale)
                .onDisappear { AppState.shared.flushConfig() }
        }.windowResizability(.contentSize)
    }
}

@MainActor
private final class StatusItemController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var showSettings: (() -> Void)?
    private var item: NSStatusItem?, panel: FloatingPanelController?, studio: NSWindow?, terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminationSignal?.setEventHandler { NSApp.terminate(nil) }; terminationSignal?.resume()

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item = status
        let button = status.button
        let image = NSImage(systemSymbolName: "sparkles.rectangle.stack", accessibilityDescription: "EasyWallpapers")
            ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "EasyWallpapers")
        image?.isTemplate = true; button?.image = image; button?.toolTip = "EasyWallpapers"
        button?.target = self; button?.action = #selector(clicked); button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let settings: () -> Void = { [weak self] in self?.openSettingsWindow() }, open: () -> Void = { [weak self] in self?.openStudio() }
        panel = FloatingPanelController { [weak button] in
            MenuPanelView(openStudio: open, openSettings: settings, maxBodyHeight: button?.window?.screen.map { max(0, $0.visibleFrame.height - 155) })
                .environmentObject(AppState.shared).environment(\.locale, MetricFormat.appLocale)
        }
        panel?.onSettings = settings; AppState.shared.openStudio = open; AppState.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { _ = AppServices.updater }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.openStudio = { [weak self] in self?.openStudio() }; urls.forEach(AppState.shared.handleURL)
    }
    func applicationWillTerminate(_ notification: Notification) { AppState.shared.shutdown() }

    @objc private func clicked() {
        guard let item, let button = item.button else { return }
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            panel?.close(); item.menu = makeMenu(); button.performClick(nil); item.menu = nil
        } else { panel?.toggle(relativeTo: button) }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func cmd(_ title: String, _ action: Selector, key: String = "") { menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self }
        menu.addItem(AboutWindow.menuItem { AppServices.about }); menu.addItem(AppServices.updater.makeMenuItem()); menu.addItem(.separator())
        cmd(String(localized: "Open EasyWallpapers"), #selector(openStudio))
        cmd(AppState.shared.config.isPaused ? String(localized: "Resume") : String(localized: "Pause"), #selector(togglePause))
        cmd(String(localized: "Settings…"), #selector(openSettingsWindow), key: ",")
        menu.addItem(Diagnostics.menuItem(fields: { AppServices.diagnosticsFields() })); menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit EasyWallpapers"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc private func togglePause() { AppState.shared.setPaused(!AppState.shared.config.isPaused) }
    @objc private func openSettingsWindow() { panel?.close(); showSettings?() }

    @objc private func openStudio() {
        panel?.close()
        if studio == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: StudioWindowView().environmentObject(AppState.shared).environment(\.locale, MetricFormat.appLocale)))
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.title = "EasyWallpapers"; w.isReleasedWhenClosed = false
            w.delegate = self; w.setContentSize(NSSize(width: 1130, height: 740)); w.center(); w.setFrameAutosaveName("EasyWallpapersStudio"); studio = w
        }
        NSApp.activate(); studio?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { studio?.contentViewController = nil; studio = nil; AppState.shared.flushConfig() }
}

@MainActor
enum AppServices {
    static let repository = URL(string: "https://github.com/S4kr0s/EasyWallpapers") ?? URL(fileURLWithPath: "/")
    private static var runningUpdater: AppUpdater?
    static let updater: AppUpdater = { let s = AppUpdater(); runningUpdater = s; return s }()
    static var about: AboutInfo { AboutInfo(license: "GPL-3.0", repository: repository, diagnosticsFields: { diagnosticsFields() }) }
    static func showAbout() { NSApp.activate(); AboutWindow.show(about) }

    static func diagnosticsFields(state: AppState? = nil) -> [DiagnosticsField] {
        let s = state ?? .shared, c = s.config
        let updates = runningUpdater.map { $0.isAvailable ? ($0.automaticallyChecksForUpdates ? "automatic" : "manual") : "not set up" } ?? "not started"
        func desc(_ id: String) -> String { s.wallpapers.first { $0.id == id }.map { "\($0.id) (\($0.kind.rawValue))" } ?? "missing" }
        return [
            DiagnosticsField("Updates", updates), DiagnosticsField("Metal GPU", MTLCreateSystemDefaultDevice()?.name ?? "unavailable"),
            DiagnosticsField("Displays", String(s.displays.count)), DiagnosticsField("Layout", c.layoutMode.rawValue),
            DiagnosticsField("Target FPS", String(c.targetFPS.rawValue)),
            DiagnosticsField("Playback", c.enabled ? (s.pauseReason ?? (c.isPaused ? "Paused" : "Live")) : "Off"),
            DiagnosticsField("IPC", s.ipcRunning ? "listening" : (c.ipcEnabled ? "unavailable" : "disabled")),
            DiagnosticsField("Custom wallpapers", String(s.wallpapers.filter { !$0.isBuiltIn }.count)), DiagnosticsField("Wallpaper", desc(c.activeWallpaperID)),
        ] + s.displays.enumerated().map { i, d in
            DiagnosticsField("Display \(i + 1)", "\(d.pixelWidth) × \(d.pixelHeight) @ \(d.backingScaleFactor)x, \(desc(c.resolvedWallpaperID(for: d.id)))")
        }
    }
}

@MainActor
enum LaunchCommands {
    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        if arguments.contains("--localization") { print(localizationReport()); return true }
        if arguments.contains("--diagnose") { print(report()); return true }
        guard let idx = arguments.firstIndex(of: "--render-snapshot") else { return false }
        do { let job = try snapshot(arguments.suffix(from: idx + 1)); try job.render(); print(job.output.path); return true }
        catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(EXIT_FAILURE) }
    }

    static func localizationReport() -> String {
        let cr = Bundle.main.localizedInfoDictionary?["NSHumanReadableCopyright"] as? String
        return [("language", Bundle.main.preferredLocalizations.first ?? "?"), ("easykit", EasyLanguage.current), ("copyright", cr ?? "?"),
                ("Library", String(localized: "Library")), ("Displays", String(localized: "Displays")),
                ("Settings…", String(localized: "Settings…")), ("Check for Updates…", String(localized: "Check for Updates…"))]
            .map { "\($0.0)\t\($0.1)" }.joined(separator: "\n")
    }

    static func report() -> String {
        let dirs = AppDirectories(), displays = AppKitDisplayProvider.displays(), slices = DesktopCanvasMath.computeSlices(for: displays)
        var lines = [AppVersion.current.nameAndVersion, "Metal GPU: \(MTLCreateSystemDefaultDevice()?.name ?? "unavailable")", "Displays: \(displays.count)"]
        if let c = slices.first { lines.append("Canvas: \(c.unifiedPixelWidth) × \(c.unifiedPixelHeight) px") }
        lines += slices.map { s in let d = s.display; return "\(d.name): \(d.pixelWidth) × \(d.pixelHeight) @ \(d.backingScaleFactor)x, \(d.refreshRateHz) Hz, slice: \(s.normalizedRectTopLeft)" }
        do { let c = try ConfigStore(directories: dirs).load()
             lines.append("Config: enabled=\(c.enabled) paused=\(c.isPaused) layout=\(c.layoutMode.rawValue) wallpaper=\(c.activeWallpaperID) fps=\(c.targetFPS.rawValue) ipc=\(c.ipcEnabled)")
        } catch { lines.append("Config: \(error.localizedDescription)") }
        return (lines + ["Wallpapers: \(WallpaperLibrary(directories: dirs).allWallpapers().count)", "Socket: \(dirs.socketFileURL.path)"]).joined(separator: "\n")
    }

    private static func snapshot(_ arguments: ArraySlice<String>) throws -> SnapshotJob {
        var args = arguments
        let invalid = WallpaperRenderError("Expected --render-snapshot OUTPUT [--wallpaper ID] [--width W] [--height H] [--time T] [--slice x,y,w,h] [--canvas-w W] [--canvas-h H]")
        guard let path = args.popFirst(), !path.hasPrefix("--") else { throw invalid }
        var req = IPCRequest(action: .exportSnapshot, outputPath: path), slice = CGRect(x: 0, y: 0, width: 1, height: 1), cw: Double?, ch: Double?
        while let key = args.popFirst() {
            guard let val = args.popFirst(), !val.hasPrefix("--") else { throw invalid }
            func num<T: LosslessStringConvertible>() throws -> T { guard let n = T(val) else { throw invalid }; return n }
            switch key {
            case "--wallpaper": req.wallpaperID = val; case "--width": req.width = try num() as Int; case "--height": req.height = try num() as Int
            case "--time": req.time = try num() as Double; case "--canvas-w": cw = try num() as Double; case "--canvas-h": ch = try num() as Double
            case "--slice":
                let p = try val.components(separatedBy: ",").map { s -> Double in guard let n = Double(s), n.isFinite else { throw invalid }; return n }
                guard p.count == 4, p[2] > 0, p[3] > 0 else { throw invalid }; slice = CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
            default: throw invalid
            }
        }
        let cfg = try ConfigStore().load(), lib = WallpaperLibrary()
        guard let item = lib.wallpaper(id: req.wallpaperID ?? cfg.activeWallpaperID) else { throw WallpaperLibraryError.notFound }
        var job = try SnapshotJob(req, item: item, config: cfg, library: lib)
        job.slice = slice; job.canvas = CGSize(width: cw ?? Double(job.width) / slice.width, height: ch ?? Double(job.height) / slice.height); return job
    }
}

struct SnapshotJob: Sendable {
    let output: URL; let item: WallpaperItem; let library: WallpaperLibrary; let parameters: SceneParameters
    let width, height: Int; let time: Double; var slice = CGRect(x: 0, y: 0, width: 1, height: 1), canvas: CGSize?

    init(_ req: IPCRequest, item: WallpaperItem, config: AppConfig, library: WallpaperLibrary) throws {
        guard let path = req.outputPath, !path.isEmpty, !path.utf8.contains(0) else { throw WallpaperRenderError("Missing PNG output path.") }
        output = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        (self.item, self.library, parameters, width, height, time) = (item, library, config.resolvedParameters(for: item), req.width ?? 3840, req.height ?? 2160, req.time ?? 0)
    }

    func render() throws {
        guard item.kind == .builtinScene || item.kind == .metalShader else { throw WallpaperRenderError("Snapshots require a built-in scene or Metal shader.") }
        try MetalSnapshotRenderer.renderSnapshot(scene: item.builtinScene, customShaderSource: library.shaderSource(for: item),
                                                 parameters: parameters, width: width, height: height, time: time, sliceRect: slice, unifiedResolution: canvas, to: output)
    }
}

extension WallpaperLibrary {
    func shaderSource(for item: WallpaperItem) throws -> String? {
        guard item.kind == .metalShader else { return nil }
        guard let url = resolveAssetURL(for: item) else { throw WallpaperLibraryError.invalidSource }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
