import Foundation
import SlicerEngine

// Druckerprofile von Bambu Lab (Datenquelle: Bambu Studio, resources/profiles/BBL, AGPL-3.0).
// Die Rohprofile liegen in Resources/bambu_profiles.json (erzeugt mit Tools/gen_bambu_profiles.py)
// und werden hier wie in Bambu Studio über "inherits"/"include" zusammengeführt.

/// Wert aus einem Profil: einzelner Text oder Liste (z. B. je Extruder oder je Düsenvariante)
public enum ProfileValue: Sendable, Equatable {
    case text(String)
    case list([String])

    public var values: [String] {
        switch self {
        case .text(let s): return [s]
        case .list(let l): return l
        }
    }
    public var first: String? { values.first }

    init?(any: Any) {
        if let s = any as? String { self = .text(s); return }
        if let n = any as? NSNumber { self = .text(n.stringValue); return }
        if let a = any as? [Any] {
            self = .list(a.map { v -> String in
                if let s = v as? String { return s }
                if let n = v as? NSNumber { return n.stringValue }
                return String(describing: v)
            })
            return
        }
        return nil
    }

    var jsonObject: Any {
        switch self {
        case .text(let s): return s
        case .list(let l): return l
        }
    }
}

public typealias ProfileConfig = [String: ProfileValue]

/// Ein Druckermodell (z. B. „Bambu Lab A1“) mit seinen Düsenvarianten
public struct BambuPrinterModel: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public let name: String
    public let modelId: String
    public let defaultBedType: String
    public let unsupportedBedTypes: [String]
    public let variants: [Variant]

    public struct Variant: Sendable, Hashable {
        public let nozzle: String
        public let machine: String
        public let processes: [String]
        public let filaments: [String]
        public let defaultProcess: String
        public let defaultFilament: String
    }

    /// „A1“, „X2D“, „H2D Pro“ …
    public var shortName: String { name.replacingOccurrences(of: "Bambu Lab ", with: "") }

    public func variant(_ nozzle: String) -> Variant? {
        variants.first { $0.nozzle == nozzle } ?? variants.first { $0.nozzle == "0.4" } ?? variants.first
    }

    /// Nach Düsendurchmesser sortiert
    public var nozzles: [String] { variants.map(\.nozzle).sorted { (Double($0) ?? 0) < (Double($1) ?? 0) } }

    public func supports(_ bed: BedType) -> Bool {
        !unsupportedBedTypes.contains { u in
            u == bed.rawValue || (bed == .highTemp && u.contains("High Temp"))
        }
    }

    /// Modelle mit KI-Kamera (Spaghetti-Erkennung per M981)
    var hasSpaghettiDetector: Bool {
        let s = shortName
        return s.hasPrefix("X1") || s.hasPrefix("X2") || s.hasPrefix("H2") || s.hasPrefix("H3")
            || s.hasPrefix("P2") || s.hasPrefix("P3")
    }

    /// Ablage der Druckdatei: neuere Modelle mit internem Speicher, ältere auf der SD-Karte
    public var usesInternalStorage: Bool {
        let s = shortName
        return !(s.hasPrefix("A1") || s.hasPrefix("P1") || s.hasPrefix("X1"))
    }
}

/// Druckplatten-Typen wie in Bambu Studio
public enum BedType: String, CaseIterable, Identifiable, Sendable, Codable {
    case texturedPEI = "Textured PEI Plate"
    case highTemp = "High Temp Plate"
    case cool = "Cool Plate"
    case superTack = "Cool Plate (SuperTack)"
    case engineering = "Engineering Plate"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .texturedPEI: return "Texturierte PEI-Platte"
        case .highTemp: return "Glatte PEI-/Hochtemperaturplatte"
        case .cool: return "Cool Plate"
        case .superTack: return "Cool Plate SuperTack"
        case .engineering: return "Engineering Plate"
        }
    }

    /// Schlüsselanfang der Betttemperaturen im Filamentprofil
    var tempKey: String {
        switch self {
        case .texturedPEI: return "textured_plate_temp"
        case .highTemp: return "hot_plate_temp"
        case .cool: return "cool_plate_temp"
        case .superTack: return "supertack_plate_temp"
        case .engineering: return "eng_plate_temp"
        }
    }

    /// Kennung in Metadata/plate_1.json
    public var packageCode: String {
        switch self {
        case .texturedPEI: return "textured_plate"
        case .highTemp: return "hot_plate"
        case .cool: return "cool_plate"
        case .superTack: return "supertack_plate"
        case .engineering: return "eng_plate"
        }
    }
}

