import SlicerKit
import SwiftUI
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case colors = "Farben", print = "Druck", object = "Modell"
    var id: String { rawValue }
}

struct ContentView: View {
    @State private var model: AppModel
    @State private var importing = false
    @State private var exporting = false
    @State private var sending = false
    @State private var showPrinter = false
    @State private var monitor: PrintMonitor?
    @State private var tab: PanelTab = .colors
    @State private var dropTargeted = false
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init(model: AppModel? = nil, tab: PanelTab = .colors) {
        _model = State(initialValue: model ?? AppModel())
        _tab = State(initialValue: tab)
    }

    private var empty: Bool { model.isEmpty }

    var body: some View {
        dialogs
            .task(id: scenePhase) { if scenePhase == .active { await model.watchPrints() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active { model.saveSession() } }
            .onChange(of: monitor?.printer.id) { _, id in model.monitoredPrinter = id }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                model.dropOtherResults()
            }
            .sensoryFeedback(.success, trigger: model.mode) { _, new in new == .preview }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            TopBar(model: model, exporting: $exporting, sending: $sending, showPrinter: $showPrinter, importing: $importing,
                   watch: openMonitor)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    viewport(panel: empty ? 0 : min(390, geo.size.width * 0.46) + 12)
                    .zIndex(0)
                    if !empty {
                        SidePanel(model: model, tab: $tab, exporting: $exporting, sending: $sending, showPrinter: $showPrinter)
                            .frame(width: min(390, geo.size.width * 0.46))
                            .padding([.trailing, .bottom], 12)
                            .zIndex(1)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.45), value: empty)
        .animation(.smooth(duration: 0.3), value: model.mode)
        .background(LinearGradient(colors: [Color(hex: 0x1B2029), Theme.canvas], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.stlModel, .threeMF], allowsMultipleSelection: true) { res in
            switch res {
            case .success(let urls): Task { await model.importFiles(urls) }
            case .failure(let e): model.alertMessage = e.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting,
                      document: GcodeDocument(data: model.result?.gcode ?? Data()),
                      contentType: .gcodeFile,
                      defaultFilename: model.exportName) { res in
            if case .failure(let e) = res { model.alertMessage = e.localizedDescription }
        }
    }

