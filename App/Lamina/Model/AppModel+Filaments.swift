import SlicerKit
import SwiftUI

/// Womit gedruckt werden soll: eine Spule im Drucker, ein schon benutztes Filament oder ein Profil
enum FilamentPick {
    case tray(AMSTray)
    case used(Int)
    case profile(FilamentChoice)
}

/// Farben zuordnen, ohne dass man Filamentlisten pflegen muss:
/// Filamente entstehen beim Zuweisen und verschwinden, sobald sie niemand mehr braucht.
extension AppModel {
    /// Filamente, die Objekte oder Farbwechsel gerade benutzen
    var usedFilaments: [Int] {
        used(on: [plate])
    }

    private func used(on list: [Plate]) -> [Int] {
        let objects = list.flatMap(\.objects)
        guard !objects.isEmpty else { return [0] }
        let valid = 0..<filamentCount
        let all = objects.map(\.filament) + list.flatMap(\.colorChanges).map(\.filament)
        return Array(Set(all.map { valid.contains($0) ? $0 : 0 })).sorted()
    }

    func trayRef(ofFilament i: Int) -> TrayRef? {
        if i == 0 { return printer?.trayRef }
        return settings.extraFilaments.indices.contains(i - 1) ? settings.extraFilaments[i - 1].tray : nil
    }

    func filamentTitle(_ i: Int) -> String {
        i > 0 && settings.extraFilaments.indices.contains(i - 1) ? settings.extraFilaments[i - 1].title : settings.filamentTitle
    }

    /// Düse eines Filaments, nil bei Druckern mit nur einer Düse
    func nozzleName(ofFilament i: Int) -> String? {
        guard let r = settings.withFilament(i).resolvedProfile, r.extruderCount > 1 else { return nil }
        return r.nozzleTitle(r.extruder)
    }

    func setNozzle(_ n: Int, filament i: Int) {
        if i == 0 { settings.selectNozzle(n) }
        else if settings.extraFilaments.indices.contains(i - 1) { settings.extraFilaments[i - 1].nozzle = n }
    }

    /// Ist die Spule für alle genannten Objekte gewählt?
    func isActive(_ t: AMSTray, for targets: [PlateObject]) -> Bool {
        !targets.isEmpty && targets.allSatisfy { trayRef(ofFilament: $0.filament) == t.ref }
    }

