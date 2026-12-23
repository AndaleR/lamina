import BambuLAN
import CoreMedia
import Foundation

// MARK: - Laufender Druck

/// Zustand des Druckers, wie ihn die Druckansicht zeigt
public struct JobStatus: Sendable, Equatable {
    public struct Temperature: Sendable, Equatable, Identifiable {
        public let name: String
        public let value: Double
        public let target: Double?
        public var id: String { name }
        public init(name: String, value: Double, target: Double?) {
            self.name = name; self.value = value; self.target = target
        }
    }

    public var state = ""
    public var stage: String?
    public var percent: Int?
    public var remainingMinutes: Int?
    public var layer: Int?
    public var totalLayers: Int?
    public var jobName: String?
    public var temperatures: [Temperature] = []
    /// nil = der Drucker meldet kein Licht
    public var lightOn: Bool?
    public var lightNodes: [String] = []
    /// Fehlercode in der Schreibweise des Druckers, z. B. „0300-8003“
    public var errorCode: String?
    /// Weitere Meldungen des Druckers, die wichtigsten zuerst
    public var alerts: [PrinterAlertCode] = []

    public init() {}

    public var isRunning: Bool { state == "RUNNING" }
    public var isPaused: Bool { state == "PAUSE" }
    public var isActive: Bool { ["RUNNING", "PAUSE", "PREPARE", "SLICING"].contains(state) }

    public var title: String {
        switch state {
        case "": return "Verbinde …"
        case "IDLE": return "Bereit"
        case "RUNNING": return "Druckt"
        case "PREPARE", "SLICING": return "Bereitet vor"
        case "PAUSE": return "Pausiert"
        case "FINISH": return "Fertig"
        case "FAILED": return "Abgebrochen"
        default: return state.capitalized
        }
    }
}

/// Setzt den Zustand aus Voll- und Teilberichten zusammen (A1/P1 melden nur Änderungen)
struct ReportMerger {
    private(set) var report: [String: Any] = [:]

    /// Gibt false zurück, wenn die Nachricht nichts zum Druckzustand enthält
    mutating func merge(_ json: String) -> Bool {
        guard let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["print"] as? [String: Any] else { return false }
        // Antworten auf Befehle (z. B. „pause“) sind keine Zustandsberichte
        if let c = p["command"] as? String, c != "push_status" { return false }
        report = Self.merged(report, p)
        return report["gcode_state"] != nil
    }

    private static func merged(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        a.merging(b) { old, new in
            if let o = old as? [String: Any], let n = new as? [String: Any] { return merged(o, n) }
            return new
        }
    }

