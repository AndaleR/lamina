import Foundation
import SlicerEngine

/// Ein weiteres Filament für mehrfarbige Drucke (das erste steckt in SliceSettings selbst)
public struct ExtraFilament: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var profile: String
    public var color: String
    /// Fach im Drucker (AMS-Einheit und Fach, 0-basiert); nil = noch nicht zugeordnet
    public var tray: TrayRef?
    /// Düse bei Druckern mit zwei Düsen; nil = Hauptdüse
    public var nozzle: Int?

    public init(profile: String, color: String, tray: TrayRef? = nil, nozzle: Int? = nil) {
        self.profile = profile
        self.color = color
        self.tray = tray
        self.nozzle = nozzle
    }

    public var title: String { BambuProfiles.title(profile) }
}

/// Verweis auf ein Filamentfach des Druckers
public struct TrayRef: Codable, Equatable, Hashable, Sendable {
    public var amsId: Int
    public var slot: Int
    public init(amsId: Int, slot: Int) {
        self.amsId = amsId
        self.slot = slot
    }

    public var isExternal: Bool { amsId >= 254 }
    public var isHT: Bool { amsId >= 128 && amsId < 254 }
    public var isToolRack: Bool { amsId == AMSTray.toolRackId }

    /// Kurzbezeichnung wie in Bambu Studio
    public var shortTitle: String {
        AMSTray(amsId: amsId, slot: slot, colorHex: nil, type: "", trayInfoIdx: "", subBrand: "").shortTitle
    }

    /// Eintrag für ams_mapping und ams_mapping2
    var mapping: (Int, [String: Int]) {
        if isExternal { return (-1, ["ams_id": 255, "slot_id": 0]) }
        if isHT { return (amsId, ["ams_id": amsId, "slot_id": 0]) }
        if isToolRack { return (slot, ["ams_id": amsId, "slot_id": slot]) }
        return (amsId * 4 + slot, ["ams_id": amsId, "slot_id": slot])
    }
}

/// Ab dieser Höhe wird mit einem anderen Filament weitergedruckt
public struct ColorChange: Equatable, Identifiable, Sendable {
    public var id = UUID()
    /// Unterkante der ersten Schicht mit dem neuen Filament (mm)
    public var z: Double
    /// 0 = Hauptfilament, danach die weiteren Filamente
    public var filament: Int
    public init(z: Double, filament: Int) {
        self.z = z
        self.filament = filament
    }
}

/// Welche Filamente ein Druck tatsächlich braucht, in der Reihenfolge des Druckauftrags
public struct FilamentPlan: Sendable {
    public struct Used: Sendable {
        /// Position in der App (0 = Hauptfilament)
        public let index: Int
        /// Einstellungen mit den Werten dieses Filaments
        public let settings: SliceSettings
    }

    public let used: [Used]
    /// je Objekt und Farbe des Modells: Position in `used`
    public let objectFilaments: [[Int]]
    /// filament = Position in `used`
    public let changes: [ColorChange]

    public var isMulti: Bool { used.count > 1 }

    /// Werden beide Düsen benutzt?
    public var usesTwoNozzles: Bool { Set(used.map { $0.settings.resolvedProfile?.extruder ?? 0 }).count > 1 }

    public init(settings: SliceSettings, objectFilaments: [[Int]] = [], changes: [ColorChange] = [], height: Double = 0,
                first: Int? = nil) {
        let count = settings.extraFilaments.count + 1
        let objects = objectFilaments.map { $0.map { (0..<count).contains($0) ? $0 : 0 } }
        // Filamente der Objekte zuerst: damit beginnt die erste Schicht
        var order = Array(Set(objects.flatMap { $0 })).sorted()
        if order.isEmpty { order = [0] }
        let valid = changes
            .filter { $0.z > 1e-6 && $0.z < height - settings.layerHeight * 0.5 && (0..<count).contains($0.filament) }
            .sorted { $0.z < $1.z }
        for c in valid where !order.contains(c.filament) { order.append(c.filament) }
        if let first, let i = order.firstIndex(of: first) { order.insert(order.remove(at: i), at: 0) }
        used = order.map { Used(index: $0, settings: settings.withFilament($0)) }
        self.objectFilaments = objects.map { $0.map { o in order.firstIndex(of: o) ?? 0 } }
        self.changes = valid.map { c in ColorChange(z: c.z, filament: order.firstIndex(of: c.filament) ?? 0) }
    }

    /// Hinweise zur Kombination der Filamente
    public var warnings: [String] {
        guard isMulti, let first = used.first?.settings else { return [] }
        var out: [String] = []
        let types = used.map(\.settings.filamentType)
        if Set(types).count > 1 {
            out.append("Verschiedene Materialien (\(Array(Set(types)).sorted().joined(separator: ", "))) haften oft schlecht aneinander.")
        }
        if used.contains(where: { abs($0.settings.firstLayerBedTemp - first.firstLayerBedTemp) > 10 }) {
            out.append("Die Filamente brauchen unterschiedliche Betttemperaturen. Gedruckt wird mit \(Int(first.bedTemp)) °C.")
        }
        return out
    }
}

