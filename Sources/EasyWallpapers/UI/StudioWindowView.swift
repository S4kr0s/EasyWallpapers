import EasyKit
import EasyWallpapersCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum StudioPage: CaseIterable {
    case library, displays, connector

    var title: String {
        switch self {
        case .library: String(localized: "Library")
        case .displays: String(localized: "Displays")
        case .connector: String(localized: "AI Connector")
        }
    }

    var symbol: String {
        switch self {
        case .library: "square.grid.2x2"
        case .displays: "display.2"
        case .connector: "terminal"
        }
    }
}

struct StudioWindowView: View {
    @State private var page: StudioPage? = .library

    var body: some View {
        NavigationSplitView {
            List(StudioPage.allCases, id: \.self, selection: $page) { section in
                Label(section.title, systemImage: section.symbol).foregroundStyle(EasyTokens.ink).tag(section)
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min: 155, ideal: 175, max: 215)
        } detail: {
            VStack(alignment: .leading, spacing: EasyTokens.space3) {
                Text((page ?? .library).title).font(EasyTokens.windowTitle).foregroundStyle(EasyTokens.ink)
                ErrorNotice()
                switch page ?? .library {
                case .library: LibraryView()
                case .displays: DisplaysView()
                case .connector: ConnectorView()
                }
            }.padding(EasyTokens.space4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(EasyTokens.surfaceWindow)
        }.frame(minWidth: 960, minHeight: 610).font(EasyTokens.body)
            .symbolRenderingMode(.monochrome).tint(EasyTokens.inkSecondary)
    }
}

private enum LibraryFilter: CaseIterable {
    case all, scenes, images, videos, other

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .scenes: String(localized: "3D scenes")
        case .images: String(localized: "Images")
        case .videos: String(localized: "Videos")
        case .other: String(localized: "Shaders & web")
        }
    }

    func includes(_ item: WallpaperItem) -> Bool {
        switch self {
        case .all: true
        case .scenes: item.kind == .builtinScene
        case .images: item.kind == .image
        case .videos: item.kind == .video
        case .other: item.kind == .metalShader || item.kind == .webScene
        }
    }
}

private extension WallpaperKind {
    var title: String {
        switch self {
        case .builtinScene: String(localized: "3D scene")
        case .image: String(localized: "Image")
        case .video: String(localized: "Video")
        case .metalShader: String(localized: "Metal shader")
        case .webScene: String(localized: "Web scene")
        }
    }

    var symbol: String {
        switch self {
        case .builtinScene: "sparkles"
        case .image: "photo"
        case .video: "film"
        case .metalShader: "chevron.left.forwardslash.chevron.right"
        case .webScene: "globe"
        }
    }
}

private struct LibraryView: View {
    @EnvironmentObject private var state: AppState
    @State private var filter = LibraryFilter.all
    @State private var removing: WallpaperItem?
    @State private var targeted = false

    private var items: [WallpaperItem] { state.wallpapers.filter(filter.includes) }