    var status: JobStatus {
        var s = JobStatus()
        let p = report
        s.state = (p["gcode_state"] as? String ?? "").uppercased()
        s.percent = Self.num(p["mc_percent"]).map { min(100, max(0, Int($0))) }
        s.remainingMinutes = Self.num(p["mc_remaining_time"]).map { Int($0) }
        s.layer = Self.num(p["layer_num"]).map { Int($0) }
        s.totalLayers = Self.num(p["total_layer_num"]).map { Int($0) }
        s.jobName = (p["subtask_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if s.isActive, let c = Self.num(p["stg_cur"]) { s.stage = Self.stages[Int(c)] }
        s.temperatures = Self.temperatures(p)
        if let lights = p["lights_report"] as? [[String: Any]] {
            let chamber = lights.filter { ($0["node"] as? String)?.hasPrefix("chamber_light") == true }
            if !chamber.isEmpty {
                s.lightNodes = chamber.compactMap { $0["node"] as? String }
                s.lightOn = chamber.contains { ($0["mode"] as? String) == "on" }
            }
        }
        s.alerts = (p["hms"] as? [Any] ?? []).compactMap(PrinterAlertCode.init).sorted { $0.level < $1.level }
        s.errorCode = Self.errorCode(p["print_error"])
        return s
    }

    /// „1200-8006“, nil = kein Fehler
    static func errorCode(_ v: Any?) -> String? {
        guard let e = num(v), e > 0, e <= Double(UInt32.max) else { return nil }
        let c = UInt32(e)
        return String(format: "%04X-%04X", c >> 16, c & 0xFFFF)
    }

    static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// Neuere Drucker packen Soll- und Istwert in eine Zahl (obere/untere 16 Bit)
    private static func packed(_ v: Any?) -> (Double, Double?)? {
        guard let n = num(v), n >= 0, n <= Double(UInt32.max) else { return nil }
        let i = UInt32(n)
        if i <= 500 { return (Double(i), nil) }
        return (Double(i & 0xFFFF), Double(i >> 16))
    }

    private static func temperatures(_ p: [String: Any]) -> [JobStatus.Temperature] {
        var out: [JobStatus.Temperature] = []
        let device = p["device"] as? [String: Any]
        let ext = ((device?["extruder"] as? [String: Any])?["info"] as? [[String: Any]]) ?? []
        if ext.count == 2 {
            // Geräte-Kennung 1 = links, 0 = rechts
            for e in ext.sorted(by: { (num($0["id"]) ?? 0) > (num($1["id"]) ?? 0) }) {
                if let t = packed(e["temp"]) {
                    out.append(.init(name: num(e["id"]) == 1 ? "Düse links" : "Düse rechts", value: t.0, target: t.1))
                }
            }
        }
        if out.isEmpty, let t = num(p["nozzle_temper"]) {
            out.append(.init(name: "Düse", value: t, target: num(p["nozzle_target_temper"])))
        }
        if let t = num(p["bed_temper"]) {
            out.append(.init(name: "Bett", value: t, target: num(p["bed_target_temper"])))
        } else if let t = packed(((device?["bed"] as? [String: Any])?["info"] as? [String: Any])?["temp"]) {
            out.append(.init(name: "Bett", value: t.0, target: t.1))
        }
        if let t = packed(((device?["ctc"] as? [String: Any])?["info"] as? [String: Any])?["temp"]) {
            out.append(.init(name: "Kammer", value: t.0, target: t.1))
        } else if let t = num(p["chamber_temper"]), t > 5 {
            // 5 ist der Platzhalter von Druckern ohne Kammerfühler
            out.append(.init(name: "Kammer", value: t, target: nil))
        }
        return out
    }

    private static let stages: [Int: String] = [
        1: "Vermisst das Druckbett", 2: "Heizt das Bett auf", 3: "Prüft die Achsen", 4: "Wechselt das Filament",
        6: "Filament ist leer", 7: "Heizt die Düse auf", 8: "Kalibriert den Filamentfluss", 9: "Prüft das Druckbett",
        10: "Prüft die erste Schicht", 11: "Erkennt die Druckplatte", 13: "Fährt in die Grundstellung",
        14: "Reinigt die Düse", 15: "Prüft die Düsentemperatur", 16: "Pause durch Benutzer",
        17: "Frontabdeckung fehlt", 20: "Fehler bei der Düsentemperatur", 21: "Fehler bei der Betttemperatur",
        22: "Entlädt das Filament", 23: "Schrittverlust erkannt", 24: "Lädt das Filament",
        29: "Kühlt die Kammer", 35: "Düse ist verstopft"
    ]
}

public enum PrinterCommand: Sendable, Equatable {
    case pause, resume, stop
    /// Filament nach einem Fehler erneut einziehen
    case retryFilament
    /// Bestätigt, dass Filament aus der Düse kommt
    case filamentDone
    case light(on: Bool, nodes: [String])
}

/// Abbruchmerker, den der C-Code liest
private final class CancelFlag: @unchecked Sendable {
    let pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    init() { pointer.initialize(to: 0) }
    func cancel() { pointer.pointee = 1 }
    deinit { pointer.deallocate() }
}

private final class ReportSink {
    var merger = ReportMerger()
    let yield: (JobStatus) -> Void
    init(_ y: @escaping (JobStatus) -> Void) { yield = y }
    func receive(_ json: String) { if merger.merge(json) { yield(merger.status) } }
}

extension BambuLANClient {
    /// Beobachtet den Drucker, bis der Strom beendet wird. Reißt die Verbindung ab, endet er mit einem Fehler.
    public static func watch(config: BambuPrinterConfig, accessCode: String) -> AsyncThrowingStream<JobStatus, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { c in
            let flag = CancelFlag()
            c.onTermination = { _ in flag.cancel() }
            let thread = Thread {
                let sink = ReportSink { c.yield($0) }
                let ctx = Unmanaged.passRetained(sink).toOpaque()
                var err = [CChar](repeating: 0, count: 512)
                let cap = err.count
                let rc: Int32 = makePrinter(config, accessCode) { p in
                    bl_mqtt_watch(&p, { ctx, json in
                        guard let ctx, let json else { return }
                        Unmanaged<ReportSink>.fromOpaque(ctx).takeUnretainedValue().receive(String(cString: json))
                    }, ctx, flag.pointer, &err, cap)
                }
                Unmanaged<ReportSink>.fromOpaque(ctx).release()
                if Int(rc) == Int(BL_OK) { c.finish() }
                else { c.finish(throwing: BambuLANError.message(String(cString: err))) }
            }
            thread.name = "Lamina Druckerstatus"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    /// Schickt einen Befehl und wartet auf die Bestätigung des Druckers
    public static func send(_ command: PrinterCommand, config: BambuPrinterConfig, accessCode: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            let seq = String(Int(Date().timeIntervalSince1970) % 100000)
            func run(_ group: String, _ name: String, _ body: [String: Any]) throws {
                var b = body
                b["sequence_id"] = seq
                b["command"] = name
                let data = try JSONSerialization.data(withJSONObject: [group: b])
                let reply = try mqtt(config: config, accessCode: accessCode, payload: String(decoding: data, as: UTF8.self),
                                     waitFor: "\"\(name)\"", waitSeconds: 8)
                if let o = try? JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
                   let r = o[group] as? [String: Any], let result = r["result"] as? String,
                   result.lowercased().hasPrefix("fail") {
                    let reason = (r["reason"] as? String) ?? ""
                    throw BambuLANError.message("Der Drucker hat den Befehl abgelehnt." + (reason.isEmpty ? "" : " (\(reason))"))
                }
            }
            switch command {
            case .pause: try run("print", "pause", ["param": ""])
            case .resume: try run("print", "resume", ["param": ""])
            case .stop: try run("print", "stop", ["param": ""])
            case .retryFilament: try run("print", "ams_control", ["param": "resume"])
            case .filamentDone: try run("print", "ams_control", ["param": "done"])
            case .light(let on, let nodes):
                for n in nodes.isEmpty ? ["chamber_light"] : nodes {
                    try run("system", "ledctrl", ["led_node": n, "led_mode": on ? "on" : "off", "led_on_time": 500,
                                                  "led_off_time": 500, "loop_times": 0, "interval_time": 0])
                }
            }
        }.value
    }
}

// MARK: - Kamera

public enum CameraFrame: @unchecked Sendable {
    case jpeg(Data)
    /// H.264-Bild; key = vollständiges Bild, ab dem die Anzeige einsteigen kann
    case video(CMSampleBuffer, key: Bool)
}

/// Baut aus den Rohdaten der Kamera Bilder für AVSampleBufferDisplayLayer
private final class CameraSink {
    let yield: (CameraFrame) -> Void
    var frames = 0
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var format: CMVideoFormatDescription?

    init(_ y: @escaping (CameraFrame) -> Void) { yield = y }

    func receive(kind: Int, bytes: UnsafeRawBufferPointer) {
        switch kind {
        case Int(BL_FRAME_JPEG):
            frames += 1
            yield(.jpeg(Data(bytes)))
        case Int(BL_FRAME_SPS):
            let n = Array(bytes)
            if n != sps { sps = n; format = nil }
        case Int(BL_FRAME_PPS):
            let n = Array(bytes)
            if n != pps { pps = n; format = nil }
        case Int(BL_FRAME_H264), Int(BL_FRAME_H264_KEY):
            if format == nil { format = makeFormat() }
            guard let format, let buffer = sample(bytes, format) else { return }
            frames += 1
            yield(.video(buffer, key: kind == Int(BL_FRAME_H264_KEY)))
        default: break
        }
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        guard !sps.isEmpty, !pps.isEmpty else { return nil }
        var out: CMVideoFormatDescription?
        sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let sets = [s.baseAddress!, p.baseAddress!]
                let sizes = [s.count, p.count]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: sets,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &out)
            }
        }
        return out
    }

    private func sample(_ bytes: UnsafeRawBufferPointer, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard let base = bytes.baseAddress else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: bytes.count) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = bytes.count
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &out) == noErr, let out else { return nil }
        // Live-Bild: sofort zeigen, nicht nach Zeitstempel
        if let list = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return out
    }
}

