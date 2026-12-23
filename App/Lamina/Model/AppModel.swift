import Foundation
import Observation
import simd
import SlicerKit
import UniformTypeIdentifiers

enum WorkMode: String, CaseIterable, Identifiable {
    case prepare = "Vorbereiten"
    case preview = "Vorschau"
    var id: String { rawValue }
}

enum SliceState: Equatable {
    case idle
    case slicing(Double)
    case failed(String)
}

@MainActor
@Observable
final class AppModel {
    /// Immer mindestens eine
    var plates: [Plate] = [Plate(name: "Platte 1")]
    var currentPlateID: UUID?
    var plate: Plate { plates.first { $0.id == currentPlateID } ?? plates[0] }

    // Inhalt der gewählten Platte
    var objects: [PlateObject] {
        get { plate.objects }
        set { plate.objects = newValue }
    }
    var selectedID: UUID? {
        get { plate.selectedID }
        set { plate.selectedID = newValue }
    }
    /// Alle Platten leer: Startbildschirm
    var isEmpty: Bool { plates.count == 1 && plates[0].objects.isEmpty }
    var allObjects: [PlateObject] { plates.flatMap(\.objects) }
    var mode: WorkMode = .prepare

    var settings: SliceSettings {
        didSet {
            guard settings != oldValue else { return }
            saveSettings()
            for p in plates { p.touch() }
        }
    }

    var sliceState: SliceState = .idle
    private(set) var result: SliceResult? {
        get { plate.result }
        set { plate.result = newValue }
    }
    private(set) var resultIsStale: Bool {
        get { plate.resultIsStale }
        set { plate.resultIsStale = newValue }
    }
    var previewLayer: Int {
        get { plate.previewLayer }
        set { plate.previewLayer = newValue }
    }
    var onlyCurrentLayer = false
    var showModelsInPreview = false
    var hiddenKinds: Set<PathKind> = []
    /// Vorschau nach Filamentfarbe statt nach Linientyp (nur bei mehreren Filamenten)
    var previewByFilament = true
    /// Farbwechsel ab einer Höhe (gilt für alle Objekte auf der Platte)
    var colorChanges: [ColorChange] {
        get { plate.colorChanges }
        set {
            guard newValue != plate.colorChanges else { return }
            plate.colorChanges = newValue
            invalidateResult()
        }
    }
    /// Drucker, dessen Status gerade die Druckansicht liefert
    @ObservationIgnored var monitoredPrinter: UUID?
    /// Ein Druck aus Lamina steht und braucht Hilfe
    var printerProblem: PrinterProblem?
    /// Farben aus Dateien, denen eine Spule oder ein Filament zugeordnet ist
    var matchedColors: Set<String> = []
    /// Im Farben-Reiter gewählte Farbe des Modells
    var pickedColor: String?
    @ObservationIgnored var sessionText = ""

    var alertMessage: String?
    var recentFiles: [RecentFile] = RecentFiles.list()
    /// Erhöhen, um die Kamera zurückzusetzen
    var cameraResetToken = 0

    /// Rückgängig und Wiederholen
    let history = History()
    /// Wartet darauf, dass die Fläche angetippt wird, auf der das Objekt liegen soll
    var layingFlat = false

    // MARK: Drucker

    /// Gespeicherte Drucker (Zugangscodes liegen im Schlüsselbund)
    var printers: [BambuPrinterConfig] {
        didSet {
            guard printers != oldValue else { return }
            if let d = try? JSONEncoder().encode(printers) { UserDefaults.standard.set(d, forKey: Self.printersKey) }
        }
    }
    var selectedPrinterID: UUID? {
        didSet {
            guard selectedPrinterID != oldValue else { return }
            UserDefaults.standard.set(selectedPrinterID?.uuidString, forKey: Self.selectedPrinterKey)
            printerStatus = nil
            printerMessage = nil
            diagnosticLines = []
            // Profil folgt dem Drucker
            if let p = printer, p.model != settings.printerModel {
                settings.selectPrinter(p.model)
            }
        }
    }

    /// Aktuell gewählter Drucker
    var printer: BambuPrinterConfig? {
        get { printers.first { $0.id == selectedPrinterID } ?? printers.first }
        set {
            guard let newValue, let i = printers.firstIndex(where: { $0.id == newValue.id }) else { return }
            let modelChanged = printers[i].model != newValue.model
            printers[i] = newValue
            if modelChanged && newValue.id == selectedPrinterID && newValue.model != settings.printerModel {
                settings.selectPrinter(newValue.model)
            }
        }
    }

    /// Zugangscode des gewählten Druckers
    var accessCode: String {
        get {
            _ = accessCodeVersion
            guard let id = printer?.id else { return "" }
            return accessCode(for: id)
        }
        set {
            guard let id = printer?.id else { return }
            Keychain.save(newValue, for: "access-code-\(id.uuidString)")
            accessCodeVersion += 1
        }
    }
    private var accessCodeVersion = 0