/// Eintrag der Filamentauswahl
public struct FilamentChoice: Identifiable, Hashable, Sendable {
    public enum Source: String, Sendable {
        case bambuStudio = "Bambu Studio"
        case orcaSlicer = "OrcaSlicer"
        case user = "Eigenes"
    }

    public var id: String { profile }
    public let profile: String     // vollständiger Profilname
    public let title: String       // ohne „@BBL …“
    public let source: Source
    public let vendor: String
    public let type: String
    public let color: String
}

public final class BambuProfiles: @unchecked Sendable {
    public static let shared = BambuProfiles()

    public let models: [BambuPrinterModel]
    private let raw: [String: [String: [String: Any]]]
    private let defaults: [String: Any]
    private var cache: [String: ProfileConfig] = [:]
    private let lock = NSLock()
    /// Importierte eigene Filamentprofile (Schlüssel „User/Name“), roh wie aus Bambu Studio/OrcaSlicer
    private var userFilaments: [String: [String: Any]] = [:]

    static let orcaPrefix = "Orca/"
    static let userPrefix = "User/"

    /// Profilname ohne interne Präfixe („Orca/“, „User/“)
    public static func displayName(_ key: String) -> String {
        if key.hasPrefix(orcaPrefix) { return String(key.dropFirst(orcaPrefix.count)) }
        if key.hasPrefix(userPrefix) { return String(key.dropFirst(userPrefix.count)) }
        return key
    }

    /// Kurzer Titel ohne „@BBL …“
    public static func title(_ key: String) -> String {
        let n = displayName(key)
        return n.components(separatedBy: " @").first ?? n
    }

    public static func source(_ key: String) -> FilamentChoice.Source {
        key.hasPrefix(orcaPrefix) ? .orcaSlicer : (key.hasPrefix(userPrefix) ? .user : .bambuStudio)
    }

    private func rawProfile(_ kind: String, _ name: String) -> [String: Any]? {
        if let d = raw[kind]?[name] { return d }
        guard kind == "filament" else { return nil }
        lock.lock(); defer { lock.unlock() }
        return userFilaments[name]
    }

    init() {
        var models: [BambuPrinterModel] = []
        var raw: [String: [String: [String: Any]]] = [:]
        var defaults: [String: Any] = [:]
        if let url = Bundle.module.url(forResource: "bambu_profiles", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for kind in ["machine", "process", "filament"] {
                raw[kind] = root[kind] as? [String: [String: Any]] ?? [:]
            }
            defaults = root["defaults"] as? [String: Any] ?? [:]
            for m in root["models"] as? [[String: Any]] ?? [] {
                let variants = (m["variants"] as? [[String: Any]] ?? []).map { v in
                    BambuPrinterModel.Variant(
                        nozzle: v["nozzle"] as? String ?? "0.4",
                        machine: v["machine"] as? String ?? "",
                        processes: v["processes"] as? [String] ?? [],
                        filaments: v["filaments"] as? [String] ?? [],
                        defaultProcess: v["defaultProcess"] as? String ?? "",
                        defaultFilament: v["defaultFilament"] as? String ?? "")
                }
                models.append(BambuPrinterModel(
                    name: m["name"] as? String ?? "",
                    modelId: m["modelId"] as? String ?? "",
                    defaultBedType: m["defaultBedType"] as? String ?? BedType.texturedPEI.rawValue,
                    unsupportedBedTypes: m["unsupportedBedTypes"] as? [String] ?? [],
                    variants: variants))
            }
        }
        // Reihenfolge wie bei Bambu Lab: Serien nach Alter
        let order = ["A1 mini", "A1", "A2L", "P1P", "P1S", "P2S", "P3C", "X1", "X1 Carbon", "X1E", "X2D",
                     "H2S", "H2D", "H2D Pro", "H2C", "H3C"]
        self.models = models.sorted {
            (order.firstIndex(of: $0.shortName) ?? 99, $0.name) < (order.firstIndex(of: $1.shortName) ?? 99, $1.name)
        }
        self.raw = raw
        self.defaults = defaults
        loadUserFilaments()
    }

