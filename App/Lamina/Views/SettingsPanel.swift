import SlicerKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers

/// Druckprofil: Drucker, Qualität, Filament und alle Details
struct SettingsPanel: View {
    @Bindable var model: AppModel
    @State private var showGcode = false
    @State private var showFilaments = false
    @State private var addingFilament = false
    @State private var confirmReset = false
    /// Normal: was man pro Druck entscheidet. Experte: Feinabstimmung.
    @AppStorage("lamina.expertSettings") private var expert = false

    private var s: SliceSettings { model.settings }

    var body: some View {
        VStack(spacing: 12) {
            modeSwitch
            printerCard
            qualityCard
            filamentCard
            extraFilamentCard
            supportCard

            if expert { expertSections }

            Button(role: .destructive) { confirmReset = true } label: {
                Label("Profilwerte zurücksetzen", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.danger))
            .padding(.top, 4)

            Text("Profile: Bambu Studio (Bambu Lab) und OrcaSlicer-Filamentbibliothek, beide AGPL-3.0")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 8)
        }
        .sheet(isPresented: $showGcode) {
            GcodeEditor(model: model)
                .largeSheet()
        }
        .sheet(isPresented: $showFilaments) {
            FilamentPicker(model: model)
                .largeSheet()
        }
        .sheet(isPresented: $addingFilament) {
            FilamentPicker(model: model, onPick: { c in
                model.addFilament(profile: c.profile, color: c.color.hasPrefix("#") ? String(c.color.prefix(7)) : nil)
            })
            .largeSheet()
        }
        .confirmationDialog("Alle Werte auf das Profil „\(s.processTitle)“ mit „\(s.filamentTitle)“ zurücksetzen?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Zurücksetzen", role: .destructive) { model.resetSettings() }
        }
    }

    // MARK: Modus

    private var modeSwitch: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Ansicht", selection: $expert) {
                Text("Normal").tag(false)
                Text("Experte").tag(true)
            }
            .pickerStyle(.segmented)
            Text(expert
                 ? "Alle Einstellungen, auch zur Feinabstimmung."
                 : "Die Einstellungen, die man pro Druck entscheidet. Alles andere kommt aus dem Profil.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    /// Nur im Expertenmodus
    @ViewBuilder private var expertSections: some View {
            Disclosure("Linienbreiten", symbol: "line.3.horizontal",
                       summary: String(format: "%.2f mm", s.lineWidth)) {
                NumberRow(title: "Linienbreite", value: $model.settings.lineWidth, unit: "mm", step: 0.01, range: 0.1...2.0)
                NumberRow(title: "Linienbreite 1. Schicht", value: $model.settings.firstLayerLineWidth, unit: "mm", step: 0.01, range: 0.1...2.0)
            }

            Disclosure("Kühlung", symbol: "fan",
                       summary: "\(Int(s.fanMinSpeed * 100))–\(Int(s.fanSpeed * 100)) %") {
                PercentRow(title: "Lüfter maximal", value: $model.settings.fanSpeed)
                PercentRow(title: "Lüfter minimal", value: $model.settings.fanMinSpeed)
                NumberRow(title: "Volle Kühlung unter", value: $model.settings.fanCoolingLayerTime, unit: "s", step: 5, range: 0...300, digits: 0)
                IntRow(title: "Lüfter ab Schicht", value: Binding(
                    get: { model.settings.fanStartLayer + 1 },
                    set: { model.settings.fanStartLayer = $0 - 1 }), range: 1...10)
                RowDivider()
                NumberRow(title: "Min. Schichtzeit", value: $model.settings.minLayerTime, unit: "s", step: 1, range: 0...60, digits: 0)
                NumberRow(title: "Min. Druckgeschw.", value: $model.settings.minPrintSpeed, unit: "mm/s", step: 5, range: 5...100, digits: 0)
            }

            Disclosure("Geschwindigkeit", symbol: "gauge.with.dots.needle.67percent",
                       summary: "Außenwand \(Int(s.speedOuterWall)) mm/s") {
                NumberRow(title: "Außenwand", value: $model.settings.speedOuterWall, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Innenwand", value: $model.settings.speedInnerWall, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Infill", value: $model.settings.speedSparseInfill, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Massive Flächen", value: $model.settings.speedSolidInfill, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Stützen", value: $model.settings.speedSupport, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Erste Schicht", value: $model.settings.speedFirstLayer, unit: "mm/s", step: 5, range: 5...300, digits: 0)
                NumberRow(title: "Eilgang", value: $model.settings.speedTravel, unit: "mm/s", step: 50, range: 50...1500, digits: 0)
            }

            Disclosure("Rückzug", symbol: "arrow.uturn.backward",
                       summary: String(format: "%.1f mm · Z-Hop %.1f", s.retractLength, s.zHop)) {
                NumberRow(title: "Länge", value: $model.settings.retractLength, unit: "mm", step: 0.1, range: 0...10)
                NumberRow(title: "Geschwindigkeit", value: $model.settings.retractSpeed, unit: "mm/s", step: 5, range: 5...150, digits: 0)
                NumberRow(title: "Ab Fahrweg", value: $model.settings.retractMinTravel, unit: "mm", step: 0.5, range: 0...20, digits: 1)
                NumberRow(title: "Z-Hop", value: $model.settings.zHop, unit: "mm", step: 0.1, range: 0...3)
                NumberRow(title: "Wischen beim Rückzug", value: $model.settings.wipeDistance, unit: "mm", step: 0.5, range: 0...10, digits: 1)
            }

            Disclosure("Maschinen-G-Code", symbol: "chevron.left.forwardslash.chevron.right",
                       summary: s.startGcodeOverride == nil && s.endGcodeOverride == nil ? "vom Druckerprofil" : "eigener") {
                Text("Start- und End-G-Code stammen aus dem Bambu-Studio-Profil des Druckers und werden beim Slicen mit allen Bedingungen und Variablen ausgewertet.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                if let problem = model.templateProblem {
                    Notice(text: problem, tint: Theme.danger)
                }
                Button { showGcode = true } label: {
                    Label("G-Code ansehen oder anpassen", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(SecondaryButtonStyle())
            }

    }

    // MARK: Drucker

    private var printerCard: some View {
        let models = BambuProfiles.shared.models
        let info = s.printerModelInfo
        return Card("Drucker", symbol: "printer.fill") {
            MenuRow(title: "Modell",
                    selection: Binding(get: { s.printerModel },
                                       set: { model.settings.selectPrinter($0) }),
                    options: models.map(\.name),
                    label: { $0.replacingOccurrences(of: "Bambu Lab ", with: "") })

            if let info, info.nozzles.count > 1 {
                HStack {
                    Text("Düse").font(.subheadline)
                    Spacer()
                    Picker("Düse", selection: Binding(get: { s.nozzle },
                                                      set: { model.settings.selectPrinter(s.printerModel, nozzle: $0) })) {
                        ForEach(info.nozzles, id: \.self) { Text("\($0) mm").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 230)
                }
            }

            MenuRow(title: "Druckplatte",
                    selection: Binding(get: { s.bedType }, set: { model.settings.applyBedType($0) }),
                    options: BedType.allCases.filter { info?.supports($0) ?? true },
                    label: { $0.title })

            ValueRow(title: "Bauraum",
                     value: String(format: "%.0f × %.0f × %.0f mm", s.bedSizeX, s.bedSizeY, s.maxHeight))

            if let p = model.printer, p.model != s.printerModel {
                Notice(text: "Das Profil gehört zum \(s.printerModelInfo?.shortName ?? s.printerModel), der gewählte Drucker „\(p.name)“ ist ein \(p.shortModel).")
                Button {
                    model.settings.selectPrinter(p.model)
                } label: {
                    Label("Profil an \(p.shortModel) anpassen", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
            }
        }
    }

    // MARK: Qualität

    private var qualityCard: some View {
        let processes = s.printerModelInfo?.variant(s.nozzle)?.processes ?? []
        return Card("Qualität", symbol: "square.3.layers.3d") {
            MenuRow(title: "Voreinstellung",
                    selection: Binding(get: { s.processProfile }, set: { model.settings.applyProcess($0) }),
                    options: processes.isEmpty ? [s.processProfile] : processes,
                    label: { $0.components(separatedBy: " @").first ?? $0 })

            HStack(spacing: 8) {
                StatTile(value: String(format: "%.2f", s.layerHeight), label: "Schicht mm", symbol: "align.vertical.bottom")
                StatTile(value: "\(s.wallCount)", label: "Wände", symbol: "square.dashed")
                StatTile(value: "\(Int((s.infillDensity * 100).rounded())) %", label: "Infill", symbol: "squareshape.split.3x3")
            }

            NumberRow(title: "Schichthöhe", value: $model.settings.layerHeight, unit: "mm", step: 0.02,
                      range: 0.04...max(0.08, s.nozzleDiameter * 0.75))
            PercentRow(title: "Infill-Dichte", value: $model.settings.infillDensity)
            MenuRow(title: "Infill-Muster", selection: $model.settings.infillPattern,
                    options: InfillPattern.allCases, label: { $0.title })
            RowDivider()
            IntRow(title: "Wandlinien", value: $model.settings.wallCount, range: 1...10)
            IntRow(title: "Deckschichten oben", value: $model.settings.topLayers, range: 0...20)
            IntRow(title: "Bodenschichten", value: $model.settings.bottomLayers, range: 0...20)
            if expert {
                NumberRow(title: "Höhe 1. Schicht", value: $model.settings.firstLayerHeight, unit: "mm", step: 0.02, range: 0.06...0.6)
            }
        }
    }

    // MARK: Filament

    private var filamentCard: some View {
        Card("Filament", symbol: "paintpalette.fill") {
            Button { showFilaments = true } label: {
                HStack(spacing: 12) {
                    FilamentSwatch(hex: s.filamentColor, size: 30)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.filamentTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        HStack(spacing: 6) {
                            Tag(text: s.filamentType)
                            if !s.filamentVendor.isEmpty {
                                Tag(text: s.filamentVendor, tint: Theme.textSecondary)
                            }
                            if s.filamentSource != .bambuStudio {
                                Tag(text: s.filamentSource.rawValue,
                                    tint: s.filamentSource == .user ? Theme.success : Theme.info)
                            }
                        }
                    }
                    Spacer()
                    Text("Ändern").font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.textTertiary)
                }
                .padding(10)
                .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

            colorRows

            if let r = s.resolvedProfile, r.extruderCount > 1 {
                nozzleRow(r, selection: Binding(get: { r.extruder }, set: { model.settings.selectNozzle($0) }))
            }

            if s.bedTypeUnsuitable {
                Notice(text: "Für dieses Filament ist „\(s.bedType.title)“ nicht vorgesehen.")
            }

            HStack(spacing: 8) {
                StatTile(value: "\(Int(s.nozzleTemp))°", label: "Düse", symbol: "flame.fill", tint: Theme.danger)
                StatTile(value: "\(Int(s.bedTemp))°", label: "Bett", symbol: "square.fill.on.square.fill", tint: Theme.warning)
                StatTile(value: String(format: "%.0f", s.maxVolumetricSpeed), label: "mm³/s max.", symbol: "drop.fill", tint: Theme.info)
            }

            NumberRow(title: "Düse", value: $model.settings.nozzleTemp, unit: "°C", step: 5, range: 150...350, digits: 0)
            NumberRow(title: "Bett", value: $model.settings.bedTemp, unit: "°C", step: 5, range: 0...120, digits: 0)
            if expert {
                NumberRow(title: "Düse 1. Schicht", value: $model.settings.firstLayerNozzleTemp, unit: "°C", step: 5, range: 150...350, digits: 0)
                NumberRow(title: "Bett 1. Schicht", value: $model.settings.firstLayerBedTemp, unit: "°C", step: 5, range: 0...120, digits: 0)
                NumberRow(title: "Max. Volumenstrom", value: $model.settings.maxVolumetricSpeed, unit: "mm³/s", step: 1, range: 1...80, digits: 1)
                NumberRow(title: "Flussrate", value: $model.settings.flowRatio, unit: "", step: 0.01, range: 0.5...1.5, digits: 3)
            }
        }
    }

    // MARK: Weitere Filamente (mehrfarbig)

    private var extraFilamentCard: some View {
        // Fächer, die sich noch als weiteres Filament eignen
        let used = Set(s.extraFilaments.compactMap(\.tray) + [model.printer?.trayRef].compactMap { $0 })
        let free = model.printerTrays.filter { !$0.isExternal && $0.isKnownUnit && !$0.isToolRack && !used.contains($0.ref) }
        return Card("Weitere Filamente", symbol: "swatchpalette") {
            if s.supportsMulticolor {
                Text(s.extraFilaments.isEmpty
                     ? "Für mehrfarbige Drucke über das AMS: ein Filament pro Objekt oder Farbwechsel ab einer Höhe."
                     : "Zuweisen im Tab „Objekte“: je Objekt oder als Farbwechsel nach Höhe.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Notice(text: "Mehrfarbiger Druck wird für dieses Druckermodell noch nicht unterstützt.")
            }
            ForEach(Array(s.extraFilaments.enumerated()), id: \.element.id) { i, e in
                extraFilamentRow(i, e)
            }
            if s.supportsMulticolor && !s.extraFilaments.isEmpty {
                if twoNozzles {
                    Text("Beide Düsen im Einsatz: Der Reinigungsturm wird immer mitgedruckt, weil die wartende Düse nachtropft.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ToggleRow(title: "Reinigungsturm", subtitle: "saubere Farbwechsel, kostet etwas Material",
                              isOn: $model.settings.primeTower)
                }
            }
            if s.supportsMulticolor {
                HStack(spacing: 8) {
                    if !free.isEmpty {
                        Menu {
                            ForEach(free) { t in
                                Button("\(t.shortTitle) · \(t.materialName)") { model.addFilament(from: t) }
                            }
                        } label: { Label("Aus dem Drucker", systemImage: "tray.and.arrow.down") }
                            .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                    }
                    Button { addingFilament = true } label: { Label("Aus Profilen", systemImage: "plus") }
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                    Spacer()
                }
            }
        }
    }

    private var twoNozzles: Bool {
        guard let r = s.resolvedProfile, r.extruderCount > 1 else { return false }
        return s.extraFilaments.contains { ($0.nozzle ?? r.mainExtruder) != r.extruder }
    }

    private func nozzleRow(_ r: ResolvedProfile, selection: Binding<Int>) -> some View {
        MenuRow(title: "Düse", selection: selection, options: Array(0..<r.extruderCount), label: { r.nozzleTitle($0) })
    }

    private func extraFilamentRow(_ i: Int, _ e: ExtraFilament) -> some View {
        HStack(spacing: 10) {
            ColorPicker("Farbe", selection: Binding(
                get: { Color(hexString: e.color) ?? .gray },
                set: { c in changeExtra(e.id) { $0.color = c.hexString } }), supportsOpacity: false)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text("\(i + 2) · \(e.title)").font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Menu {
                    ForEach(model.printerTrays.filter { !$0.isExternal && $0.isKnownUnit && !$0.isToolRack }) { t in
                        Button("\(t.shortTitle) · \(t.materialName)") {
                            changeExtra(e.id) { x in
                                x.tray = t.ref
                                x.nozzle = model.nozzle(of: t) ?? x.nozzle
                                if let hex = t.colorHex { x.color = hex }
                            }
                        }
                    }
                } label: {
                    Text(e.tray.map { "Fach \($0.shortTitle)" } ?? "Fach wählen")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(e.tray == nil ? Theme.warning : Theme.accent)
                }
                .disabled(model.printerTrays.isEmpty)
                if let r = s.resolvedProfile, r.extruderCount > 1 {
                    Menu {
                        ForEach(0..<r.extruderCount, id: \.self) { n in
                            Button(r.nozzleTitle(n)) { changeExtra(e.id) { $0.nozzle = n } }
                        }
                    } label: {
                        Text(r.nozzleTitle(e.nozzle ?? r.mainExtruder))
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                    }
                }
            }
            Spacer()
            Button(role: .destructive) { model.removeFilament(i + 1) } label: { Image(systemName: "trash") }
                .foregroundStyle(Theme.danger)
        }
        .padding(10)
        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func changeExtra(_ id: UUID, _ change: (inout ExtraFilament) -> Void) {
        guard let i = model.settings.extraFilaments.firstIndex(where: { $0.id == id }) else { return }
        change(&model.settings.extraFilaments[i])
    }

    /// Farbe wählen oder vom Drucker lesen
    private var filamentColorBinding: Binding<Color> {
        Binding(get: { Color(hexString: model.settings.filamentColor) ?? .gray },
                set: { model.settings.filamentColor = $0.hexString })
    }

    @ViewBuilder private var colorRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Im Drucker").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Button {
                    Task { await model.refreshTrays() }
                } label: {
                    if model.filamentSyncBusy { ProgressView().controlSize(.small) }
                    else { Label("Vom Drucker lesen", systemImage: "arrow.triangle.2.circlepath") }
                }
                .font(.footnote.weight(.medium))
                .disabled(model.filamentSyncBusy || !model.printerReady)
            }

            if !model.printerReady {
                Text("Zum Auslesen zuerst den Drucker im Tab „Drucker“ einrichten.")
                    .font(.footnote).foregroundStyle(Theme.textTertiary)
            } else if model.printerTrays.isEmpty && !model.filamentSyncBusy {
                Text("Tippe auf „Vom Drucker lesen“, um die eingelegten Filamente zu sehen.")
                    .font(.footnote).foregroundStyle(Theme.textTertiary)
            }

            if !model.printerTrays.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                    ForEach(model.printerTrays) { t in
                        trayButton(t)
                    }
                }
            }

            if let m = model.filamentSyncMessage {
                Text(m).font(.footnote).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.printerTraysRaw.isEmpty {
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = model.printerTraysRaw
                    #endif
                    model.filamentSyncMessage = "Fachdaten kopiert – bitte an den Entwickler schicken."
                } label: {
                    Label("Fachdaten kopieren", systemImage: "doc.on.doc")
                        .font(.footnote)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
            }

            HStack {
                Text("Farbe für Vorschau").font(.footnote).foregroundStyle(Theme.textSecondary)
                Spacer()
                ColorPicker("Farbe", selection: filamentColorBinding, supportsOpacity: false)
                    .labelsHidden()
            }
        }
        .task {
            if model.printerReady && model.printerTrays.isEmpty { await model.refreshTrays(silent: true) }
        }
    }

    private func trayButton(_ t: AMSTray) -> some View {
        let selected = model.isSelected(t)
        return Button { model.useTray(t) } label: {
            HStack(spacing: 8) {
                FilamentSwatch(hex: t.colorHex ?? "#808080", size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.shortTitle).font(.caption2.weight(.bold)).foregroundStyle(Theme.textSecondary)
                    Text(t.materialName.isEmpty ? "Unbekannt" : t.materialName)
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                }
            }
            .padding(8)
            .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    // MARK: Stützen & Haftung

    private var supportCard: some View {
        Card("Stützen & Haftung", symbol: "building.columns") {
            ToggleRow(title: "Stützstrukturen", subtitle: "für Überhänge", isOn: $model.settings.supportEnabled)
            if s.supportEnabled {
                ToggleRow(title: "Nur auf der Druckplatte", isOn: $model.settings.supportBuildplateOnly)
            }
            if s.supportEnabled && expert {
                NumberRow(title: "Grenzwinkel", value: $model.settings.supportThresholdAngle, unit: "°", step: 5, range: 5...85, digits: 0)
                PercentRow(title: "Dichte", value: $model.settings.supportDensity, range: 0.05...0.5)
                NumberRow(title: "Abstand XY", value: $model.settings.supportXYDistance, unit: "mm", step: 0.05, range: 0...3)
                IntRow(title: "Abstand Z", value: $model.settings.supportZGapLayers, range: 0...5, unit: "Schichten")
                IntRow(title: "Kontaktschichten", value: $model.settings.supportInterfaceLayers, range: 0...5)
            }
            RowDivider()
            NumberRow(title: "Brim-Breite", value: $model.settings.brimWidth, unit: "mm", step: 1, range: 0...20, digits: 1)
            IntRow(title: "Skirt-Linien", value: $model.settings.skirtLoops, range: 0...5)
            if s.skirtLoops > 0 && expert {
                NumberRow(title: "Skirt-Abstand", value: $model.settings.skirtDistance, unit: "mm", step: 1, range: 0.5...20, digits: 1)
            }
        }
    }
}

// MARK: - Filamentauswahl

private struct FilamentPicker: View {
    @Bindable var model: AppModel
    /// nil = Hauptfilament ändern
    var onPick: ((FilamentChoice) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var type = "Alle"
    @State private var source: FilamentChoice.Source?
    @State private var importing = false
    @State private var message: String?
    @State private var refresh = 0

    private var choices: [FilamentChoice] {
        _ = refresh
        guard let v = model.settings.printerModelInfo?.variant(model.settings.nozzle) else { return [] }
        return BambuProfiles.shared.filamentChoices(v)
    }

    private var types: [String] {
        ["Alle"] + Array(Set(choices.map(\.type).filter { !$0.isEmpty })).sorted()
    }

    private var filtered: [FilamentChoice] {
        choices.filter { c in
            (type == "Alle" || c.type == type)
                && (source == nil || c.source == source)
                && (query.isEmpty || c.title.localizedCaseInsensitiveContains(query)
                    || c.type.localizedCaseInsensitiveContains(query)
                    || c.vendor.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        sourceChip(nil, "Alle Quellen")
                        sourceChip(.bambuStudio, "Bambu Studio")
                        sourceChip(.orcaSlicer, "OrcaSlicer")
                        sourceChip(.user, "Eigene")
                        Rectangle().fill(Theme.hairline).frame(width: 1, height: 20).padding(.horizontal, 4)
                        ForEach(types, id: \.self) { t in chip(t, selected: type == t) { type = t } }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                if let message {
                    Notice(text: message, symbol: "info.circle.fill", tint: Theme.info)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                List {
                    ForEach(groups, id: \.0) { vendor, items in
                        Section(vendor) {
                            ForEach(items) { c in row(c) }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if filtered.isEmpty {
                        EmptyState(symbol: "magnifyingglass", title: "Nichts gefunden",
                                   text: source == .user
                                     ? "Importiere Profile aus Bambu Studio oder OrcaSlicer (.json, .bbsflmt, .orca_filament)."
                                     : "Andere Suche oder Filter versuchen.")
                    }
                }
            }
            .background(Theme.panel)
            .searchable(text: $query, prompt: "Filament, Hersteller oder Typ suchen")
            .navigationTitle("Filament für \(model.settings.printerModelInfo?.shortName ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { importing = true } label: { Label("Importieren", systemImage: "square.and.arrow.down") }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .zip, .data],
                          allowsMultipleSelection: true) { result in
                importFiles(result)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ c: FilamentChoice) -> some View {
        Button {
            if let onPick { onPick(c) } else { model.settings.applyFilament(c.profile) }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                FilamentSwatch(hex: c.color.isEmpty ? "#808080" : c.color, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).foregroundStyle(.white)
                    Text(BambuProfiles.displayName(c.profile))
                        .font(.caption2).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer()
                if c.source != .bambuStudio {
                    Tag(text: c.source.rawValue, tint: c.source == .user ? Theme.success : Theme.info)
                }
                if !c.type.isEmpty { Tag(text: c.type) }
                if onPick == nil && c.profile == model.settings.filamentProfile {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                }
            }
        }
        .listRowBackground(Theme.card)
        .contextMenu {
            if c.source == .user {
                Button(role: .destructive) {
                    BambuProfiles.shared.deleteUserFilament(c.profile)
                    if model.settings.filamentProfile == c.profile,
                       let v = model.settings.printerModelInfo?.variant(model.settings.nozzle) {
                        model.settings.applyFilament(v.defaultFilament)
                    }
                    refresh += 1
                } label: { Label("Profil löschen", systemImage: "trash") }
            }
        }
    }

    private func chip(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(text, action: action)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? .white : Theme.textSecondary)
            .background(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.06)),
                        in: Capsule())
            .buttonStyle(.plain)
    }

    private func sourceChip(_ s: FilamentChoice.Source?, _ text: String) -> some View {
        chip(text, selected: source == s) { source = s }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e):
            message = e.localizedDescription
        case .success(let urls):
            var names: [String] = []
            var errors: [String] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    names += try BambuProfiles.shared.importFilamentProfiles(data: data, fileName: url.lastPathComponent)
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            refresh += 1
            let v = model.settings.printerModelInfo?.variant(model.settings.nozzle)
            let usable = names.filter { k in v.map { BambuProfiles.shared.isFilament(k, availableIn: $0) } ?? false }
            var text = names.isEmpty ? "" : "\(names.count) Profil\(names.count == 1 ? "" : "e") importiert."
            if names.count > usable.count {
                text += " \(names.count - usable.count) davon gehören zu einem anderen Drucker oder einer anderen Düse."
            }
            if !errors.isEmpty { text += (text.isEmpty ? "" : " ") + errors.joined(separator: " ") }
            message = text
            if usable.count == 1 { source = .user }
        }
    }

    private var groups: [(String, [FilamentChoice])] {
        let order = ["Eigene Profile", "Bambu Lab", "Generic"]
        let dict = Dictionary(grouping: filtered) { c -> String in
            if c.source == .user { return "Eigene Profile" }
            return c.vendor.isEmpty ? "Weitere" : c.vendor
        }
        return dict.keys.sorted { a, b in
            (order.firstIndex(of: a) ?? 9, a) < (order.firstIndex(of: b) ?? 9, b)
        }
        .map { key in (key == "Generic" ? "Generisch" : key, dict[key] ?? []) }
    }
}

// MARK: - Maschinen-G-Code

private struct GcodeEditor: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var start = ""
    @State private var end = ""
    @State private var customStart = false
    @State private var customEnd = false

    private var profileStart: String { model.settings.resolvedProfile.map { gcodeTemplate($0, start: true) } ?? "" }
    private var profileEnd: String { model.settings.resolvedProfile.map { gcodeTemplate($0, start: false) } ?? "" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("", selection: $tab) {
                    Text("Start-G-Code").tag(0)
                    Text("End-G-Code").tag(1)
                }
                .pickerStyle(.segmented)

                Toggle("Eigenen G-Code verwenden", isOn: tab == 0 ? $customStart : $customEnd)
                    .tint(Theme.accent)

                TextEditor(text: tab == 0 ? $start : $end)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    .disabled(tab == 0 ? !customStart : !customEnd)
                    .opacity((tab == 0 ? customStart : customEnd) ? 1 : 0.6)

                Text("Platzhalter wie in Bambu Studio: [variable], {ausdruck}, {if …}{else}{endif}.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding()
            .background(Theme.panel)
            .navigationTitle("Maschinen-G-Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Übernehmen") {
                        model.settings.startGcodeOverride = customStart ? start : nil
                        model.settings.endGcodeOverride = customEnd ? end : nil
                        dismiss()
                    }
                }
            }
            .onAppear {
                customStart = model.settings.startGcodeOverride != nil
                customEnd = model.settings.endGcodeOverride != nil
                start = model.settings.startGcodeOverride ?? profileStart
                end = model.settings.endGcodeOverride ?? profileEnd
            }
            .onChange(of: customStart) { _, on in if !on { start = profileStart } }
            .onChange(of: customEnd) { _, on in if !on { end = profileEnd } }
        }
        .preferredColorScheme(.dark)
    }

    private func gcodeTemplate(_ r: ResolvedProfile, start: Bool) -> String {
        r.machine[start ? "machine_start_gcode" : "machine_end_gcode"]?.first ?? ""
    }
}
