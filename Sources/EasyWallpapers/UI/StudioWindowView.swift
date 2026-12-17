import EasyKit
import EasyWallpapersCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum StudioPage: CaseIterable {
    case library, displays, connector
    var title: String { switch self { case .library: String(localized: "Library"); case .displays: String(localized: "Displays"); case .connector: String(localized: "AI Connector") } }
    var symbol: String { switch self { case .library: "square.grid.2x2"; case .displays: "display.2"; case .connector: "terminal" } }
}

struct StudioWindowView: View {
    @State private var page: StudioPage? = .library
    var body: some View {
        NavigationSplitView {
            List(StudioPage.allCases, id: \.self, selection: $page) { s in Label(s.title, systemImage: s.symbol).foregroundStyle(EasyTokens.ink).tag(s) }
                .listStyle(.sidebar).navigationSplitViewColumnWidth(min: 155, ideal: 175, max: 215)
        } detail: {
            VStack(alignment: .leading, spacing: EasyTokens.space3) {
                Text((page ?? .library).title).font(EasyTokens.windowTitle).foregroundStyle(EasyTokens.ink)
                ErrorNotice()
                switch page ?? .library { case .library: LibraryView(); case .displays: DisplaysView(); case .connector: ConnectorView() }
            }.padding(EasyTokens.space4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(EasyTokens.surfaceWindow)
        }.frame(minWidth: 960, minHeight: 610).font(EasyTokens.body).symbolRenderingMode(.monochrome).tint(EasyTokens.inkSecondary)
    }
}

private enum LibraryFilter: CaseIterable {
    case all, scenes, images, videos, other
    var title: String {
        switch self { case .all: String(localized: "All"); case .scenes: String(localized: "3D scenes"); case .images: String(localized: "Images")
                      case .videos: String(localized: "Videos"); case .other: String(localized: "Shaders & web") }
    }
    func includes(_ i: WallpaperItem) -> Bool {
        switch self { case .all: true; case .scenes: i.kind == .builtinScene; case .images: i.kind == .image
                      case .videos: i.kind == .video; case .other: i.kind == .metalShader || i.kind == .webScene }
    }
}

private extension WallpaperKind {
    var title: String {
        switch self { case .builtinScene: String(localized: "3D scene"); case .image: String(localized: "Image"); case .video: String(localized: "Video")
                      case .metalShader: String(localized: "Metal shader"); case .webScene: String(localized: "Web scene") }
    }
    var symbol: String {
        switch self { case .builtinScene: "sparkles"; case .image: "photo"; case .video: "film"; case .metalShader: "chevron.left.forwardslash.chevron.right"; case .webScene: "globe" }
    }
}

private extension ImageFitMode {
    var title: String { switch self { case .fill: String(localized: "Fill"); case .fit: String(localized: "Fit"); case .stretch: String(localized: "Stretch"); case .center: String(localized: "Center") } }
}

private struct LibraryView: View {
    @EnvironmentObject private var state: AppState
    @State private var filter = LibraryFilter.all; @State private var removing: WallpaperItem?; @State private var targeted = false
    private var items: [WallpaperItem] { state.wallpapers.filter(filter.includes) }

    var body: some View {
        VStack(spacing: EasyTokens.space3) {
            HStack {
                Picker("Filter wallpapers", selection: $filter) { ForEach(LibraryFilter.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                Spacer(); Button("Add wallpaper…", systemImage: "plus", action: openFiles)
            }
            HStack(alignment: .top, spacing: EasyTokens.space3) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: EasyTokens.space3)], spacing: EasyTokens.space3) {
                        ForEach(items) { item in
                            WallpaperCard(item: item).contextMenu {
                                Button("Apply span") { state.selectWallpaper(item.id, layoutMode: .span) }
                                Button("Apply clone") { state.selectWallpaper(item.id, layoutMode: .clone) }
                                if !item.isBuiltIn { Divider(); Button("Remove…", role: .destructive) { removing = item } }
                            }
                        }
                    }.padding(2)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).overlay {
                    if items.isEmpty {
                        ContentUnavailableView("No wallpapers here", systemImage: "photo.on.rectangle",
                            description: Text("Drop an image, video, Metal shader, HTML file or web folder here."))
                    }
                }
                if let item = state.wallpaper(state.selectedWallpaperID) ?? items.first { ScrollView { Inspector(item: item).id(item.id) }.frame(width: 326) }
            }
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: EasyTokens.radiusCard).strokeBorder(EasyTokens.accent, lineWidth: 3).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for p in providers {
                p.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, err in
                    let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    Task { @MainActor in if let url { await add(url) } else { state.lastError = err?.localizedDescription ?? String(localized: "Couldn’t read this file.") } }
                }
            }
            return !providers.isEmpty
        }
        .confirmationDialog("Remove wallpaper?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("Remove", role: .destructive) { Task { do { try await state.removeWallpaper(id: item.id) } catch { state.lastError = error.localizedDescription } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This deletes the library copy of \($0.name).") }
    }

    private func openFiles() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp", "bmp", "mp4", "mov", "m4v", "metal", "html"].compactMap { UTType(filenameExtension: $0) } + [.folder]
        p.message = String(localized: "Choose images, videos, Metal shaders, HTML files or folders containing index.html.")
        p.begin { res in guard res == .OK else { return }; let urls = p.urls; Task { @MainActor in for u in urls { await add(u) } } }
    }

    private func add(_ url: URL) async {
        do { try await state.importFile(url: url); filter = .all }
        catch WallpaperLibraryError.invalidSource { state.lastError = String(localized: "Choose a supported image, video, Metal shader, HTML file or folder containing index.html.") }
        catch WallpaperLibraryError.unsafePath { state.lastError = String(localized: "The folder contains an unsafe link or an unsupported file.") }
        catch { state.lastError = error.localizedDescription }
    }
}

