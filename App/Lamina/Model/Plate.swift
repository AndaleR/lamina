import Foundation
import Observation
import SlicerKit

/// Eine Druckplatte mit ihren Objekten und ihrem Ergebnis. Die Druckeinstellungen gelten für alle Platten.
@MainActor
@Observable
final class Plate: Identifiable {
    nonisolated let id = UUID()
    var name: String
    var objects: [PlateObject] = []
    var colorChanges: [ColorChange] = []
    var selectedID: UUID?
    var result: SliceResult?
    var resultIsStale = false
    var previewLayer = 0
    /// Gesendet oder gedruckt; nil = noch nicht
    var print: PlatePrint?

    init(name: String) { self.name = name }

    func touch() { if result != nil && !resultIsStale { resultIsStale = true } }
}