extension SliceSettings {
    /// Einstellungen mit dem gewählten Filament (0 = Hauptfilament) als einzigem Filament
    public func withFilament(_ index: Int) -> SliceSettings {
        var s = self
        s.extraFilaments = []
        if index > 0, extraFilaments.indices.contains(index - 1) {
            let e = extraFilaments[index - 1]
            s.filamentNozzle = e.nozzle
            s.applyFilament(e.profile)
            s.filamentColor = e.color
        }
        s.limitToNozzle()
        return s
    }

    /// Profile, die es auf diesem Gerät nicht gibt (z. B. eigene Filamente aus einem fremden Projekt), ersetzen.
    /// Gibt Hinweise dazu zurück.
    public mutating func replaceMissingProfiles() -> [String] {
        let profiles = BambuProfiles.shared
        guard let v = printerModelInfo?.variant(nozzle) else { return [] }
        var notes: [String] = []
        if !v.processes.contains(processProfile) {
            notes.append("Die Voreinstellung „\(processTitle)“ gibt es hier nicht, verwendet wird die des Druckers.")
            applyProcess(v.defaultProcess)
        }
        func substitute(_ type: String) -> String {
            v.filaments.first { BambuProfiles.title($0) == "Generic \(type)" } ?? v.defaultFilament
        }
        if !profiles.isFilament(filamentProfile, availableIn: v) {
            let old = filamentTitle, color = filamentColor
            applyFilament(substitute(filamentType))
            filamentColor = color
            notes.append("Das Filament „\(old)“ gibt es hier nicht, verwendet wird „\(filamentTitle)“.")
        }
        for i in extraFilaments.indices where !profiles.isFilament(extraFilaments[i].profile, availableIn: v) {
            let old = extraFilaments[i].title
            extraFilaments[i].profile = substitute(filamentType)
            notes.append("Das Filament „\(old)“ gibt es hier nicht, verwendet wird „\(extraFilaments[i].title)“.")
        }
        return notes
    }

    /// Wählt die Düse des Hauptfilaments und übernimmt deren Rückzug und Volumenstrom
    public mutating func selectNozzle(_ index: Int?) {
        let old = resolvedProfile?.extruder
        filamentNozzle = index
        guard let r = resolvedProfile, r.extruder != old else { return }
        maxVolumetricSpeed = r.filamentDouble("filament_max_volumetric_speed") ?? maxVolumetricSpeed
        retractLength = r.filamentDouble("filament_retraction_length") ?? r.machineDouble("retraction_length") ?? retractLength
        retractSpeed = r.filamentDouble("filament_retraction_speed") ?? r.machineDouble("retraction_speed") ?? retractSpeed
        zHop = r.filamentDouble("filament_z_hop") ?? r.machineDouble("z_hop") ?? zHop
    }

    /// Die zweite Düse druckt langsamer (X2D: Bowden): Werte auf ihr Prozessprofil begrenzen
    mutating func limitToNozzle() {
        guard let r = resolvedProfile, r.extruder != r.mainExtruder else { return }
        func cap(_ v: inout Double, _ key: String) {
            if let p = r.processDouble(key), p > 0, r.process(key)?.hasSuffix("%") != true { v = min(v, p) }
        }
        cap(&speedOuterWall, "outer_wall_speed"); cap(&speedInnerWall, "inner_wall_speed")
        cap(&speedSparseInfill, "sparse_infill_speed"); cap(&speedSolidInfill, "internal_solid_infill_speed")
        cap(&speedTopSurface, "top_surface_speed")
        cap(&speedSupport, "support_speed"); cap(&speedFirstLayer, "initial_layer_speed")
        cap(&accelDefault, "default_acceleration"); cap(&accelOuterWall, "outer_wall_acceleration")
        accelInnerWall = min(accelInnerWall, accelDefault)
        accelSparseInfill = min(accelSparseInfill, accelDefault)
    }

    /// Drucker, bei denen Lamina mehrere Filamente nacheinander über eine Düse drucken kann.
    /// Werkzeug- und Hotend-Wechsler ordnen Filamente anders zu.
    public var supportsMulticolor: Bool {
        let m = printerModel.replacingOccurrences(of: "Bambu Lab ", with: "")
        return !(m.hasPrefix("P3C") || m.hasPrefix("H3C") || m.hasPrefix("H2C"))
    }
}

extension ResolvedProfile {
    /// Düse für Druckauftrag und Slice-Kern (0 bei nur einer Düse)
    var packageNozzle: Int { extruderCount > 1 ? extruder : 0 }

    var changeFilamentTemplate: String { machine["change_filament_gcode"]?.first ?? "" }

    /// Spülmengen (mm³), Zeile = altes, Spalte = neues Filament
    func flushMatrix(_ all: [SliceSettings]) -> [Double] {
        func rgb(_ hex: String) -> UInt32 { UInt32(hex.replacingOccurrences(of: "#", with: "").prefix(6), radix: 16) ?? 0x808080 }
        let volume = machineDouble("nozzle_volume") ?? 107
        let dual: Int32 = (machineDouble("nozzle_flush_dataset") ?? 0) > 0 ? 1 : 0
        var out: [Double] = []
        for a in all.indices {
            for b in all.indices {
                if a == b { out.append(0); continue }
                var v = max(volume, sl_flush_volume(rgb(all[a].filamentColor), rgb(all[b].filamentColor), volume, dual))
                // Materialwechsel gründlich spülen
                if all[a].filamentType != all[b].filamentType { v = max(v, 650) }
                out.append(v)
            }
        }
        return out
    }