    var body: some View {
        VStack(spacing: EasyTokens.space3) {
            HStack {
                Picker("Filter wallpapers", selection: $filter) {
                    ForEach(LibraryFilter.allCases, id: \.self) { option in Text(option.title).tag(option) }
                }.pickerStyle(.segmented).labelsHidden()
                Spacer()
                Button("Add wallpaper…", systemImage: "plus", action: openFiles)
            }
            HStack(alignment: .top, spacing: EasyTokens.space3) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: EasyTokens.space3)],
                              spacing: EasyTokens.space3) {
                        ForEach(items) { item in
                            WallpaperCard(item: item)
                                .contextMenu {
                                    Button("Apply span") { state.selectWallpaper(item.id, layoutMode: .span) }
                                    Button("Apply clone") { state.selectWallpaper(item.id, layoutMode: .clone) }
                                    if !item.isBuiltIn {
                                        Divider()
                                        Button("Remove…", role: .destructive) { removing = item }
                                    }
                                }
                        }
                    }.padding(2)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).overlay {
                    if items.isEmpty {
                        ContentUnavailableView("No wallpapers here", systemImage: "photo.on.rectangle",
                            description: Text("Drop an image, video, Metal shader, HTML file or web folder here."))
                    }
                }
                if let item = state.wallpaper(state.selectedWallpaperID) ?? items.first {
                    ScrollView { Inspector(item: item).id(item.id) }.frame(width: 326)
                }
            }
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: EasyTokens.radiusCard).strokeBorder(EasyTokens.accent, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for provider in providers {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                    let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    Task { @MainActor in
                        if let url { await add(url) }
                        else { state.lastError = error?.localizedDescription ?? String(localized: "Couldn’t read this file.") }
                    }
                }
            }
            return !providers.isEmpty
        }
        .confirmationDialog("Remove wallpaper?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { item in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await state.removeWallpaper(id: item.id) }
                    catch { state.lastError = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text("This deletes the library copy of \(item.name).") }
    }

    private func openFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "bmp",
                                     "mp4", "mov", "m4v", "metal", "html"].compactMap { UTType(filenameExtension: $0) } + [.folder]
        panel.message = String(localized: "Choose images, videos, Metal shaders, HTML files or folders containing index.html.")
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                for url in urls { await add(url) }
            }
        }
    }

    private func add(_ url: URL) async {
        do {
            try await state.importFile(url: url)
            filter = .all
        } catch WallpaperLibraryError.invalidSource {
            state.lastError = String(localized: "Choose a supported image, video, Metal shader, HTML file or folder containing index.html.")
        } catch WallpaperLibraryError.unsafePath {
            state.lastError = String(localized: "The folder contains an unsafe link or an unsupported file.")
        } catch { state.lastError = error.localizedDescription }
    }
}

private struct WallpaperCard: View {
    @EnvironmentObject private var state: AppState
    let item: WallpaperItem

    private var subtitle: String {
        guard let w = item.pixelWidth, let h = item.pixelHeight else { return item.kind.title }
        return "\(item.kind.title) · \(w) × \(h)"
    }

    var body: some View {
        let selected = state.selectedWallpaperID == item.id
        Button { state.selectedWallpaperID = item.id } label: {
            VStack(alignment: .leading, spacing: EasyTokens.space1) {
                Thumbnail(item: item, library: state.library)
                    .overlay(alignment: .topTrailing) {
                        if state.isActive(item.id) {
                            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(EasyTokens.live)
                                .background(.black, in: Circle()).padding(EasyTokens.space2).accessibilityLabel("Active")
                        }
                    }
                Text(item.name).font(EasyTokens.headline).lineLimit(1)
                Text(subtitle).font(EasyTokens.hint).monospacedDigit().foregroundStyle(EasyTokens.inkSecondary)
            }.padding(EasyTokens.space2)
                .background(EasyTokens.surfaceCard, in: RoundedRectangle(cornerRadius: EasyTokens.radiusCard))
                .overlay(RoundedRectangle(cornerRadius: EasyTokens.radiusCard)
                    .strokeBorder(selected ? EasyTokens.accent : EasyTokens.hairline, lineWidth: selected ? 2 : 0.5))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct Thumbnail: View {
    let item: WallpaperItem
    let library: WallpaperLibrary
    @State private var image: NSImage?

    var body: some View {
        Color.black.aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: item.kind.symbol).font(.largeTitle).foregroundStyle(.white.opacity(0.7)) }
            }.clipShape(RoundedRectangle(cornerRadius: EasyTokens.radiusMd))
            .task(id: item.id) {
                let bitmap = await Task.detached(priority: .utility) { [item, library] in
                    Self.load(item, library: library)
                }.value
                if !Task.isCancelled, let bitmap { image = NSImage(cgImage: bitmap, size: .zero) }
            }
    }

    // Downsample imports without decoding a full panorama for every visible card.
    nonisolated private static func load(_ item: WallpaperItem, library: WallpaperLibrary) -> CGImage? {
        let file: URL
        if item.isBuiltIn {
            file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        } else if item.kind == .image, let url = library.resolveAssetURL(for: item) { file = url }
        else { return nil }
        defer { if item.isBuiltIn { try? FileManager.default.removeItem(at: file) } }
        if item.isBuiltIn {
            do { try MetalSnapshotRenderer.renderSnapshot(scene: item.builtinScene, width: 512, height: 288, time: 12, to: file) }
            catch { return nil }
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ] as CFDictionary)
    }
}

