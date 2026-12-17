import EasyKit
import EasyUpdater
import SwiftUI

@main
struct EasyWallpapersApp: App {
    @NSApplicationDelegateAdaptor(StatusItemController.self) private var controller
    @Environment(\.openSettings) private var openSettings

    init() {
        if LaunchCommands.runIfRequested() { exit(EXIT_SUCCESS) }
    }

    var body: some Scene {
        controller.showSettings = { [openSettings] in
            NSApp.activate()
            openSettings()
        }
        return Settings {
            SettingsView()
                .navigationTitle("EasyWallpapers Settings")
                .environmentObject(AppState.shared)
                .environment(\.locale, MetricFormat.appLocale)
                .onDisappear { AppState.shared.flushConfig() }
        }.windowResizability(.contentSize)
    }
}

@MainActor
private final class StatusItemController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var showSettings: (() -> Void)?
    private var item: NSStatusItem?
    private var panel: FloatingPanelController?
    private var studio: NSWindow?
    private var terminationSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminationSignal?.setEventHandler { NSApp.terminate(nil) }
        terminationSignal?.resume()

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        let button = status.button
        let image = NSImage(systemSymbolName: "sparkles.rectangle.stack", accessibilityDescription: "EasyWallpapers")
            ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "EasyWallpapers")
        image?.isTemplate = true
        button?.image = image
        button?.toolTip = "EasyWallpapers"
        button?.target = self
        button?.action = #selector(clicked)
        button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let settings: () -> Void = { [weak self] in self?.openSettingsWindow() }
        let open: () -> Void = { [weak self] in self?.openStudio() }
        panel = FloatingPanelController { [weak button] in
            MenuPanelView(openStudio: open, openSettings: settings,
                          maxBodyHeight: button?.window?.screen.map { max(0, $0.visibleFrame.height - 155) })
                .environmentObject(AppState.shared)
                .environment(\.locale, MetricFormat.appLocale)
        }
        panel?.onSettings = settings
        AppState.shared.openStudio = open
        AppState.shared.start()
        _ = AppServices.updater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Launch Services can deliver a URL before applicationDidFinishLaunching.
        AppState.shared.openStudio = { [weak self] in self?.openStudio() }
        for url in urls { AppState.shared.handleURL(url) }
    }

    func applicationWillTerminate(_ notification: Notification) { AppState.shared.shutdown() }

    @objc private func clicked() {
        guard let item, let button = item.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            panel?.close()
            item.menu = makeMenu()
            button.performClick(nil)
            item.menu = nil
        } else {
            panel?.toggle(relativeTo: button)
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func command(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        menu.addItem(AboutWindow.menuItem { AppServices.about })
        menu.addItem(AppServices.updater.makeMenuItem())
        menu.addItem(.separator())
        command(String(localized: "Open EasyWallpapers"), #selector(openStudio))
        command(AppState.shared.config.isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                #selector(togglePause))
        command(String(localized: "Settings…"), #selector(openSettingsWindow), key: ",")
        menu.addItem(Diagnostics.menuItem(fields: { AppServices.diagnosticsFields() }))
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit EasyWallpapers"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc private func togglePause() { AppState.shared.setPaused(!AppState.shared.config.isPaused) }

    @objc private func openSettingsWindow() {
        panel?.close()
        showSettings?()
    }

    @objc private func openStudio() {
        panel?.close()
        if studio == nil {
            let view = StudioWindowView().environmentObject(AppState.shared).environment(\.locale, MetricFormat.appLocale)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = "EasyWallpapers"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 1130, height: 740))
            window.center()
            window.setFrameAutosaveName("EasyWallpapersStudio")
            studio = window
        }
        NSApp.activate()
        studio?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Release the standalone preview and its display link when Studio closes.
        studio = nil
        AppState.shared.flushConfig()
    }
}
