import BambuLAN
import Foundation

/// Ein gespeicherter Drucker (ohne Zugangscode – der liegt im Schlüsselbund, Schlüssel = id).
public struct BambuPrinterConfig: Codable, Equatable, Identifiable, Sendable {
    public enum StoragePath: String, Codable, CaseIterable, Identifiable, Sendable {
        case root = "ftp:///"            // X2D/H2D/P2S: interner Speicher
        case sdcard = "file:///sdcard/"  // ältere Modelle (X1, P1, A1)
        public var id: String { rawValue }
        public var title: String { self == .root ? "Interner Speicher" : "SD-Karte" }
    }

    public enum FilamentSource: String, Codable, CaseIterable, Identifiable, Sendable {
        case external = "ext"     // externe Spule
        case amsHT = "ht"         // AMS HT (ein Fach)
        case ams = "ams"          // AMS / AMS lite (Fach 1–4)
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .external: return "Externe Spule"
            case .amsHT: return "AMS HT"
            case .ams: return "AMS (Fach 1–4)"
            }
        }
    }

    /// Wie die App den Drucker erreicht
    public enum Connection: String, Codable, CaseIterable, Identifiable, Sendable {
        case direct          // direkt im LAN
        case bambuddyProxy   // über Bambuddy im Proxy-Modus (z. B. von unterwegs per VPN)
        case bambuddyVirtual // an einen virtuellen Drucker von Bambuddy (Warteschlange/Archiv)
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .direct: return "Direkt im WLAN"
            case .bambuddyProxy: return "Bambuddy – Proxy"
            case .bambuddyVirtual: return "Bambuddy – Warteschlange"
            }
        }
        public var symbol: String {
            switch self {
            case .direct: return "wifi"
            case .bambuddyProxy: return "point.3.connected.trianglepath.dotted"
            case .bambuddyVirtual: return "tray.full"
            }
        }
    }

    public var id = UUID()
    public var name = "Mein Drucker"
    /// Bambu-Modell, z. B. „Bambu Lab A1“
    public var model = "Bambu Lab X2D"
    public var connection = Connection.direct
    public var host = ""
    public var serial = ""
    public var ftpPort = 990
    public var mqttPort = 8883
    public var storagePath = StoragePath.root
    public var source = FilamentSource.amsHT
    public var amsSlot = 1            // 1…4
    public var amsUnit = 0            // AMS-ID: 0–3 AMS, 128+ AMS HT, 33 Werkzeugablage P3C/H3C
    public var experimentalToolChanger = false
    public var bedLeveling = true
    public var timelapse = false

    public init() {}

    public init(name: String, model: String) {
        self.name = name
        self.model = model
        applyModelDefaults()
    }

    /// Ablageort und Filamentquelle passend zum Modell
    public mutating func applyModelDefaults() {
        let short = model.replacingOccurrences(of: "Bambu Lab ", with: "")
        let internalStorage = BambuProfiles.shared.model(named: model)?.usesInternalStorage
            ?? !(short.hasPrefix("A1") || short.hasPrefix("P1") || short.hasPrefix("X1"))
        storagePath = internalStorage ? .root : .sdcard
        if source == .amsHT && !(short.hasPrefix("X2") || short.hasPrefix("H2") || short.hasPrefix("H3")
                                 || short.hasPrefix("P2")) {
            source = .ams
        }
    }

    // Tolerant gegenüber älteren gespeicherten Daten (v1: ein einzelner X2D)
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "X2D"
        model = (try? c.decode(String.self, forKey: .model)) ?? "Bambu Lab X2D"
        connection = (try? c.decode(Connection.self, forKey: .connection)) ?? .direct
        host = (try? c.decode(String.self, forKey: .host)) ?? ""
        serial = (try? c.decode(String.self, forKey: .serial)) ?? ""
        ftpPort = (try? c.decode(Int.self, forKey: .ftpPort)) ?? 990
        mqttPort = (try? c.decode(Int.self, forKey: .mqttPort)) ?? 8883
        storagePath = (try? c.decode(StoragePath.self, forKey: .storagePath)) ?? .root
        source = (try? c.decode(FilamentSource.self, forKey: .source)) ?? .amsHT
        amsSlot = (try? c.decode(Int.self, forKey: .amsSlot)) ?? 1
        amsUnit = (try? c.decode(Int.self, forKey: .amsUnit)) ?? 0
        experimentalToolChanger = (try? c.decode(Bool.self, forKey: .experimentalToolChanger)) ?? false
        bedLeveling = (try? c.decode(Bool.self, forKey: .bedLeveling)) ?? true
        timelapse = (try? c.decode(Bool.self, forKey: .timelapse)) ?? false
    }

    /// ams_mapping / ams_mapping2 für den Druckbefehl
    var amsMapping: (useAMS: Bool, mapping: [Int], mapping2: [[String: Int]]) {
        switch source {
        case .external: return (false, [], [["ams_id": 255, "slot_id": 0]])
        case .amsHT:
            let id = amsUnit >= 128 ? amsUnit : 128
            return (true, [id], [["ams_id": id, "slot_id": 0]])
        case .ams:
            if amsUnit == AMSTray.toolRackId {
                // P3C/H3C (experimentell): Werkzeugablage mit 7 Fächern, der Drucker meldet
                // das aktive Fach ohne Einheit, daher hier die reine Fachnummer
                let slot = max(0, min(15, amsSlot - 1))
                return (true, [slot], [["ams_id": amsUnit, "slot_id": slot]])
            }
            let unit = max(0, min(3, amsUnit < 128 ? amsUnit : 0))
            let slot = max(0, min(3, amsSlot - 1))
            return (true, [unit * 4 + slot], [["ams_id": unit, "slot_id": slot]])
        }
    }

    /// Gewähltes Fach als Verweis
    public var trayRef: TrayRef {
        switch source {
        case .external: return TrayRef(amsId: 254, slot: 0)
        case .amsHT: return TrayRef(amsId: amsUnit >= 128 ? amsUnit : 128, slot: 0)
        case .ams: return TrayRef(amsId: amsUnit < 128 ? amsUnit : 0, slot: max(0, amsSlot - 1))
        }
    }

    public var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !serial.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var shortModel: String { model.replacingOccurrences(of: "Bambu Lab ", with: "") }
}

