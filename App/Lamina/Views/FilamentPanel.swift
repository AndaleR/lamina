import SlicerKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Farben: Spule antippen, fertig. Düse und Filamentliste ergeben sich daraus.
struct FilamentPanel: View {
    @Bindable var model: AppModel
    @Binding var showPrinter: Bool
    @State private var paintAll = false
    @State private var picker: PickerPurpose?

    enum PickerPurpose: Identifiable {
        case paint, change(Int), colorChange(UUID?)
        var id: String {
            switch self {
            case .paint: return "paint"
            case .change(let i): return "change\(i)"
            case .colorChange(let u): return "cc\(u?.uuidString ?? "neu")"
            }
        }
    }

    /// Farben, die im Modell festgelegt sind; leer = das gewählte Objekt bekommt eine Farbe
    private var palette: [ModelColor] {
        if let s = model.selected, s.modelColors.isEmpty { return [] }
        return model.plateColors
    }

    private var picked: ModelColor? { palette.first { $0.id == model.pickedColor } ?? model.unmatchedColors.first ?? palette.first }

    private var targets: [ColorTarget] {
        if !palette.isEmpty, let picked { return model.targets(of: picked.id) }
        let list = model.objects.count == 1 || paintAll ? model.objects : model.selected.map { [$0] } ?? model.objects
        return list.flatMap(\.allColors)
    }

    private func paint(_ p: FilamentPick) {
        let color = picked?.id
        model.paint(p, targets: targets)
        // Gleich zur nächsten Farbe, die noch eine Spule braucht
        if !palette.isEmpty { model.pickedColor = model.unmatchedColors.first?.id ?? color }
    }

    private var trays: [AMSTray] { model.printerTrays.filter { $0.isKnownUnit } }

    var body: some View {
        VStack(spacing: 12) {
            spoolCard
            if model.settings.supportsMulticolor {
                changeCard
            } else if model.filamentCount > 1 {
                Card {
                    Notice(text: "Mehrere Farben gehen mit diesem Druckermodell noch nicht.")
                    singleColorButton
                }
            }
            usedCard
        }
        .sensoryFeedback(.selection, trigger: model.objects.map(\.colors))
        .task {
            if model.printerReady && model.printerTrays.isEmpty { await model.refreshTrays(silent: true) }
        }
        .sheet(item: $picker) { purpose in
            FilamentPicker(model: model, onPick: { c in
                switch purpose {
                case .paint: paint(.profile(c))
                case .change(let i): model.changeProfile(filament: i, to: c)
                case .colorChange(let id?): model.setColorChange(id, pick: .profile(c))
                case .colorChange(nil): model.addColorChange(z: newChangeHeight, pick: .profile(c))
                }
            })
            .largeSheet()
        }
    }

    // MARK: Spulen