private struct WallpaperCard: View {
    @EnvironmentObject private var state: AppState; let item: WallpaperItem
    private var subtitle: String { item.pixelWidth.flatMap { w in item.pixelHeight.map { "\(item.kind.title) · \(w) × \($0)" } } ?? item.kind.title }
    var body: some View {
        let sel = state.selectedWallpaperID == item.id
        Button { state.selectedWallpaperID = item.id } label: {
            VStack(alignment: .leading, spacing: EasyTokens.space1) {
                Thumbnail(item: item, library: state.library).overlay(alignment: .topTrailing) {
                    if state.isActive(item.id) {
                        Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(EasyTokens.live)
                            .background(.black, in: Circle()).padding(EasyTokens.space2).accessibilityLabel("Active")
                    }
                }
                Text(item.name).font(EasyTokens.headline).lineLimit(1)
                Text(subtitle).font(EasyTokens.hint).monospacedDigit().foregroundStyle(EasyTokens.inkSecondary)
            }.padding(EasyTokens.space2).background(EasyTokens.surfaceCard, in: RoundedRectangle(cornerRadius: EasyTokens.radiusCard))
                .overlay(RoundedRectangle(cornerRadius: EasyTokens.radiusCard).strokeBorder(sel ? EasyTokens.accent : EasyTokens.hairline, lineWidth: sel ? 2 : 0.5))
        }.buttonStyle(.plain).accessibilityAddTraits(sel ? .isSelected : [])
    }
}

private enum ThumbnailCache {
    static let store: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 64; c.totalCostLimit = 24 * 1024 * 1024; return c }()
    static func key(for item: WallpaperItem) -> NSString { "\(item.id):\(item.createdAt.timeIntervalSince1970)" as NSString }
}

private struct Thumbnail: View {
    let item: WallpaperItem; let library: WallpaperLibrary; @State private var image: NSImage?
    var body: some View {
        Color.black.aspectRatio(16 / 9, contentMode: .fit).overlay {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: item.kind.symbol).font(.largeTitle).foregroundStyle(.white.opacity(0.7)) }
        }.clipShape(RoundedRectangle(cornerRadius: EasyTokens.radiusMd)).task(id: item.id) {
            let key = ThumbnailCache.key(for: item)
            if let cached = ThumbnailCache.store.object(forKey: key) { image = cached; return }
            let bmp = await Task.detached(priority: .utility) { [item, library] in Self.load(item, library: library) }.value
            if !Task.isCancelled, let bmp {
                let img = NSImage(cgImage: bmp, size: .zero)
                ThumbnailCache.store.setObject(img, forKey: key, cost: bmp.width * bmp.height * 4); image = img
            }
        }
    }

    nonisolated private static func load(_ item: WallpaperItem, library: WallpaperLibrary) -> CGImage? {
        if item.isBuiltIn { return try? MetalSnapshotRenderer.renderImage(scene: item.builtinScene, width: 512, height: 288, time: 12) }
        guard item.kind == .image, let url = library.resolveAssetURL(for: item), let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 720] as CFDictionary)
    }
}

struct MetalPreviewRepresentable: NSViewRepresentable {
    let item: WallpaperItem; let library: WallpaperLibrary; let parameters: SceneParameters
    func makeNSView(context: Context) -> NSView {
        do { return try DeepSpaceMetalView(frame: CGRect(x: 0, y: 0, width: 288, height: 162), scene: item.builtinScene ?? .deepSpaceProbe16K,
                                           customShaderSource: library.shaderSource(for: item), parameters: parameters, preferredFramesPerSecond: 30) }
        catch { return NSTextField(wrappingLabelWithString: error.localizedDescription) }
    }
    func updateNSView(_ view: NSView, context: Context) { (view as? DeepSpaceMetalView)?.updateParameters(parameters) }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? DeepSpaceMetalView)?.pause() }
}