/// Ein Filamentfach, wie es der Drucker meldet (AMS, AMS HT oder externe Spule)
public struct AMSTray: Sendable, Identifiable {
    public let amsId: Int          // 0–3 AMS, 128+ AMS HT, 254/255 externe Spule
    public let slot: Int           // 0-basiert
    public let colorHex: String?   // „#RRGGBB“, nil bei leerem Fach
    public let type: String        // z. B. „PLA“
    public let trayInfoIdx: String // Bambu-Filament-ID, z. B. „GFA00“
    public let subBrand: String    // z. B. „PLA Basic“
    /// Düse, zu der die Einheit gehört (0 = Hauptdüse, 1 = zweite Düse), nil = unbekannt
    public var extruder: Int?
    public var ref: TrayRef { TrayRef(amsId: amsId, slot: slot) }

    public init(amsId: Int, slot: Int, colorHex: String?, type: String, trayInfoIdx: String, subBrand: String,
                extruder: Int? = nil) {
        self.amsId = amsId; self.slot = slot; self.colorHex = colorHex; self.type = type
        self.trayInfoIdx = trayInfoIdx; self.subBrand = subBrand; self.extruder = extruder
    }
    public var id: String { "\(amsId)-\(slot)" }
    public var isExternal: Bool { amsId >= 254 }
    public var isHT: Bool { amsId >= 128 && amsId < 254 }
    public var isEmpty: Bool { colorHex == nil && type.isEmpty }
    /// Werkzeugablage der Werkzeugwechsler P3C/H3C (meldet sich als Einheit 33)
    public static let toolRackId = 33
    public var isToolRack: Bool { amsId == Self.toolRackId }
    /// Einheit, die Lamina zuordnen kann (AMS 0–3 mit 4 Fächern, AMS HT, externe Spule, Werkzeugablage)
    public var isKnownUnit: Bool {
        isExternal || isHT || isToolRack || ((0...3).contains(amsId) && (0...3).contains(slot))
    }
    public var title: String {
        if isExternal { return "Externe Spule" }
        if isHT { return "AMS HT" }
        if isToolRack { return "PrintTool \(slot + 1)" }
        return "AMS \(amsId + 1) · Fach \(slot + 1)"
    }
    /// Kurzbezeichnung wie in Bambu Studio: A1…A4, B1…, HT, Ext
    public var shortTitle: String {
        if isExternal { return "Ext" }
        if isHT { return amsId == 128 ? "HT" : "HT\(amsId - 127)" }
        if isToolRack { return "T\(slot + 1)" }
        guard isKnownUnit else { return "ID \(amsId)·\(slot)" }
        let letter = String(UnicodeScalar(UInt8(65 + amsId)))
        return "\(letter)\(slot + 1)"
    }
    /// Materialname, z. B. „PLA Basic“, sonst der Typ
    public var materialName: String { subBrand.isEmpty ? type : subBrand }
}

