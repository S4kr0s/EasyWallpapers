import AppKit
import Combine
import EasyKit
import EasyWallpapersCore
import OSLog
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    let directories: AppDirectories
    let library: WallpaperLibrary
    private let store: ConfigStore
    private let displayProvider: @MainActor () -> [DisplayDescriptor]
    private var desktopManager: DesktopWindowManager?
    private var server: IPCServer?
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    private var configReadError: Error?
    private var libraryReadError: Error?
    var openStudio: (() -> Void)?

    @Published private(set) var config: AppConfig
    @Published private(set) var wallpapers: [WallpaperItem]
    @Published private(set) var displays: [DisplayDescriptor] = []
    @Published private(set) var slices: [DisplaySlice] = []
    @Published private(set) var pauseReason: String?
    @Published private(set) var animatingDisplayCount: Int = 0
    @Published private(set) var ipcRunning = false
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var lastError: String?
    @Published var selectedWallpaperID: String

    init(directories: AppDirectories = .init(),
         displayProvider: @escaping @MainActor () -> [DisplayDescriptor] = { AppKitDisplayProvider.displays() }) {
        self.displayProvider = displayProvider
        self.directories = directories
        store = ConfigStore(directories: directories)
        library = WallpaperLibrary(directories: directories)
        let initial: AppConfig
        do { initial = try store.load() }
        catch {
            initial = AppConfig(enabled: false, ipcEnabled: false)
            configReadError = error
            lastError = error.localizedDescription
        }
        config = initial
        do { wallpapers = try WallpaperItem.builtInWallpapers + library.importedWallpapers() }
        catch {
            wallpapers = WallpaperItem.builtInWallpapers
            libraryReadError = error
            lastError = error.localizedDescription
        }
        selectedWallpaperID = initial.activeWallpaperID
        refreshDisplays()
    }

    func start() {
        guard desktopManager == nil else { return }
        let manager = DesktopWindowManager(displayProvider: displayProvider)
        manager.onPauseReasonChange = { [weak self] reason in self?.pauseReason = reason }
        manager.onPlaybackStateChange = { [weak self, weak manager] in
            guard let self, let manager else { return }
            self.pauseReason = manager.currentPauseReason
            self.animatingDisplayCount = manager.animatingDisplayCount
        }
        manager.onDisplaysChanged = { [weak self] displays in self?.updateDisplays(displays) }
        desktopManager = manager
        refreshDisplays()
        syncIPC()
        Diagnostics.logger.notice("Started with \(self.displays.count, privacy: .public) displays")
    }

    func shutdown() {
        server?.stop()
        server = nil
        ipcRunning = false
        desktopManager?.stopAll()
        desktopManager = nil
        pauseReason = nil
        animatingDisplayCount = 0
        flushConfig()
        Diagnostics.logger.notice("Stopped wallpapers")
    }

    private func syncIPC() {
        guard desktopManager != nil else { return }
        guard config.ipcEnabled else {
            server?.stop()
            server = nil
            ipcRunning = false
            return
        }
        guard server == nil else { return }
        let listener = IPCServer(socketURL: directories.socketFileURL) { [weak self] request in
            guard let self, !Task.isCancelled else { return .failure("Server stopped.") }
            return await self.handleIPC(request)
        }
        do {
            try listener.start()
            server = listener
            ipcRunning = true
            Diagnostics.logger.notice("IPC listening")
        } catch {
            lastError = error.localizedDescription
            Diagnostics.logger.error("IPC start failed: \((error as NSError).code, privacy: .public)")
        }
    }

    private func updateDisplays(_ screens: [DisplayDescriptor]) {
        displays = screens
        slices = DesktopCanvasMath.computeSlices(for: screens, offsets: config.displayCanvasOffsets)
    }

    func refreshDisplays() {
        updateDisplays(displayProvider())
        render()
    }

    private func render() {
        guard let desktopManager else { return }
        desktopManager.apply(config: config, library: library, displays: displays)
        pauseReason = desktopManager.currentPauseReason
        animatingDisplayCount = desktopManager.animatingDisplayCount
        if let message = desktopManager.lastRenderError { lastError = message }
    }

    func reloadLibrary() {
        do { try readLibrary() }
        catch { lastError = error.localizedDescription }
    }

    private func readLibrary(reloadingConfig: Bool = false) throws {
        // Read both files before publishing either half of a reload.
        let items = try WallpaperItem.builtInWallpapers + library.importedWallpapers()
        if reloadingConfig {
            let restored = try store.load()
            if lastError == configReadError?.localizedDescription { lastError = nil }
            configReadError = nil
            dirty = false
            config = restored
            selectedWallpaperID = restored.activeWallpaperID
        }
        if lastError == libraryReadError?.localizedDescription { lastError = nil }
        libraryReadError = nil
        wallpapers = items
        if !wallpapers.contains(where: { $0.id == selectedWallpaperID }) {
            selectedWallpaperID = wallpapers.first { $0.id == config.activeWallpaperID }?.id ?? AppConfig().activeWallpaperID
        }
        render()
    }

    private func save() throws {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        if let configReadError { throw configReadError }
        try store.save(config)
        dirty = false
    }

    func flushConfig() {
        do { try save() }
        catch { lastError = error.localizedDescription }
    }

    func changeConfig(_ edit: (inout AppConfig) -> Void) {
        var next = config
        edit(&next)
        guard next != config else { return }
        let ipcChanged = next.ipcEnabled != config.ipcEnabled
        config = next
        slices = DesktopCanvasMath.computeSlices(for: displays, offsets: next.displayCanvasOffsets)
        dirty = true
        flushConfig()
        if ipcChanged { syncIPC() }
        render()
    }

    func setEnabled(_ enabled: Bool) { changeConfig { $0.enabled = enabled } }
    func setPaused(_ paused: Bool) { changeConfig { $0.isPaused = paused } }
    func setLayoutMode(_ mode: LayoutMode) { changeConfig { $0.layoutMode = mode } }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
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
    func selectWallpaper(_ id: String, displayID: String? = nil, layoutMode: LayoutMode? = nil,
                         fitMode: ImageFitMode? = nil) -> Bool {
        guard wallpaper(id) != nil else { return false }
        var next = config
        guard next.selectWallpaper(id, displayID: displayID, layout: layoutMode, fit: fitMode, displays: displays)
        else { return false }
        selectedWallpaperID = id
        changeConfig { $0 = next }
        Diagnostics.logger.notice("Selected wallpaper in \(self.config.layoutMode.rawValue, privacy: .public) mode")
        return true
    }

    func updateSceneParameters(_ parameters: SceneParameters, for id: String) {
        guard wallpaper(id) != nil else { return }
        let clamped = parameters.clamped()
        config.sceneParameterOverrides[id] = clamped
        desktopManager?.updateLiveParameters(clamped, for: id)
        scheduleSave()
    }

    func updateVideoVolume(_ volume: Double) {
        guard (0...1).contains(volume), volume != config.videoVolume else { return }
        config.videoVolume = volume
        desktopManager?.updateVideoVolume(volume)
        scheduleSave()
    }

    private func scheduleSave() {
        dirty = true
        // At most one write per interval, including during a continuous drag.
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.flushConfig()
        }
    }

    func resetSceneParameters(for id: String) {
        guard let item = wallpaper(id) else { return }
        config.sceneParameterOverrides[id] = nil
        desktopManager?.updateLiveParameters(config.resolvedParameters(for: item), for: id)
        dirty = true
        flushConfig()
    }

    func updateDisplayOffset(_ offset: DisplayCanvasOffset, for displayID: String) {
        let clamped = offset.clamped()
        if clamped.isZero {
            config.displayCanvasOffsets[displayID] = nil
        } else {
            config.displayCanvasOffsets[displayID] = clamped
        }
        slices = DesktopCanvasMath.computeSlices(for: displays, offsets: config.displayCanvasOffsets)
        desktopManager?.updateCanvasOffsets(config.displayCanvasOffsets)
        dirty = true
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.flushConfig()
        }
    }

    func resetDisplayOffsets(for displayID: String? = nil) {
        changeConfig { config in
            if let displayID {
                config.displayCanvasOffsets[displayID] = nil
            } else {
                config.displayCanvasOffsets.removeAll()
            }
        }
    }

    @discardableResult
    func importFile(url: URL, name: String? = nil, fitMode: ImageFitMode = .fill, tags: [String] = [],
                    author: String? = nil, apply: Bool = false, span: Bool = false) async throws -> WallpaperItem {
        guard url.isFileURL else { throw WallpaperLibraryError.invalidSource }
        let action: IPCRequest.Action
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { action = .addWeb }
        else {
            switch url.pathExtension.lowercased() {
            case "metal": action = .addShader
            case "html": action = .addWeb
            case "mp4", "mov", "m4v": action = .addVideo
            default: action = .addImage
            }
        }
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
        libraryReadError = nil
        Diagnostics.logger.notice("Imported \(item.kind.rawValue, privacy: .public)")
        return config.resolved(item)
    }

    func removeWallpaper(id: String) async throws {
        try await Task.detached(priority: .userInitiated) { [library] in
            try library.removeWallpaper(id: id)
        }.value
        changeConfig {
            if $0.activeWallpaperID == id { $0.activeWallpaperID = AppConfig().activeWallpaperID }
            $0.perDisplayWallpaperIDs = $0.perDisplayWallpaperIDs.filter { $0.value != id }
            $0.sceneParameterOverrides[id] = nil
            $0.fitModeOverrides[id] = nil
        }
        try readLibrary()
    }

    var cliURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/easywallpapers") }

    @discardableResult
    func installCLI(to directory: URL = URL.homeDirectory.appendingPathComponent(".local/bin")) throws -> URL {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: cliURL.path) else {
            throw WallpaperRenderError(String(localized: "Install the packaged app to use the CLI."))
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("easywallpapers")
        if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if existing == cliURL.path { return link }
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: cliURL)
        return link
    }

    func mcpConfigJSON() -> String {
        let json = ["mcpServers": ["easywallpapers": ["command": cliURL.path, "args": ["mcp"]] as [String: Any]]]
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private var status: StatusPayload {
        StatusPayload(appVersion: AppVersion.current.version, enabled: config.enabled, isPaused: config.isPaused,
                      pauseReason: pauseReason ?? (config.isPaused ? "Paused" : nil), layoutMode: config.layoutMode,
                      activeWallpaperID: config.activeWallpaperID, perDisplayWallpaperIDs: config.perDisplayWallpaperIDs,
                      displayCanvasOffsets: config.displayCanvasOffsets,
                      targetFPS: config.targetFPS.rawValue, motionPolicy: config.motionPolicy,
                      displayCount: displays.count,
                      animatingDisplayCount: desktopManager?.animatingDisplayCount ?? 0,
                      socketPath: directories.socketFileURL.path)
    }

    func handleIPC(_ request: IPCRequest) async -> IPCResponse {
        let id = request.wallpaperID ?? config.activeWallpaperID
        do {
            if let configReadError, request.action == .set || request.action == .remove ||
                request.action == .setPlayback || request.action == .setDisplayOffset ||
                (request.action == .setParams && request.parameters != nil) {
                throw configReadError
            }
            switch request.action {
            case .status: return IPCResponse(status: status)
            case .displays: return IPCResponse(displays: displays)
            case .list:
                if let libraryReadError { throw libraryReadError }
                return IPCResponse(wallpapers: wallpapers.map(config.resolved))
            case .set:
                guard let item = wallpaper(id), request.wallpaperID != nil else { throw WallpaperLibraryError.notFound }
                guard selectWallpaper(id, displayID: request.displayID, layoutMode: request.layoutMode, fitMode: request.fitMode)
                else { return .failure("Invalid display.") }
                try save()
                return IPCResponse(status: status, wallpaper: config.resolved(item))
            case .addImage, .addVideo, .addShader, .addWeb:
                return try await IPCResponse(wallpaper: add(request))
            case .remove:
                guard let id = request.wallpaperID else { throw WallpaperLibraryError.invalidID }
                try await removeWallpaper(id: id)
            case .setParams:
                guard let item = wallpaper(id) else { throw WallpaperLibraryError.notFound }
                if let changes = request.parameters {
                    if changes.isEmpty { resetSceneParameters(for: id) }
                    else { updateSceneParameters(try config.resolvedParameters(for: item).merging(changes), for: id) }
                    try save()
                }
                return IPCResponse(wallpaper: config.resolved(item))
            case .setPlayback:
                if let volume = request.videoVolume, !(0...1).contains(volume) { return .failure("Invalid volume.") }
                changeConfig { config in
                    if let v = request.enabled { config.enabled = v }
                    if let v = request.isPaused { config.isPaused = v }
                    if let v = request.targetFPS { config.targetFPS = v }
                    if let v = request.motionPolicy { config.motionPolicy = v }
                    else if let v = request.pauseOnFullscreen { config.pauseOnFullscreen = v }
                    if let v = request.pauseOnBattery { config.pauseOnBattery = v }
                    if let v = request.videoMuted { config.videoMuted = v }
                    if let v = request.videoVolume { config.videoVolume = v }
                }
            case .setDisplayOffset:
                if let x = request.offsetX, !x.isFinite { return .failure("Invalid offset.") }
                if let y = request.offsetY, !y.isFinite { return .failure("Invalid offset.") }
                if request.displayID == nil || request.displayID == "all" {
                    guard request.offsetX == nil && request.offsetY == nil else {
                        return .failure("Specify a display ID to set an offset.")
                    }
                    resetDisplayOffsets()
                } else {
                    let target: String?
                    if request.displayID == "main" {
                        target = displays.first(where: \.isMain)?.id
                    } else if let requested = request.displayID, displays.contains(where: { $0.id == requested }) {
                        target = requested
                    } else {
                        target = nil
                    }
                    guard let target else { return .failure("Invalid display.") }
                    if request.offsetX == nil && request.offsetY == nil {
                        resetDisplayOffsets(for: target)
                    } else {
                        let current = config.displayCanvasOffsets[target] ?? DisplayCanvasOffset()
                        let updated = DisplayCanvasOffset(x: request.offsetX ?? current.x, y: request.offsetY ?? current.y)
                        updateDisplayOffset(updated, for: target)
                        try save()
                    }
                }
            case .exportSnapshot:
                guard let item = wallpaper(id) else { throw WallpaperLibraryError.notFound }
                let job = try SnapshotJob(request, item: item, config: config, library: library)
                try await Task.detached { try job.render() }.value
                return IPCResponse(snapshotPath: job.output.path)
            case .reload:
                if configReadError == nil { try save() }
                try readLibrary(reloadingConfig: true)
                syncIPC()
            }
            try save()
            return IPCResponse(status: status)
        } catch { return .failure(error.localizedDescription) }
    }

    func handleURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "easywallpapers",
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/",
              let action = components.host?.lowercased(),
              action == "set" || components.query == nil else { return }
        switch action {
        case "pause": setPaused(true)
        case "resume": setPaused(false)
        case "open": openStudio?()
        case "set":
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] {
                guard ["id", "layout", "display"].contains(item.name), query[item.name] == nil,
                      let value = item.value, !value.isEmpty else { return }
                query[item.name] = value
            }
            let raw = query["layout"]
            let mode = raw == "per-display" ? LayoutMode.perDisplay : raw.flatMap(LayoutMode.init(rawValue:))
            guard let id = query["id"], raw == nil || mode != nil else { return }
            selectWallpaper(id, displayID: query["display"], layoutMode: mode)
        default: break
        }
    }
}