    func accessCode(for id: UUID) -> String { Keychain.load("access-code-\(id.uuidString)") ?? "" }

    var printerReady: Bool { (printer?.isComplete ?? false) && !accessCode.isEmpty }

    /// Druckansicht braucht den echten Drucker, nicht die Warteschlange von Bambuddy
    var canWatchPrinter: Bool { printerReady && printer?.connection != .bambuddyVirtual }

    func addPrinter(model: String) {
        let short = model.replacingOccurrences(of: "Bambu Lab ", with: "")
        var name = short
        var n = 2
        while printers.contains(where: { $0.name == name }) { name = "\(short) \(n)"; n += 1 }
        let p = BambuPrinterConfig(name: name, model: model)
        printers.append(p)
        selectedPrinterID = p.id
    }

    func deletePrinter(_ id: UUID) {
        Keychain.save("", for: "access-code-\(id.uuidString)")
        printers.removeAll { $0.id == id }
        if selectedPrinterID == id { selectedPrinterID = printers.first?.id }
    }

    var printerStatus: PrinterStatus?
    var printerBusy = false
    var printerMessage: String?

    func testPrinter() async {
        guard let p = printer, printerReady else {
            printerMessage = "Bitte Adresse, Seriennummer und Zugangscode eintragen."
            return
        }
        printerBusy = true
        printerMessage = nil
        defer { printerBusy = false }
        do {
            printerStatus = try await BambuLANClient.status(config: p, accessCode: accessCode)
            if printerStatus?.state.isEmpty ?? true {
                printerMessage = "Verbunden, aber der Drucker hat keinen Status geschickt."
            }
        } catch {
            printerStatus = nil
            printerMessage = error.localizedDescription
        }
    }

    var filamentSyncMessage: String?
    var filamentSyncBusy = false
    /// Fächer, die der Drucker zuletzt gemeldet hat
    var printerTrays: [AMSTray] = []
    /// Rohdaten der Fächer vom letzten Auslesen
    var printerTraysRaw = ""

    /// Werkzeugwechsler, deren Filamentzuordnung Lamina noch nicht kennt
    var printerIsToolChanger: Bool {
        let m = (printer?.model ?? settings.printerModel).replacingOccurrences(of: "Bambu Lab ", with: "")
        return m.hasPrefix("P3C") || m.hasPrefix("H3C")
    }

    /// Prüft vor dem Druckstart, ob die Filamentquelle zum Drucker passt.
    /// Gibt einen Grund zurück, wenn nicht gedruckt werden soll.
    func checkBeforePrint(_ plan: FilamentPlan) async -> String? {
        guard let p = printer else { return nil }
        if let c = unmatchedColors.first {
            return "Für \(unmatchedColors.count == 1 ? "eine Farbe" : "\(unmatchedColors.count) Farben") des Modells\(c.hex.isEmpty ? "" : " (z. B. \(c.hex))") ist noch keine Spule gewählt. Bitte im Reiter „Farben“ zuordnen. Der Druck wurde nicht gestartet."
        }
        let toolRack = p.source == .ams && p.amsUnit == AMSTray.toolRackId
        if printerIsToolChanger {
            let name = p.model.replacingOccurrences(of: "Bambu Lab ", with: "")
            guard p.experimentalToolChanger else {
                return "Werkzeugwechsler wie der \(name) werden von Lamina noch nicht unterstützt. Der Druck wurde nicht gestartet, damit der Drucker nicht in der Vorbereitung hängen bleibt. (Zum Testen: Drucker-Tab → „P3C/H3C experimentell erlauben“.)"
            }
            guard toolRack else {
                return "Beim \(name) bitte unter Profil → Filament „Vom Drucker lesen“ tippen und das PrintTool (T1–T7) auswählen. Der Druck wurde nicht gestartet."
            }
        }
        if plan.isMulti || plan.used.first?.index != 0 { return await checkFilaments(plan, p) }
        guard let st = try? await BambuLANClient.statusWithTrays(config: p, accessCode: accessCode) else {
            return nil // Prüfung nicht möglich: nicht blockieren
        }
        printerTrays = st.trays.filter { !$0.isEmpty }
        printerTraysRaw = st.rawTrays
        if p.source == .external || st.trays.isEmpty { return nil }
        if p.source == .ams && !(0...3).contains(p.amsUnit) && !toolRack {
            return "Das gewählte Fach liegt in einer Einheit, die Lamina noch nicht zuordnen kann. Der Druck wurde nicht gestartet."
        }
        let wanted: AMSTray? = p.source == .amsHT
            ? st.trays.first { $0.isHT && $0.amsId == (p.amsUnit >= 128 ? p.amsUnit : 128) }
            : st.trays.first { $0.amsId == p.amsUnit && $0.slot == p.amsSlot - 1 }
        let label = p.source == .amsHT ? "AMS HT"
            : toolRack ? "T\(p.amsSlot)"
            : "\(String(UnicodeScalar(UInt8(65 + max(0, min(3, p.amsUnit))))))\(p.amsSlot)"
        guard let t = wanted, !t.isEmpty else {
            let loaded = st.trays.filter { !$0.isEmpty && $0.isKnownUnit }.map(\.shortTitle).joined(separator: ", ")
            return "Im gewählten Fach \(label) meldet der Drucker kein Filament." +
                (loaded.isEmpty ? "" : " Eingelegt: \(loaded).") +
                " Bitte unter Profil → Filament das richtige Fach antippen. Der Druck wurde nicht gestartet."
        }
        return nil
    }