public struct PrinterStatus: Sendable {
    public let state: String           // IDLE, RUNNING, PAUSE, FINISH, FAILED …
    public let nozzleTemp: Double?
    public let bedTemp: Double?
    public let percent: Int?
    public let remainingMinutes: Int?
    public let jobName: String?
    public var trays: [AMSTray] = []
    /// Rohdaten der Filamentfächer (für Diagnose)
    public var rawTrays: String = ""
    /// Fehlercode wie auf dem Display, z. B. „1200-8006“
    public var errorCode: String?

    public var isBusy: Bool { ["RUNNING", "PREPARE", "PAUSE", "SLICING"].contains(state.uppercased()) }

    public var stateText: String {
        switch state.uppercased() {
        case "IDLE": return "Bereit"
        case "RUNNING": return "Druckt"
        case "PREPARE": return "Bereitet vor"
        case "PAUSE": return "Pausiert"
        case "FINISH": return "Fertig"
        case "FAILED": return "Abgebrochen/Fehler"
        case "": return "Unbekannt"
        default: return state
        }
    }
}

public enum BambuLANError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}

/// Spricht direkt mit dem Drucker: Status per MQTT, Upload per FTPS, Druckstart per MQTT.
public enum BambuLANClient {
    /// Fragt den vollständigen Status ab („pushall“).
    public static func status(config: BambuPrinterConfig, accessCode: String) async throws -> PrinterStatus {
        try await Task.detached(priority: .userInitiated) {
            let payload = #"{"pushing":{"sequence_id":"1","command":"pushall"}}"#
            let json = try mqtt(config: config, accessCode: accessCode, payload: payload,
                                waitFor: "\"gcode_state\"", waitSeconds: 10)
            return parseStatus(json)
        }.value
    }

    /// Fragt Status samt Filamentfächern ab (wartet auf einen Bericht mit Fachdaten).
    public static func statusWithTrays(config: BambuPrinterConfig, accessCode: String) async throws -> PrinterStatus {
        try await Task.detached(priority: .userInitiated) {
            let payload = #"{"pushing":{"sequence_id":"1","command":"pushall"}}"#
            let json = try mqtt(config: config, accessCode: accessCode, payload: payload,
                                waitFor: "\"tray_color\"", waitSeconds: 10)
            return parseStatus(json)
        }.value
    }

