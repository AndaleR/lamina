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
        bedLeveling = (try? c.decode(Bool.self, forKey: .bedLeveling)) ?? true
        timelapse = (try? c.decode(Bool.self, forKey: .timelapse)) ?? false
    }

    /// ams_mapping / ams_mapping2 für den Druckbefehl
    var amsMapping: (useAMS: Bool, mapping: [Int], mapping2: [[String: Int]]) {
        switch source {
        case .external: return (false, [], [["ams_id": 255, "slot_id": 0]])
        case .amsHT: return (true, [128], [["ams_id": 128, "slot_id": 0]])
        case .ams:
            let slot = max(0, min(3, amsSlot - 1))
            return (true, [slot], [["ams_id": 0, "slot_id": slot]])
        }
    }

    public var isComplete: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !serial.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var shortModel: String { model.replacingOccurrences(of: "Bambu Lab ", with: "") }
}

public struct PrinterStatus: Sendable {
    public let state: String           // IDLE, RUNNING, PAUSE, FINISH, FAILED …
    public let nozzleTemp: Double?
    public let bedTemp: Double?
    public let percent: Int?
    public let remainingMinutes: Int?
    public let jobName: String?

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

    /// Lädt den Auftrag hoch und startet den Druck. Gibt eine Statusmeldung zurück.
    public static func print(config: BambuPrinterConfig, accessCode: String,
                             package: Data, md5: String, jobName: String,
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

    private static func makePrinter<T>(_ config: BambuPrinterConfig, _ accessCode: String,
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

    private static func mqtt(config: BambuPrinterConfig, accessCode: String, payload: String?,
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
                             jobName: p["subtask_name"] as? String)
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