    private var dialogs: some View {
        layout
        .sheet(isPresented: $sending) {
            SendToPrinterSheet(model: model, watch: model.canWatchPrinter ? {
                sending = false
                // Erst das Blatt schließen lassen, dann die Druckansicht öffnen
                Task { try? await Task.sleep(for: .milliseconds(600)); openMonitor() }
            } : nil)
        }
        .fullScreenCover(isPresented: Binding(get: { monitor != nil }, set: { if !$0 { monitor = nil } })) {
            if let monitor { MonitorView(monitor: monitor) }
        }
        .sheet(isPresented: $showPrinter) { PrinterSheet(model: model) }
        .sheet(item: $model.pending3MF) { _ in ThreeMFPicker(model: model) }
        .alert("Projekt „\(model.pendingProject?.fileName ?? "")“ öffnen?",
               isPresented: Binding(get: { model.pendingProject != nil }, set: { if !$0 { model.pendingProject = nil } }),
               presenting: model.pendingProject) { p in
            Button("Alles ersetzen") { Task { await model.openProject(p) } }
            Button("Dazulegen") { Task { await model.addProjectObjects(p) } }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Es ist schon etwas geöffnet. „Alles ersetzen“ übernimmt auch die Einstellungen und Farben des Projekts.")
        }
        .alert("Hinweis", isPresented: Binding(get: { model.alertMessage != nil },
                                               set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private func openMonitor() {
        guard let p = model.printer, model.canWatchPrinter else { return }
        openMonitor(p, code: model.accessCode)
    }

    private func openMonitor(_ p: BambuPrinterConfig, code: String) {
        let m = PrintMonitor(printer: p, accessCode: code)
        m.onStatus = { [weak model = self.model] s in model?.printerReported(state: s.state, jobName: s.jobName, error: s.errorCode, printer: p.id) }
        monitor = m
    }

    /// Druck steht: Grund nennen und mit einem Tipp zur Druckansicht
    private func problemBanner(_ x: PrinterProblem) -> some View {
        Button {
            if let p = model.printers.first(where: { $0.id == x.printerID }) { openMonitor(p, code: model.accessCode(for: p.id)) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(Theme.danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(x.name) braucht Hilfe").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(x.text).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(3).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Theme.textSecondary)
            }
            .padding(14)
            .frame(maxWidth: 520)
            .glass(radius: 20)
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: 3D-Ansicht

    private func viewport(panel: CGFloat) -> some View {
        ZStack {
            // Die Szene ist breiter als ihr Platz: Sie läuft unter der Seitenleiste weiter,
            // die Mitte bleibt trotzdem in der Mitte der freien Fläche.
            GeometryReader { g in
                PlateSceneView(model: model)
                    .frame(width: g.size.width + 2 * panel, height: g.size.height + g.safeAreaInsets.bottom + 40)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08)],
                                         startPoint: .top, endPoint: .bottom))
                    .offset(x: -panel, y: -20)
            }
            .ignoresSafeArea(edges: .bottom)
            .opacity(empty ? 0.5 : 1)

            if empty {
                StartScreen(model: model, importing: $importing)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                HStack {
                    ToolRail(model: model, importing: $importing).padding(.leading, 16)
                    Spacer()
                }
                .transition(.move(edge: .leading).combined(with: .opacity))

                if model.objects.isEmpty {
                    VStack(spacing: 14) {
                        Text("Diese Platte ist leer").font(.title3.weight(.semibold)).foregroundStyle(.white)
                        Button { importing = true } label: { Label("Modell hinzufügen", systemImage: "plus") }
                            .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                    }
                    .padding(24)
                    .glass()
                    .transition(.opacity)
                }

                VStack {
                    if model.plates.count > 1 || model.plate.print != nil {
                        PlateStrip(model: model)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let x = model.printerProblem { problemBanner(x) }
                    Spacer()
                    BottomHUD(model: model, showColors: { tab = .colors })
                        .padding(.horizontal, 20)
                        .padding(.bottom, 18)
                }
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 3)
                    .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 28))
                    .padding(14)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: dropTargeted)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { ["stl", "3mf"].contains($0.pathExtension.lowercased()) }
            guard !files.isEmpty else {
                model.alertMessage = "Bitte STL- oder 3MF-Dateien ablegen."
                return false
            }
            // Sofort lesen: abgelegte Dateien sind nur kurz erreichbar
            var items: [(name: String, data: Data)] = []
            for url in files {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) { items.append((url.lastPathComponent, d)) }
            }
            Task { await model.importFileData(items) }
            return !items.isEmpty
        } isTargeted: { dropTargeted = $0 }
    }
}

// MARK: - Kopfzeile

private struct TopBar: View {
    @Bindable var model: AppModel
    @Binding var exporting: Bool
    @Binding var sending: Bool
    @Binding var showPrinter: Bool
    @Binding var importing: Bool
    let watch: () -> Void
    @State private var project: ProjectDocument?

    private var fresh: Bool { model.result != nil && !model.resultIsStale }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ZStack {
                HStack(spacing: 14) {
                    LayerMark().frame(width: 32, height: 32)
                    Text("Lamina").font(.system(.title3, design: .rounded).weight(.bold))
                    Spacer()
                    actions
                }
                modes
            }
            .frame(minWidth: 1000)
            // Hochformat und geteilter Bildschirm
            HStack(spacing: 12) {
                LayerMark().frame(width: 32, height: 32)
                modes
                Spacer(minLength: 0)
                actions
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .animation(.snappy(duration: 0.3), value: fresh)
        .animation(.snappy(duration: 0.3), value: model.isSlicing)
        .fileExporter(isPresented: Binding(get: { project != nil }, set: { if !$0 { project = nil } }),
                      document: project, contentType: .threeMF, defaultFilename: model.projectFileName) { [data = project?.data] res in
            switch res {
            case .success(let url): if let data { model.projectSaved(name: url.lastPathComponent, data: data) }
            case .failure(let e): model.alertMessage = e.localizedDescription
            }
        }
    }