    /// Fächer des Druckauftrags, ein Eintrag je Filament; nil = ein Filament ohne Zuordnung
    func trays(for plan: FilamentPlan) -> [TrayRef?] {
        plan.used.map { u in
            u.index == 0 ? printer?.trayRef
                : (settings.extraFilaments.indices.contains(u.index - 1) ? settings.extraFilaments[u.index - 1].tray : nil)
        }
    }

    /// Prüfung für Drucke, die weitere Filamente verwenden
    private func checkFilaments(_ plan: FilamentPlan, _ p: BambuPrinterConfig) async -> String? {
        let refs = trays(for: plan)
        for (i, r) in refs.enumerated() where r == nil {
            return "Für das Filament „\(plan.used[i].settings.filamentTitle)“ ist noch kein Fach gewählt. Bitte unter Profil → Weitere Filamente zuordnen. Der Druck wurde nicht gestartet."
        }
        let trays = refs.compactMap { $0 }
        if plan.isMulti {
            if trays.contains(where: \.isExternal) {
                return "Bei mehreren Filamenten müssen alle im AMS liegen; die externe Spule kann der Drucker nicht selbst wechseln. Bitte unter Profil → Filament ein AMS-Fach wählen. Der Druck wurde nicht gestartet."
            }
            if Set(trays).count < trays.count {
                return "Zwei Filamente sind demselben Fach zugeordnet. Bitte unter Profil → Filament verschiedene Fächer wählen. Der Druck wurde nicht gestartet."
            }
        }
        guard let st = try? await BambuLANClient.statusWithTrays(config: p, accessCode: accessCode), !st.trays.isEmpty else {
            return plan.isMulti && p.connection != .bambuddyVirtual
                ? "Die Filamentfächer konnten nicht gelesen werden. Mehrfarbige Drucke startet Lamina nur, wenn die Belegung geprüft ist."
                : nil
        }
        printerTrays = st.trays.filter { !$0.isEmpty }
        printerTraysRaw = st.rawTrays
        for (i, r) in trays.enumerated() where !r.isExternal {
            let s = plan.used[i].settings
            guard let t = st.trays.first(where: { $0.ref == r }), !t.isEmpty else {
                return "Im Fach \(r.shortTitle) (\(s.filamentTitle)) meldet der Drucker kein Filament. Der Druck wurde nicht gestartet."
            }
            let a = t.type.uppercased(), b = s.filamentType.uppercased()
            if plan.isMulti, !a.isEmpty, !a.hasPrefix(b), !b.hasPrefix(a) {
                return "Im Fach \(r.shortTitle) liegt \(t.type), geslict wurde aber mit \(s.filamentType). Der Druck wurde nicht gestartet."
            }
            if let profile = s.resolvedProfile, let n = nozzle(of: t), n != profile.extruder {
                return "Das Fach \(r.shortTitle) versorgt die \(profile.nozzleTitle(n)), geslict wurde \(s.filamentTitle) aber für die \(profile.nozzleTitle(profile.extruder)). Bitte das Fach unter Profil neu auswählen und neu slicen. Der Druck wurde nicht gestartet."
            }
        }
        return nil
    }

    // MARK: Weitere Filamente

    /// Düse, die ein Fach versorgt (nur bei Druckern mit zwei Düsen)
    func nozzle(of t: AMSTray) -> Int? {
        t.extruder.flatMap { settings.resolvedProfile?.nozzleIndex(device: $0) }
    }

    var filamentCount: Int { settings.extraFilaments.count + 1 }

    func filamentColor(_ i: Int) -> String {
        i > 0 && settings.extraFilaments.indices.contains(i - 1) ? settings.extraFilaments[i - 1].color : settings.filamentColor
    }

    func filamentName(_ i: Int) -> String {
        i > 0 && settings.extraFilaments.indices.contains(i - 1)
            ? "\(i + 1) · \(settings.extraFilaments[i - 1].title)" : "1 · \(settings.filamentTitle)"
    }

