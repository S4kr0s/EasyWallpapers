import EasyKit
import EasyUpdater
import EasyWallpapersCore
import SwiftUI

extension AppState {
    func binding<Value>(_ key: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: key] }, set: { value in self.changeConfig { $0[keyPath: key] = value } })
    }
}

struct InstallCLIButton: View {
    @EnvironmentObject private var state: AppState
    @State private var installed: URL?
    var body: some View {
        Button("Install CLI") {
            do { installed = try state.installCLI() }
            catch { state.lastError = error.localizedDescription }
        }.alert("CLI installed", isPresented: Binding(get: { installed != nil }, set: { if !$0 { installed = nil } })) {
            Button("Done") { installed = nil }
        } message: { Text(installed?.path ?? "") }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(get: { state.launchAtLogin }, set: state.setLaunchAtLogin))
                Picker("Target frame rate", selection: state.binding(\.targetFPS)) {
                    ForEach(FrameRateLimit.allCases, id: \.self) { fps in Text("\(fps.rawValue) fps").tag(fps) }
                }.pickerStyle(.segmented)
                Picker("Background motion", selection: state.binding(\.motionPolicy)) {
                    ForEach(MotionPolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Text("Evaluated per display. \"When background is visible\" keeps animating behind normal windows and Liquid Glass, pausing only on displays in native fullscreen.")
                    .font(EasyTokens.hint).foregroundStyle(EasyTokens.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Pause on battery", isOn: state.binding(\.pauseOnBattery))
                Toggle("Mute videos", isOn: state.binding(\.videoMuted))
                LabeledContent("Video volume") {
                    Slider(value: Binding(get: { state.config.videoVolume }, set: state.updateVideoVolume),
                           in: 0...1).accessibilityLabel("Video volume")
                    Text(MetricFormat.value(state.config.videoVolume * 100, .percent)).monospacedDigit()
                        .frame(width: 50, alignment: .trailing)
                }.disabled(state.config.videoMuted)
            }
            Section("AI Connector") {
                Toggle("Enable local IPC socket", isOn: state.binding(\.ipcEnabled))
                InstallCLIButton()
            }
            Section("Updates") { UpdateSettings(AppServices.updater) }
            Section("Support and diagnostics") {
                HStack {
                    CopyDiagnosticsButton(fields: { AppServices.diagnosticsFields() })
                    Button("About EasyWallpapers…", action: AppServices.showAbout)
                }
            }
            ErrorNotice()
        }.formStyle(.grouped).toggleStyle(.checkbox).frame(width: 550, height: 690)
            .symbolRenderingMode(.monochrome).font(EasyTokens.body)
    }
}
