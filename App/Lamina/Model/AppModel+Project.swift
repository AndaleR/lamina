import Foundation
import simd
import SlicerKit

/// Projekte sichern und öffnen
extension AppModel {
    /// Vorschlag für den Dateinamen
    var projectFileName: String {
        projectName ?? (plates.count == 1 && objects.count == 1 ? objects[0].name : "Druckplatte")
    }

    func projectContents() -> (project: LaminaProject, meshes: [MeshModel], transforms: [simd_double4x4]) {
        var meshes: [MeshModel] = []
        var items: [LaminaProject.Item] = []
        var transforms: [simd_double4x4] = []
        for (n, p) in plates.enumerated() {
            // Für andere Programme liegen die Platten nebeneinander
            let shift = Matrix.translation(SIMD3(Double(n) * settings.bedSizeX * 1.2, 0, 0))
            for o in p.objects {
                let index = meshes.firstIndex { $0 === o.mesh } ?? meshes.count
                if index == meshes.count { meshes.append(o.mesh) }
                items.append(.init(name: o.name, mesh: index, x: o.position.x, y: o.position.y,
                                   rotation: [o.rotation.x, o.rotation.y, o.rotation.z], scale: o.scale,
                                   filaments: o.colors, modelColors: o.modelColors, plate: n))
                transforms.append(shift * o.transform)
            }
        }
        let infos = plates.map { LaminaProject.PlateInfo(name: $0.name, colorChanges: $0.colorChanges, print: $0.print) }
        return (LaminaProject(name: projectName, settings: settings, objects: items, plates: infos,
                              matchedColors: matchedColors.sorted()), meshes, transforms)
    }