    public var isLoaded: Bool { !models.isEmpty }

    public func model(named name: String) -> BambuPrinterModel? { models.first { $0.name == name } }

    /// Profil inklusive aller geerbten und eingebundenen Werte
    public func flatten(_ kind: String, _ name: String) -> ProfileConfig {
        let key = kind + "/" + name
        lock.lock()
        if let c = cache[key] { lock.unlock(); return c }
        lock.unlock()
        var out: ProfileConfig = [:]
        guard let d = rawProfile(kind, name) else { return out }
        if let parent = d["inherits"] as? String, !parent.isEmpty {
            out = flatten(kind, parent)
        }
        for inc in d["include"] as? [String] ?? [] {
            for (k, v) in flatten(kind, inc) where !["name", "type", "from", "instantiation", "inherits"].contains(k) {
                out[k] = v
            }
        }
        for (k, v) in d where k != "include" {
            if let pv = ProfileValue(any: v) { out[k] = pv }
        }
        lock.lock()
        cache[key] = out
        lock.unlock()
        return out
    }

    /// Filamente einer Düsenvariante, Bambu-Filamente zuerst
    public func filamentChoices(_ variant: BambuPrinterModel.Variant) -> [FilamentChoice] {
        (userFilamentKeys(for: variant) + variant.filaments).map { name in
            let f = flatten("filament", name)
            return FilamentChoice(profile: name, title: Self.title(name), source: Self.source(name),
                                  vendor: f["filament_vendor"]?.first ?? "",
                                  type: f["filament_type"]?.first ?? "",
                                  color: f["default_filament_colour"]?.first ?? "")
        }
        .sorted { a, b in
            func vendorRank(_ c: FilamentChoice) -> Int {
                if c.source == .user { return -1 }
                return c.vendor == "Bambu Lab" ? 0 : (c.vendor == "Generic" ? 1 : 2)
            }
            let types = ["PLA", "PETG", "ABS", "ASA", "TPU", "PC", "PA", "PET", "PVA"]
            func typeRank(_ c: FilamentChoice) -> Int {
                types.firstIndex { c.type == $0 } ?? types.firstIndex { c.type.hasPrefix($0) }.map { $0 + 20 } ?? 99
            }
            return (vendorRank(a), typeRank(a), a.title) < (vendorRank(b), typeRank(b), b.title)
        }
    }

    /// Passendes Profil zu einem Drucker-Fach: zuerst über die Bambu-Filament-ID
    /// (tray_info_idx), sonst ein generisches Profil des gleichen Typs.
    public func filamentProfile(trayInfoIdx: String, type: String,
                                variant: BambuPrinterModel.Variant) -> String? {
        let names = userFilamentKeys(for: variant) + variant.filaments
        if !trayInfoIdx.isEmpty {
            let hits = names.filter { flatten("filament", $0)["filament_id"]?.first == trayInfoIdx }
            if let best = hits.first(where: { Self.source($0) == .bambuStudio }) ?? hits.first { return best }
        }
        let t = type.uppercased()
        guard !t.isEmpty else { return nil }
        let sameType = names.filter { (flatten("filament", $0)["filament_type"]?.first ?? "").uppercased() == t }
        return sameType.first { Self.title($0).hasPrefix("Generic") && Self.source($0) == .bambuStudio }
            ?? sameType.first { Self.source($0) == .bambuStudio }
            ?? sameType.first
    }

    /// Ist ein Filamentprofil für diese Düsenvariante wählbar?
    public func isFilament(_ key: String, availableIn variant: BambuPrinterModel.Variant) -> Bool {
        variant.filaments.contains(key) || userFilamentKeys(for: variant).contains(key)
    }

    // MARK: Eigene Filamentprofile

    /// Eigene Profile, die zu dieser Düsenvariante passen
    public func userFilamentKeys(for variant: BambuPrinterModel.Variant) -> [String] {
        lock.lock()
        let all = userFilaments
        lock.unlock()
        return all.filter { _, d in
            if let cp = d["compatible_printers"] as? [String], !cp.isEmpty { return cp.contains(variant.machine) }
            if let parent = d["inherits"] as? String, !parent.isEmpty,
               raw["filament"]?[parent] != nil {
                // nur für Drucker, für die das Ausgangsprofil gedacht ist
                if variant.filaments.contains(parent) { return true }
                let base = raw["filament"]?[parent]
                if let cp = base?["compatible_printers"] as? [String], !cp.isEmpty { return cp.contains(variant.machine) }
                return true
            }
            return true
        }
        .keys.sorted()
    }

