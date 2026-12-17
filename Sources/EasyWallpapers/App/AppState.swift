import AppKit
import Combine
import EasyKit
import EasyWallpapersCore
import OSLog
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    let directories: AppDirectories, library: WallpaperLibrary
    private let store: ConfigStore, displayProvider: @MainActor () -> [DisplayDescriptor]
    private var desktopManager: DesktopWindowManager?, server: IPCServer?, saveTask: Task<Void, Never>?
    private var dirty = false, configReadError: Error?, libraryReadError: Error?
    var openStudio: (() -> Void)?

    @Published private(set) var config: AppConfig
    @Published private(set) var wallpapers: [WallpaperItem]
    @Published private(set) var displays: [DisplayDescriptor] = []
    @Published private(set) var slices: [DisplaySlice] = []
    @Published private(set) var pauseReason: String?
    @Published private(set) var animatingDisplayCount = 0
    @Published private(set) var ipcRunning = false
    @Published private(set) var launchAtLogin = false
    @Published var lastError: String?
    @Published var selectedWallpaperID: String

    init(directories: AppDirectories = .init(),
         displayProvider: @escaping @MainActor () -> [DisplayDescriptor] = { AppKitDisplayProvider.displays() }) {
        (self.displayProvider, self.directories) = (displayProvider, directories)
        store = ConfigStore(directories: directories); library = WallpaperLibrary(directories: directories)
        let initial: AppConfig
        do { initial = try store.load() }
        catch { initial = AppConfig(enabled: false, ipcEnabled: false); configReadError = error; lastError = error.localizedDescription }
        config = initial
        do { wallpapers = try WallpaperItem.builtInWallpapers + library.importedWallpapers() }
        catch { wallpapers = WallpaperItem.builtInWallpapers; libraryReadError = error; lastError = error.localizedDescription }
        selectedWallpaperID = initial.activeWallpaperID; updateDisplays(displayProvider())
    }

    func start() {
        guard desktopManager == nil else { return }
        let manager = DesktopWindowManager(displayProvider: displayProvider)
        manager.onPauseReasonChange = { [weak self] in self?.pauseReason = $0 }
        manager.onPlaybackStateChange = { [weak self, weak manager] in
            guard let self, let manager else { return }
            self.pauseReason = manager.currentPauseReason; self.animatingDisplayCount = manager.animatingDisplayCount
        }
        manager.onDisplaysChanged = { [weak self] in self?.updateDisplays($0) }
        desktopManager = manager
        if displays.isEmpty { updateDisplays(displayProvider()) }
        render(); syncIPC(); refreshLaunchAtLogin()
        Diagnostics.logger.notice("Started with \(self.displays.count, privacy: .public) displays")
    }

    func shutdown() {
        server?.stop(); server = nil; ipcRunning = false; desktopManager?.stopAll(); desktopManager = nil
        pauseReason = nil; animatingDisplayCount = 0; flushConfig(); Diagnostics.logger.notice("Stopped wallpapers")
    }

    func refreshLaunchAtLogin() {
        Task { launchAtLogin = await Task.detached(priority: .utility) { SMAppService.mainApp.status == .enabled }.value }
    }

    private func syncIPC() {
        guard desktopManager != nil else { return }
        guard config.ipcEnabled else { server?.stop(); server = nil; ipcRunning = false; return }
        guard server == nil else { return }
        let listener = IPCServer(socketURL: directories.socketFileURL) { [weak self] req in
            guard let self, !Task.isCancelled else { return .failure("Server stopped.") }; return await self.handleIPC(req)
        }
        do { try listener.start(); server = listener; ipcRunning = true; Diagnostics.logger.notice("IPC listening") }
        catch { lastError = error.localizedDescription; Diagnostics.logger.error("IPC start failed: \((error as NSError).code, privacy: .public)") }
    }

    private func updateDisplays(_ screens: [DisplayDescriptor]) {
        displays = screens; slices = DesktopCanvasMath.computeSlices(for: screens, offsets: config.displayCanvasOffsets)
    }
    func refreshDisplays() { updateDisplays(displayProvider()); render() }

    private func render() {
        guard let desktopManager else { return }
        desktopManager.apply(config: config, library: library, displays: displays, wallpapers: wallpapers)
        pauseReason = desktopManager.currentPauseReason; animatingDisplayCount = desktopManager.animatingDisplayCount
        if let msg = desktopManager.lastRenderError { lastError = msg }
    }

    func reloadLibrary() { do { try readLibrary() } catch { lastError = error.localizedDescription } }

    private func readLibrary(reloadingConfig: Bool = false) throws {
        let items = try WallpaperItem.builtInWallpapers + library.importedWallpapers()
        if reloadingConfig {
            let restored = try store.load()
            if lastError == configReadError?.localizedDescription { lastError = nil }
            configReadError = nil; dirty = false; config = restored; selectedWallpaperID = restored.activeWallpaperID
            slices = DesktopCanvasMath.computeSlices(for: displays, offsets: restored.displayCanvasOffsets)
        }
        if lastError == libraryReadError?.localizedDescription { lastError = nil }
        libraryReadError = nil; wallpapers = items
        if !wallpapers.contains(where: { $0.id == selectedWallpaperID }) {
            selectedWallpaperID = wallpapers.first { $0.id == config.activeWallpaperID }?.id ?? AppConfig().activeWallpaperID
        }
        render()
    }

    private func save() throws {
        saveTask?.cancel(); saveTask = nil; guard dirty else { return }
        if let configReadError { throw configReadError }
        try store.save(config); dirty = false
    }
    func flushConfig() { do { try save() } catch { lastError = error.localizedDescription } }

    private func scheduleSave() {
        dirty = true; guard saveTask == nil else { return }
        saveTask = Task { [weak self] in do { try await Task.sleep(for: .milliseconds(300)) } catch { return }; self?.flushConfig() }
    }

    func changeConfig(_ edit: (inout AppConfig) -> Void) {
        var next = config; edit(&next); guard next != config else { return }
        let ipcChanged = next.ipcEnabled != config.ipcEnabled
        config = next; slices = DesktopCanvasMath.computeSlices(for: displays, offsets: next.displayCanvasOffsets)
        dirty = true; flushConfig(); if ipcChanged { syncIPC() }; render()
    }

    func setEnabled(_ enabled: Bool) { changeConfig { $0.enabled = enabled } }
    func setPaused(_ paused: Bool) { changeConfig { $0.isPaused = paused } }
    func setLayoutMode(_ mode: LayoutMode) { changeConfig { $0.layoutMode = mode } }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { lastError = error.localizedDescription }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func wallpaper(_ id: String) -> WallpaperItem? { wallpapers.first { $0.id == id } }
    func isActive(_ id: String) -> Bool {
        guard config.layoutMode == .perDisplay, !displays.isEmpty else { return config.activeWallpaperID == id }
        return displays.contains { config.resolvedWallpaperID(for: $0.id) == id }
    }

    @discardableResult
    func selectWallpaper(_ id: String, displayID: String? = nil, layoutMode: LayoutMode? = nil, fitMode: ImageFitMode? = nil) -> Bool {
        guard wallpaper(id) != nil else { return false }
        var next = config
        guard next.selectWallpaper(id, displayID: displayID, layout: layoutMode, fit: fitMode, displays: displays) else { return false }
        selectedWallpaperID = id; changeConfig { $0 = next }
        Diagnostics.logger.notice("Selected wallpaper in \(self.config.layoutMode.rawValue, privacy: .public) mode"); return true
    }

    func updateSceneParameters(_ parameters: SceneParameters, for id: String) {
        guard wallpaper(id) != nil else { return }
        let clamped = parameters.clamped(); config.sceneParameterOverrides[id] = clamped
        desktopManager?.updateLiveParameters(clamped, for: id); scheduleSave()
    }

    func updateVideoVolume(_ volume: Double) {
        guard (0...1).contains(volume), volume != config.videoVolume else { return }
        config.videoVolume = volume; desktopManager?.updateVideoVolume(volume); scheduleSave()
    }

    func resetSceneParameters(for id: String) {
        guard let item = wallpaper(id) else { return }
        config.sceneParameterOverrides[id] = nil
        desktopManager?.updateLiveParameters(config.resolvedParameters(for: item), for: id); dirty = true; flushConfig()
    }

    func updateDisplayOffset(_ offset: DisplayCanvasOffset, for displayID: String) {
        let clamped = offset.clamped(); config.displayCanvasOffsets[displayID] = clamped.isZero ? nil : clamped
        slices = DesktopCanvasMath.computeSlices(for: displays, offsets: config.displayCanvasOffsets)
        desktopManager?.updateCanvasOffsets(config.displayCanvasOffsets); scheduleSave()
    }

    func resetDisplayOffsets(for displayID: String? = nil) {
        changeConfig { if let displayID { $0.displayCanvasOffsets[displayID] = nil } else { $0.displayCanvasOffsets.removeAll() } }
    }

    @discardableResult
    func importFile(url: URL, name: String? = nil, fitMode: ImageFitMode = .fill, tags: [String] = [],
                    author: String? = nil, apply: Bool = false, span: Bool = false) async throws -> WallpaperItem {
        guard url.isFileURL else { throw WallpaperLibraryError.invalidSource }
        let action: IPCRequest.Action
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { action = .addWeb }
        else { action = switch url.pathExtension.lowercased() { case "metal": .addShader; case "html": .addWeb; case "mp4", "mov", "m4v": .addVideo; default: .addImage } }
        let item = try await add(IPCRequest(action: action, fitMode: fitMode, path: url.path,
                                            name: name ?? url.deletingPathExtension().lastPathComponent, tags: tags, author: author))
        selectedWallpaperID = item.id
        if apply || span { selectWallpaper(item.id, displayID: "all", layoutMode: span ? .span : nil, fitMode: fitMode) }
        return item
    }

    private func add(_ request: IPCRequest) async throws -> WallpaperItem {
        let item = try await Task.detached(priority: .userInitiated) { [library] in
            try library.importWallpaper(request, validateShader: MetalSnapshotRenderer.validateCustomShader)
        }.value
        wallpapers = try WallpaperItem.builtInWallpapers + library.importedWallpapers()
        libraryReadError = nil; Diagnostics.logger.notice("Imported \(item.kind.rawValue, privacy: .public)"); return config.resolved(item)
    }

    func removeWallpaper(id: String) async throws {
        try await Task.detached(priority: .userInitiated) { [library] in try library.removeWallpaper(id: id) }.value
        changeConfig { $0.cleanupRemovedWallpaper(id) }; try readLibrary()
    }

    var cliURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/easywallpapers") }

    @discardableResult
    func installCLI(to directory: URL = URL.homeDirectory.appendingPathComponent(".local/bin")) throws -> URL {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: cliURL.path) else { throw WallpaperRenderError(String(localized: "Install the packaged app to use the CLI.")) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("easywallpapers")
        if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) { if existing == cliURL.path { return link }; try fm.removeItem(at: link) }
        try fm.createSymbolicLink(at: link, withDestinationURL: cliURL); return link
    }

    func mcpConfigJSON() -> String {
        let obj = ["mcpServers": ["easywallpapers": ["command": cliURL.path, "args": ["mcp"]] as [String: Any]]]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private var status: StatusPayload {
        StatusPayload(appVersion: AppVersion.current.version, enabled: config.enabled, isPaused: config.isPaused,
                      pauseReason: pauseReason ?? (config.isPaused ? "Paused" : nil), layoutMode: config.layoutMode,
                      activeWallpaperID: config.activeWallpaperID, perDisplayWallpaperIDs: config.perDisplayWallpaperIDs,
                      displayCanvasOffsets: config.displayCanvasOffsets, targetFPS: config.targetFPS.rawValue, motionPolicy: config.motionPolicy,
                      displayCount: displays.count, animatingDisplayCount: desktopManager?.animatingDisplayCount ?? 0, socketPath: directories.socketFileURL.path)
    }

    func handleIPC(_ request: IPCRequest) async -> IPCResponse {
        let id = request.wallpaperID ?? config.activeWallpaperID
        do {
            if let configReadError, request.mutatesConfig { throw configReadError }
            switch request.action {
            case .status: return IPCResponse(status: status)
            case .displays: return IPCResponse(displays: displays)
            case .list: if let libraryReadError { throw libraryReadError }; return IPCResponse(wallpapers: wallpapers.map(config.resolved))
            case .set:
                guard let item = wallpaper(id), request.wallpaperID != nil else { throw WallpaperLibraryError.notFound }
                guard selectWallpaper(id, displayID: request.displayID, layoutMode: request.layoutMode, fitMode: request.fitMode) else { return .failure("Invalid display.") }
                try save(); return IPCResponse(status: status, wallpaper: config.resolved(item))
            case .addImage, .addVideo, .addShader, .addWeb: return try await IPCResponse(wallpaper: add(request))
            case .remove: guard let target = request.wallpaperID else { throw WallpaperLibraryError.invalidID }; try await removeWallpaper(id: target)
            case .setParams:
                guard let item = wallpaper(id) else { throw WallpaperLibraryError.notFound }
                if let changes = request.parameters {
                    if changes.isEmpty { resetSceneParameters(for: id) }
                    else { updateSceneParameters(try config.resolvedParameters(for: item).merging(changes), for: id) }
                    try save()
                }
                return IPCResponse(wallpaper: config.resolved(item))
            case .setPlayback: var next = config; try next.applyPlayback(request); changeConfig { $0 = next }
            case .setDisplayOffset:
                var next = config; try next.applyDisplayOffset(request, displays: displays)
                config = next; slices = DesktopCanvasMath.computeSlices(for: displays, offsets: next.displayCanvasOffsets)
                desktopManager?.updateCanvasOffsets(next.displayCanvasOffsets); dirty = true
            case .exportSnapshot:
                guard let item = wallpaper(id) else { throw WallpaperLibraryError.notFound }
                let job = try SnapshotJob(request, item: item, config: config, library: library)
                try await Task.detached { try job.render() }.value; return IPCResponse(snapshotPath: job.output.path)
            case .reload: if configReadError == nil { try save() }; try readLibrary(reloadingConfig: true); syncIPC()
            }
            try save(); return IPCResponse(status: status)
        } catch { return .failure(error.localizedDescription) }
    }

    func handleURL(_ url: URL) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.scheme?.lowercased() == "easywallpapers",
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
              let action = c.host?.lowercased(), action == "set" || c.query == nil else { return }
        switch action {
        case "pause": setPaused(true); case "resume": setPaused(false); case "open": openStudio?()
        case "set":
            var q: [String: String] = [:]
            for item in c.queryItems ?? [] {
                guard ["id", "layout", "display"].contains(item.name), q[item.name] == nil, let v = item.value, !v.isEmpty else { return }
                q[item.name] = v
            }
            let raw = q["layout"], mode = raw == "per-display" ? LayoutMode.perDisplay : raw.flatMap(LayoutMode.init(rawValue:))
            guard let id = q["id"], raw == nil || mode != nil else { return }
            selectWallpaper(id, displayID: q["display"], layoutMode: mode)
        default: break
        }
    }
}
