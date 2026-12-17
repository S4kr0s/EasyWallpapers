import EasyKit
import EasyUpdater
import EasyWallpapersCore
import SwiftUI

extension AppState {
    func binding<Value>(_ key: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: key] }, set: { v in self.changeConfig { $0[keyPath: key] = v } })
    }
}

extension LayoutMode {
    var title: String { switch self { case .span: String(localized: "Span"); case .clone: String(localized: "Clone"); case .perDisplay: String(localized: "Per display") } }
}

extension MotionPolicy {
    var title: String { switch self { case .whenEmpty: String(localized: "When desktop is empty"); case .whenVisible: String(localized: "When background is visible"); case .always: String(localized: "Always animate") } }
    var shortTitle: String { switch self { case .whenEmpty: String(localized: "Empty"); case .whenVisible: String(localized: "Visible"); case .always: String(localized: "Always") } }
}

extension DisplayDescriptor { var resolution: String { "\(pixelWidth) × \(pixelHeight)" } }

struct LayoutPicker: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        Picker("Layout", selection: Binding(get: { state.config.layoutMode }, set: state.setLayoutMode)) {
            ForEach(LayoutMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

struct SceneSliders: View {
    @EnvironmentObject private var state: AppState
    let item: WallpaperItem; var compact = false
    var body: some View {
        slider(String(localized: "Pan speed"), \.panSpeed, 0...2)
        if !compact {
            slider(String(localized: "Pan range"), \.panAmplitude, 0...1)
            slider(String(localized: "Travel speed"), \.driftSpeed, 0...2)
            slider(String(localized: "Star density"), \.starDensity, 0.1...2)
        }
        slider(String(localized: "Nebula glow"), \.nebulaIntensity, 0...1)
        if !compact {
            slider(String(localized: "OLED black floor"), \.oledBlackFloor, 0...1)
            slider(String(localized: "Brightness"), \.brightness, 0.2...2)
            slider(String(localized: "Color temperature"), \.colorTemperature, -1...1)
            Button("Reset defaults") { state.resetSceneParameters(for: item.id) }
        }
    }

    private func slider(_ label: String, _ key: WritableKeyPath<SceneParameters, Double>, _ range: ClosedRange<Double>) -> some View {
        let binding = Binding(get: { state.config.resolvedParameters(for: item)[keyPath: key] }, set: { v in
            var p = state.config.resolvedParameters(for: item); p[keyPath: key] = v; state.updateSceneParameters(p, for: item.id)
        })
        return HStack(spacing: EasyTokens.space2) {
            Text(label).frame(width: compact ? 105 : 125, alignment: .leading)
            Slider(value: binding, in: range).accessibilityLabel(label).onTapGesture(count: 2) { binding.wrappedValue = item.sceneParameters[keyPath: key] }
            Text(binding.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 40, alignment: .trailing)
        }.font(EasyTokens.label)
    }
}

struct MenuPanelView: View {
    @EnvironmentObject private var state: AppState
    let openStudio: () -> Void, openSettings: () -> Void, maxBodyHeight: CGFloat?

    private var status: StatusChip {
        guard state.config.enabled else { return StatusChip(String(localized: "Off"), state: .neutral) }
        if let reason = state.pauseReason {
            let label = switch reason {
            case "On battery": String(localized: "Paused — on battery"); case "Fullscreen app": String(localized: "Paused — fullscreen app")
            case "Fullscreen space": String(localized: "Paused — fullscreen space"); case "Desktop covered": String(localized: "Paused — desktop covered")
            case "Display asleep": String(localized: "Paused — display asleep"); case "Session inactive": String(localized: "Paused — session inactive")
            default: String(localized: "Paused")
            }
            return StatusChip(label, state: .warning)
        }
        let n = state.displays.count, a = state.animatingDisplayCount
        let screens = (n > 1 && a > 0 && a < n) ? String(localized: "\(a)/\(n) displays")
            : (n == 1 ? String(localized: "1 display") : String(localized: "\(n) displays"))
        let layout = state.config.layoutMode.title, fps = state.config.targetFPS.rawValue
        return StatusChip(String(localized: "Live — \(screens) · \(layout) · \(fps) fps"), state: .live)
    }

    private var quickItems: [WallpaperItem] {
        let recent = state.wallpapers.filter { !$0.isBuiltIn }.reversed(), vis = Set(recent.prefix(3).map(\.id))
        return state.wallpapers.filter(\.isBuiltIn) + recent.filter { vis.contains($0.id) || state.isActive($0.id) }
    }

    var body: some View {
        Panel("EasyWallpapers", status: status, open: openStudio, settings: openSettings,
              quit: { NSApp.terminate(nil) }, hostBacked: true, maxBodyHeight: maxBodyHeight) {
            HStack(spacing: EasyTokens.space2) {
                PanelUpdateButton(updater: AppServices.updater)
                Toggle("Enable wallpapers", isOn: Binding(get: { state.config.enabled }, set: state.setEnabled)).toggleStyle(.switch).labelsHidden()
            }
        } content: {
            tile(String(localized: "Quick controls"), symbol: "slider.horizontal.3") {
                LayoutPicker()
                ForEach(quickItems) { item in QuickRow(item: item, checked: state.isActive(item.id)) { state.selectWallpaper(item.id, displayID: "all") } }
                Divider()
                HStack(spacing: EasyTokens.space2) {
                    Text("Motion").font(EasyTokens.label).foregroundStyle(EasyTokens.inkSecondary)
                    Picker("Motion", selection: state.binding(\.motionPolicy)) { ForEach(MotionPolicy.allCases, id: \.self) { Text($0.shortTitle).tag($0) } }
                        .labelsHidden().pickerStyle(.segmented)
                }
                let id = state.displays.first(where: \.isMain).map { state.config.resolvedWallpaperID(for: $0.id) } ?? state.config.activeWallpaperID
                if let item = state.wallpaper(id), item.kind == .builtinScene { SceneSliders(item: item, compact: true) }
                Button(state.config.isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                       systemImage: state.config.isPaused ? "play.fill" : "pause.fill") { state.setPaused(!state.config.isPaused) }.disabled(!state.config.enabled)
            }
            tile(String(localized: "Displays"), symbol: "display.2") {
                ForEach(state.displays) { d in HStack { Text(d.name).lineLimit(1); Spacer(); Text(d.resolution).monospacedDigit().foregroundStyle(EasyTokens.inkSecondary) } }
            }
            ErrorNotice()
        }
    }

    private func tile<C: View>(_ title: String, symbol: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: EasyTokens.space1) {
            Label(title, systemImage: symbol).font(EasyTokens.sectionLabel).foregroundStyle(EasyTokens.inkSecondary); content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(EasyTokens.space2).background(EasyTokens.surfaceTile, in: RoundedRectangle(cornerRadius: EasyTokens.radiusMd))
    }
}

private struct QuickRow: View {
    let item: WallpaperItem; let checked: Bool; let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack { Image(systemName: "checkmark").opacity(checked ? 1 : 0).accessibilityHidden(true); Text(item.name).lineLimit(1); Spacer() }
                .padding(.horizontal, EasyTokens.space2).frame(minHeight: EasyTokens.rowHeight)
                .background(hovered ? EasyTokens.surfaceTileHover : .clear, in: RoundedRectangle(cornerRadius: EasyTokens.radiusSm)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : []).onHover { hovered = $0 }
    }
}

private struct PanelUpdateButton: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        if updater.isAvailable {
            Button("Check for Updates…", systemImage: "arrow.down.circle", action: updater.checkForUpdates)
                .labelStyle(.iconOnly).help("Check for Updates…").disabled(!updater.canCheckForUpdates)
        }
    }
}