    public var userFilamentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return userFilaments.count
    }

    /// Importiert Filamentprofile aus Bambu Studio oder OrcaSlicer
    /// (.json, .bbsflmt, .orca_filament oder .zip). Gibt die Namen der übernommenen Profile zurück.
    @discardableResult
    public func importFilamentProfiles(data: Data, fileName: String) throws -> [String] {
        var documents: [(String, Data)] = []
        if data.starts(with: [0x50, 0x4B]) { // ZIP
            for (name, content) in try ZipReader.entries(data, suffix: ".json") {
                if name.lowercased().hasSuffix("bundle_structure.json") { continue }
                documents.append((name, content))
            }
        } else {
            documents.append((fileName, data))
        }
        var imported: [String] = []
        var problems: [String] = []
        for (name, content) in documents {
            guard let obj = try? JSONSerialization.jsonObject(with: content) else {
                problems.append("\(name): kein gültiges JSON")
                continue
            }
            let dicts: [[String: Any]] = (obj as? [[String: Any]]) ?? ((obj as? [String: Any]).map { [$0] } ?? [])
            for var d in dicts {
                let type = d["type"] as? String
                let looksLikeFilament = type == "filament" || d["filament_type"] != nil
                    || d["filament_settings_id"] != nil || (d["inherits"] as? String)?.contains("PLA") == true
                    || d["nozzle_temperature"] != nil
                if type == "machine" || type == "process" || !looksLikeFilament {
                    problems.append("\(name): kein Filamentprofil")
                    continue
                }
                let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
                let profileName = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? base
                if let parent = d["inherits"] as? String, !parent.isEmpty {
                    if raw["filament"]?[parent] == nil, raw["filament"]?[Self.orcaPrefix + parent] != nil {
                        d["inherits"] = Self.orcaPrefix + parent
                    }
                }
                d["name"] = profileName
                d["instantiation"] = "true"
                let key = Self.userPrefix + profileName
                lock.lock()
                userFilaments[key] = d
                cache = cache.filter { !$0.key.hasPrefix("filament/" + Self.userPrefix) }
                lock.unlock()
                imported.append(key)
            }
        }
        if imported.isEmpty {
            throw ProfileImportError.nothingImported(problems.first ?? "Keine Filamentprofile gefunden.")
        }
        saveUserFilaments()
        return imported
    }

    public func deleteUserFilament(_ key: String) {
        lock.lock()
        userFilaments[key] = nil
        cache = cache.filter { !$0.key.hasPrefix("filament/" + Self.userPrefix) }
        lock.unlock()
        saveUserFilaments()
    }

    private static var userFileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("user_filaments.json")
    }

    private func loadUserFilaments() {
        guard let url = Self.userFileURL, let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return }
        lock.lock()
        userFilaments = obj
        lock.unlock()
    }

    private func saveUserFilaments() {
        lock.lock()
        let all = userFilaments
        lock.unlock()
        guard let url = Self.userFileURL,
              let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Standardwerte für Schlüssel, die in keinem Profil stehen (aus einem Bambu-Studio-Projekt)
    var projectDefaults: [String: Any] { defaults }
}

// MARK: - Aufgelöstes Profil eines Slice-Vorgangs

/// Drucker-, Prozess- und Filamentprofil zu den aktuellen Einstellungen, mit gewählter Düsenvariante
public struct ResolvedProfile: Sendable {
    public let model: BambuPrinterModel
    public let variant: BambuPrinterModel.Variant
    public let machine: ProfileConfig
    public let process: ProfileConfig
    public let filament: ProfileConfig
    /// Verwendeter Extruder (0-basiert); bei X2D/H2D der Hauptextruder
    public let extruder: Int
    public let extruderCount: Int
    /// Hauptdüse des Druckers (0-basiert)
    public let mainExtruder: Int
    /// z. B. „Direct Drive Standard“
    public let variantName: String