    func addFilament(profile: String, color: String?, tray: TrayRef? = nil, nozzle: Int? = nil) {
        guard filamentCount < 16 else { return }
        settings.extraFilaments.append(ExtraFilament(profile: profile, color: color ?? "#FFFFFF", tray: tray, nozzle: nozzle))
    }

    /// Weiteres Filament aus einem Fach des Druckers
    func addFilament(from t: AMSTray) {
        guard let v = settings.printerModelInfo?.variant(settings.nozzle) else { return }
        let profile = BambuProfiles.shared.filamentProfile(trayInfoIdx: t.trayInfoIdx, type: t.type, variant: v)
        guard let profile else {
            filamentSyncMessage = "\(t.shortTitle): kein passendes Profil gefunden. Bitte das Filament aus den Profilen hinzufügen."
            return
        }
        addFilament(profile: profile, color: t.colorHex, tray: t.ref, nozzle: nozzle(of: t))
    }

    func removeFilament(_ i: Int) {
        guard i > 0, settings.extraFilaments.indices.contains(i - 1) else { return }
        settings.extraFilaments.remove(at: i - 1)
        for p in plates {
            for o in p.objects {
                o.colors = o.colors.map { $0 == i ? 0 : $0 > i ? $0 - 1 : $0 }
            }
            p.colorChanges = p.colorChanges.compactMap { c in
                if c.filament == i { return nil }
                var n = c
                if n.filament > i { n.filament -= 1 }
                return n
            }
            p.touch()
        }
    }

    func addColorChange(z: Double, filament: Int? = nil) {
        colorChanges.removeAll { abs($0.z - z) < 0.01 }
        colorChanges.append(ColorChange(z: z, filament: filament ?? min(1, filamentCount - 1)))
        colorChanges.sort { $0.z < $1.z }
    }

    /// Liest die Filamentfächer (Material und Farbe) vom Drucker
    func refreshTrays(silent: Bool = false) async {
        guard let p = printer, printerReady else {
            if !silent { filamentSyncMessage = "Bitte zuerst im Tab „Drucker“ Adresse, Seriennummer und Zugangscode eintragen." }
            return
        }
        filamentSyncBusy = true
        if !silent { filamentSyncMessage = nil }
        defer { filamentSyncBusy = false }
        do {
            let st = try await BambuLANClient.statusWithTrays(config: p, accessCode: accessCode)
            printerTrays = st.trays.filter { !$0.isEmpty }
            printerTraysRaw = st.rawTrays
            if printerTrays.isEmpty { filamentSyncMessage = "Der Drucker meldet kein eingelegtes Filament." }
            // Vom Drucker gelesene Farben sind kein Arbeitsschritt, den man rückgängig machen will
            history.commit()
            assignModelColors()
            syncWithTrays()
            history.rebase()
        } catch {
            if !silent { filamentSyncMessage = error.localizedDescription }
        }
    }

    /// Ist dieses Fach die aktuelle Filamentquelle?
    func isSelected(_ t: AMSTray) -> Bool {
        guard let p = printer else { return false }
        if t.isExternal { return p.source == .external }
        if t.isHT { return p.source == .amsHT && (p.amsUnit >= 128 ? p.amsUnit : 128) == t.amsId }
        return p.source == .ams && p.amsUnit == t.amsId && p.amsSlot == t.slot + 1
    }

    /// Übernimmt Material, Farbe und Fach eines Drucker-Fachs
    func useTray(_ t: AMSTray) {
        // Filamentquelle für den Druckauftrag
        if var p = printer {
            if t.isExternal { p.source = .external }
            else if t.isHT { p.source = .amsHT; p.amsUnit = t.amsId }
            else { p.source = .ams; p.amsUnit = t.amsId; p.amsSlot = t.slot + 1 }
            printer = p
        }
        if let n = nozzle(of: t) { settings.selectNozzle(n) }
        // Profil
        var text = "\(t.shortTitle): "
        if let v = settings.printerModelInfo?.variant(settings.nozzle),
           let name = BambuProfiles.shared.filamentProfile(trayInfoIdx: t.trayInfoIdx, type: t.type, variant: v) {
            settings.applyFilament(name)
            text += BambuProfiles.title(name)
        } else {
            text += "kein passendes Profil gefunden, \(settings.filamentTitle) bleibt"
        }
        if let hex = t.colorHex { settings.filamentColor = hex }
        filamentSyncMessage = text
    }

    var diagnosticLines: [BambuDiagnostics.Line] = []
    var diagnosing = false