private struct Inspector: View {
    @EnvironmentObject private var state: AppState; let item: WallpaperItem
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
            case .video, .webScene: Label(item.kind.title, systemImage: item.kind.symbol); Text("Apply this wallpaper to view it on your desktop.").font(EasyTokens.hint)
            }
            ViewThatFits(in: .horizontal) { HStack { applyButtons }; VStack(alignment: .leading) { applyButtons } }
            Menu("Apply to display") { ForEach(state.displays) { d in Button(d.name) { state.selectWallpaper(item.id, displayID: d.id) } } }.disabled(state.displays.isEmpty)
            if item.kind == .image || item.kind == .video {
                Picker("Scaling", selection: Binding(get: { state.config.fitModeOverrides[item.id] ?? item.fitMode },
                                                     set: { m in state.changeConfig { $0.fitModeOverrides[item.id] = m } })) {
                    ForEach(ImageFitMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            if item.kind == .builtinScene || item.kind == .metalShader { Divider(); SceneSliders(item: item) }
        }
    }
}

private struct DisplaysView: View {
    @EnvironmentObject private var state: AppState
    @State private var draggingID: String?; @State private var dragStartOffset = DisplayCanvasOffset(); @State private var dragScale: CGFloat?

    var body: some View {
        ScrollView {
            VStack(spacing: EasyTokens.space3) {
                DashboardCard(String(localized: "Display arrangement"), systemImage: "display.2") {
                    GeometryReader { proxy in
                        ZStack {
                            Color.black
                            Canvas { ctx, sz in
                                var path = Path()
                                for x in stride(from: CGFloat(24), to: sz.width, by: 24) { path.move(to: .init(x: x, y: 0)); path.addLine(to: .init(x: x, y: sz.height)) }
                                for y in stride(from: CGFloat(24), to: sz.height, by: 24) { path.move(to: .init(x: 0, y: y)); path.addLine(to: .init(x: sz.width, y: y)) }
                                ctx.stroke(path, with: .color(.white.opacity(0.06)), lineWidth: 0.5)
                            }.allowsHitTesting(false)
                            if let canvas = state.slices.first?.unifiedSizePoints, canvas.width > 0, canvas.height > 0 {
                                let fit = min((proxy.size.width - 48) / canvas.width, (proxy.size.height - 48) / canvas.height)
                                let scale = max(0.001, dragScale ?? fit), width = canvas.width * scale, height = canvas.height * scale
                                ForEach(state.slices, id: \.display.id) { slice in
                                    let r = slice.normalizedRectTopLeft, dragging = draggingID == slice.display.id
                                    let offset = state.config.displayCanvasOffsets[slice.display.id] ?? .init()
                                    monitor(slice.display, offset: offset, isDragging: dragging)
                                        .frame(width: max(40, width * r.width - 4), height: max(30, height * r.height - 4))
                                        .background(dragging ? EasyTokens.accent.opacity(0.28) : .white.opacity(0.13), in: RoundedRectangle(cornerRadius: EasyTokens.radiusSm))
                                        .overlay(RoundedRectangle(cornerRadius: EasyTokens.radiusSm).strokeBorder(dragging ? EasyTokens.accent : .white.opacity(0.45), lineWidth: dragging ? 2 : 1))
                                        .position(x: proxy.size.width / 2 + width * (r.midX - 0.5), y: proxy.size.height / 2 + height * (r.midY - 0.5)).zIndex(dragging ? 1 : 0)
                                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("displayCanvas")).onChanged { v in
                                            if draggingID != slice.display.id { draggingID = slice.display.id; dragStartOffset = state.config.displayCanvasOffsets[slice.display.id] ?? .init(); dragScale = fit }
                                            let s = max(0.001, dragScale ?? fit)
                                            var nx = (dragStartOffset.x + v.translation.width / s).rounded(), ny = (dragStartOffset.y - v.translation.height / s).rounded()
                                            if abs(nx) <= 10 { nx = 0 }; if abs(ny) <= 10 { ny = 0 }
                                            state.updateDisplayOffset(.init(x: nx, y: ny), for: slice.display.id)
                                        }.onEnded { _ in draggingID = nil; dragScale = nil; state.flushConfig() })
                                }
                            }
                        }.coordinateSpace(name: "displayCanvas")
                    }.frame(height: 295).clipShape(RoundedRectangle(cornerRadius: EasyTokens.radiusMd))
                    Text("Starts from macOS Display Settings. Drag a display or use the X/Y offsets below to match physical height and bezel gaps in Span mode.")
                        .font(EasyTokens.hint).foregroundStyle(EasyTokens.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    LayoutPicker()
                } trailing: {
                    HStack(spacing: EasyTokens.space2) {
                        if !state.config.displayCanvasOffsets.isEmpty { Button("Reset to macOS layout") { state.resetDisplayOffsets() } }
                        Button("Refresh", systemImage: "arrow.clockwise", action: state.refreshDisplays)
                    }
                }
                ForEach(state.displays) { d in
                    let off = state.config.displayCanvasOffsets[d.id] ?? .init()
                    DashboardCard(d.name, systemImage: "display") {
                        VStack(alignment: .leading, spacing: EasyTokens.space2) {
                            HStack {
                                Text(specs(d)); Spacer()
                                if state.config.layoutMode == .perDisplay {
                                    Picker("Wallpaper", selection: Binding(get: { state.config.resolvedWallpaperID(for: d.id) }, set: { state.selectWallpaper($0, displayID: d.id) })) {
                                        ForEach(state.wallpapers) { Text($0.name).tag($0.id) }
                                    }.frame(maxWidth: 330)
                                } else { Text(assignment(d)) }
                            }
                            if state.displays.count > 1 {
                                Divider()
                                HStack(spacing: EasyTokens.space3) {
                                    Text("Wallpaper offset").font(EasyTokens.label).foregroundStyle(EasyTokens.inkSecondary)
                                    offsetStepper("X", value: off.x) { state.updateDisplayOffset(.init(x: $0, y: off.y), for: d.id) }
                                    offsetStepper("Y", value: off.y) { state.updateDisplayOffset(.init(x: off.x, y: $0), for: d.id) }
                                    Spacer()
                                    if !off.isZero { Button("Reset") { state.resetDisplayOffsets(for: d.id) }.controlSize(.small) }
                                }
                            }
                        }
                    } trailing: { if d.isMain { StatusChip(String(localized: "Main")) } }
                }
            }
        }
    }

    private func offsetStepper(_ axis: String, value: Double, set: @escaping (Double) -> Void) -> some View {
        let label = "\(Int(value.rounded())) pt"
        return HStack(spacing: EasyTokens.space1) {
            Text(axis).font(EasyTokens.label).foregroundStyle(EasyTokens.inkSecondary)
            Stepper(value: Binding(get: { value }, set: set), in: -4000...4000, step: 10) { Text(label).monospacedDigit().frame(minWidth: 54, alignment: .trailing) }.controlSize(.small)
        }
    }

    private func assignment(_ d: DisplayDescriptor) -> String { state.wallpaper(state.config.resolvedWallpaperID(for: d.id))?.name ?? String(localized: "Unavailable") }
    private func specs(_ d: DisplayDescriptor) -> String { "\(d.resolution) · \(d.refreshRateHz.formatted(.number.precision(.fractionLength(0...2)).locale(MetricFormat.appLocale))) Hz" }

    private func monitor(_ d: DisplayDescriptor, offset: DisplayCanvasOffset, isDragging: Bool) -> some View {
        VStack(spacing: EasyTokens.space1) {
            if d.isMain { Text("Main").padding(.horizontal, 6).background(.white.opacity(0.2), in: Capsule()) }
            Text(d.name).font(EasyTokens.headline); Text(specs(d))
            if !offset.isZero || isDragging {
                let delta = "Δ \(Int(offset.x.rounded())), \(Int(offset.y.rounded())) pt"
                Text(delta).foregroundStyle(isDragging ? .white : .white.opacity(0.85))
            } else { Text(assignment(d)).foregroundStyle(.white.opacity(0.75)) }
        }.font(EasyTokens.label).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white).monospacedDigit().padding(4).clipped()
    }
}

private struct ConnectorView: View {
    @EnvironmentObject private var state: AppState; @State private var copied: String?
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
                    HStack { InstallCLIButton(); copyButton(String(localized: "Copy CLI path"), text: state.cliURL.path) }
                } trailing: { StatusChip(state.ipcRunning ? String(localized: "Online") : String(localized: "Offline"), state: state.ipcRunning ? .live : .neutral) }
                DashboardCard(String(localized: "MCP server configuration"), systemImage: "point.3.connected.trianglepath.dotted") {
                    Text(state.mcpConfigJSON()).font(EasyTokens.mono).textSelection(.enabled)
                    copyButton(String(localized: "Copy MCP config"), text: state.mcpConfigJSON())
                }
                DashboardCard(String(localized: "URL schemes and quick commands"), systemImage: "link") { Text(examples).font(EasyTokens.mono).textSelection(.enabled) }
            }
        }
    }

    private func copyButton(_ title: String, text: String) -> some View {
        Button(copied == title ? String(localized: "Copied") : title) {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); copied = title
        }.task(id: copied) { guard copied == title else { return }; do { try await Task.sleep(for: .seconds(2)) } catch { return }; copied = nil }
    }
}