    /// Schreibt den Arbeitsstand im Hintergrund in eine 3MF-Datei
    func makeProject() async -> Data? {
        guard !allObjects.isEmpty else { return nil }
        let c = projectContents()
        do {
            return try await Task.detached(priority: .userInitiated) {
                try c.project.write(meshes: c.meshes, transforms: c.transforms)
            }.value
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Nach dem Sichern: Name merken und unter „Zuletzt geöffnet“ anbieten
    func projectSaved(name: String, data: Data) {
        projectName = (name as NSString).deletingPathExtension
        RecentFiles.remember(name: name, data: data)
        recentFiles = RecentFiles.list()
    }

    /// Ersetzt die Platte durch das Projekt
    func openProject(_ p: PendingProject) async {
        pendingProject = nil
        guard let project = p.file.project, let loaded = await loadObjects(p) else { return }
        var notes: [String] = []
        var s = project.settings
        let known = s.printerModelInfo != nil
        var sameModel = true
        let oldCenter = SIMD2(s.bedOriginX + s.bedSizeX / 2, s.bedOriginY + s.bedSizeY / 2)

        if !known || printer?.model != s.printerModel {
            if known, let match = printers.first(where: { $0.model == s.printerModel }) {
                selectedPrinterID = match.id
            } else {
                // Kein solcher Drucker eingerichtet: auf den gewählten umstellen
                sameModel = false
                let wanted = printer?.model ?? settings.printerModel
                let old = s.printerModel.replacingOccurrences(of: "Bambu Lab ", with: "")
                if known { s.selectPrinter(wanted) } else { s = SliceSettings.standard(printer: wanted) }
                s.startGcodeOverride = nil
                s.endGcodeOverride = nil
                notes.append("Das Projekt wurde für den \(old) angelegt. Druckwerte und Filamente kommen jetzt aus den Profilen des \(s.printerModelInfo?.shortName ?? wanted).")
            }
        }
        notes += s.replaceMissingProfiles()
        if let g = s.startGcodeOverride ?? s.endGcodeOverride, !g.isEmpty,
           s.startGcodeOverride != settings.startGcodeOverride || s.endGcodeOverride != settings.endGcodeOverride {
            notes.append("Das Projekt bringt eigenen Maschinen-G-Code mit. Bei fremden Dateien vor dem Drucken unter Profil → Experte → Maschinen-G-Code prüfen oder ausschalten.")
        }

        let filaments = s.extraFilaments.count + 1
        let shift = SIMD2(s.bedOriginX + s.bedSizeX / 2, s.bedOriginY + s.bedSizeY / 2) - oldCenter
        for (o, item) in zip(loaded, project.objects) {
            o.position = SIMD2(item.x, item.y) + shift
            let list = item.colors ?? [item.filament]
            o.colors = o.colors.indices.map { list.indices.contains($0) && (0..<filaments).contains(list[$0]) ? list[$0] : 0 }
            o.modelColors = item.modelColors?.count == o.colors.count ? item.modelColors ?? [] : []
        }
        let opened = makePlates(project, loaded)
        for q in opened { q.colorChanges = q.colorChanges.filter { (0..<filaments).contains($0.filament) } }
        settings = s
        plates = opened
        // Auf einem anderen Drucker liegen andere Spulen
        if sameModel { matchedColors.formUnion(project.matchedColors ?? []) } else { matchedColors.subtract(project.matchedColors ?? []) }
        assignModelColors()
        // Bei der ersten Platte weitermachen, die noch nicht gedruckt ist
        currentPlateID = (opened.first { $0.print == nil && !$0.objects.isEmpty } ?? opened[0]).id
        projectName = p.isSession ? project.name : p.fileName
        layingFlat = false
        mode = .prepare
        cameraResetToken += 1
        if !notes.isEmpty { alertMessage = notes.joined(separator: "\n\n") }
    }

    /// Nur die Objekte dazulegen, Einstellungen bleiben
    func addProjectObjects(_ p: PendingProject) async {
        pendingProject = nil
        guard let project = p.file.project, let loaded = await loadObjects(p) else { return }
        if project.allPlates.count > 1 {
            let added = makePlates(project, loaded).filter { !$0.objects.isEmpty }
            for q in added {
                q.name = freePlateName()
                q.colorChanges = []
                q.print = nil
                plates.append(q)
                if !fits(q) { arrange(q) }
            }
            if let first = added.first { selectPlate(first.id) }
            mode = .prepare
            return
        }
        for o in loaded {
            o.name = freeName(o.name)
            objects.append(o)
        }
        selectedID = loaded.last?.id
        arrange()
        mode = .prepare
    }

    /// Verteilt die geladenen Objekte (gleiche Reihenfolge wie im Projekt) auf ihre Platten
    private func makePlates(_ project: LaminaProject, _ loaded: [PlateObject]) -> [Plate] {
        let list = project.allPlates.map { info in
            let q = Plate(name: info.name)
            q.colorChanges = info.colorChanges
            q.print = info.print
            return q
        }
        for (o, item) in zip(loaded, project.objects) {
            list[min(max(item.plate ?? 0, 0), list.count - 1)].objects.append(o)
        }
        for q in list { q.selectedID = q.objects.first?.id }
        return list
    }

    private func loadObjects(_ p: PendingProject) async -> [PlateObject]? {
        guard let project = p.file.project else { return nil }
        let file = p.file
        do {
            let used = Set(project.objects.map(\.mesh))
            let meshes = try await Task.detached(priority: .userInitiated) {
                try used.reduce(into: [Int: MeshModel]()) { $0[$1] = try file.mesh(at: $1) }
            }.value
            return try project.objects.map { item in
                guard let mesh = meshes[item.mesh] else { throw SlicerError.load("Das Projekt ist unvollständig.") }
                let o = PlateObject(name: item.name, mesh: mesh, position: SIMD2(item.x, item.y))
                if item.rotation.count == 3 { o.rotation = SIMD3(item.rotation[0], item.rotation[1], item.rotation[2]) }
                o.scale = item.scale > 0 ? item.scale : 1
                return o
            }
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }
}

/// Geöffnetes Projekt, das auf die Entscheidung „ersetzen oder dazulegen“ wartet
struct PendingProject: Identifiable {
    let id = UUID()
    let file: ThreeMFFile
    let fileName: String
    /// Automatisch gesicherter Stand, keine Datei des Benutzers
    var isSession = false
}