    func runDiagnostics() async {
        guard let p = printer, printerReady else {
            printerMessage = "Bitte Adresse, Seriennummer und Zugangscode eintragen."
            return
        }
        diagnosing = true
        diagnosticLines = []
        await BambuDiagnostics.run(config: p, accessCode: accessCode) { line in
            Task { @MainActor in self.diagnosticLines.append(line) }
        }
        // Fach-Rohdaten (z. B. für neue Druckermodelle)
        if let st = try? await BambuLANClient.statusWithTrays(config: p, accessCode: accessCode) {
            printerTraysRaw = st.rawTrays
            let list = st.trays.map { "\($0.shortTitle)=\($0.amsId)/\($0.slot) \($0.type)" }.joined(separator: ", ")
            diagnosticLines.append(.init(ok: nil, text: "Fächer: " + (list.isEmpty ? "keine" : list)))
            if !st.rawTrays.isEmpty { diagnosticLines.append(.init(ok: nil, text: "Rohdaten: " + st.rawTrays)) }
        }
        try? await Task.sleep(for: .milliseconds(200))
        diagnosing = false
    }

    private static let printersKey = "BambuPrinters.v2"
    private static let selectedPrinterKey = "BambuPrinter.selected"
    private static let legacyPrinterKey = "BambuPrinter.v1"
    private var job: SliceJob?
    private var layerPlayback: Task<Void, Never>?
    private(set) var isPlayingLayers = false
    private static let settingsKey = "SliceSettings.v2"

    init() {
        var list: [BambuPrinterConfig] = []
        if let d = UserDefaults.standard.data(forKey: Self.printersKey),
           let p = try? JSONDecoder().decode([BambuPrinterConfig].self, from: d) {
            list = p
        } else if let d = UserDefaults.standard.data(forKey: Self.legacyPrinterKey),
                  var p = try? JSONDecoder().decode(BambuPrinterConfig.self, from: d) {
            // Übernahme der bisherigen X2D-Verbindung
            p.name = "X2D"
            p.model = "Bambu Lab X2D"
            list = [p]
            if let code = Keychain.load("access-code") {
                Keychain.save(code, for: "access-code-\(p.id.uuidString)")
            }
        }
        if list.isEmpty { list = [BambuPrinterConfig(name: "X2D", model: "Bambu Lab X2D")] }
        printers = list
        let sel = UserDefaults.standard.string(forKey: Self.selectedPrinterKey).flatMap(UUID.init(uuidString:))
        selectedPrinterID = list.contains { $0.id == sel } ? sel : list.first?.id

        let model = list.first { $0.id == (sel ?? list.first?.id) }?.model ?? "Bambu Lab X2D"
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(SliceSettings.self, from: data),
           BambuProfiles.shared.model(named: s.printerModel) != nil {
            settings = s
        } else {
            settings = SliceSettings.standard(printer: model)
        }
        if let p = printers.first(where: { $0.id == selectedPrinterID }), p.model != settings.printerModel {
            settings.selectPrinter(p.model)
        }
        if let d = UserDefaults.standard.data(forKey: Self.settingsKey), !d.isEmpty {} else { saveSettings() }
        history.start(self)
    }

    var selected: PlateObject? { objects.first { $0.id == selectedID } }

    var bedCenter: SIMD2<Double> {
        SIMD2(settings.bedOriginX + settings.bedSizeX / 2, settings.bedOriginY + settings.bedSizeY / 2)
    }

    var isSlicing: Bool {
        if case .slicing = sliceState { return true }
        return false
    }

    // MARK: Objekte

    /// Dateien aus dem Datei-Dialog oder per Drag & Drop (STL und 3MF)
    func importFiles(_ urls: [URL]) async {
        var items: [(name: String, data: Data)] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                items.append((url.lastPathComponent, try Data(contentsOf: url)))
            } catch {
                alertMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        await importFileData(items)
    }

    /// Sortiert nach Dateityp: STL direkt, 3MF über die Auswahl
    func importFileData(_ files: [(name: String, data: Data)], remember: Bool = true) async {
        var stl: [(name: String, data: Data)] = []
        for f in files {
            let ext = (f.name as NSString).pathExtension.lowercased()
            let base = (f.name as NSString).deletingPathExtension
            if remember { RecentFiles.remember(name: f.name, data: f.data) }
            if ext == "3mf" {
                await open3MF(name: base, data: f.data)
            } else {
                stl.append((base, f.data))
            }
        }
        if !stl.isEmpty { await importData(stl) }
        if remember { recentFiles = RecentFiles.list() }
    }

    // MARK: 3MF

    /// Wartende 3MF-Auswahl (zeigt das Auswahlblatt)
    var pending3MF: Pending3MF?
    /// Geöffnetes Projekt, solange noch etwas auf der Platte liegt
    var pendingProject: PendingProject?
    /// Name des gesicherten oder geöffneten Projekts
    var projectName: String?

