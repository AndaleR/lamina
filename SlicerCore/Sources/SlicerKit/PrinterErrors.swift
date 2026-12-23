import Foundation

/// Meldung aus dem Diagnosesystem des Druckers (HMS)
public struct PrinterAlertCode: Sendable, Equatable, Identifiable {
    /// 16 Hexadezimalziffern, z. B. „1200200000020001“
    public let code: String
    /// 1 = schwerwiegend, 2 = ernst, 3 = Hinweis, 4 = Information
    public let level: Int
    public var id: String { code }

    init?(_ any: Any) {
        guard let o = any as? [String: Any], let a = ReportMerger.num(o["attr"]), let c = ReportMerger.num(o["code"]),
              (0...Double(UInt32.max)).contains(a), (0...Double(UInt32.max)).contains(c), a > 0 || c > 0 else { return nil }
        code = String(format: "%08X%08X", UInt32(a), UInt32(c))
        level = Int(UInt32(c) >> 16)
    }

    /// In Viererblöcken, wie auf dem Display des Druckers
    public var display: String { PrinterErrors.grouped(code) }
}

/// Deutsche Klartexte zu den Fehlernummern der Drucker (aus Bambu Studio)
public enum PrinterErrors {
    private struct Table: Decodable { let h: [String: Int]; let e: [String: Int] }
    private struct File: Decodable {
        let texts: [String]
        let base: Table
        let dev: [String: Table]
        let retry: Set<String>
        let done: Set<String>
    }

    private static let file: File? = {
        guard let url = Bundle.module.url(forResource: "error_texts", withExtension: "bin"),
              let packed = try? Data(contentsOf: url),
              let raw = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(File.self, from: raw)
    }()

    static func grouped(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    /// A1 und A1 mini melden Filamentprobleme unter 12…, die übrigen Drucker unter 07…
    private static func related(_ code: String) -> [String] {
        code.hasPrefix("12") ? [code, "07" + code.dropFirst(2)] : [code]
    }

    /// Text zu einem Druckfehler („1200-8006“) oder einer Meldung (16 Stellen); nil = unbekannt
    public static func text(_ code: String, serial: String) -> String? {
        guard let file else { return nil }
        let key = code.replacingOccurrences(of: "-", with: "").uppercased()
        let isAlert = key.count == 16
        func table(_ t: Table) -> [String: Int] { isAlert ? t.h : t.e }
        // Die ersten drei Stellen der Seriennummer stehen für das Modell
        let own = file.dev[String(serial.uppercased().prefix(3))]
        for k in related(key) {
            if let i = own.flatMap({ table($0)[k] }) ?? table(file.base)[k], file.texts.indices.contains(i) { return file.texts[i] }
        }
        return nil
    }

    /// Bietet der Drucker bei diesem Fehler an, das Filament erneut einzuziehen?
    public static func canRetryFilament(_ code: String) -> Bool {
        let key = code.replacingOccurrences(of: "-", with: "").uppercased()
        return related(key).contains { file?.retry.contains($0) ?? false }
    }

    /// Fragt der Drucker, ob Filament aus der Düse kommt?
    public static func asksForExtrusion(_ code: String) -> Bool {
        let key = code.replacingOccurrences(of: "-", with: "").uppercased()
        return related(key).contains { file?.done.contains($0) ?? false }
    }
}
