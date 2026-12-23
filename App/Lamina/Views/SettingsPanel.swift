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
    @State private var confirmReset = false
    @State private var showAbout = false
    /// Normal: was man pro Druck entscheidet. Experte: Feinabstimmung.
    @AppStorage("lamina.expertSettings") private var expert = false

    private var s: SliceSettings { model.settings }

    var body: some View {
        VStack(spacing: 12) {
            modeSwitch
            qualityCard
            supportCard
            plateCard
            temperatureSection

            if expert { expertSections }

            Button(role: .destructive) { confirmReset = true } label: {
                Label("Profilwerte zurücksetzen", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.danger))
            .padding(.top, 4)

            Button { showAbout = true } label: {
                Label("Über Lamina, Lizenzen und Quellcode", systemImage: "info.circle")
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showGcode) {
            GcodeEditor(model: model)
                .largeSheet()
        }
        .sheet(isPresented: $showAbout) { AboutView() }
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
                NumberRow(title: "Oberseite", value: $model.settings.speedTopSurface, unit: "mm/s", step: 10, range: 10...1000, digits: 0)
                NumberRow(title: "Brücken", value: $model.settings.bridgeSpeed, unit: "mm/s", step: 5, range: 5...300, digits: 0)
                ToggleRow(title: "Überhänge langsamer", isOn: $model.settings.overhangSlowdown)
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

    // MARK: Platte und Düse

    private var plateCard: some View {
        let info = s.printerModelInfo
        return Card("Platte und Düse") {
            MenuRow(title: "Druckplatte",
                    selection: Binding(get: { s.bedType }, set: { model.settings.applyBedType($0) }),
                    options: BedType.allCases.filter { info?.supports($0) ?? true },
                    label: { $0.title })
            if let info, info.nozzles.count > 1 {
                MenuRow(title: "Düsendurchmesser",
                        selection: Binding(get: { s.nozzle },
                                           set: { model.settings.selectPrinter(s.printerModel, nozzle: $0) }),
                        options: info.nozzles, label: { "\($0.replacingOccurrences(of: ".", with: ",")) mm" })
            }
            if expert {
                MenuRow(title: "Druckerprofil",
                        selection: Binding(get: { s.printerModel }, set: { model.settings.selectPrinter($0) }),
                        options: BambuProfiles.shared.models.map(\.name),
                        label: { $0.replacingOccurrences(of: "Bambu Lab ", with: "") })
            }
            if let p = model.printer, p.model != s.printerModel {
                Notice(text: "Das Profil gehört zum \(info?.shortName ?? s.printerModel), der gewählte Drucker „\(p.name)“ ist ein \(p.shortModel).")
                Button {
                    model.settings.selectPrinter(p.model)
                } label: { Label("An \(p.shortModel) anpassen", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
            }
        }
    }

    // MARK: Temperaturen

    private var temperatureSection: some View {
        Disclosure("Temperaturen", symbol: "thermometer.medium",
                   summary: "Düse \(Int(s.nozzleTemp))°, Bett \(Int(s.bedTemp))°") {
            if s.extraFilaments.count > 0 {
                Text("Gilt für \(s.filamentTitle). Die anderen Filamente nehmen ihre Profilwerte.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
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

    // MARK: Qualität

private struct QualityLevel: Identifiable {
        let title: String, process: String, height: String
        var id: String { process }
    }

    /// Fein, Standard, Schnell: passende Voreinstellungen des Druckers
    private var levels: [QualityLevel] {
        guard let v = s.printerModelInfo?.variant(s.nozzle) else { return [] }
        func height(_ p: String) -> Double? { Double(p.prefix { $0.isNumber || $0 == "." }) }
        let all = v.processes.compactMap { p in height(p).map { (name: p, h: $0) } }
        guard let std = height(v.defaultProcess) else { return [] }
        let nozzle = Double(s.nozzle) ?? 0.4
        // Mitte: übliche halbe Düsenbreite, falls vorhanden
        let mid = all.first { abs($0.h - nozzle / 2) < 0.001 && $0.name.contains("Standard") } ?? (name: v.defaultProcess, h: std)
        var out: [QualityLevel] = []
        func label(_ h: Double) -> String { h.formatted(.number.precision(.fractionLength(2))) + " mm" }
        if let f = all.filter({ $0.h >= mid.h * 0.55 && $0.h < mid.h - 0.001 }).min(by: { $0.h < $1.h }) {
            out.append(.init(title: "Fein", process: f.name, height: label(f.h)))
        }
        out.append(.init(title: "Standard", process: mid.name, height: label(mid.h)))
        if let q = all.filter({ $0.h > mid.h + 0.001 && $0.h <= mid.h * 1.45 }).max(by: { $0.h < $1.h }) {
            out.append(.init(title: "Schnell", process: q.name, height: label(q.h)))
        }
        return out
    }

    private var qualityCard: some View {
        let processes = s.printerModelInfo?.variant(s.nozzle)?.processes ?? []
        return Card("Qualität") {
            HStack(spacing: 8) {
                ForEach(levels) { l in
                    let on = s.processProfile == l.process
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { model.settings.applyProcess(l.process) }
                    } label: {
                        VStack(spacing: 3) {
                            Text(l.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            Text(l.height).font(.caption).foregroundStyle(on ? .white.opacity(0.9) : Theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(on ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.cardRaised),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .sensoryFeedback(.selection, trigger: s.processProfile)
            if expert || !levels.contains(where: { $0.process == s.processProfile }) {
                MenuRow(title: "Voreinstellung",
                        selection: Binding(get: { s.processProfile }, set: { model.settings.applyProcess($0) }),
                        options: processes.isEmpty ? [s.processProfile] : processes,
                        label: { $0.components(separatedBy: " @").first ?? $0 })
            }
            if expert {
                NumberRow(title: "Schichthöhe", value: $model.settings.layerHeight, unit: "mm", step: 0.02,
                          range: 0.04...max(0.08, s.nozzleDiameter * 0.75))
            }
            RowDivider()
            PercentRow(title: "Füllung", value: $model.settings.infillDensity)
            MenuRow(title: "Füllmuster", selection: $model.settings.infillPattern,
                    options: InfillPattern.allCases, label: { $0.title })
            RowDivider()
            IntRow(title: "Wandlinien", value: $model.settings.wallCount, range: 1...10)
            MenuRow(title: "Naht", selection: $model.settings.seamPosition,
                    options: SeamPosition.allCases, label: { $0.title })
            ToggleRow(title: "Oberseiten bügeln", subtitle: "glatter, dauert länger", isOn: $model.settings.ironing)
            if expert {
                IntRow(title: "Deckschichten oben", value: $model.settings.topLayers, range: 0...20)
                IntRow(title: "Bodenschichten", value: $model.settings.bottomLayers, range: 0...20)
                NumberRow(title: "Höhe 1. Schicht", value: $model.settings.firstLayerHeight, unit: "mm", step: 0.02, range: 0.06...0.6)
                NumberRow(title: "1. Schicht einrücken", value: $model.settings.elephantFoot, unit: "mm", step: 0.05, range: 0...0.5)
                NumberRow(title: "Löcher vergrößern", value: $model.settings.holeOffset, unit: "mm", step: 0.05, range: 0...0.5)
                ToggleRow(title: "Dünne Stellen anpassen", subtitle: "schmale Wände und Lücken", isOn: $model.settings.thinFeatures)
            }
        }
    }

    // MARK: Stützen & Haftung

    private var supportCard: some View {
        Card("Stützen und Haftung") {
            ToggleRow(title: "Stützstrukturen", subtitle: "für Überhänge", isOn: $model.settings.supportEnabled)
            if s.supportEnabled {
                MenuRow(title: "Art", selection: $model.settings.supportTree, options: [false, true],
                        label: { $0 ? "Baum" : "Gerade" })
                ToggleRow(title: "Nur auf der Druckplatte", isOn: $model.settings.supportBuildplateOnly)
            }
            if s.supportEnabled && expert {
                NumberRow(title: "Grenzwinkel", value: $model.settings.supportThresholdAngle, unit: "°", step: 5, range: 5...85, digits: 0)
                if !s.supportTree { PercentRow(title: "Dichte", value: $model.settings.supportDensity, range: 0.05...0.5) }
                NumberRow(title: "Abstand XY", value: $model.settings.supportXYDistance, unit: "mm", step: 0.05, range: 0...3)
                IntRow(title: "Abstand Z", value: $model.settings.supportZGapLayers, range: 0...5, unit: "Schichten")
                IntRow(title: "Kontaktschichten", value: $model.settings.supportInterfaceLayers, range: 0...5)
            }
            RowDivider()
            NumberRow(title: "Rand am Boden (Brim)", value: $model.settings.brimWidth, unit: "mm", step: 1, range: 0...20, digits: 1)
            if expert { IntRow(title: "Skirt-Linien", value: $model.settings.skirtLoops, range: 0...5) }
            if s.skirtLoops > 0 && expert {
                NumberRow(title: "Skirt-Abstand", value: $model.settings.skirtDistance, unit: "mm", step: 1, range: 0.5...20, digits: 1)
            }
        }
    }
}

// MARK: - Filamentauswahl

struct FilamentPicker: View {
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
