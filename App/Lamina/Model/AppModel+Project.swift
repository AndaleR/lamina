import Foundation
import simd
import SlicerKit

/// Projekte sichern und öffnen
extension AppModel {
    /// Vorschlag für den Dateinamen
    var projectFileName: String {
        projectName ?? (objects.count == 1 ? objects[0].name : "Druckplatte")
    }

    /// Schreibt den Arbeitsstand im Hintergrund in eine 3MF-Datei
    func makeProject() async -> Data? {
        guard !objects.isEmpty else { return nil }
        var meshes: [MeshModel] = []
        var items: [LaminaProject.Item] = []
        for o in objects {
            let index = meshes.firstIndex { $0 === o.mesh } ?? meshes.count
            if index == meshes.count { meshes.append(o.mesh) }
            items.append(.init(name: o.name, mesh: index, x: o.position.x, y: o.position.y,
                               rotation: [o.rotation.x, o.rotation.y, o.rotation.z], scale: o.scale, filament: o.filament))
        }
        let project = LaminaProject(settings: settings, objects: items, colorChanges: colorChanges)
        let transforms = objects.map(\.transform)
        do {
            return try await Task.detached(priority: .userInitiated) { [meshes] in
                try project.write(meshes: meshes, transforms: transforms)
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
        let oldCenter = SIMD2(s.bedOriginX + s.bedSizeX / 2, s.bedOriginY + s.bedSizeY / 2)

        if !known || printer?.model != s.printerModel {
            if known, let match = printers.first(where: { $0.model == s.printerModel }) {
                selectedPrinterID = match.id
            } else {
                // Kein solcher Drucker eingerichtet: auf den gewählten umstellen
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
            o.name = item.name
            o.position = SIMD2(item.x, item.y) + shift
            o.filament = (0..<filaments).contains(item.filament) ? item.filament : 0
        }
        settings = s
        objects = loaded
        colorChanges = project.colorChanges.filter { (0..<filaments).contains($0.filament) }
        selectedID = loaded.first?.id
        projectName = p.fileName
        layingFlat = false
        mode = .prepare
        cameraResetToken += 1
        invalidateResult()
        if !notes.isEmpty { alertMessage = notes.joined(separator: "\n\n") }
    }

    /// Nur die Objekte dazulegen, Einstellungen bleiben
    func addProjectObjects(_ p: PendingProject) async {
        pendingProject = nil
        guard let loaded = await loadObjects(p) else { return }
        for o in loaded {
            o.name = freeName(o.name)
            objects.append(o)
        }
        selectedID = loaded.last?.id
        arrange()
        mode = .prepare
    }

    private func loadObjects(_ p: PendingProject) async -> [PlateObject]? {
        guard let project = p.file.project else { return nil }
        let file = p.file
        do {
            let used = Set(project.objects.map(\.mesh))
            let meshes = try await Task.detached(priority: .userInitiated) {
                try used.reduce(into: [Int: MeshModel]()) { $0[$1] = try file.mesh(at: $1) }
            }.value
            return project.objects.compactMap { item in
                guard let mesh = meshes[item.mesh] else { return nil }
                let o = PlateObject(name: item.name, mesh: mesh, position: bedCenter)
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
}