struct ErrorNotice: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        if let msg = state.lastError {
            HStack { Text(msg).font(EasyTokens.hint).foregroundStyle(EasyTokens.danger).textSelection(.enabled); Spacer(); Button("Dismiss") { state.lastError = nil } }.padding(EasyTokens.space2)
        }
    }
}

struct InstallCLIButton: View {
    @EnvironmentObject private var state: AppState; @State private var installed: URL?
    var body: some View {
        Button("Install CLI") { do { installed = try state.installCLI() } catch { state.lastError = error.localizedDescription } }
            .alert("CLI installed", isPresented: Binding(get: { installed != nil }, set: { if !$0 { installed = nil } })) { Button("Done") { installed = nil } }
                message: { Text(installed?.path ?? "") }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin }, set: state.setLaunchAtLogin))
                Picker("Target frame rate", selection: state.binding(\.targetFPS)) { ForEach(FrameRateLimit.allCases, id: \.self) { Text("\($0.rawValue) fps").tag($0) } }.pickerStyle(.segmented)
                Picker("Background motion", selection: state.binding(\.motionPolicy)) { ForEach(MotionPolicy.allCases, id: \.self) { Text($0.title).tag($0) } }
                Text("Evaluated per display. \"When background is visible\" keeps animating behind normal windows and Liquid Glass, pausing only on displays in native fullscreen.")
                    .font(EasyTokens.hint).foregroundStyle(EasyTokens.inkSecondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Pause on battery", isOn: state.binding(\.pauseOnBattery))
                Toggle("Mute videos", isOn: state.binding(\.videoMuted))
                LabeledContent("Video volume") {
                    Slider(value: Binding(get: { state.config.videoVolume }, set: state.updateVideoVolume), in: 0...1).accessibilityLabel("Video volume")
                    Text(MetricFormat.value(state.config.videoVolume * 100, .percent)).monospacedDigit().frame(width: 50, alignment: .trailing)
                }.disabled(state.config.videoMuted)
            }
            Section("AI Connector") { Toggle("Enable local IPC socket", isOn: state.binding(\.ipcEnabled)); InstallCLIButton() }
            Section("Updates") { UpdateSettings(AppServices.updater) }
            Section("Support and diagnostics") {
                HStack { CopyDiagnosticsButton(fields: { AppServices.diagnosticsFields() }); Button("About EasyWallpapers…", action: AppServices.showAbout) }
            }
            ErrorNotice()
        }.formStyle(.grouped).toggleStyle(.checkbox).frame(width: 550, height: 690)
            .symbolRenderingMode(.monochrome).font(EasyTokens.body).onAppear { state.refreshLaunchAtLogin() }
    }
}