    public init?(model modelName: String, nozzle: String, process: String, filament: String,
                 nozzleIndex: Int? = nil, profiles: BambuProfiles = .shared) {
        guard let m = profiles.model(named: modelName), let v = m.variant(nozzle) else { return nil }
        model = m
        variant = v
        machine = profiles.flatten("machine", v.machine)
        let pName = v.processes.contains(process) ? process : v.defaultProcess
        self.process = profiles.flatten("process", pName)
        let fName = profiles.isFilament(filament, availableIn: v) ? filament : v.defaultFilament
        self.filament = profiles.flatten("filament", fName)
        let master = Int(machine["master_extruder_id"]?.first ?? "1") ?? 1
        extruderCount = max(1, machine["nozzle_diameter"]?.values.count ?? 1)
        mainExtruder = min(max(0, master - 1), extruderCount - 1)
        extruder = min(max(0, nozzleIndex ?? mainExtruder), extruderCount - 1)
        let types = machine["extruder_type"]?.values ?? ["Direct Drive"]
        variantName = types[min(extruder, types.count - 1)] + " Standard"
    }

    /// Zeile der gewählten Düse in den Listen je Variante (gleiche Bauart kommt bei zwei Düsen doppelt vor)
    func variantIndex(_ cfg: ProfileConfig, _ variantKey: String) -> Int {
        let vl = cfg[variantKey]?.values ?? []
        if let ids = cfg[variantKey.replacingOccurrences(of: "_variant", with: "_id")]?.values, ids.count == vl.count,
           let i = vl.indices.first(where: { vl[$0] == variantName && ids[$0] == String(extruder + 1) }) { return i }
        return vl.firstIndex(of: variantName) ?? 0
    }

    // MARK: Zwei Düsen

    /// Nummern der Düsen im G-Code und in den Meldungen des Druckers, je Düse des Profils
    var physicalMap: [Int] {
        let m = (machine["physical_extruder_map"]?.values ?? []).compactMap { Int($0) }
        return Set(m) == Set(0..<extruderCount) && m.count == extruderCount ? m : Array(0..<extruderCount)
    }

    /// Düse des Profils zu der Nummer, die der Drucker meldet
    public func nozzleIndex(device: Int) -> Int? {
        extruderCount > 1 ? physicalMap.firstIndex(of: device) : nil
    }

    public func nozzleTitle(_ i: Int) -> String {
        let side = i == 0 ? "links" : "rechts"
        return (i == mainExtruder ? "Hauptdüse" : "Zweite Düse") + " (\(side))"
    }

    /// Reichweite der gewählten Düse in X und Z
    var nozzleReach: (minX: Double, maxX: Double, maxZ: Double) {
        guard extruderCount > 1, let areas = machine["extruder_printable_area"]?.values, areas.indices.contains(extruder) else { return (0, 0, 0) }
        let xs = areas[extruder].split(separator: ",").compactMap {
            $0.split(separator: "x").first.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        }
        let hs = machine["extruder_printable_height"]?.values ?? []
        return (xs.min() ?? 0, xs.max() ?? 0, hs.indices.contains(extruder) ? (Double(hs[extruder]) ?? 0) : 0)
    }

    /// Wert für die gewählte Düsenvariante (Listen je Variante werden aufgelöst)
    func resolved(_ cfg: ProfileConfig, _ key: String, variantKey: String) -> [String]? {
        guard let v = cfg[key] else { return nil }
        let vals = v.values
        if let vl = cfg[variantKey]?.values, vl.count > 1, vals.count == vl.count {
            return [vals[variantIndex(cfg, variantKey)]]
        }
        return vals
    }

    public func machine(_ key: String) -> String? { resolved(machine, key, variantKey: "printer_extruder_variant")?.first }
    public func process(_ key: String) -> String? { resolved(process, key, variantKey: "print_extruder_variant")?.first }
    public func filament(_ key: String) -> String? { resolved(filament, key, variantKey: "filament_extruder_variant")?.first }

    public func machineDouble(_ key: String) -> Double? { machine(key).flatMap(parseNumber) }
    public func processDouble(_ key: String) -> Double? { process(key).flatMap(parseNumber) }
    public func filamentDouble(_ key: String) -> Double? { filament(key).flatMap(parseNumber) }