    /// Objekte mit dieser Spule oder diesem Profil drucken
    func paint(_ pick: FilamentPick, targets: [PlateObject]) {
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.id))
        let elsewhere = Set(allObjects.filter { !ids.contains($0.id) }.map(\.filament) + plates.flatMap(\.colorChanges).map(\.filament))
        var index = existing(pick)
        if index == nil {
            if let free = targets.map(\.filament).first(where: { !elsewhere.contains($0) }) {
                if replace(free, with: pick) { index = free }
            } else {
                index = add(pick)
            }
        }
        guard let index else { return }
        for o in targets { o.filament = index }
        cleanUpFilaments()
        invalidateResult()
    }

    /// Ab dieser Höhe mit einer anderen Spule weiterdrucken
    func addColorChange(z: Double, pick: FilamentPick) {
        guard let i = existing(pick) ?? add(pick) else { return }
        addColorChange(z: z, filament: i)
        cleanUpFilaments()
    }

    func setColorChange(_ id: UUID, pick: FilamentPick) {
        guard let i = existing(pick) ?? add(pick),
              let k = colorChanges.firstIndex(where: { $0.id == id }) else { return }
        colorChanges[k].filament = i
        cleanUpFilaments()
    }

    func removeColorChange(_ id: UUID) {
        colorChanges.removeAll { $0.id == id }
        cleanUpFilaments()
    }

    /// Anderes Profil für ein benutztes Filament
    func changeProfile(filament i: Int, to c: FilamentChoice) { _ = replace(i, with: .profile(c)) }

    /// Gleicht die benutzten Filamente mit den eingelegten Spulen ab (Farbe, Material, Düse)
    func syncWithTrays() {
        let known = printerTrays.filter { $0.isKnownUnit }
        guard !known.isEmpty else { return }
        for i in 0..<filamentCount {
            guard let r = trayRef(ofFilament: i) else { continue }
            if let t = known.first(where: { $0.ref == r }) {
                let s = settings.withFilament(i)
                let sameNozzle = nozzle(of: t) == nil || nozzle(of: t) == s.resolvedProfile?.extruder
                let sameType = t.type.isEmpty || t.type.uppercased() == s.filamentType.uppercased()
                let sameColor = t.colorHex == nil || t.colorHex == filamentColor(i)
                if !(sameNozzle && sameType && sameColor) { _ = replace(i, with: .tray(t)) }
            } else if i == 0, let t = known.first(where: { !$0.isExternal }) {
                _ = replace(0, with: .tray(t))
            }
        }
    }

    // MARK: Intern

    private func existing(_ pick: FilamentPick) -> Int? {
        switch pick {
        case .used(let i): return i < filamentCount ? i : nil
        case .profile: return nil
        case .tray(let t):
            guard let i = (0..<filamentCount).first(where: { trayRef(ofFilament: $0) == t.ref }) else { return nil }
            // Material und Farbe der Spule können sich geändert haben
            _ = replace(i, with: pick)
            return i
        }
    }

    private func entry(for pick: FilamentPick) -> ExtraFilament? {
        switch pick {
        case .used: return nil
        case .profile(let c):
            return ExtraFilament(profile: c.profile, color: c.color.hasPrefix("#") ? String(c.color.prefix(7)) : "#C8CDD4")
        case .tray(let t):
            guard let v = settings.printerModelInfo?.variant(settings.nozzle),
                  let p = BambuProfiles.shared.filamentProfile(trayInfoIdx: t.trayInfoIdx, type: t.type, variant: v) else {
                filamentSyncMessage = "\(t.shortTitle): Für \(t.materialName) gibt es kein passendes Profil. Wähle das Filament unter „Aus Profilen“."
                return nil
            }
            return ExtraFilament(profile: p, color: t.colorHex ?? "#C8CDD4", tray: t.ref, nozzle: nozzle(of: t))
        }
    }

    private func add(_ pick: FilamentPick) -> Int? {
        guard filamentCount < 16, let e = entry(for: pick) else { return nil }
        settings.extraFilaments.append(e)
        return filamentCount - 1
    }

    private func replace(_ i: Int, with pick: FilamentPick) -> Bool {
        guard let e = entry(for: pick) else { return false }
        if i == 0 {
            makePrimary(e)
        } else if settings.extraFilaments.indices.contains(i - 1) {
            var n = e
            n.id = settings.extraFilaments[i - 1].id
            if n.tray == nil { n.nozzle = settings.extraFilaments[i - 1].nozzle }
            settings.extraFilaments[i - 1] = n
        }
        return true
    }

    /// Setzt das Hauptfilament; eigene Temperaturen bleiben, wenn sich das Profil nicht ändert
    private func makePrimary(_ e: ExtraFilament) {
        if let t = e.tray, var p = printer {
            if t.isExternal { p.source = .external }
            else if t.isHT { p.source = .amsHT; p.amsUnit = t.amsId }
            else { p.source = .ams; p.amsUnit = t.amsId; p.amsSlot = t.slot + 1 }
            printer = p
        }
        var s = settings
        if let n = e.nozzle { s.selectNozzle(n) }
        if s.filamentProfile != e.profile { s.applyFilament(e.profile) }
        s.filamentColor = e.color
        settings = s
    }

    /// Entfernt Filamente, die nicht mehr gebraucht werden
    func cleanUpFilaments() {
        guard !allObjects.isEmpty else { return }
        let used = self.used(on: plates)
        if !used.contains(0), let i = used.first {
            // Hauptfilament wird nicht mehr benutzt: das erste benutzte rückt nach
            makePrimary(settings.extraFilaments[i - 1])
            for p in plates {
                for o in p.objects where o.filament == i { o.filament = 0 }
                p.colorChanges = p.colorChanges.map { c in
                    var n = c
                    if n.filament == i { n.filament = 0 }
                    return n
                }
            }
        }
        let keep = self.used(on: plates)
        for i in stride(from: filamentCount - 1, to: 0, by: -1) where !keep.contains(i) { removeFilament(i) }
    }
}

// MARK: - Zuletzt geöffnet

struct RecentFile: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// Kopien der zuletzt geöffneten Dateien, damit man sie mit einem Tipp wieder laden kann
enum RecentFiles {
    private static let limit = 5
    private static let maxBytes = 60_000_000

    private static var folder: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let u = base.appendingPathComponent("Zuletzt", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func date(_ u: URL) -> Date {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    static func list() -> [RecentFile] {
        guard let folder else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.sorted { date($0) > date($1) }.map(RecentFile.init)
    }

    static func remember(name: String, data: Data) {
        guard data.count <= maxBytes, let folder else { return }
        try? data.write(to: folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-")))
        for old in list().dropFirst(limit) { try? FileManager.default.removeItem(at: old.url) }
    }
}