struct MetalPreviewRepresentable: NSViewRepresentable {
    let item: WallpaperItem
    let library: WallpaperLibrary
    let parameters: SceneParameters

    func makeNSView(context: Context) -> NSView {
        do {
            return try DeepSpaceMetalView(frame: CGRect(x: 0, y: 0, width: 288, height: 162),
                scene: item.builtinScene ?? .deepSpaceProbe16K, customShaderSource: library.shaderSource(for: item),
                parameters: parameters, preferredFramesPerSecond: 30)
        } catch {
            return NSTextField(wrappingLabelWithString: error.localizedDescription)
        }
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? DeepSpaceMetalView)?.updateParameters(parameters)
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? DeepSpaceMetalView)?.pause() }
}

private extension ImageFitMode {
    var title: String {
        switch self {
        case .fill: String(localized: "Fill")
        case .fit: String(localized: "Fit")
        case .stretch: String(localized: "Stretch")
        case .center: String(localized: "Center")
        }
    }
}

private struct Inspector: View {
    @EnvironmentObject private var state: AppState
    let item: WallpaperItem

    @ViewBuilder private var applyButtons: some View {
        Button("Span all") { state.selectWallpaper(item.id, layoutMode: .span) }
        Button("Clone all") { state.selectWallpaper(item.id, layoutMode: .clone) }
    }