    /// Rückzug vor dem Filamentwechsel: Filamentwert, sonst Druckerwert
    var toolchangeRetraction: Double {
        filamentDouble("filament_retract_length_toolchange") ?? machineDouble("retract_length_toolchange") ?? 2
    }

    var filamentChangeTime: Double {
        (machineDouble("machine_load_filament_time") ?? 0) + (machineDouble("machine_unload_filament_time") ?? 0)
    }

    /// Vorlagenwerte mehrerer Filamente: filamentbezogene Werte werden Listen (ein Wert je Filament)
    func templateValues(_ all: [SliceSettings]) -> [String: [String]] {
        guard let base = all.first else { return [:] }
        guard all.count > 1 else { return templateValues(base) }
        var keys: Set<String> = [
            "nozzle_temperature", "nozzle_temperature_initial_layer", "first_layer_temperature",
            "bed_temperature", "bed_temperature_initial_layer", "flush_temperatures", "flush_volumetric_speeds",
            "filament_colour", "filament_settings_id"
        ]
        let overrides = ["retract_length_toolchange", "long_retractions_when_cut", "retraction_distances_when_cut",
                         "long_retractions_when_ec", "retraction_distances_when_ec", "z_hop_types"]
        keys.formUnion(overrides)
        var single: [[String: [String]]] = []
        for s in all {
            let r = s.resolvedProfile ?? self
            var c = r.templateValues(s)
            for k in overrides {
                if let v = c["filament_" + k]?.first, v != "nil", !v.isEmpty { c[k] = [v] }
                else { c[k] = [c[k]?.first ?? "0"] }
            }
            keys.formUnion(r.filament.keys)
            single.append(c)
        }
        var out = single[0]
        for k in keys where single.contains(where: { $0[k] != nil }) {
            out[k] = single.map { $0[k]?.first ?? "" }
        }
        let nozzles = all.map { ($0.resolvedProfile ?? self).extruder }
        out["filament_map"] = nozzles.map { String($0 + 1) }
        var first = Array(repeating: "-1", count: extruderCount)
        for (f, n) in nozzles.enumerated().reversed() { first[physicalMap[n]] = String(f) }
        out["first_filaments"] = first
        out["first_non_support_filaments"] = first
        func combine(_ key: String, _ f: ([Double]) -> Double?) {
            let v = single.compactMap { $0[key]?.first.flatMap(parseNumber) }
            if let r = f(v) { out[key] = [r == r.rounded() ? String(Int(r)) : String(format: "%g", r)] }
        }
        combine("overall_chamber_temperature") { $0.max() }
        combine("max_additional_fan") { $0.max() }
        combine("min_vitrification_temperature") { $0.min() }
        out["is_all_bbl_filament"] = [all.allSatisfy { $0.filamentVendor == "Bambu Lab" } ? "1" : "0"]
        out["has_tpu_in_first_layer"] = [all.contains { $0.filamentType == "TPU" } ? "1" : "0"]
        return out
    }

    /// project_settings.config für mehrere Filamente: Filamentlisten hintereinander
    func projectSettingsJSON(for all: [SliceSettings]) -> String? {
        guard let base = all.first else { return nil }
        guard all.count > 1 else { return projectSettingsJSON(for: base) }
        let parts: [[String: Any]] = all.compactMap { s in
            guard let t = (s.resolvedProfile ?? self).projectSettingsJSON(for: s) else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [String: Any]
        }
        guard parts.count == all.count, var j = parts.first else { return nil }
        var keys = Set(parts.flatMap(\.keys).filter { $0.hasPrefix("filament_") })
        for s in all { keys.formUnion((s.resolvedProfile ?? self).filament.keys) }
        for k in keys where parts.contains(where: { $0[k] is [Any] }) {
            var list: [Any] = []
            for p in parts {
                if let a = p[k] as? [Any] { list += a }
                else if let a = parts[0][k] as? [Any] { list += a }
            }
            j[k] = list
        }
        j["filament_self_index"] = parts.enumerated().flatMap { i, p in
            Array(repeating: String(i + 1), count: max(1, (p["filament_extruder_variant"] as? [Any])?.count ?? 1))
        }
        j["filament_multi_colour"] = all.map(\.filamentColor)
        j["filament_nozzle_map"] = all.map { String(($0.resolvedProfile ?? self).packageNozzle) }
        let flush = flushMatrix(all).map { String(Int($0.rounded())) }
        j["flush_volumes_matrix"] = (0..<extruderCount).flatMap { _ in flush }
        j["flush_volumes_vector"] = Array(repeating: "140", count: 2 * all.count)
        j["different_settings_to_system"] = Array(repeating: "", count: all.count + 2)
        guard let d = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
}