    private func open3MF(name: String, data: Data) async {
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                try ThreeMFFile(data: data)
            }.value
            if file.project != nil {
                let p = PendingProject(file: file, fileName: name)
                if isEmpty { await openProject(p) } else { pendingProject = p }
            } else if file.entries.count == 1 {
                await add3MFObjects(file: file, indices: [0], fileName: name)
            } else {
                pending3MF = Pending3MF(file: file, fileName: name, selection: Set(file.entries.map(\.id)))
            }
        } catch {
            alertMessage = "\(name).3mf: \(error.localizedDescription)"
        }
    }

    func confirm3MF() async {
        guard let p = pending3MF else { return }
        pending3MF = nil
        if p.separate && p.file.plates.count > 1 {
            await add3MFPlates(file: p.file, selection: p.selection, fileName: p.fileName)
        } else {
            await add3MFObjects(file: p.file, indices: p.selection.sorted(), fileName: p.fileName)
        }
    }

    /// Jede Platte der Datei wird eine eigene Platte; die Anordnung der Objekte bleibt erhalten
    private func add3MFPlates(file: ThreeMFFile, selection: Set<Int>, fileName: String) async {
        let wasEmpty = isEmpty
        var first: Plate?
        for number in file.plates {
            let entries = file.entries.filter { $0.plate == number && selection.contains($0.id) }
            guard !entries.isEmpty else { continue }
            do {
                let meshes = try await Task.detached(priority: .userInitiated) {
                    try entries.map { try file.mesh(at: $0.id) }
                }.value
                let lo = meshes.map(\.boundsMin).reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) }
                let hi = meshes.map(\.boundsMax).reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) }
                let middle = SIMD2(Double(lo.x + hi.x), Double(lo.y + hi.y)) / 2
                var loaded: [PlateObject] = []
                for (e, m) in zip(entries, meshes) {
                    let c = SIMD2(Double(m.center.x), Double(m.center.y))
                    loaded.append(PlateObject(name: freeName(e.name, in: loaded), mesh: m, position: bedCenter + c - middle))
                }
                let target: Plate
                if first == nil && plate.objects.isEmpty { target = plate } else {
                    target = Plate(name: freePlateName())
                    plates.append(target)
                }
                let wanted = "Platte \(number)"
                if number > 0, !plates.contains(where: { $0 !== target && $0.name == wanted }) { target.name = wanted }
                applyFileColors(file, zip(loaded, entries.map(\.id)).map { $0 })
                target.objects = loaded
                target.selectedID = loaded.first?.id
                target.colorChanges = []
                target.print = nil
                target.touch()
                if !fits(target) { arrange(target) }
                if first == nil { first = target }
            } catch {
                alertMessage = error.localizedDescription
            }
        }
        guard let first else { return }
        keepColorsIfSeveral()
        if wasEmpty { projectName = fileName }
        currentPlateID = first.id
        cameraResetToken += 1
        mode = .prepare
    }

    private func add3MFObjects(file: ThreeMFFile, indices: [Int], fileName: String) async {
        for i in indices {
            do {
                let mesh = try await Task.detached(priority: .userInitiated) {
                    try file.mesh(at: i)
                }.value
                let entry = file.entries[i]
                let name = file.entries.count == 1 ? fileName : entry.name
                let obj = PlateObject(name: freeName(name), mesh: mesh,
                                      position: bedCenter)
                applyFileColors(file, [(obj, i)])
                if objects.isEmpty { cameraResetToken += 1 }
                objects.append(obj)
                selectedID = obj.id
            } catch {
                alertMessage = error.localizedDescription
            }
        }
        keepColorsIfSeveral()
        if objects.count > 1 { arrange() }
        mode = .prepare
        invalidateResult()
    }

    /// Bereits gelesene STL-Daten auf die Platte legen
    func importData(_ items: [(name: String, data: Data)]) async {
        for item in items {
            do {
                let data = item.data
                let mesh = try await Task.detached(priority: .userInitiated) {
                    try MeshModel(stlData: data)
                }.value
                let obj = PlateObject(name: freeName(item.name), mesh: mesh,
                                      position: bedCenter)
                if objects.isEmpty { cameraResetToken += 1 }
                objects.append(obj)
                selectedID = obj.id
            } catch {
                alertMessage = "\(item.name): \(error.localizedDescription)"
            }
        }
        if objects.count > 1 { arrange() }
        mode = .prepare
        invalidateResult()
    }

    /// Mitgeliefertes Testobjekt
    func loadSample() async {
        guard let url = Bundle.main.url(forResource: "Kugel", withExtension: "stl"),
              let data = try? Data(contentsOf: url) else { return }
        await importFileData([("Kugel.stl", data)], remember: false)
    }

    /// „Kugel“, „Kugel 2“, „Kugel 3“ …
    func freeName(_ wanted: String) -> String { freeName(wanted, in: objects) }

    private func freeName(_ wanted: String, in objects: [PlateObject]) -> String {
        var base = wanted
        if let r = wanted.range(of: " [0-9]+$", options: .regularExpression), objects.contains(where: { $0.name == wanted }) {
            base = String(wanted[..<r.lowerBound])
        }
        var name = wanted, n = 2
        while objects.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    func duplicateSelected() {
        guard let s = selected else { return }
        let c = s.copy()
        c.name = freeName(s.name)
        objects.append(c)
        selectedID = c.id
        arrange()
        invalidateResult()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        objects.removeAll { $0.id == id }
        selectedID = objects.last?.id
        if objects.isEmpty { deleteAll(); return }
        cleanUpFilaments()
        invalidateResult()
    }

    /// Leert die gewählte Platte
    func deleteAll() {
        clear(plate)
        if allObjects.isEmpty {
            settings.extraFilaments = []
            if isEmpty { projectName = nil }
        } else {
            cleanUpFilaments()
        }
        mode = .prepare
        cameraResetToken += 1
    }

    private func clear(_ p: Plate) {
        p.objects = []
        p.selectedID = nil
        p.colorChanges = []
        p.result = nil
        p.resultIsStale = false
        p.print = nil
    }

    // MARK: Platten

    func freePlateName() -> String {
        var n = plates.count + 1
        while plates.contains(where: { $0.name == "Platte \(n)" }) { n += 1 }
        return "Platte \(n)"
    }

    func selectPlate(_ id: UUID) {
        guard !isSlicing, id != plate.id, let target = plates.first(where: { $0.id == id }) else { return }
        history.commit()
        layerPlayback?.cancel()
        isPlayingLayers = false
        layingFlat = false
        currentPlateID = id
        if target.result == nil { mode = .prepare }
        dropOldResults()
        history.rebase()
    }

    /// Fertige Druckdaten anderer Platten freigeben, wenn sie zu viel Speicher belegen
    private func dropOldResults() {
        var budget = 150_000_000
        for p in plates where p !== plate {
            guard let r = p.result else { continue }
            budget -= r.gcode.count
            if budget < 0 { p.result = nil; p.resultIsStale = false }
        }
    }

    /// Bei knappem Speicher nur das Ergebnis der gewählten Platte behalten
    func dropOtherResults() {
        for p in plates where p !== plate { p.result = nil; p.resultIsStale = false }
    }

    func addPlate() {
        guard !isSlicing else { return }
        let p = Plate(name: freePlateName())
        plates.append(p)
        selectPlate(p.id)
    }

    func duplicatePlate(_ p: Plate) {
        guard !isSlicing else { return }
        let n = Plate(name: freePlateName())
        n.objects = p.objects.map { o in
            let c = o.copy()
            c.position = o.position
            return c
        }
        n.selectedID = n.objects.first?.id
        n.colorChanges = p.colorChanges
        if let i = plates.firstIndex(where: { $0 === p }) { plates.insert(n, at: i + 1) } else { plates.append(n) }
        selectPlate(n.id)
    }

    func deletePlate(_ p: Plate) {
        guard !isSlicing, let i = plates.firstIndex(where: { $0 === p }) else { return }
        guard plates.count > 1 else { deleteAll(); return }
        if p === plate { selectPlate(plates[i == 0 ? 1 : i - 1].id) }
        plates.removeAll { $0 === p }
        if allObjects.isEmpty { settings.extraFilaments = [] } else { cleanUpFilaments() }
        if isEmpty { projectName = nil; cameraResetToken += 1 }
    }

    /// Alle Platten schließen, zurück zum Startbildschirm
    func closeAll() {
        guard !isSlicing else { return }
        layerPlayback?.cancel()
        isPlayingLayers = false
        layingFlat = false
        let p = Plate(name: "Platte 1")
        plates = [p]
        currentPlateID = p.id
        settings.extraFilaments = []
        projectName = nil
        mode = .prepare
        cameraResetToken += 1
    }

    /// Einfache Reihen-Packung auf dem Bett, mittig ausgerichtet.
    func arrange(_ which: Plate? = nil) {
        let target = which ?? plate
        let objects = target.objects
        guard !objects.isEmpty else { return }
        let gap = 6.0
        let bedX = settings.bedSizeX, bedY = settings.bedSizeY
        let sorted = objects.sorted { $0.size.y > $1.size.y }
        var rows: [[PlateObject]] = [[]]
        var rowWidth = 0.0
        for o in sorted {
            if rowWidth + o.size.x > bedX && !rows[rows.count - 1].isEmpty {
                rows.append([])
                rowWidth = 0
            }
            rows[rows.count - 1].append(o)
            rowWidth += o.size.x + gap
        }
        let rowHeights = rows.map { $0.map(\.size.y).max() ?? 0 }
        let total = rowHeights.reduce(0, +) + gap * Double(max(0, rows.count - 1))
        var y = (bedY + total) / 2 // von hinten nach vorne
        for (ri, row) in rows.enumerated() {
            let width = row.map(\.size.x).reduce(0, +) + gap * Double(max(0, row.count - 1))
            var x = (bedX - width) / 2
            for o in row {
                o.position = SIMD2(x + o.size.x / 2, y - rowHeights[ri] / 2)
                x += o.size.x + gap
            }
            y -= rowHeights[ri] + gap
        }
        target.touch()
    }

    func objectChanged() { invalidateResult() }

    /// Dreht das Objekt so, dass die Fläche mit dieser Normalen (Koordinaten des Meshs) unten liegt
    func layFlat(_ o: PlateObject, normal: SIMD3<Double>) {
        layingFlat = false
        guard simd_length(normal) > 1e-6 else { return }
        o.rotation = Matrix.rotation(laying: normal, current: o.baseTransform)
        objectChanged()
    }

    var allObjectsFit: Bool { fits(plate) }

    func fits(_ p: Plate) -> Bool {
        p.objects.allSatisfy { $0.fits(bedX: settings.bedSizeX, bedY: settings.bedSizeY, maxZ: settings.maxHeight) }
    }

    // MARK: Slicen

    func invalidateResult() {
        plate.touch()
    }

    func slice() {
        guard !objects.isEmpty, !isSlicing else { return }
        let objs = objects.map { SliceObject(mesh: $0.mesh, transform: $0.transform, filaments: $0.colors) }
        let settings = self.settings
        let changes = colorChanges
        let target = plate
        let job = SliceJob()
        self.job = job
        sliceState = .slicing(0)

        // Fortschritt abfragen
        Task { [weak self] in
            while let self, self.job === job, self.isSlicing {
                self.sliceState = .slicing(job.progress)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        Task { [weak self] in
            do {
                let r = try await job.run(objects: objs, settings: settings, colorChanges: changes)
                guard let self, self.job === job else { return }
                target.result = r
                target.resultIsStale = false
                target.previewLayer = 0
                self.sliceState = .idle
                self.mode = .preview
                self.playLayers()
            } catch SlicerError.cancelled {
                self?.sliceState = .idle
            } catch {
                self?.sliceState = .failed(error.localizedDescription)
                self?.alertMessage = error.localizedDescription
            }
            if self?.job === job { self?.job = nil }
        }
    }

    /// Lässt den Druck in der Vorschau Schicht für Schicht wachsen
    func playLayers() {
        layerPlayback?.cancel()
        guard let r = result, r.layerCount > 1 else { return }
        let last = r.layerCount - 1
        let duration = min(3.0, 1.0 + Double(last) / 200)
        let start = Date()
        isPlayingLayers = true
        layerPlayback = Task { [weak self] in
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(start) / duration)
                let eased = 1 - pow(1 - t, 2.2)
                self?.previewLayer = Int((Double(last) * eased).rounded())
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.isPlayingLayers = false }
        }
    }

    /// Schicht von Hand wählen
    func showLayer(_ i: Int) {
        layerPlayback?.cancel()
        isPlayingLayers = false
        previewLayer = i
    }

    func cancelSlicing() {
        job?.cancel()
    }

    // MARK: Export

    var exportName: String {
        let part = plates.count > 1 ? " \(plate.name)" : ""
        return "\(projectFileName)\(part)_\(settings.filamentType.replacingOccurrences(of: "/", with: "-"))"
    }

    // MARK: Speicherung

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    func resetSettings() {
        var s = SliceSettings.standard(printer: settings.printerModel, nozzle: settings.nozzle)
        s.extraFilaments = settings.extraFilaments
        settings = s
    }

    /// Prüft die G-Code-Vorlagen vor dem Slicen (Fehler erscheinen sonst erst im Kern)
    var templateProblem: String? { settings.validateGcodeTemplates() }
}

extension UTType {
    static let stlModel = UTType("public.standard-tesselated-geometry-format")
        ?? UTType(filenameExtension: "stl")
        ?? .data
    static let threeMF = UTType("com.microsoft.3mf")
        ?? UTType(filenameExtension: "3mf")
        ?? .data
    static let gcodeFile = UTType(filenameExtension: "gcode", conformingTo: .plainText) ?? .plainText
}

/// Auswahl, welche Objekte eines 3MF-Projekts übernommen werden
struct Pending3MF: Identifiable {
    let id = UUID()
    let file: ThreeMFFile
    let fileName: String
    var selection: Set<Int>
    /// Platten der Datei als eigene Platten öffnen
    var separate = true
}