    @ViewBuilder private var modes: some View {
        if !model.objects.isEmpty {
            ModeSwitch(mode: $model.mode, previewAvailable: model.result != nil).transition(.opacity)
        }
    }

    private var actions: some View {
        HStack(spacing: 14) {
            if model.canWatchPrinter {
                Button(action: watch) {
                    Image(systemName: "video.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(PressStyle())
                .hoverEffect(.lift)
                .accessibilityLabel("Druck ansehen")
            }
            PrinterChip(model: model, showPrinter: $showPrinter)
            if !model.isEmpty {
                mainAction
                moreMenu
            }
        }
    }

    /// Immer genau ein nächster Schritt
    @ViewBuilder private var mainAction: some View {
        if case .slicing(let p) = model.sliceState {
            Button { model.cancelSlicing() } label: {
                HStack(spacing: 10) {
                    Text("\(Int(p * 100)) %").monospacedDigit().contentTransition(.numericText())
                    Image(systemName: "xmark").font(.footnote.weight(.bold))
                }
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 128, height: 44)
                .background(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.1))
                        Rectangle().fill(Theme.accentGradient).frame(width: 128 * max(0.04, p))
                            .animation(.linear(duration: 0.12), value: p)
                    }
                }
                .clipShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Slicen abbrechen, \(Int(p * 100)) Prozent")
        } else if fresh && model.printerReady {
            big("Drucken", "paperplane.fill") { sending = true }
        } else if fresh {
            big("Drucker verbinden", "printer.fill") { showPrinter = true }
        } else {
            big("Slicen", "square.3.layers.3d") { model.slice() }
                .disabled(model.objects.isEmpty)
                .opacity(model.objects.isEmpty ? 0.4 : 1)
        }
    }

    private func big(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(minWidth: 128, minHeight: 44)
                .background(Theme.accentGradient, in: Capsule())
        }
        .buttonStyle(PressStyle())
        .hoverEffect(.lift)
    }

    private var moreMenu: some View {
        Menu {
            Button { importing = true } label: { Label("Datei öffnen", systemImage: "folder") }
            Button { withAnimation(.snappy) { model.addPlate() } } label: { Label("Neue Platte", systemImage: "rectangle.stack.badge.plus") }
            Button { Task { if let d = await model.makeProject() { project = ProjectDocument(data: d) } } } label: {
                Label("Projekt sichern", systemImage: "square.and.arrow.down")
            }
            if fresh {
                Button { exporting = true } label: { Label("G-Code sichern", systemImage: "square.and.arrow.up") }
                Button { model.slice() } label: { Label("Neu slicen", systemImage: "arrow.clockwise") }
            }
            Divider()
            Button(role: .destructive) { withAnimation { model.deleteAll() } } label: {
                Label("Platte leeren", systemImage: "trash")
            }
            if model.plates.count > 1 {
                Button(role: .destructive) { withAnimation { model.closeAll() } } label: {
                    Label("Alle Platten schließen", systemImage: "xmark.square")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Color.white.opacity(0.08), in: Circle())
        }
        .disabled(model.isSlicing)
        .accessibilityLabel("Mehr")
    }
}

/// Gestapelte Schichten als Bildmarke
struct LayerMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accentGradient)
            VStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule()
                        .fill(.white.opacity(1 - Double(i) * 0.16))
                        .frame(width: 8 + CGFloat(i) * 3.5, height: 3)
                }
            }
            .offset(y: 1)
        }
    }
}

