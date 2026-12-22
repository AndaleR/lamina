import Foundation
import Observation
import SlicerKit

/// Hält Status und Kamera eines Druckers, solange die Druckansicht offen ist
@MainActor
@Observable
final class PrintMonitor {
    let printer: BambuPrinterConfig
    private let accessCode: String

    var status = JobStatus()
    /// Verbindungsproblem beim Status
    var statusProblem: String?
    /// Kamera: nil = läuft oder verbindet noch
    var cameraProblem: String?
    var cameraRunning = false
    var commandMessage: String?
    private(set) var pending: PrinterCommand?

    /// Ziel für die Bilder (die Kamera-Ansicht); bewusst nicht beobachtet
    @ObservationIgnored var showFrame: ((CameraFrame) -> Void)?

    @ObservationIgnored var onStatus: (@MainActor (JobStatus) -> Void)?

    init(printer: BambuPrinterConfig, accessCode: String) {
        self.printer = printer
        self.accessCode = accessCode
    }

    /// Läuft, bis die umgebende Aufgabe endet; verbindet nach Abrissen neu
    func watchStatus() async {
        while !Task.isCancelled {
            do {
                for try await s in BambuLANClient.watch(config: printer, accessCode: accessCode) {
                    status = s
                    onStatus?(s)
                    statusProblem = nil
                }
            } catch {
                if Task.isCancelled { return }
                statusProblem = error.localizedDescription
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func watchCamera() async {
        cameraProblem = nil
        while !Task.isCancelled {
            do {
                for try await f in BambuCamera.frames(config: printer, accessCode: accessCode) {
                    showFrame?(f)
                    if !cameraRunning { cameraRunning = true; cameraProblem = nil }
                }
            } catch {
                if Task.isCancelled { break }
                cameraProblem = error.localizedDescription
            }
            cameraRunning = false
            try? await Task.sleep(for: .seconds(5))
        }
        cameraRunning = false
    }

    func send(_ c: PrinterCommand) async {
        guard pending == nil else { return }
        pending = c
        defer { pending = nil }
        do {
            try await BambuLANClient.send(c, config: printer, accessCode: accessCode)
        } catch {
            commandMessage = error.localizedDescription
        }
    }
}