    var body: some View {
        DashboardCard(item.name, systemImage: item.kind.symbol) {
            switch item.kind {
            case .builtinScene, .metalShader:
                MetalPreviewRepresentable(item: item, library: state.library, parameters: state.config.resolvedParameters(for: item))
                    .frame(height: 164).clipShape(RoundedRectangle(cornerRadius: EasyTokens.radiusMd))
            case .image: Thumbnail(item: item, library: state.library)
            case .video, .webScene:
                Label(item.kind.title, systemImage: item.kind.symbol)
                Text("Apply this wallpaper to view it on your desktop.").font(EasyTokens.hint)
            }
            ViewThatFits(in: .horizontal) {
                HStack { applyButtons }
                VStack(alignment: .leading) { applyButtons }
            }
            Menu("Apply to display") {
                ForEach(state.displays) { display in
                    Button(display.name) { state.selectWallpaper(item.id, displayID: display.id) }
                }
            }.disabled(state.displays.isEmpty)
            if item.kind == .image || item.kind == .video {
                Picker("Scaling", selection: Binding(get: { state.config.fitModeOverrides[item.id] ?? item.fitMode },
                        set: { mode in state.changeConfig { $0.fitModeOverrides[item.id] = mode } })) {
                    ForEach(ImageFitMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
            }
            if item.kind == .builtinScene || item.kind == .metalShader {
                Divider()
                SceneSliders(item: item)
            }
        }
    }
}

private struct DisplaysView: View {
    @EnvironmentObject private var state: AppState
    @State private var draggingID: String?
    @State private var dragStartOffset: DisplayCanvasOffset = .init()
    @State private var dragScale: CGFloat?

    var body: some View {
        ScrollView {
            VStack(spacing: EasyTokens.space3) {
                DashboardCard(String(localized: "Display arrangement"), systemImage: "display.2") {
                    GeometryReader { proxy in
                        ZStack {
                            Color.black
                            gridOverlay(size: proxy.size)
                            if let canvas = state.slices.first?.unifiedSizePoints {
                                let fitScale = min((proxy.size.width - 48) / max(1, canvas.width),
                                                   (proxy.size.height - 48) / max(1, canvas.height))
                                let scale = dragScale ?? fitScale
                                let width = canvas.width * scale, height = canvas.height * scale
                                ForEach(state.slices, id: \.display.id) { slice in
                                    let rect = slice.normalizedRectTopLeft
                                    let isDragging = draggingID == slice.display.id
                                    let offset = state.config.displayCanvasOffsets[slice.display.id] ?? .init()
                                    monitor(slice.display, offset: offset, isDragging: isDragging)
                                        .frame(width: max(40, width * rect.width - 4), height: max(30, height * rect.height - 4))
                                        .background((isDragging ? EasyTokens.accent.opacity(0.28) : .white.opacity(0.13)),
                                                    in: RoundedRectangle(cornerRadius: EasyTokens.radiusSm))
                                        .overlay(RoundedRectangle(cornerRadius: EasyTokens.radiusSm)
                                            .strokeBorder(isDragging ? EasyTokens.accent : .white.opacity(0.45),
                                                          lineWidth: isDragging ? 2 : 1))
                                        .position(x: proxy.size.width / 2 + width * (rect.midX - 0.5),
                                                  y: proxy.size.height / 2 + height * (rect.midY - 0.5))
                                        .zIndex(isDragging ? 1 : 0)
                                        .gesture(
                                            DragGesture(minimumDistance: 2, coordinateSpace: .named("displayCanvas"))
                                                .onChanged { value in
                                                    if draggingID != slice.display.id {
                                                        draggingID = slice.display.id
                                                        dragStartOffset = state.config.displayCanvasOffsets[slice.display.id] ?? .init()
                                                        dragScale = fitScale
                                                    }
                                                    let activeScale = max(0.001, dragScale ?? fitScale)
                                                    var nextX = (dragStartOffset.x + value.translation.width / activeScale).rounded()
                                                    // SwiftUI drag +Y is downward; AppKit canvas +Y is upward.
                                                    var nextY = (dragStartOffset.y - value.translation.height / activeScale).rounded()
                                                    if abs(nextX) <= 10 { nextX = 0 }
                                                    if abs(nextY) <= 10 { nextY = 0 }
                                                    state.updateDisplayOffset(DisplayCanvasOffset(x: nextX, y: nextY),
                                                                              for: slice.display.id)
                                                }
                                                .onEnded { _ in
                                                    draggingID = nil
                                                    dragScale = nil
                                                    state.flushConfig()
                                                }
                                        )
                                }
                            }
                        }.coordinateSpace(name: "displayCanvas")
                    }.frame(height: 295).clipShape(RoundedRectangle(cornerRadius: EasyTokens.radiusMd))
                    Text("Starts from macOS Display Settings. Drag a display or use the X/Y offsets below to match physical height and bezel gaps in Span mode.")
                        .font(EasyTokens.hint).foregroundStyle(EasyTokens.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LayoutPicker()
                } trailing: {
                    HStack(spacing: EasyTokens.space2) {
                        if !state.config.displayCanvasOffsets.isEmpty {
                            Button("Reset to macOS layout") { state.resetDisplayOffsets() }
                        }
                        Button("Refresh", systemImage: "arrow.clockwise", action: state.refreshDisplays)
                    }
                }
                ForEach(state.displays) { display in
                    let offset = state.config.displayCanvasOffsets[display.id] ?? .init()
                    DashboardCard(display.name, systemImage: "display") {
                        VStack(alignment: .leading, spacing: EasyTokens.space2) {
                            HStack {
                                Text(specs(display))
                                Spacer()
                                if state.config.layoutMode == .perDisplay {
                                    Picker("Wallpaper", selection: Binding(get: { state.config.resolvedWallpaperID(for: display.id) },
                                        set: { id in state.selectWallpaper(id, displayID: display.id) })) {
                                        ForEach(state.wallpapers) { item in Text(item.name).tag(item.id) }
                                    }.frame(maxWidth: 330)
                                } else { Text(assignment(display)) }
                            }
                            if state.displays.count > 1 {
                                Divider()
                                HStack(spacing: EasyTokens.space3) {
                                    Text("Wallpaper offset").font(EasyTokens.label).foregroundStyle(EasyTokens.inkSecondary)
                                    offsetStepper("X", value: offset.x) { newX in
                                        state.updateDisplayOffset(DisplayCanvasOffset(x: newX, y: offset.y), for: display.id)
                                    }
                                    offsetStepper("Y", value: offset.y) { newY in
                                        state.updateDisplayOffset(DisplayCanvasOffset(x: offset.x, y: newY), for: display.id)
                                    }
                                    Spacer()
                                    if !offset.isZero {
                                        Button("Reset") { state.resetDisplayOffsets(for: display.id) }
                                            .controlSize(.small)
                                    }
                                }
                            }
                        }
                    } trailing: {
                        if display.isMain { StatusChip(String(localized: "Main")) }
                    }
                }
            }
        }
    }

    private func gridOverlay(size: CGSize) -> some View {
        Canvas { context, canvasSize in
            let step: CGFloat = 24
            var path = Path()
            var x: CGFloat = step
            while x < canvasSize.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: canvasSize.height))
                x += step
            }
            var y: CGFloat = step
            while y < canvasSize.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: canvasSize.width, y: y))
                y += step
            }
            context.stroke(path, with: .color(.white.opacity(0.06)), lineWidth: 0.5)
        }.allowsHitTesting(false)
    }

    private func offsetStepper(_ axis: String, value: Double, set: @escaping (Double) -> Void) -> some View {
        let label = "\(Int(value.rounded())) pt"
        return HStack(spacing: EasyTokens.space1) {
            Text(axis).font(EasyTokens.label).foregroundStyle(EasyTokens.inkSecondary)
            Stepper(value: Binding(get: { value }, set: set), in: -4000...4000, step: 10) {
                Text(label).monospacedDigit().frame(minWidth: 54, alignment: .trailing)
            }.controlSize(.small)
        }
    }

    private func assignment(_ display: DisplayDescriptor) -> String {
        state.wallpaper(state.config.resolvedWallpaperID(for: display.id))?.name ?? String(localized: "Unavailable")
    }

    private func specs(_ display: DisplayDescriptor) -> String {
        let hz = display.refreshRateHz.formatted(.number.precision(.fractionLength(0...2)).locale(MetricFormat.appLocale))
        return "\(display.resolution) · \(hz) Hz"
    }

    private func monitor(_ display: DisplayDescriptor, offset: DisplayCanvasOffset, isDragging: Bool) -> some View {
        VStack(spacing: EasyTokens.space1) {
            if display.isMain {
                Text("Main").padding(.horizontal, 6).background(.white.opacity(0.2), in: Capsule())
            }
            Text(display.name).font(EasyTokens.headline)
            Text(specs(display))
            if !offset.isZero || isDragging {
                let delta = "Δ \(Int(offset.x.rounded())), \(Int(offset.y.rounded())) pt"
                Text(delta)
                    .foregroundStyle(isDragging ? .white : .white.opacity(0.85))
            } else {
                Text(assignment(display)).foregroundStyle(.white.opacity(0.75))
            }
        }.font(EasyTokens.label).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
            .monospacedDigit().padding(4).clipped()
    }
}