/// Umschalter Vorbereiten / Vorschau
private struct ModeSwitch: View {
    @Binding var mode: WorkMode
    let previewAvailable: Bool
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(WorkMode.allCases) { m in
                let selected = mode == m
                Button {
                    withAnimation(.snappy(duration: 0.25)) { mode = m }
                } label: {
                    Text(m.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .foregroundStyle(selected ? .white : Theme.textSecondary)
                        .background {
                            if selected {
                                Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "mode", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(m == .preview && !previewAvailable)
                .opacity(m == .preview && !previewAvailable ? 0.4 : 1)
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.06), in: Capsule())
        .fixedSize()
    }
}

/// Aktiver Drucker; tippen öffnet Auswahl und Verbindung
private struct PrinterChip: View {
    @Bindable var model: AppModel
    @Binding var showPrinter: Bool

    var body: some View {
        if model.printers.count > 1 {
            Menu {
                ForEach(model.printers) { p in
                    Button { model.selectedPrinterID = p.id } label: {
                        Label(p.name == p.shortModel ? p.name : "\(p.name) (\(p.shortModel))",
                              systemImage: p.id == model.printer?.id ? "checkmark" : "printer")
                    }
                }
                Divider()
                Button { showPrinter = true } label: { Label("Drucker verwalten", systemImage: "gearshape") }
            } label: { chip }
        } else {
            Button { showPrinter = true } label: { chip }.buttonStyle(PressStyle())
        }
    }

    private var chip: some View {
        HStack(spacing: 9) {
            Circle().fill(model.printerReady ? Theme.success : Theme.warning).frame(width: 9, height: 9)
            Text(model.printer?.name ?? "Drucker").font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(Color.white.opacity(0.08), in: Capsule())
        .accessibilityLabel("Drucker \(model.printer?.name ?? ""), \(model.printerReady ? "eingerichtet" : "nicht eingerichtet")")
    }
}

private struct PrinterSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { PrinterPanel(model: model).padding(16).frame(maxWidth: 640).frame(maxWidth: .infinity) }
                .background(Theme.panel)
                .navigationTitle("Drucker")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
        }
        .preferredColorScheme(.dark)
        .largeSheet()
        .onDisappear { if model.printerReady { Task { await model.refreshTrays(silent: true) } } }
    }
}

// MARK: - Werkzeuge

private struct ToolRail: View {
    @Bindable var model: AppModel
    @Binding var importing: Bool