    /// Druckbereich aus printable_area („0x0,256x0,256x256,0x256“)
    public var printableArea: (min: SIMD2<Double>, max: SIMD2<Double>) {
        let pts = (machine["printable_area"]?.values ?? []).compactMap { p -> SIMD2<Double>? in
            let c = p.trimmingCharacters(in: .whitespaces).split(separator: "x").compactMap { Double($0) }
            return c.count == 2 ? SIMD2(c[0], c[1]) : nil
        }
        guard let f = pts.first else { return (SIMD2(0, 0), SIMD2(256, 256)) }
        var lo = f, hi = f
        for p in pts { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        return (lo, hi)
    }

    public var printableHeight: Double { machineDouble("printable_height") ?? 250 }

    // MARK: G-Code-Vorlagen

    var startTemplate: String { machine["machine_start_gcode"]?.first ?? "" }
    var endTemplate: String { machine["machine_end_gcode"]?.first ?? "" }
    var layerChangeTemplate: String { machine["layer_change_gcode"]?.first ?? "" }
    var timeLapseTemplate: String { machine["time_lapse_gcode"]?.first ?? "" }
    var filamentStartTemplate: String { filament["filament_start_gcode"]?.first ?? "" }
    var filamentEndTemplate: String { filament["filament_end_gcode"]?.first ?? "" }

    /// M201/M203/M204/M205 wie Bambu Studio sie vor den Start-G-Code setzt
    var machineLimitsGcode: String {
        let variants = machine["printer_extruder_variant"]?.values ?? []
        let vi = variantIndex(machine, "printer_extruder_variant")
        func v(_ key: String) -> Double {
            let vals = machine[key]?.values ?? []
            let idx = vals.count >= 2 * max(1, variants.count) ? 2 * vi : 0
            return vals.indices.contains(idx) ? (parseNumber(vals[idx]) ?? 0) : 0
        }
        func i(_ d: Double) -> String { String(Int(d.rounded())) }
        func f(_ d: Double) -> String { String(format: "%.2f", d) }
        let ext = v("machine_max_acceleration_extruding")
        return """
        M201 X\(i(v("machine_max_acceleration_x"))) Y\(i(v("machine_max_acceleration_y"))) Z\(i(v("machine_max_acceleration_z"))) E\(i(v("machine_max_acceleration_e")))
        M203 X\(i(v("machine_max_speed_x"))) Y\(i(v("machine_max_speed_y"))) Z\(i(v("machine_max_speed_z"))) E\(i(v("machine_max_speed_e")))
        M204 P\(i(ext)) R\(i(v("machine_max_acceleration_retracting"))) T\(i(ext))
        M205 X\(f(v("machine_max_jerk_x"))) Y\(f(v("machine_max_jerk_y"))) Z\(f(v("machine_max_jerk_z"))) E\(f(v("machine_max_jerk_e")))

        """
    }
}

func parseNumber(_ s: String) -> Double? {
    var t = s.trimmingCharacters(in: .whitespaces)
    if t.hasSuffix("%") { t.removeLast() }
    return Double(t)
}

public enum ProfileImportError: LocalizedError {
    case nothingImported(String)
    public var errorDescription: String? {
        switch self {
        case .nothingImported(let m): return "Es wurde kein Filamentprofil übernommen. \(m)"
        }
    }
}

/// Liest Einträge aus ZIP-Paketen (über den Slice-Kern)
enum ZipReader {
    static func entries(_ data: Data, suffix: String) throws -> [(String, Data)] {
        var out: UnsafeMutablePointer<CChar>?
        var len = 0
        var err = [CChar](repeating: 0, count: 256)
        let cap = err.count
        let rc = data.withUnsafeBytes { raw in
            suffix.withCString { suf in
                sl_zip_extract(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, suf, &out, &len, &err, cap)
            }
        }
        guard rc == 0, let out else { throw ProfileImportError.nothingImported(String(cString: err)) }
        defer { sl_free(out) }
        let all = Data(bytes: out, count: len)
        var result: [(String, Data)] = []
        for record in all.split(separator: 0x1E, omittingEmptySubsequences: true) {
            guard let sep = record.firstIndex(of: 0x1F) else { continue }
            let name = String(decoding: record[record.startIndex..<sep], as: UTF8.self)
            result.append((name, Data(record[record.index(after: sep)...])))
        }
        return result
    }
}
