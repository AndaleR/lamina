import Foundation
import Observation
import SlicerKit

/// Rückgängig und Wiederholen. Beobachtet den Arbeitsstand (Objekte, Farben, Einstellungen) und merkt sich
/// nach jeder Änderung den vorigen Stand; schnelle Änderungen wie Ziehen zählen als ein Schritt.
@MainActor
@Observable
final class History {
    private struct Item: Equatable {
        let object: PlateObject
        let name: String
        let position: SIMD2<Double>
        let rotation: SIMD3<Double>
        let scale: Double
        let colors: [Int]
        let modelColors: [ModelColor]
        static func == (a: Item, b: Item) -> Bool {
            a.object === b.object && a.name == b.name && a.position == b.position && a.rotation == b.rotation
                && a.scale == b.scale && a.colors == b.colors
                && a.modelColors == b.modelColors
        }
    }

    private struct PlateState: Equatable {
        let plate: Plate
        let name: String
        let items: [Item]
        let changes: [ColorChange]
        static func == (a: PlateState, b: PlateState) -> Bool {
            a.plate === b.plate && a.name == b.name && a.items == b.items && a.changes == b.changes
        }
    }

    private struct State: Equatable {
        var plates: [PlateState]
        /// Wohin „Rückgängig“ springt; ein Wechsel der Platte allein ist kein Schritt
        var currentPlate: UUID
        var settings: SliceSettings
        var printerID: UUID?
        var source: BambuPrinterConfig.FilamentSource?
        var slot: Int?
        var unit: Int?
        static func == (a: State, b: State) -> Bool {
            a.plates == b.plates && a.settings == b.settings && a.printerID == b.printerID
                && a.source == b.source && a.slot == b.slot && a.unit == b.unit
        }
    }

    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Während einer Geste nichts festhalten
    @ObservationIgnored var paused = false {
        didSet { if oldValue && !paused { schedule() } }
    }

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var current: State?
    @ObservationIgnored private var past: [State] = []
    @ObservationIgnored private var future: [State] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    private static let limit = 60

    func start(_ m: AppModel) {
        model = m
        current = snapshot()
        observe()
    }

    func undo() { step(back: true) }
    func redo() { step(back: false) }

    /// Ausstehende Änderung sofort als Schritt festhalten
    func commit() {
        pending?.cancel()
        pending = nil
        guard let now = snapshot(), let before = current, now != before else { return }
        current = now
        if now.printerID != before.printerID || now.settings.printerModel != before.settings.printerModel {
            // Anderer Drucker: frühere Stände passen nicht mehr dazu
            past = []
        } else {
            past.append(before)
            if past.count > Self.limit { past.removeFirst() }
        }
        future = []
        refresh()
    }

    /// Den jetzigen Stand übernehmen, ohne dass ein Schritt entsteht
    func rebase() {
        pending?.cancel()
        pending = nil
        current = snapshot()
    }

    private func step(back: Bool) {
        guard let model else { return }
        // Eine noch nicht festgehaltene Änderung wird mit dem ersten „Rückgängig“ zurückgenommen
        if pending != nil { commit() }
        guard let now = current, let target = back ? past.popLast() : future.popLast() else { refresh(); return }
        if back { future.append(now) } else { past.append(now) }
        apply(target, to: model)
        rebase()
        refresh()
    }

    private func refresh() {
        canUndo = !past.isEmpty
        canRedo = !future.isEmpty
    }

    private func observe() {
        withObservationTracking { _ = snapshot() } onChange: { [weak self] in
            Task { @MainActor in
                self?.schedule()
                self?.observe()
            }
        }
    }

    private func schedule() {
        guard !paused else { return }
        pending?.cancel()
        pending = nil
        guard snapshot() != current else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.commit() }
        }
        canUndo = true
    }

    private func snapshot() -> State? {
        guard let m = model else { return nil }
        let p = m.printer
        return State(plates: m.plates.map { p in
            PlateState(plate: p, name: p.name, items: p.objects.map {
                Item(object: $0, name: $0.name, position: $0.position, rotation: $0.rotation, scale: $0.scale, colors: $0.colors,
                     modelColors: $0.modelColors)
            }, changes: p.colorChanges)
        }, currentPlate: m.plate.id, settings: m.settings, printerID: p?.id, source: p?.source, slot: p?.amsSlot, unit: p?.amsUnit)
    }

    private func apply(_ s: State, to m: AppModel) {
        if var p = m.printer, p.id == s.printerID {
            p.source = s.source ?? p.source
            p.amsSlot = s.slot ?? p.amsSlot
            p.amsUnit = s.unit ?? p.amsUnit
            m.printer = p
        }
        m.settings = s.settings
        let wasEmpty = m.isEmpty
        let before = snapshot()?.plates ?? []
        for ps in s.plates {
            // Platten ohne Änderung behalten ihr Ergebnis
            if before.contains(ps) { continue }
            for i in ps.items {
                let o = i.object
                o.name = i.name
                o.position = i.position
                if o.rotation != i.rotation { o.rotation = i.rotation }
                if o.scale != i.scale { o.scale = i.scale }
                o.colors = i.colors
                o.modelColors = i.modelColors
            }
            let p = ps.plate
            p.name = ps.name
            p.objects = ps.items.map(\.object)
            p.colorChanges = ps.changes
            if !p.objects.contains(where: { $0.id == p.selectedID }) { p.selectedID = p.objects.last?.id }
            if before.contains(where: { $0.plate === p }) { p.touch() }
        }
        m.plates = s.plates.map(\.plate)
        m.currentPlateID = s.currentPlate
        m.layingFlat = false
        if m.plate.result == nil { m.mode = .prepare }
        if wasEmpty != m.isEmpty { m.cameraResetToken += 1 }
    }
}