    private var spoolCard: some View {
        Card(targetTitle, trailing: AnyView(refreshButton)) {
            if !palette.isEmpty {
                colorChips
            } else if model.objects.count > 1 {
                Picker("Ziel", selection: $paintAll) {
                    Text(model.selected?.name ?? "Auswahl").tag(false)
                    Text("Alle Objekte").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(model.selected == nil)
            }

            if trays.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.printerReady
                         ? "Lamina hat noch keine Spulen gelesen."
                         : "Verbinde deinen Drucker, dann erscheinen hier die eingelegten Spulen.")
                        .font(.subheadline).foregroundStyle(Theme.textSecondary)
                    Button {
                        if model.printerReady { Task { await model.refreshTrays() } } else { showPrinter = true }
                    } label: {
                        Label(model.printerReady ? "Spulen lesen" : "Drucker verbinden",
                              systemImage: model.printerReady ? "arrow.clockwise" : "printer")
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                }
            } else {
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 8) {
                        if let t = g.title {
                            Text(t).font(.footnote).foregroundStyle(Theme.textSecondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], alignment: .leading, spacing: 10) {
                            ForEach(g.trays) { t in
                                SpoolButton(tray: t, active: model.isActive(t, for: targets)) {
                                    withAnimation(.snappy(duration: 0.25)) { paint(.tray(t)) }
                                }
                            }
                        }
                    }
                }
            }

            if let m = model.filamentSyncMessage {
                Text(m).font(.footnote).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { picker = .paint } label: { Label("Aus Profilen wählen", systemImage: "list.bullet") }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
        }
    }

    // MARK: Farben aus der Datei

    private var colorChips: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.unmatchedColors.isEmpty
                 ? "Tippe eine Farbe an und wähle darunter eine andere Spule."
                 : "Wähle für jede Farbe eine Spule. Markierte Farben sind noch offen.")
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 6)], alignment: .leading, spacing: 8) {
                ForEach(palette) { c in colorChip(c) }
            }
            RowDivider()
        }
    }

    private func colorChip(_ c: ModelColor) -> some View {
        let on = c.id == picked?.id, matched = model.matchedColors.contains(c.id)
        let filament = model.targets(of: c.id).first?.filament ?? 0
        let tray = matched ? model.trayRef(ofFilament: filament) : nil
        return Button { withAnimation(.snappy(duration: 0.2)) { model.pickedColor = c.id } } label: {
            VStack(spacing: 5) {
                Spool(hex: model.filamentColor(filament), size: 42)
                    .padding(4)
                    .overlay(Circle().strokeBorder(on ? Theme.accent : .clear, lineWidth: 3))
                    // Kleiner Punkt: so ist die Farbe im Modell angelegt
                    .overlay(alignment: .topTrailing) {
                        if matched {
                            Circle().fill(Color(hexString: c.hex) ?? .gray).frame(width: 14, height: 14)
                                .overlay(Circle().strokeBorder(Theme.card, lineWidth: 2))
                        } else {
                            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.black, Theme.warning)
                        }
                    }
                Text(tray?.shortTitle ?? (matched ? "Profil" : "offen"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(matched ? (on ? .white : Theme.textSecondary) : Theme.warning)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Farbe \(c.hex) des Modells, \(matched ? "Spule \(tray?.shortTitle ?? "aus Profil")" : "noch keine Spule")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var singleColorButton: some View {
        Button { withAnimation(.snappy) { model.makeSingleColor() } } label: { Label("Einfarbig drucken", systemImage: "circle.fill") }
            .buttonStyle(SecondaryButtonStyle())
    }

    private var targetTitle: String {
        if !palette.isEmpty { return "Farben im Modell" }
        if model.objects.count == 1 { return "Farbe wählen" }
        return !paintAll && model.selected != nil ? "Farbe für dieses Objekt" : "Farbe für alle Objekte"
    }

    private var refreshButton: some View {
        Button { Task { await model.refreshTrays() } } label: {
            if model.filamentSyncBusy { ProgressView().controlSize(.small) }
            else { Image(systemName: "arrow.clockwise").font(.subheadline.weight(.semibold)) }
        }
        .foregroundStyle(Theme.textSecondary)
        .frame(width: 30, height: 30)
        .disabled(model.filamentSyncBusy || !model.printerReady)
        .accessibilityLabel("Spulen neu lesen")
    }

    /// Spulen nach Düse geordnet, wenn der Drucker zwei hat
    private struct SpoolGroup: Identifiable {
        let title: String?, trays: [AMSTray]
        var id: String { title ?? "" }
    }

    private var groups: [SpoolGroup] {
        guard let r = model.settings.resolvedProfile, r.extruderCount > 1 else { return [SpoolGroup(title: nil, trays: trays)] }
        var out: [SpoolGroup] = []
        for n in 0..<r.extruderCount {
            let t = trays.filter { model.nozzle(of: $0) == n }
            if !t.isEmpty { out.append(SpoolGroup(title: r.nozzleTitle(n), trays: t)) }
        }
        let rest = trays.filter { model.nozzle(of: $0) == nil }
        if !rest.isEmpty { out.append(SpoolGroup(title: out.isEmpty ? nil : "Ohne Zuordnung", trays: rest)) }
        return out
    }

    // MARK: Farbwechsel nach Höhe

    private var topHeight: Double { model.objects.map(\.size.z).max() ?? 0 }
    private var newChangeHeight: Double {
        let last = model.colorChanges.map(\.z).max() ?? 0
        let z = last + (topHeight - last) / 2
        let step = max(0.01, model.settings.layerHeight)
        return (z / step).rounded() * step
    }

    private var changeCard: some View {
        Card("Farbwechsel nach Höhe", trailing: AnyView(addChangeMenu)) {
            if model.colorChanges.isEmpty {
                Text("Unten eine Farbe, oben eine andere: Tippe auf das Plus und wähle die Spule für den oberen Teil.")
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HeightBar(model: model, height: topHeight, base: model.filamentColor(targets.first?.filament ?? 0))
                VStack(spacing: 6) {
                    ForEach(model.colorChanges.sorted { $0.z < $1.z }) { c in changeRow(c) }
                }
            }
        }
    }

    private var addChangeMenu: some View {
        PickMenu(model: model, trays: trays,
                 pick: { p in withAnimation(.snappy) { model.addColorChange(z: newChangeHeight, pick: p) } },
                 fromProfiles: { picker = .colorChange(nil) }) {
            Image(systemName: "plus")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Theme.accentGradient, in: Circle())
        }
        .accessibilityLabel("Farbwechsel hinzufügen")
        .disabled(topHeight <= 0)
    }

    private func changeRow(_ c: ColorChange) -> some View {
        HStack(spacing: 10) {
            PickMenu(model: model, trays: trays, pick: { p in withAnimation(.snappy) { model.setColorChange(c.id, pick: p) } },
                     fromProfiles: { picker = .colorChange(c.id) }) {
                HStack(spacing: 8) {
                    Spool(hex: model.filamentColor(c.filament), size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("ab \(c.z.formatted(.number.precision(.fractionLength(1)))) mm")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .monospacedDigit().contentTransition(.numericText())
                        Text(model.filamentTitle(c.filament)).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            StepButtons(onMinus: { move(c.id, by: -1) }, onPlus: { move(c.id, by: 1) })
            Button { withAnimation(.snappy) { model.removeColorChange(c.id) } } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 30, height: 30)
            }
            .foregroundStyle(Theme.textSecondary)
            .accessibilityLabel("Farbwechsel entfernen")
        }
    }

    private func move(_ id: UUID, by layers: Double) {
        guard let i = model.colorChanges.firstIndex(where: { $0.id == id }) else { return }
        let h = model.settings.layerHeight
        withAnimation(.snappy(duration: 0.15)) {
            model.colorChanges[i].z = min(max(h, model.colorChanges[i].z + layers * h), max(h, topHeight - h))
        }
    }

    // MARK: Benutzte Filamente

    private var usedCard: some View {
        let used = model.usedFilaments
        let nozzles = Set(used.compactMap { model.nozzleName(ofFilament: $0) })
        return Card(used.count == 1 ? "Filament" : "Filamente in diesem Druck") {
            ForEach(used, id: \.self) { i in usedRow(i) }
            if model.settings.bedTypeUnsuitable {
                Notice(text: "Für dieses Filament ist „\(model.settings.bedType.title)“ nicht vorgesehen.")
            }
            if used.count > 1 {
                RowDivider()
                if nozzles.count > 1 {
                    Label("Beide Düsen drucken mit. Der Reinigungsturm ist dabei immer an.", systemImage: "sparkles")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                } else {
                    ToggleRow(title: "Reinigungsturm", subtitle: "sauberere Wechsel, etwas mehr Material",
                              isOn: $model.settings.primeTower)
                }
            }
        }
    }

    private func usedRow(_ i: Int) -> some View {
        let tray = model.trayRef(ofFilament: i)
        let known = tray.flatMap { r in trays.first { $0.ref == r } }
        return HStack(spacing: 12) {
            if known != nil {
                Spool(hex: model.filamentColor(i), size: 34)
            } else {
                ColorPicker("Farbe", selection: Binding(
                    get: { Color(hexString: model.filamentColor(i)) ?? .gray },
                    set: { c in
                        if i == 0 { model.settings.filamentColor = c.hexString }
                        else if model.settings.extraFilaments.indices.contains(i - 1) { model.settings.extraFilaments[i - 1].color = c.hexString }
                    }), supportsOpacity: false)
                    .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.filamentTitle(i)).font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if let known { Text("Fach \(known.shortTitle)") }
                    if let n = model.nozzleName(ofFilament: i) {
                        if known.flatMap({ model.nozzle(of: $0) }) != nil { Text(n) } else { nozzleMenu(i, n) }
                    }
                }
                .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            Button("Profil") { picker = .change(i) }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
        }
    }

    /// Nur nötig, wenn der Drucker die Düse nicht selbst meldet
    private func nozzleMenu(_ i: Int, _ current: String) -> some View {
        Menu {
            if let r = model.settings.resolvedProfile {
                ForEach(0..<r.extruderCount, id: \.self) { n in
                    Button(r.nozzleTitle(n)) { model.setNozzle(n, filament: i) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(current)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(Theme.accent)
        }
    }
}

// MARK: - Bausteine

/// Filamentspule von der Seite
struct Spool: View {
    let hex: String
    var size: CGFloat = 54

    var body: some View {
        let c = Color(hexString: hex) ?? .gray
        ZStack {
            Circle().fill(Color(hex: 0x3A414E))
            Circle().fill(c).padding(size * 0.055)
            ForEach(1..<5, id: \.self) { i in
                Circle().strokeBorder(.black.opacity(0.13), lineWidth: 1).padding(size * (0.055 + 0.05 * CGFloat(i)))
            }
            Circle().fill(LinearGradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.2)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)).padding(size * 0.055)
            Circle().fill(Color(hex: 0x3A414E)).frame(width: size * 0.42)
            Circle().fill(Theme.card).frame(width: size * 0.2)
        }
        .frame(width: size, height: size)
    }
}

private struct SpoolButton: View {
    let tray: AMSTray
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Spool(hex: tray.colorHex ?? "#808080")
                    .padding(4)
                    .overlay(Circle().strokeBorder(active ? Theme.accent : .clear, lineWidth: 3))
                    .overlay(alignment: .bottomTrailing) {
                        if active {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Theme.accent)
                                .font(.title3)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                VStack(spacing: 1) {
                    Text(tray.shortTitle).font(.footnote.weight(.bold)).foregroundStyle(.white)
                    Text(tray.materialName.isEmpty ? "Unbekannt" : tray.materialName)
                        .font(.caption2).foregroundStyle(Theme.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(tray.title), \(tray.materialName)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Menü mit allen Spulen, benutzten Filamenten und dem Weg zu den Profilen
struct PickMenu<L: View>: View {
    let model: AppModel
    let trays: [AMSTray]
    let pick: (FilamentPick) -> Void
    let fromProfiles: (() -> Void)?
    @ViewBuilder let label: () -> L

    var body: some View {
        Menu {
            if !trays.isEmpty {
                Section("Im Drucker") {
                    ForEach(trays) { t in
                        Button { pick(.tray(t)) } label: {
                            Label { Text("\(t.shortTitle)  \(t.materialName)") } icon: { swatch(t.colorHex ?? "#808080") }
                        }
                    }
                }
            }
            let own = model.usedFilaments.filter { i in !trays.contains { $0.ref == model.trayRef(ofFilament: i) } }
            if !own.isEmpty {
                Section("Schon benutzt") {
                    ForEach(own, id: \.self) { i in
                        Button { pick(.used(i)) } label: {
                            Label { Text(model.filamentTitle(i)) } icon: { swatch(model.filamentColor(i)) }
                        }
                    }
                }
            }
            if let fromProfiles {
                Button { fromProfiles() } label: { Label("Aus Profilen wählen", systemImage: "list.bullet") }
            }
        } label: { label() }
            .buttonStyle(.plain)
    }

    private func swatch(_ hex: String) -> Image {
        let size = CGSize(width: 22, height: 22)
        let img = UIGraphicsImageRenderer(size: size).image { c in
            UIColor(Color(hexString: hex) ?? .gray).setFill()
            c.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
            UIColor.gray.withAlphaComponent(0.6).setStroke()
            c.cgContext.strokeEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
        }
        return Image(uiImage: img.withRenderingMode(.alwaysOriginal))
    }
}

/// Das Objekt als Balken von unten (links) nach oben (rechts); die Grenzen lassen sich ziehen
private struct HeightBar: View {
    @Bindable var model: AppModel
    let height: Double
    let base: String
    @State private var dragging: UUID?

    var body: some View {
        let changes = model.colorChanges.sorted { $0.z < $1.z }
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(Array(bounds(changes).enumerated()), id: \.offset) { _, s in
                            Rectangle().fill(Color(hexString: s.hex) ?? .gray)
                                .frame(width: max(0, w * (s.to - s.from) / max(height, 0.01)))
                        }
                    }
                    .frame(width: w, height: 26, alignment: .leading)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.25)))

                    ForEach(changes) { c in
                        let x = w * min(1, c.z / max(height, 0.01))
                        Circle()
                            .fill(.white)
                            .frame(width: 30, height: 30)
                            .overlay(Circle().fill(Color(hexString: model.filamentColor(c.filament)) ?? .gray).padding(5))
                            .shadow(color: .black.opacity(0.5), radius: 5, y: 2)
                            .scaleEffect(dragging == c.id ? 1.2 : 1)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .position(x: x, y: 22)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("bar"))
                                .onChanged { g in
                                    if dragging == nil { withAnimation(.snappy(duration: 0.15)) { dragging = c.id } }
                                    set(c.id, Double(g.location.x / max(1, w)) * height)
                                }
                                .onEnded { _ in withAnimation(.snappy(duration: 0.2)) { dragging = nil } })
                            .accessibilityHidden(true) // Höhe lässt sich darunter in Schritten einstellen
                    }
                }
                .frame(height: 44)
                .coordinateSpace(name: "bar")
            }
            .frame(height: 44)
            HStack {
                Text("unten")
                Spacer()
                Text("oben, \(height.formatted(.number.precision(.fractionLength(1)))) mm")
            }
            .font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    private func set(_ id: UUID, _ z: Double) {
        guard let i = model.colorChanges.firstIndex(where: { $0.id == id }) else { return }
        let step = max(0.01, model.settings.layerHeight)
        let v = min(max(step, (z / step).rounded() * step), max(step, height - step))
        if abs(v - model.colorChanges[i].z) > 1e-6 { model.colorChanges[i].z = v }
    }

    private func bounds(_ changes: [ColorChange]) -> [(from: Double, to: Double, hex: String)] {
        var out: [(from: Double, to: Double, hex: String)] = []
        var at = 0.0, hex = base
        for c in changes where c.z < height {
            out.append((at, max(at, c.z), hex))
            at = max(at, c.z); hex = model.filamentColor(c.filament)
        }
        out.append((at, max(at, height), hex))
        return out
    }
}
