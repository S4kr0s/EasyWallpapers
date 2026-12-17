import AppKit
import EasyKit
import EasyUpdater
import EasyWallpapersCore
import Metal

@MainActor
enum AppServices {
    static let repository = URL(string: "https://github.com/S4kr0s/EasyWallpapers")!
    // Only the GUI asks for the updater. Collecting diagnostics never starts Sparkle.
    private static var runningUpdater: AppUpdater?
    static let updater: AppUpdater = {
        let service = AppUpdater()
        runningUpdater = service
        return service
    }()

    static var about: AboutInfo {
        AboutInfo(license: "GPL-3.0", repository: repository, diagnosticsFields: { diagnosticsFields() })
    }

    static func showAbout() {
        NSApp.activate()
        AboutWindow.show(about)
    }

    static func diagnosticsFields(state: AppState? = nil) -> [DiagnosticsField] {
        let state = state ?? .shared
        let config = state.config
        let updates: String
        if let service = runningUpdater, service.isAvailable {
            updates = service.automaticallyChecksForUpdates ? "automatic" : "manual"
        } else {
            updates = runningUpdater == nil ? "not started" : "not set up"
        }
        var fields = [
            DiagnosticsField("Updates", updates),
            DiagnosticsField("Metal GPU", MTLCreateSystemDefaultDevice()?.name ?? "unavailable"),
            DiagnosticsField("Displays", String(state.displays.count)),
            DiagnosticsField("Layout", config.layoutMode.rawValue),
            DiagnosticsField("Target FPS", String(config.targetFPS.rawValue)),
            DiagnosticsField("Playback", config.enabled ? (state.pauseReason ?? (config.isPaused ? "Paused" : "Live")) : "Off"),
            DiagnosticsField("IPC", state.ipcRunning ? "listening" : (config.ipcEnabled ? "unavailable" : "disabled")),
            DiagnosticsField("Custom wallpapers", String(state.wallpapers.filter { !$0.isBuiltIn }.count))
        ]
        func describe(_ id: String) -> String {
            guard let item = state.wallpapers.first(where: { $0.id == id }) else { return "missing" }
            return "\(item.id) (\(item.kind.rawValue))"
        }
        fields.append(DiagnosticsField("Wallpaper", describe(config.activeWallpaperID)))
        for (index, display) in state.displays.enumerated() {
            let pixels = "\(display.pixelWidth) × \(display.pixelHeight) @ \(display.backingScaleFactor)x"
            fields.append(DiagnosticsField("Display \(index + 1)", pixels + ", " + describe(config.resolvedWallpaperID(for: display.id))))
        }
        return fields
    }
}