    var body: some View {
        VStack(spacing: 4) {
            if model.mode == .prepare {
                Button { importing = true } label: { Label("Modell hinzufügen", systemImage: "plus") }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(model.isSlicing)
                Button { withAnimation(.smooth) { model.arrange() } } label: { Label("Anordnen", systemImage: "square.grid.2x2") }
                    .buttonStyle(ToolButtonStyle())
            }
            Button { model.cameraResetToken += 1 } label: { Label("Ansicht zurücksetzen", systemImage: "viewfinder") }
                .buttonStyle(ToolButtonStyle())
            if model.mode == .prepare {
                Capsule().fill(Color.white.opacity(0.14)).frame(width: 22, height: 1).padding(.vertical, 3)
                Button { withAnimation(.smooth) { model.history.undo() } } label: { Label("Rückgängig", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(!model.history.canUndo || model.isSlicing)
                    .opacity(model.history.canUndo ? 1 : 0.35)
                    .keyboardShortcut("z", modifiers: .command)
                if model.history.canRedo {
                    Button { withAnimation(.smooth) { model.history.redo() } } label: { Label("Wiederholen", systemImage: "arrow.uturn.forward") }
                        .buttonStyle(ToolButtonStyle())
                        .disabled(model.isSlicing)
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .transition(.opacity.combined(with: .scale))
                }
            }
        }
        .padding(5)
        .glass(radius: 27)
        .animation(.snappy(duration: 0.25), value: model.history.canRedo)
    }
}

private struct BottomHUD: View {
    @Bindable var model: AppModel
    let showColors: () -> Void

    var body: some View {
        ZStack {
            if model.mode == .preview, let r = model.result, r.layerCount > 0 {
                LayerScrubber(model: model, result: r, showColors: showColors)
                    .frame(maxWidth: 720)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let o = model.selected {
                ObjectBar(model: model, object: o)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: model.selectedID)
    }
}

/// Die häufigsten Handgriffe am ausgewählten Objekt
private struct ObjectBar: View {
    let model: AppModel
    let object: PlateObject

    private var fits: Bool {
        object.fits(bedX: model.settings.bedSizeX, bedY: model.settings.bedSizeY, maxZ: model.settings.maxHeight)
    }

    var body: some View {
        VStack(spacing: 10) {
            if !fits {
                Label("Das Objekt ragt über die Druckplatte hinaus.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.warning)
                    .padding(.horizontal, 14).padding(.vertical, 8).glass(radius: 16)
            }
            if model.layingFlat {
                Text("Tippe auf die Fläche, die unten liegen soll.")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8).glass(radius: 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 2) {
                action("Auflegen", "arrow.down.to.line", tint: model.layingFlat ? Theme.accent : .white) { model.layingFlat.toggle() }
                action("Kippen", "rotate.3d") { turn(\.x) }
                action("Drehen", "rotate.right") { turn(\.z) }
                action("Duplizieren", "plus.square.on.square") { model.duplicateSelected() }
                action("Entfernen", "trash", tint: Theme.danger) { model.deleteSelected() }
            }
            .padding(5)
            .glass(radius: 24)
        }
        .animation(.snappy(duration: 0.25), value: model.layingFlat)
        .onDisappear { model.layingFlat = false }
    }

    private func turn(_ axis: WritableKeyPath<SIMD3<Double>, Double>) {
        var r = object.rotation
        r[keyPath: axis] += 90
        if r[keyPath: axis] > 180 { r[keyPath: axis] -= 360 }
        object.rotation = r
        model.objectChanged()
    }

    private func action(_ title: String, _ symbol: String, tint: Color = .white, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Text(title).font(.caption2.weight(.medium))
            }
            .foregroundStyle(tint)
            .frame(width: 70, height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

/// Schicht-Regler der Vorschau
private struct LayerScrubber: View {
    @Bindable var model: AppModel
    let result: SliceResult
    let showColors: () -> Void

    var body: some View {
        let maxLayer = result.layerCount - 1
        let current = min(model.previewLayer, maxLayer)
        HStack(spacing: 14) {
            Button { model.playLayers() } label: { Label("Abspielen", systemImage: "play.fill") }
                .buttonStyle(ToolButtonStyle(active: model.isPlayingLayers))
            VStack(spacing: 2) {
                HStack {
                    Text("Schicht \(current + 1) von \(result.layerCount)").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 6)
                    Text("\(result.layerZ(current).formatted(.number.precision(.fractionLength(1)))) mm")
                        .font(.subheadline).foregroundStyle(Theme.textSecondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Slider(value: Binding(get: { Double(current) }, set: { model.showLayer(Int($0.rounded())) }),
                       in: 0...Double(max(1, maxLayer)), step: 1)
            }
            Button { model.onlyCurrentLayer.toggle() } label: {
                Label("Nur diese Schicht", systemImage: "square.2.layers.3d.top.filled")
            }
            .buttonStyle(ToolButtonStyle(active: model.onlyCurrentLayer))
            if current > 0 && model.settings.supportsMulticolor {
                // Unterkante dieser Schicht = Oberkante der vorherigen
                PickMenu(model: model, trays: model.printerTrays.filter { $0.isKnownUnit }, pick: { p in
                    model.addColorChange(z: result.layerZ(current - 1), pick: p)
                    showColors()
                    withAnimation { model.mode = .prepare }
                }, fromProfiles: nil) {
                    Image(systemName: "paintpalette.fill").font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Ab dieser Schicht andere Farbe")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glass(radius: 28)
    }
}

// MARK: - Seitenbereich

private struct SidePanel: View {
    @Bindable var model: AppModel
    @Binding var tab: PanelTab
    @Binding var exporting: Bool
    @Binding var sending: Bool
    @Binding var showPrinter: Bool
    @Namespace private var ns

    var body: some View {
        VStack(spacing: 0) {
            if model.mode == .prepare { tabs }
            ScrollView {
                Group {
                    if model.mode == .preview {
                        ResultPanel(model: model, exporting: $exporting, sending: $sending)
                    } else {
                        switch tab {
                        case .colors: FilamentPanel(model: model, showPrinter: $showPrinter)
                        case .print: SettingsPanel(model: model)
                        case .object: ObjectPanel(model: model)
                        }
                    }
                }
                .padding(12)
                .transition(.opacity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.hairline))
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { t in
                let on = tab == t
                Button {
                    withAnimation(.snappy(duration: 0.25)) { tab = t }
                } label: {
                    Text(t.rawValue)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(on ? .white : Theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            if on {
                                Capsule().fill(Color.white.opacity(0.14)).matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.05), in: Capsule())
        .padding([.horizontal, .top], 12)
    }
}

// MARK: - Vorschau in Xcode

#if DEBUG
extension AppModel {
    /// Zwei Kugeln mit gefülltem AMS, nur für die Xcode-Vorschau
    static func demo(objects count: Int = 1, change: Bool = false, slice doSlice: Bool = false) -> AppModel {
        let m = AppModel()
        m.settings = .standard(printer: "Bambu Lab X2D")
        m.printerTrays = [
            AMSTray(amsId: 0, slot: 0, colorHex: "#F2F2F2", type: "PLA", trayInfoIdx: "GFA00", subBrand: "PLA Basic", extruder: 1),
            AMSTray(amsId: 0, slot: 1, colorHex: "#00AE42", type: "PLA", trayInfoIdx: "GFA00", subBrand: "PLA Basic", extruder: 1),
            AMSTray(amsId: 0, slot: 2, colorHex: "#0A6CFF", type: "PETG", trayInfoIdx: "GFG00", subBrand: "PETG Basic", extruder: 1),
            AMSTray(amsId: 0, slot: 3, colorHex: "#FFC72C", type: "PLA", trayInfoIdx: "GFA01", subBrand: "PLA Matte", extruder: 1),
            AMSTray(amsId: 128, slot: 0, colorHex: "#C52C18", type: "PLA", trayInfoIdx: "GFA00", subBrand: "PLA Basic", extruder: 0)
        ]
        m.syncWithTrays()
        guard count > 0 else { return m }
        Task {
            for _ in 0..<count { await m.loadSample() }
            m.paint(.tray(m.printerTrays[1]), targets: m.objects.flatMap(\.allColors))
            if count > 1 { m.paint(.tray(m.printerTrays[4]), targets: m.objects[1].allColors) }
            if change { m.addColorChange(z: 14, pick: .tray(m.printerTrays[4])) }
            if doSlice { m.slice() }
        }
        return m
    }
}

#Preview("Start", traits: .landscapeLeft) { ContentView(model: .demo(objects: 0)) }
#Preview("Farbwechsel", traits: .landscapeLeft) { ContentView(model: .demo(change: true)) }
#Preview("Zwei Objekte", traits: .landscapeLeft) { ContentView(model: .demo(objects: 2)) }
#Preview("Druck", traits: .landscapeLeft) { ContentView(model: .demo(), tab: .print) }
#Preview("Vorschau", traits: .landscapeLeft) { ContentView(model: .demo(change: true, slice: true)) }
#endif