private struct ConnectorView: View {
    @EnvironmentObject private var state: AppState
    @State private var copied: String?
    private let examples = """
    easywallpapers displays
    easywallpapers list
    easywallpapers set deep-space-probe-16k --layout span
    easywallpapers params deep-space-probe-16k --set panSpeed=0.4

    easywallpapers://set?id=void-starfield-oled&layout=clone&display=all
    easywallpapers://pause
    easywallpapers://resume
    easywallpapers://open
    """

    var body: some View {
        ScrollView {
            VStack(spacing: EasyTokens.space3) {
                DashboardCard(String(localized: "Local IPC and CLI"), systemImage: "terminal") {
                    Text(state.directories.socketFileURL.path).font(EasyTokens.mono).textSelection(.enabled)
                    HStack {
                        InstallCLIButton()
                        copyButton(String(localized: "Copy CLI path"), text: state.cliURL.path)
                    }
                } trailing: {
                    StatusChip(state.ipcRunning ? String(localized: "Online") : String(localized: "Offline"),
                               state: state.ipcRunning ? .live : .neutral)
                }
                DashboardCard(String(localized: "MCP server configuration"), systemImage: "point.3.connected.trianglepath.dotted") {
                    Text(state.mcpConfigJSON()).font(EasyTokens.mono).textSelection(.enabled)
                    copyButton(String(localized: "Copy MCP config"), text: state.mcpConfigJSON())
                }
                DashboardCard(String(localized: "URL schemes and quick commands"), systemImage: "link") {
                    Text(examples).font(EasyTokens.mono).textSelection(.enabled)
                }
            }
        }
    }

    private func copyButton(_ title: String, text: String) -> some View {
        Button(copied == title ? String(localized: "Copied") : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = title
        }.task(id: copied) {
            guard copied == title else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }
}
