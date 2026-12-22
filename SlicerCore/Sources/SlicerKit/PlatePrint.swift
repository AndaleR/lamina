import Foundation

/// Was mit einer Platte nach dem Senden passiert ist
public struct PlatePrint: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case sent, printing, printed, failed }

    public var state: State
    /// Auftragsname, wie ihn der Drucker meldet; leer bei von Hand gesetzter Markierung
    public var job: String
    /// nil, wenn der Fortschritt nicht abgefragt werden kann (Bambuddy-Warteschlange, von Hand)
    public var printerID: UUID?
    public var sentAt: Date
    /// Geschätzte Druckzeit in Sekunden
    public var duration: TimeInterval
    public var finishedAt: Date?

    public init(jobName: String, printerID: UUID?, duration: TimeInterval, sentAt: Date = Date()) {
        state = .sent
        job = BambuLANClient.safeFileName(jobName)
        self.printerID = printerID
        self.duration = duration
        self.sentAt = sentAt
    }

    /// Von Hand als gedruckt markiert
    public static func manual() -> PlatePrint {
        var p = PlatePrint(jobName: "", printerID: nil, duration: 0)
        p.job = ""
        p.state = .printed
        p.finishedAt = Date()
        return p
    }

    /// Wartet noch auf eine Meldung des Druckers
    public var isOpen: Bool { (state == .sent || state == .printing) && printerID != nil }

    /// Wertet eine Meldung des Druckers aus. Gibt true zurück, wenn sich etwas geändert hat.
    public mutating func update(printerState: String, jobName: String?, now: Date = Date()) -> Bool {
        guard isOpen, let jobName, jobName == job else { return false }
        let old = state
        let elapsed = now.timeIntervalSince(sentAt)
        switch printerState.uppercased() {
        case "RUNNING", "PAUSE", "PREPARE", "SLICING":
            state = .printing
        case "FINISH":
            // Kurz nach dem Senden kann noch das Ende eines früheren Drucks gleichen Namens gemeldet werden
            if state == .printing || elapsed > duration * 0.5 { state = .printed; finishedAt = now }
        case "FAILED":
            if state == .printing || elapsed > 600 { state = .failed; finishedAt = now }
        default: break
        }
        return state != old
    }
}