    /// Lädt den Auftrag hoch und startet den Druck. Gibt eine Statusmeldung zurück.
    public static func print(config: BambuPrinterConfig, accessCode: String,
                             package: Data, md5: String, jobName: String,
                             trays: [TrayRef]? = nil,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            // 1. Ist der Drucker frei?
            let st = parseStatus(try mqtt(config: config, accessCode: accessCode,
                                          payload: #"{"pushing":{"sequence_id":"1","command":"pushall"}}"#,
                                          waitFor: "\"gcode_state\"", waitSeconds: 10))
            if st.isBusy {
                throw BambuLANError.message("Der Drucker ist beschäftigt (\(st.stateText)). Bitte warten, bis er frei ist.")
            }

            // 2. Hochladen
            let remote = safeFileName(jobName) + ".gcode.3mf"
            try upload(config: config, accessCode: accessCode, data: package, remoteName: remote, progress: progress)

            // 3. Druck starten
            var param: [String: Any] = [
                "sequence_id": String(Int(Date().timeIntervalSince1970) % 100000),
                "command": "project_file",
                "param": "Metadata/plate_1.gcode",
                "project_id": "0", "profile_id": "0", "task_id": "0", "subtask_id": "0",
                "subtask_name": safeFileName(jobName),
                "file": remote,
                "url": config.storagePath.rawValue + remote,
                "md5": md5,
                "timelapse": config.timelapse,
                "bed_type": "auto",
                "bed_leveling": config.bedLeveling,
                "bed_levelling": config.bedLeveling,
                "flow_cali": false,
                "vibration_cali": false,
                "layer_inspect": false
            ]
            let map = config.amsMapping
            param["use_ams"] = map.useAMS
            param["ams_mapping"] = map.mapping
            param["ams_mapping2"] = map.mapping2
            // Mehrere Filamente: ein Eintrag je Filament des Auftrags
            if let trays, !trays.isEmpty {
                param["use_ams"] = trays.contains { !$0.isExternal }
                param["ams_mapping"] = trays.map { $0.mapping.0 }
                param["ams_mapping2"] = trays.map { $0.mapping.1 }
            }
            let body = try JSONSerialization.data(withJSONObject: ["print": param])
            let payload = String(decoding: body, as: UTF8.self)

            do {
                let reply = try mqtt(config: config, accessCode: accessCode, payload: payload,
                                     waitFor: "\"project_file\"", waitSeconds: 20)
                return interpretPrintReply(reply)
            } catch BambuLANError.message(let m) where m.contains("Keine passende Antwort") {
                return "Druckbefehl gesendet, aber keine Bestätigung erhalten. Bitte am Drucker nachsehen."
            }
        }.value
    }

    // MARK: - Intern

    static func makePrinter<T>(_ config: BambuPrinterConfig, _ accessCode: String,
                                       _ body: (inout bl_printer) throws -> T) rethrows -> T {
        try config.host.trimmingCharacters(in: .whitespaces).withCString { host in
            try accessCode.withCString { code in
                try config.serial.trimmingCharacters(in: .whitespaces).withCString { serial in
                    var p = bl_printer(host: host, access_code: code, serial: serial,
                                       ftp_port: Int32(config.ftpPort), mqtt_port: Int32(config.mqttPort),
                                       timeout_s: config.connection == .direct ? 15 : 25)
                    return try body(&p)
                }
            }
        }
    }

    static func mqtt(config: BambuPrinterConfig, accessCode: String, payload: String?,
                             waitFor: String, waitSeconds: Int32) throws -> String {
        let respCap = 256 * 1024
        var response = [CChar](repeating: 0, count: respCap)
        var err = [CChar](repeating: 0, count: 512)
        let errCap = err.count
        let rc: Int32 = makePrinter(config, accessCode) { p in
            waitFor.withCString { wf in
                if let payload {
                    return payload.withCString { pl in
                        bl_mqtt_request(&p, pl, wf, waitSeconds, &response, respCap, &err, errCap)
                    }
                }
                return bl_mqtt_request(&p, nil, wf, waitSeconds, &response, respCap, &err, errCap)
            }
        }
        if Int(rc) != Int(BL_OK) {
            throw BambuLANError.message(String(cString: err))
        }
        return String(cString: response)
    }

    private final class ProgressBox: @unchecked Sendable {
        let handler: @Sendable (Double) -> Void
        init(_ h: @escaping @Sendable (Double) -> Void) { handler = h }
    }

    private static func upload(config: BambuPrinterConfig, accessCode: String, data: Data, remoteName: String,
                               progress: @escaping @Sendable (Double) -> Void) throws {
        var err = [CChar](repeating: 0, count: 512)
        let errCap = err.count
        let box = ProgressBox(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        let rc: Int32 = makePrinter(config, accessCode) { p in
            remoteName.withCString { name in
                data.withUnsafeBytes { raw in
                    bl_ftps_upload(&p, name, raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                   { c, f in
                                       guard let c else { return }
                                       Unmanaged<ProgressBox>.fromOpaque(c).takeUnretainedValue().handler(f)
                                   }, ctx, &err, errCap)
                }
            }
        }
        if Int(rc) != Int(BL_OK) {
            throw BambuLANError.message(String(cString: err))
        }
    }

    static func parseStatus(_ json: String) -> PrinterStatus {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let p = obj["print"] as? [String: Any] else {
            return PrinterStatus(state: "", nozzleTemp: nil, bedTemp: nil, percent: nil, remainingMinutes: nil, jobName: nil)
        }
        func num(_ k: String) -> Double? {
            if let d = p[k] as? Double { return d }
            if let i = p[k] as? Int { return Double(i) }
            if let s = p[k] as? String { return Double(s) }
            return nil
        }
        return PrinterStatus(state: p["gcode_state"] as? String ?? "",
                             nozzleTemp: num("nozzle_temper"),
                             bedTemp: num("bed_temper"),
                             percent: num("mc_percent").map { Int($0) },
                             remainingMinutes: num("mc_remaining_time").map { Int($0) },
                             jobName: p["subtask_name"] as? String,
                             trays: parseTrays(p), rawTrays: rawTrayJSON(p),
                             errorCode: ReportMerger.errorCode(p["print_error"]))
    }

    /// Fach- und Werkzeugdaten des Berichts als JSON (ams, vt_tray, vir_slot, device)
    static func rawTrayJSON(_ p: [String: Any]) -> String {
        var sub: [String: Any] = [:]
        for k in ["ams", "vt_tray", "vir_slot", "device"] { if let v = p[k] { sub[k] = v } }
        guard !sub.isEmpty,
              let d = try? JSONSerialization.data(withJSONObject: sub, options: [.sortedKeys]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// Filamentfächer aus dem pushall-Bericht (print.ams.ams[].tray[] und print.vt_tray)
    static func parseTrays(_ p: [String: Any]) -> [AMSTray] {
        func int(_ v: Any?) -> Int? {
            if let i = v as? Int { return i }
            if let s = v as? String { return Int(s) }
            return nil
        }
        func tray(amsId: Int, _ t: [String: Any], fallbackSlot: Int, extruder: Int? = nil) -> AMSTray {
            var hex: String?
            if let c = t["tray_color"] as? String, c.count >= 6 {
                let rgb = String(c.prefix(6)).uppercased()
                let alpha = c.count >= 8 ? String(c.suffix(2)) : "FF"
                // 00000000 = nichts eingelegt / unbekannt
                if !(rgb == "000000" && alpha == "00") { hex = "#" + rgb }
            }
            let type = (t["tray_type"] as? String) ?? ""
            return AMSTray(amsId: amsId, slot: int(t["id"]) ?? fallbackSlot,
                           colorHex: type.isEmpty && hex == nil ? nil : hex, type: type,
                           trayInfoIdx: (t["tray_info_idx"] as? String) ?? "",
                           subBrand: (t["tray_sub_brands"] as? String) ?? "", extruder: extruder)
        }
        var result: [AMSTray] = []
        if let ams = p["ams"] as? [String: Any], let units = ams["ams"] as? [[String: Any]] {
            for u in units {
                let uid = int(u["id"]) ?? 0
                // „info“ ist eine Hexzahl, Bits 8–11 nennen die Düse
                let nozzle = (u["info"] as? String).flatMap { Int($0, radix: 16) }.map { ($0 >> 8) & 0xF }
                for (i, t) in ((u["tray"] as? [[String: Any]]) ?? []).enumerated() {
                    result.append(tray(amsId: uid, t, fallbackSlot: i, extruder: nozzle))
                }
            }
        }
        if let vt = p["vt_tray"] as? [String: Any] {
            result.append(tray(amsId: int(vt["id"]) ?? 254, vt, fallbackSlot: 0))
        }
        return result
    }

    static func interpretPrintReply(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let p = obj["print"] as? [String: Any] else {
            return "Druckbefehl gesendet."
        }
        let result = (p["result"] as? String ?? "").lowercased()
        let code = (p["err_code"] as? Int) ?? Int(p["err_code"] as? String ?? "") ?? 0
        if code == 84033543 {
            return "Der Drucker hat den Befehl abgelehnt: Entwicklermodus ist nicht aktiv (Fehler 84033543)."
        }
        if result == "success" || (result.isEmpty && code == 0) {
            return "Druck gestartet."
        }
        let reason = p["reason"] as? String ?? ""
        return "Der Drucker meldet: \(result.isEmpty ? "Fehler" : result) \(reason) (Code \(code))."
    }

    static func safeFileName(_ s: String) -> String {
        let map: [Character: String] = ["ä": "ae", "ö": "oe", "ü": "ue", "Ä": "Ae", "Ö": "Oe", "Ü": "Ue", "ß": "ss"]
        var out = ""
        for ch in s {
            if let r = map[ch] { out += r; continue }
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") { out.append(ch) }
            else if ch == " " || ch == "." { out.append("_") }
        }
        if out.isEmpty { out = "Lamina" }
        return String(out.prefix(60))
    }
}