public enum BambuCamera {
    /// A- und P1-Serie senden Einzelbilder, die übrigen Drucker Video
    static func prefersJPEG(_ model: String) -> Bool {
        let m = model.replacingOccurrences(of: "Bambu Lab ", with: "")
        return m.hasPrefix("A") || m.hasPrefix("P1")
    }

    /// Kamerabilder, bis der Strom beendet wird. Klappt der übliche Weg des Modells nicht, wird der andere versucht.
    public static func frames(config: BambuPrinterConfig, accessCode: String) -> AsyncThrowingStream<CameraFrame, Error> {
        AsyncThrowingStream { c in
            let flag = CancelFlag()
            c.onTermination = { _ in flag.cancel() }
            let host = config.host.trimmingCharacters(in: .whitespaces)
            let jpegFirst = prefersJPEG(config.model)
            let thread = Thread {
                let sink = CameraSink { c.yield($0) }
                let ctx = Unmanaged.passRetained(sink).toOpaque()
                defer { Unmanaged<CameraSink>.fromOpaque(ctx).release() }
                var firstError: String?
                for jpeg in [jpegFirst, !jpegFirst] {
                    var err = [CChar](repeating: 0, count: 512)
                    let cap = err.count
                    let rc = bl_camera_run(host, 0, accessCode, Int32(jpeg ? BL_CAM_JPEG : BL_CAM_RTSP), { ctx, kind, data, n in
                        guard let ctx, let data else { return }
                        Unmanaged<CameraSink>.fromOpaque(ctx).takeUnretainedValue()
                            .receive(kind: Int(kind), bytes: UnsafeRawBufferPointer(start: data, count: n))
                    }, ctx, flag.pointer, &err, cap)
                    if Int(rc) == Int(BL_OK) { c.finish(); return }
                    if firstError == nil { firstError = String(cString: err) }
                    if sink.frames > 0 { break } // lief schon: nur abgerissen
                }
                c.finish(throwing: BambuLANError.message(firstError ?? "Die Kamera ist nicht erreichbar."))
            }
            thread.name = "Lamina Kamera"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}
