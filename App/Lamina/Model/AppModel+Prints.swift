import Foundation
import SlicerKit
import UIKit

/// Gedruckte Platten erkennen und den Arbeitsstand über App-Neustarts retten
extension AppModel {
    // MARK: Druckende

    /// Nach dem Senden der gewählten Platte
    func markSent(_ p: Plate, jobName: String, printer: BambuPrinterConfig, duration: TimeInterval) {
        // Die Warteschlange von Bambuddy meldet kein Druckende
        let id = printer.connection == .bambuddyVirtual ? nil : printer.id
        p.print = PlatePrint(jobName: jobName, printerID: id, duration: duration)
        saveSession()
    }

    /// Meldung eines Druckers auf die offenen Platten anwenden
    func printerReported(state: String, jobName: String?, error: String?, printer: UUID) {
        if state.uppercased() == "PAUSE", let error, let p = printers.first(where: { $0.id == printer }),
           plates.contains(where: { $0.print?.isOpen == true && $0.print?.printerID == printer }) {
            let text = PrinterErrors.text(error, serial: p.serial) ?? "Der Drucker meldet den Fehler \(error)."
            let now = PrinterProblem(printerID: printer, name: p.name, text: text)
            if now != printerProblem { printerProblem = now }
        } else if printerProblem?.printerID == printer {
            printerProblem = nil
        }
        var changed = false
        for p in plates {
            guard var record = p.print, record.printerID == printer else { continue }
            if record.update(printerState: state, jobName: jobName) {
                p.print = record
                changed = true
            }
        }
        if changed { saveSession() }
    }

    /// Fragt die Drucker ab, solange Platten auf ihr Druckende warten
    func watchPrints() async {
        while !Task.isCancelled {
            let waiting = Set(plates.compactMap { p in p.print.flatMap { $0.isOpen ? $0.printerID : nil } })
            for id in waiting where id != monitoredPrinter {
                guard let config = printers.first(where: { $0.id == id }) else { continue }
                let code = accessCode(for: id)
                guard config.isComplete, !code.isEmpty,
                      let s = try? await BambuLANClient.status(config: config, accessCode: code) else { continue }
                printerReported(state: s.state, jobName: s.jobName, error: s.errorCode, printer: id)
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    // MARK: Letzte Sitzung

    private static let sessionKey = "Session.title"

    private static var sessionURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("Sitzung.3mf")
    }

    /// Beschreibung des gesicherten Stands für den Startbildschirm
    static var savedSession: String? {
        guard let u = sessionURL, FileManager.default.fileExists(atPath: u.path) else { return nil }
        return UserDefaults.standard.string(forKey: sessionKey) ?? "Letzte Platte"
    }

    /// Sichert den Stand, damit er einen Neustart der App übersteht. Unveränderte Stände werden nicht neu geschrieben.
    func saveSession() {
        guard let url = Self.sessionURL else { return }
        if isEmpty {
            // Nur löschen, was in dieser Sitzung entstanden ist
            if !sessionText.isEmpty { try? FileManager.default.removeItem(at: url); sessionText = "" }
            return
        }
        let c = projectContents()
        guard !c.meshes.isEmpty, let text = try? c.project.json(), text != sessionText else { return }
        sessionText = text
        let name = projectFileName
        UserDefaults.standard.set(plates.count > 1 ? "\(name), \(plates.count) Platten" : name, forKey: Self.sessionKey)
        let background = UIApplication.shared.beginBackgroundTask()
        Task {
            _ = await Task.detached(priority: .userInitiated) {
                if let d = try? c.project.write(meshes: c.meshes, transforms: c.transforms) {
                    try? d.write(to: url, options: .atomic)
                }
            }.value
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    func resumeSession() async {
        guard let url = Self.sessionURL else { return }
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                try ThreeMFFile(data: Data(contentsOf: url))
            }.value
            await openProject(PendingProject(file: file, fileName: "", isSession: true))
        } catch {
            alertMessage = "Die letzte Sitzung konnte nicht geöffnet werden."
            try? FileManager.default.removeItem(at: url)
        }
    }
}

struct PrinterProblem: Equatable {
    let printerID: UUID
    let name: String
    let text: String
}
