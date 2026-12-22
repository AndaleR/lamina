import SlicerKit
import SwiftUI
import UniformTypeIdentifiers

enum InspectorTab: String, CaseIterable, Identifiable {
    case objects, settings, result, printer
    var id: String { rawValue }

    var title: String {
        switch self {
        case .objects: return "Objekte"
        case .settings: return "Profil"
        case .result: return "Ergebnis"
        case .printer: return "Drucker"
        }
    }

    var symbol: String {
        switch self {
        case .objects: return "cube"
        case .settings: return "slider.horizontal.3"
        case .result: return "chart.bar.doc.horizontal"
        case .printer: return "printer"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .objects: return "cube.fill"
        case .settings: return "slider.horizontal.3"
        case .result: return "chart.bar.doc.horizontal.fill"
        case .printer: return "printer.fill"
        }
    }
}

struct ContentView: View {
    @State private var model = AppModel()
    @State private var importing = false
    @State private var exporting = false
    @State private var sending = false
    @State private var tab: InspectorTab = .objects
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(model: model, tab: $tab, exporting: $exporting, sending: $sending)
            HStack(spacing: 0) {
                viewport
                Inspector(model: model, tab: $tab, exporting: $exporting, sending: $sending)
                    .frame(width: 410)
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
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
        .sheet(isPresented: $sending) {
            SendToPrinterSheet(model: model)
        }
        .sheet(item: $model.pending3MF) { _ in
            ThreeMFPicker(model: model)
        }
        .alert("Hinweis", isPresented: Binding(get: { model.alertMessage != nil },
                                               set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .onChange(of: model.mode) { _, newMode in
            if newMode == .preview { tab = .result }
        }
        .onChange(of: model.selectedID) { _, id in
            if id != nil && model.mode == .prepare { tab = .objects }
        }
    }

    // MARK: 3D-Ansicht mit schwebenden Bedienelementen

    private var viewport: some View {
        ZStack {
            PlateSceneView(model: model)
                .ignoresSafeArea(edges: .bottom)

            if model.objects.isEmpty {
                dropHint
            }

            HStack {
                ToolRail(model: model, importing: $importing)
                    .padding(.leading, 16)
                Spacer()
            }

            VStack {
                Spacer()
                BottomHUD(model: model)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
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

    private var dropHint: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Theme.accent)
            Text("Modell hierher ziehen")
                .font(.title3.weight(.semibold))
            Text("STL oder 3MF – oder über das Plus links importieren")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 10) {
                Button { importing = true } label: { Label("Datei öffnen", systemImage: "folder") }
                    .buttonStyle(PrimaryButtonStyle())
                if let first = model.sampleModels.first {
                    Button {
                        Task { await model.importFiles([first]) }
                    } label: { Label("Testmodell", systemImage: "cube.box") }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.top, 4)
        }
        .padding(28)
        .glass(radius: 26)
    }
}

// MARK: - Kopfzeile

private struct HeaderBar: View {
    @Bindable var model: AppModel
    @Binding var tab: InspectorTab
    @Binding var exporting: Bool
    @Binding var sending: Bool

    var body: some View {
        HStack(spacing: 16) {
            Wordmark()

            ModeSwitch(mode: $model.mode, previewAvailable: model.result != nil)
                .frame(maxWidth: .infinity)

            PrinterChip(model: model, tab: $tab)

            sliceControl
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    @ViewBuilder
    private var sliceControl: some View {
        if case .slicing(let p) = model.sliceState {
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 4)
                    Circle().trim(from: 0, to: max(0.02, p))
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.1), value: p)
                }
                .frame(width: 26, height: 26)
                Text("\(Int(p * 100)) %")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .leading)
                Button { model.cancelSlicing() } label: { Image(systemName: "xmark") }
                    .buttonStyle(SecondaryButtonStyle())
            }
        } else {
            HStack(spacing: 8) {
                Button {
                    model.slice()
                } label: {
                    Label(model.result != nil && !model.resultIsStale ? "Neu slicen" : "Slicen",
                          systemImage: "square.3.layers.3d")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.objects.isEmpty)

                if model.result != nil && !model.resultIsStale {
                    Button { sending = true } label: { Label("Drucken", systemImage: "paperplane.fill") }
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                        .disabled(!model.printerReady)
                    Button { exporting = true } label: { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityLabel("G-Code exportieren")
                }
            }
        }
    }
}

