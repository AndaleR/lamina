import SlicerKit
import SwiftUI

/// Drucker verwalten: direkt im LAN oder über Bambuddy
struct PrinterPanel: View {
    @Bindable var model: AppModel
    @State private var confirmDelete = false

    private var printer: Binding<BambuPrinterConfig> {
        Binding(get: { model.printer ?? BambuPrinterConfig() }, set: { model.printer = $0 })
    }

    var body: some View {
        VStack(spacing: 12) {
            listCard
            if model.printer != nil {
                connectionCard
                statusCard
                optionsCard
                Disclosure("Diagnose", symbol: "stethoscope",
                           summary: model.diagnosticLines.isEmpty ? nil : "\(model.diagnosticLines.count) Prüfungen") {
                    diagnostics
                }
                Disclosure("Einrichtung", symbol: "questionmark.circle") { setupHelp }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Drucker entfernen", systemImage: "trash")
                }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.danger))
                .disabled(model.printers.count <= 1)
                .padding(.bottom, 8)
            }
        }
        .confirmationDialog("„\(model.printer?.name ?? "")“ entfernen?", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Entfernen", role: .destructive) {
                if let id = model.printer?.id { model.deletePrinter(id) }
            }
        }
    }

    // MARK: Liste

    private var listCard: some View {
        Card("Meine Drucker", symbol: "printer.fill.and.paper.fill") {
            VStack(spacing: 6) {
                ForEach(model.printers) { p in
                    let selected = p.id == model.printer?.id
                    Button {
                        model.selectedPrinterID = p.id
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.06)))
                                    .frame(width: 38, height: 38)
                                Text(p.shortModel)
                                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                                    .foregroundStyle(selected ? .white : Theme.textSecondary)
                                    .minimumScaleFactor(0.6)
                                    .frame(width: 34)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                Label(p.connection.title, systemImage: p.connection.symbol)
                                    .font(.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                            }
                        }
                        .padding(8)
                        .background(selected ? Theme.accent.opacity(0.1) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Menu {
                ForEach(BambuProfiles.shared.models) { m in
                    Button(m.shortName) { model.addPrinter(model: m.name) }
                }
            } label: {
                Label("Drucker hinzufügen", systemImage: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.vertical, 6)
            }
        }
    }

    // MARK: Verbindung

    private var connectionCard: some View {
        let p = printer.wrappedValue
        return Card("Verbindung", symbol: p.connection.symbol) {
            InputField(title: "Name", text: printer.name, prompt: "z. B. Werkstatt-A1", capitalization: .sentences, monospaced: false)
            MenuRow(title: "Modell",
                    selection: Binding(get: { p.model }, set: { m in
                        var c = printer.wrappedValue
                        c.model = m
                        c.applyModelDefaults()
                        printer.wrappedValue = c
                    }),
                    options: BambuProfiles.shared.models.map(\.name),
                    label: { $0.replacingOccurrences(of: "Bambu Lab ", with: "") })

            VStack(alignment: .leading, spacing: 8) {
                Text("Verbindungsweg").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 6) {
                    ForEach(BambuPrinterConfig.Connection.allCases) { c in
                        let on = p.connection == c
                        Button {
                            printer.wrappedValue.connection = c
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: c.symbol).font(.title3)
                                Text(c.title).font(.caption2.weight(.semibold)).multilineTextAlignment(.center)
                                    .lineLimit(2).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .padding(6)
                            .foregroundStyle(on ? .white : Theme.textSecondary)
                            .background(on ? AnyShapeStyle(Theme.accent.opacity(0.22)) : AnyShapeStyle(Color.white.opacity(0.05)),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(on ? Theme.accent : Theme.hairline))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(connectionHelp(p.connection))
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            InputField(title: p.connection == .direct ? "IP-Adresse des Druckers" : "Adresse des Bambuddy-Servers",
                       text: printer.host,
                       prompt: p.connection == .direct ? "192.168.1.50" : "z. B. 10.0.0.5 oder bambuddy.local",
                       keyboard: .URL)
            InputField(title: p.connection == .bambuddyVirtual ? "Seriennummer des virtuellen Druckers" : "Seriennummer",
                       text: printer.serial, prompt: "01P00A…", capitalization: .characters)
            InputField(title: p.connection == .bambuddyVirtual ? "Zugangscode des virtuellen Druckers" : "Zugangscode",
                       text: $model.accessCode, prompt: "8 Zeichen", secure: true)
            Text("Der Zugangscode bleibt im Schlüsselbund dieses iPads.")
                .font(.caption2)
                .foregroundStyle(Theme.textTertiary)

            Disclosure("Ports & Ablage", symbol: "network",
                       summary: "FTPS \(p.ftpPort) · MQTT \(p.mqttPort)") {
                portRow("FTPS-Port", value: printer.ftpPort)
                portRow("MQTT-Port", value: printer.mqttPort)
                MenuRow(title: "Ablage auf dem Drucker", selection: printer.storagePath,
                        options: BambuPrinterConfig.StoragePath.allCases, label: { $0.title })
            }
        }
    }

    private func portRow(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            TextField(title, value: value, format: .number.grouping(.never))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.system(.subheadline, design: .monospaced))
                .frame(width: 80)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func connectionHelp(_ c: BambuPrinterConfig.Connection) -> String {
        switch c {
        case .direct:
            return "Das iPad spricht den Drucker direkt im Heimnetz an. Der Drucker muss im LAN-only-Modus mit Entwicklermodus laufen."
        case .bambuddyProxy:
            return "Bambuddy reicht die Verbindung an den echten Drucker weiter – praktisch von unterwegs über WireGuard. In Bambuddy einen virtuellen Drucker im Modus „Proxy“ anlegen; hier Seriennummer und Zugangscode des echten Druckers eintragen."
        case .bambuddyVirtual:
            return "Der Auftrag landet als Datei bzw. Warteschlangen-Eintrag in Bambuddy, statt sofort zu drucken. In Bambuddy einen virtuellen Drucker (Modus „Warteschlange“ oder „Dateiverwaltung“) anlegen und dessen Seriennummer und Zugangscode hier eintragen."
        }
    }

    // MARK: Status

    private var statusCard: some View {
        Card("Status", symbol: "dot.radiowaves.left.and.right") {
            Button {
                Task { await model.testPrinter() }
            } label: {
                HStack {
                    Label("Verbindung testen", systemImage: "antenna.radiowaves.left.and.right")
                    Spacer()
                    if model.printerBusy { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
            .disabled(model.printerBusy || !model.printerReady)

            if let s = model.printerStatus {
                HStack(spacing: 8) {
                    StatTile(value: s.stateText, label: "Zustand", symbol: "circle.fill",
                             tint: s.isBusy ? Theme.info : Theme.success)
                    if let t = s.nozzleTemp {
                        StatTile(value: String(format: "%.0f°", t), label: "Düse", symbol: "flame.fill", tint: Theme.danger)
                    }
                    if let t = s.bedTemp {
                        StatTile(value: String(format: "%.0f°", t), label: "Bett", symbol: "square.fill.on.square.fill",
                                 tint: Theme.warning)
                    }
                }
                if s.isBusy, let pct = s.percent {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(s.jobName ?? "Druck").font(.subheadline.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text("\(pct) %" + (s.remainingMinutes.map { " · noch \($0) min" } ?? ""))
                                .font(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
                        }
                        ProgressView(value: Double(pct), total: 100).tint(Theme.accent)
                    }
                }
            }
            if let m = model.printerMessage {
                Notice(text: m)
            }
            if !model.printerReady {
                Text("Adresse, Seriennummer und Zugangscode eintragen, dann testen.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    // MARK: Optionen

    private var optionsCard: some View {
        let p = printer.wrappedValue
        return Card("Druckoptionen", symbol: "slider.horizontal.below.rectangle") {
            ToggleRow(title: "Bettnivellierung vor dem Druck", isOn: printer.bedLeveling)
            ToggleRow(title: "Zeitraffer aufnehmen", isOn: printer.timelapse)
            MenuRow(title: "Filamentquelle", selection: printer.source,
                    options: BambuPrinterConfig.FilamentSource.allCases, label: { $0.title })
            if p.source == .ams {
                if p.amsUnit == AMSTray.toolRackId {
                    ValueRow(title: "Fach", value: "PrintTool \(p.amsSlot) (T\(p.amsSlot))")
                } else {
                    IntRow(title: "AMS-Fach", value: printer.amsSlot, range: 1...4)
                }
            }
            let short = p.model.replacingOccurrences(of: "Bambu Lab ", with: "")
            if short.hasPrefix("P3C") || short.hasPrefix("H3C") {
                ToggleRow(title: "P3C/H3C experimentell erlauben", isOn: printer.experimentalToolChanger)
                Text("Werkzeugwechsler sind noch nicht erprobt. Mit kleinem Testmodell drucken und beim Drucker bleiben; hängt die Vorbereitung länger als 5 Minuten, den Druck abbrechen.")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Diagnose

    @ViewBuilder
    private var diagnostics: some View {
        Text("Prüft Ports, Verschlüsselung, Anmeldung und einen kleinen Test-Upload (wird danach gelöscht).")
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
        Button {
            Task { await model.runDiagnostics() }
        } label: {
            HStack {
                Label("Diagnose starten", systemImage: "stethoscope")
                Spacer()
                if model.diagnosing { ProgressView().tint(.white) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(model.diagnosing || !model.printerReady)
        ForEach(model.diagnosticLines) { line in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: line.ok == nil ? "info.circle" : (line.ok! ? "checkmark.circle.fill" : "xmark.octagon.fill"))
                    .foregroundStyle(line.ok == nil ? Theme.textTertiary : (line.ok! ? Theme.success : Theme.danger))
                Text(line.text)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var setupHelp: some View {
        let steps = [
            "Am Drucker: Einstellungen → Netzwerk → LAN-only-Modus einschalten.",
            "Dort den Entwicklermodus einschalten.",
            "X2D/H2D/P2S: unter Speicher „Gesendete Dateien extern speichern“ einschalten.",
            "Drucker einmal aus- und wieder einschalten.",
            "IP-Adresse, Zugangscode und Seriennummer hier eintragen."
        ]
        ForEach(Array(steps.enumerated()), id: \.offset) { i, text in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(i + 1)")
                    .font(.caption.weight(.bold))
                    .frame(width: 20, height: 20)
                    .background(Theme.accent.opacity(0.18), in: Circle())
                    .foregroundStyle(Theme.accent)
                Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        }
        Text("Im LAN-only-Modus funktionieren Bambu Handy und die Cloud nicht – Bambuddy schon.")
            .font(.caption)
            .foregroundStyle(Theme.textTertiary)
    }
}

// MARK: - Senden

/// Bestätigung und Ablauf „An Drucker senden“
struct SendToPrinterSheet: View {
    @Bindable var model: AppModel
    /// Öffnet die Druckansicht; nil, wenn der Drucker nicht direkt erreichbar ist
    var watch: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var acknowledged = false
    @State private var phase: Phase = .confirm
    @State private var progress = 0.0
    @State private var message = ""

    enum Phase { case confirm, sending, done, failed }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let r = model.result, let p = model.printer {
                        Card("Auftrag", symbol: "doc.richtext") {
                            ValueRow(title: "Name", value: model.exportName)
                            ValueRow(title: "Druckzeit", value: formatTime(r.printTime))
                            FilamentUseRows(result: r)
                            ValueRow(title: "Drucker", value: "\(p.name) (\(p.shortModel))")
                            ValueRow(title: "Weg", value: p.connection.title)
                        }
                        if p.model != model.settings.printerModel {
                            Notice(text: "Geslict wurde für \(model.settings.printerModelInfo?.shortName ?? model.settings.printerModel), gesendet wird an ein \(p.shortModel). Bitte das Profil anpassen und neu slicen.",
                                   tint: Theme.danger)
                        }
                    }
                    switch phase {
                    case .confirm:
                        if let plan = model.result?.plan, plan.isMulti || plan.used.first?.index != 0 {
                            let trays = model.trays(for: plan)
                            Card("Filamente", symbol: "paintpalette.fill") {
                                ForEach(Array(plan.used.enumerated()), id: \.offset) { i, u in
                                    HStack(spacing: 8) {
                                        FilamentSwatch(hex: u.settings.filamentColor, size: 16)
                                        Text(u.settings.filamentTitle).font(.subheadline)
                                        Spacer()
                                        Text(trays[i]?.shortTitle ?? "kein Fach").font(.subheadline.weight(.semibold))
                                            .foregroundStyle(trays[i] == nil ? Theme.danger : .white)
                                    }
                                }
                                if plan.isMulti {
                                    Notice(text: "Mehrfarbiger Druck ist neu und noch nicht auf jedem Drucker erprobt. Bitte den ersten Farbwechsel am Drucker beobachten.")
                                }
                            }
                        } else if let p = model.printer {
                            Card("Filament", symbol: "paintpalette.fill") {
                                ValueRow(title: "Quelle", value: p.source == .ams ? (p.amsUnit == AMSTray.toolRackId ? "PrintTool \(p.amsSlot)" : "AMS \(String(UnicodeScalar(UInt8(65 + max(0, min(3, p.amsUnit))))))\(p.amsSlot)") : p.source.title)
                                ValueRow(title: "Profil", value: model.settings.filamentTitle)
                            }
                        }
                        Card {
                            ToggleRow(title: "Druckbett ist frei und das richtige Filament geladen",
                                      subtitle: model.printer?.connection == .bambuddyVirtual
                                        ? "Der Auftrag geht an Bambuddy." : "Der Drucker startet sofort nach dem Hochladen.",
                                      isOn: $acknowledged)
                        }
                    case .sending:
                        Card("Wird gesendet", symbol: "arrow.up.circle") {
                            ProgressView(value: progress) {
                                Text(progress < 1 ? "Hochladen …" : "Druck wird gestartet …").font(.subheadline)
                            }
                            .tint(Theme.accent)
                        }
                    case .done:
                        Card { Notice(text: message, symbol: "checkmark.circle.fill", tint: Theme.success) }
                        if let watch {
                            Button(action: watch) { Label("Druck ansehen", systemImage: "video.fill").frame(maxWidth: .infinity) }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                    case .failed:
                        Card { Notice(text: message, symbol: "xmark.octagon.fill", tint: Theme.danger) }
                    }
                }
                .padding()
            }
            .background(Theme.panel)
            .navigationTitle("An Drucker senden")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(phase == .sending)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(phase == .done || phase == .failed ? "Schließen" : "Abbrechen") { dismiss() }
                        .disabled(phase == .sending)
                }
                if phase == .confirm {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Jetzt drucken") { Task { await send() } }
                            .disabled(!acknowledged || model.printer?.model != model.settings.printerModel)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func send() async {
        guard let r = model.result, let printer = model.printer else { return }
        let plate = model.plate, jobName = model.exportName
        phase = .sending
        progress = 0
        if let reason = await model.checkBeforePrint(r.plan) {
            message = reason
            phase = .failed
            return
        }
        do {
            var o = SliceResult.PackageOptions(plan: r.plan)
            o.objectName = model.objects.count == 1 ? model.objects[0].name : model.plate.name
            let objs = model.objects
            if !objs.isEmpty {
                o.bboxMin = SIMD2(objs.map(\.worldMin.x).min()!, objs.map(\.worldMin.y).min()!)
                o.bboxMax = SIMD2(objs.map(\.worldMax.x).max()!, objs.map(\.worldMax.y).max()!)
            }
            let pkg = try r.gcode3MF(o)
            // Ein Auftrag nur mit dem Hauptfilament nutzt die Zuordnung aus den Druckoptionen
            let ownTrays = r.plan.isMulti || r.plan.used.first?.index != 0
            let msg = try await BambuLANClient.print(
                config: printer, accessCode: model.accessCode,
                package: pkg.data, md5: pkg.md5, jobName: jobName,
                trays: ownTrays ? model.trays(for: r.plan).compactMap { $0 } : nil,
                progress: { f in Task { @MainActor in progress = f } })
            message = msg
            phase = msg.hasPrefix("Druck gestartet") || msg.hasPrefix("Druckbefehl gesendet") ? .done : .failed
            if phase == .done { model.markSent(plate, jobName: jobName, printer: printer, duration: r.printTime) }
        } catch {
            message = error.localizedDescription
            phase = .failed
        }
    }
}
