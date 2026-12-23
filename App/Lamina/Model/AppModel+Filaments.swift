import SlicerKit
import SwiftUI

/// Womit gedruckt werden soll: eine Spule im Drucker, ein schon benutztes Filament oder ein Profil
enum FilamentPick {
    case tray(AMSTray)
    case used(Int)
    case profile(FilamentChoice)
    /// Farbe aus dem Modell, für die noch keine Spule da ist
    case planned(ExtraFilament)
}

/// Eine Farbe eines Objekts
struct ColorTarget: Hashable {
    let object: PlateObject
    let color: Int
    static func == (a: ColorTarget, b: ColorTarget) -> Bool { a.object === b.object && a.color == b.color }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(object)); h.combine(color) }
    var filament: Int { object.colors.indices.contains(color) ? object.colors[color] : 0 }
}

extension PlateObject {
    var allColors: [ColorTarget] { colors.indices.map { ColorTarget(object: self, color: $0) } }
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
        let all = objects.flatMap(\.colors) + list.flatMap(\.colorChanges).map(\.filament)
        return Array(Set(all.map { valid.contains($0) ? $0 : 0 })).sorted()
    }

    func trayRef(ofFilament i: Int) -> TrayRef? {
        // Eine Farbe aus der Datei ohne Spule darf nicht unbemerkt aus dem gerade gewählten Fach kommen
        if i == 0 { return unmatchedOnAllPlates.contains { $0.filament == 0 } ? nil : printer?.trayRef }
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
    func isActive(_ t: AMSTray, for targets: [ColorTarget]) -> Bool {
        !targets.isEmpty && targets.allSatisfy { trayRef(ofFilament: $0.filament) == t.ref }
    }

    /// Objekte mit dieser Spule oder diesem Profil drucken
    func paint(_ pick: FilamentPick, targets: [ColorTarget]) {
        guard !targets.isEmpty else { return }
        let chosen = Set(targets)
        let elsewhere = Set(allObjects.flatMap(\.allColors).filter { !chosen.contains($0) }.map(\.filament) + plates.flatMap(\.colorChanges).map(\.filament))
        var index = existing(pick)
        if index == nil {
            if let free = targets.map(\.filament).first(where: { !elsewhere.contains($0) }) {
                if replace(free, with: pick) { index = free }
            } else {
                index = add(pick)
            }
        }
        guard let index else { return }
        for t in targets where t.object.colors.indices.contains(t.color) { t.object.colors[t.color] = index }
        if case .planned = pick {} else {
            matchedColors.formUnion(targets.compactMap { $0.object.modelColors.indices.contains($0.color) ? $0.object.modelColors[$0.color].id : nil })
        }
        cleanUpFilaments()
        for p in plates where p.objects.contains(where: { o in targets.contains { $0.object === o } }) { p.touch() }
    }

    // MARK: Farben aus der Datei

    /// Im Modell festgelegte Farben der gewählten Platte, jede einmal
    var plateColors: [ModelColor] {
        var seen = Set<String>()
        return objects.flatMap(\.modelColors).filter { seen.insert($0.id).inserted }
    }

    var unmatchedColors: [ModelColor] { plateColors.filter { !matchedColors.contains($0.id) } }

    /// Alle Stellen mit dieser Farbe, auf allen Platten
    func targets(of id: String) -> [ColorTarget] {
        allObjects.flatMap { o in o.allColors.filter { o.modelColors.indices.contains($0.color) && o.modelColors[$0.color].id == id } }
    }

    func applyFileColors(_ file: ThreeMFFile, _ list: [(PlateObject, Int)]) {
        for (o, i) in list {
            let c = file.colors(at: i)
            if c.count == o.colors.count { o.modelColors = c }
        }
    }

    /// Nach dem Import: Hat alles dieselbe Farbe, zählt wie bisher nur das gewählte Filament
    func keepColorsIfSeveral() {
        let fresh = allObjects.filter { o in !o.modelColors.isEmpty && o.modelColors.allSatisfy { !matchedColors.contains($0.id) } }
        let byFile = Dictionary(grouping: fresh) { String($0.modelColors[0].id.prefix(36)) }
        for (_, list) in byFile where Set(list.flatMap(\.modelColors)).count < 2 {
            for o in list { o.modelColors = [] }
        }
        assignModelColors()
    }

    /// Ordnet offenen Farben passende Spulen zu; ohne passende Spule bleibt die Farbe der Datei stehen
    func assignModelColors() {
        var open: [ModelColor] = []
        for c in allObjects.flatMap(\.modelColors) where !matchedColors.contains(c.id) && !open.contains(c) { open.append(c) }
        guard !open.isEmpty else { return }
        let spools = printerTrays.filter { $0.isKnownUnit && !$0.isExternal && $0.colorHex != nil }
        var pairs: [(c: ModelColor, t: AMSTray, d: Double)] = []
        for c in open where !c.hex.isEmpty {
            for t in spools {
                let a = t.type.uppercased(), b = c.material.uppercased()
                guard b.isEmpty || a.isEmpty || a.hasPrefix(b) || b.hasPrefix(a) else { continue }
                let d = colorDistance(c.hex, t.colorHex ?? "")
                if d < 0.3 { pairs.append((c, t, d)) }
            }
        }
        var taken = Set<TrayRef>()
        for p in pairs.sorted(by: { $0.d < $1.d }) where open.contains(p.c) && !taken.contains(p.t.ref) {
            paint(.tray(p.t), targets: targets(of: p.c.id))
            guard matchedColors.contains(p.c.id) else { continue }
            taken.insert(p.t.ref)
            open.removeAll { $0 == p.c }
        }
        guard let v = settings.printerModelInfo?.variant(settings.nozzle) else { return }
        for c in open {
            let list = targets(of: c.id)
            // Schon einmal vorgemerkt
            if let f = list.first?.filament, !c.hex.isEmpty, filamentColor(f).uppercased() == c.hex.uppercased(),
               allObjects.flatMap(\.allColors).allSatisfy({ $0.filament != f || list.contains($0) }) { continue }
            let same = c.material.isEmpty || settings.filamentType.uppercased() == c.material.uppercased()
            let profile = same ? settings.filamentProfile
                : BambuProfiles.shared.filamentProfile(trayInfoIdx: "", type: c.material, variant: v) ?? settings.filamentProfile
            paint(.planned(ExtraFilament(profile: profile, color: c.hex.isEmpty ? "#C8CDD4" : c.hex)), targets: list)
        }
    }

    /// Alle Objekte der Platte in ihrer ersten Farbe drucken
    func makeSingleColor() {
        guard let first = objects.first?.filament else { return }
        for o in objects {
            o.colors = o.colors.map { _ in first }
            o.modelColors = []
        }
        cleanUpFilaments()
        invalidateResult()
    }

    private func colorDistance(_ a: String, _ b: String) -> Double {
        func rgb(_ h: String) -> SIMD3<Double> {
            let v = UInt32(h.replacingOccurrences(of: "#", with: "").prefix(6), radix: 16) ?? 0
            return SIMD3(Double((v >> 16) & 255), Double((v >> 8) & 255), Double(v & 255)) / 255
        }
        let x = rgb(a), y = rgb(b), d = x - y, r = (x.x + y.x) / 2
        // Gewichtung nach „redmean“: näher am Sehen als der reine Abstand
        return (((2 + r) * d.x * d.x + 4 * d.y * d.y + (3 - r) * d.z * d.z) / 9).squareRoot()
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
        let waiting = Set(unmatchedOnAllPlates.map(\.filament))
        for i in 0..<filamentCount where !waiting.contains(i) {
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

    private var unmatchedOnAllPlates: [ColorTarget] {
        allObjects.flatMap { o in o.allColors.filter { o.modelColors.indices.contains($0.color) && !matchedColors.contains(o.modelColors[$0.color].id) } }
    }

    // MARK: Intern

    private func existing(_ pick: FilamentPick) -> Int? {
        switch pick {
        case .used(let i): return i < filamentCount ? i : nil
        case .profile, .planned: return nil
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
        case .planned(let e): return e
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
                for o in p.objects where o.colors.contains(i) { o.colors = o.colors.map { $0 == i ? 0 : $0 } }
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