/// Logo und Name
private struct Wordmark: View {
    var body: some View {
        HStack(spacing: 10) {
            LayerMark()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text("Lamina")
                    .font(.system(.headline, design: .rounded).weight(.bold))
                Text("Slicer für Bambu Lab")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

/// Gestapelte Schichten als Bildmarke
struct LayerMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.accentGradient)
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
        HStack(spacing: 4) {
            ForEach(WorkMode.allCases) { m in
                let selected = mode == m
                Button {
                    withAnimation(.snappy(duration: 0.25)) { mode = m }
                } label: {
                    Label(m.rawValue, systemImage: m == .prepare ? "cube.transparent" : "square.stack.3d.up")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .foregroundStyle(selected ? .white : Theme.textSecondary)
                        .background {
                            if selected {
                                Capsule().fill(Theme.cardRaised)
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                                    .matchedGeometryEffect(id: "mode", in: ns)
                            }
                        }
                }
                .buttonStyle(.plain)
                .disabled(m == .preview && !previewAvailable)
                .opacity(m == .preview && !previewAvailable ? 0.4 : 1)
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.05), in: Capsule())
        .fixedSize()
    }
}

/// Aktiver Drucker mit Schnellwechsel
private struct PrinterChip: View {
    @Bindable var model: AppModel
    @Binding var tab: InspectorTab

    var body: some View {
        Menu {
            Section("Drucker wählen") {
                ForEach(model.printers) { p in
                    Button {
                        model.selectedPrinterID = p.id
                    } label: {
                        Label(p.name == p.shortModel ? p.name : "\(p.name) · \(p.shortModel)",
                              systemImage: p.id == model.printer?.id ? "checkmark" : p.connection.symbol)
                    }
                }
            }
            Button {
                tab = .printer
            } label: {
                Label("Drucker verwalten …", systemImage: "gearshape")
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .frame(width: 34, height: 34)
                    Image(systemName: "printer.fill")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 2))
                        .offset(x: 13, y: -13)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.printer?.name ?? "Kein Drucker")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(chipSubtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var chipSubtitle: String {
        let s = model.settings
        let profile = "\(s.printerModelInfo?.shortName ?? "") · \(s.nozzle) mm"
        guard let p = model.printer else { return profile }
        if p.name == p.shortModel { return "\(s.nozzle) mm Düse" }
        return profile
    }

    private var statusColor: Color {
        guard model.printerReady else { return Theme.textTertiary }
        guard let s = model.printerStatus else { return Theme.warning }
        return s.isBusy ? Theme.info : Theme.success
    }
}

// MARK: - Werkzeugleiste links

private struct ToolRail: View {
    @Bindable var model: AppModel
    @Binding var importing: Bool

    var body: some View {
        VStack(spacing: 4) {
            Button { importing = true } label: { Label("Importieren", systemImage: "plus") }
                .buttonStyle(ToolButtonStyle())
                .disabled(model.isSlicing)
            Menu {
                ForEach(model.sampleModels, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) {
                        Task { await model.importFiles([url]) }
                    }
                }
            } label: {
                Label("Testmodelle", systemImage: "cube.box")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white.opacity(0.9))
            }
            .disabled(model.isSlicing || model.sampleModels.isEmpty)

            divider

            Button { model.arrange() } label: { Label("Anordnen", systemImage: "square.grid.2x2") }
                .buttonStyle(ToolButtonStyle())
                .disabled(model.objects.isEmpty || model.mode != .prepare)
            Button {
                model.moveMode.toggle()
            } label: { Label("Verschieben", systemImage: "hand.draw") }
                .buttonStyle(ToolButtonStyle(active: model.moveMode && model.selected != nil))
                .disabled(model.selected == nil || model.mode != .prepare)
            Button { model.duplicateSelected() } label: { Label("Duplizieren", systemImage: "plus.square.on.square") }
                .buttonStyle(ToolButtonStyle())
                .disabled(model.selected == nil || model.mode != .prepare)
            Button(role: .destructive) { model.deleteSelected() } label: { Label("Entfernen", systemImage: "trash") }
                .buttonStyle(ToolButtonStyle())
                .disabled(model.selected == nil || model.mode != .prepare)

            divider

            Button { model.cameraResetToken += 1 } label: {
                Label("Ansicht zurücksetzen", systemImage: "camera.metering.center.weighted")
            }
            .buttonStyle(ToolButtonStyle())
        }
        .padding(6)
        .glass(radius: 28)
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.1)).frame(width: 24, height: 1).padding(.vertical, 4)
    }
}

// MARK: - Anzeige unten

private struct BottomHUD: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.mode == .preview, let r = model.result, r.layerCount > 0 {
            LayerScrubber(model: model, result: r)
                .frame(maxWidth: 760)
        } else if model.mode == .prepare && model.moveMode && model.selected != nil {
            Label("Objekt mit einem Finger auf dem Bett verschieben", systemImage: "hand.draw")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glass(radius: 22)
        } else if !model.objects.isEmpty {
            PlateSummary(model: model)
        }
    }
}

/// Zusammenfassung der Platte im Vorbereiten-Modus
private struct PlateSummary: View {
    let model: AppModel

    var body: some View {
        let s = model.settings
        HStack(spacing: 16) {
            item(symbol: "printer", text: "\(s.printerModelInfo?.shortName ?? s.printerModel) · \(s.nozzle) mm")
            sep
            HStack(spacing: 8) {
                FilamentSwatch(hex: s.filamentColor, size: 14)
                Text(s.filamentTitle).font(.subheadline.weight(.medium))
            }
            sep
            item(symbol: "square.3.layers.3d", text: s.processTitle)
            sep
            item(symbol: "cube", text: "\(model.objects.count) \(model.objects.count == 1 ? "Objekt" : "Objekte")")
            if !model.allObjectsFit {
                Label("außerhalb", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.danger)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glass(radius: 22)
    }

    private func item(symbol: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(Theme.textTertiary)
            Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
        }
    }

    private var sep: some View { Circle().fill(.white.opacity(0.2)).frame(width: 4, height: 4) }
}

/// Schicht-Regler der Vorschau
private struct LayerScrubber: View {
    @Bindable var model: AppModel
    let result: SliceResult

    var body: some View {
        let maxLayer = result.layerCount - 1
        let current = min(model.previewLayer, maxLayer)
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Schicht")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text("\(current + 1)")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .monospacedDigit()
                Text("/ \(result.layerCount)")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.textSecondary)
                    .monospacedDigit()
                Spacer()
                Text(String(format: "Z %.2f mm", result.layerZ(current)))
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.accent)
            }
            HStack(spacing: 12) {
                Button { model.previewLayer = max(0, current - 1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(ToolButtonStyle())
                Slider(value: Binding(get: { Double(current) },
                                      set: { model.previewLayer = Int($0.rounded()) }),
                       in: 0...Double(max(1, maxLayer)), step: 1)
                    .tint(Theme.accent)
                Button { model.previewLayer = min(maxLayer, current + 1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(ToolButtonStyle())
                Button {
                    model.onlyCurrentLayer.toggle()
                } label: { Label("Nur diese Schicht", systemImage: "square.2.layers.3d.top.filled") }
                    .buttonStyle(ToolButtonStyle(active: model.onlyCurrentLayer))
                if model.filamentCount > 1 && current > 0 && model.settings.supportsMulticolor {
                    Menu {
                        ForEach(0..<model.filamentCount, id: \.self) { i in
                            Button(model.filamentName(i)) {
                                // Unterkante dieser Schicht = Oberkante der vorherigen
                                model.addColorChange(z: result.layerZ(current - 1), filament: i)
                            }
                        }
                    } label: { Label("Farbwechsel ab hier", systemImage: "paintpalette") }
                        .buttonStyle(ToolButtonStyle())
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .glass(radius: 24)
    }
}

// MARK: - Seitenleiste rechts

private struct Inspector: View {
    @Bindable var model: AppModel
    @Binding var tab: InspectorTab
    @Binding var exporting: Bool
    @Binding var sending: Bool

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            ScrollView {
                VStack(spacing: 12) {
                    switch tab {
                    case .objects: ObjectPanel(model: model)
                    case .settings: SettingsPanel(model: model)
                    case .result: ResultPanel(model: model, exporting: $exporting, sending: $sending)
                    case .printer: PrinterPanel(model: model)
                    }
                }
                .padding(14)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 1) }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(InspectorTab.allCases) { t in
                let selected = tab == t
                Button {
                    withAnimation(.snappy(duration: 0.2)) { tab = t }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: selected ? t.selectedSymbol : t.symbol)
                            .font(.system(size: 17, weight: .medium))
                            .frame(height: 20)
                        Text(t.title).font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selected ? Theme.accent.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topTrailing) { badge(for: t) }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    @ViewBuilder
    private func badge(for t: InspectorTab) -> some View {
        switch t {
        case .objects where !model.objects.isEmpty:
            Text("\(model.objects.count)")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Theme.accent, in: Capsule())
                .foregroundStyle(.white)
                .offset(x: -14, y: 2)
        case .result where model.resultIsStale:
            Circle().fill(Theme.warning).frame(width: 8, height: 8).offset(x: -18, y: 6)
        default:
            EmptyView()
        }
    }
}
