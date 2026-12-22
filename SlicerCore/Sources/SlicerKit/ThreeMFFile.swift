import Foundation
import SlicerEngine

/// Ein gelesenes 3MF (auch Bambu-Studio-Projekte mit mehreren Platten).
public final class ThreeMFFile: @unchecked Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: Int          // Index im 3MF
        public let name: String
        public let plate: Int       // 0 = unbekannt
        public let triangleCount: Int
    }

    private let ptr: OpaquePointer
    public let entries: [Entry]
    /// Stand eines von Lamina gesicherten Projekts; nil bei allen anderen 3MF-Dateien
    public let project: LaminaProject?

    public init(data: Data) throws {
        let capacity = 256
        var err = [CChar](repeating: 0, count: capacity)
        let p: OpaquePointer? = data.withUnsafeBytes { raw -> OpaquePointer? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return sl_3mf_load(base, raw.count, &err, capacity)
        }
        guard let p else {
            let msg = String(cString: err)
            throw SlicerError.load(msg.isEmpty ? "3MF-Datei konnte nicht gelesen werden." : msg)
        }
        ptr = p
        let count = Int(sl_3mf_object_count(p))
        if let text = sl_3mf_project(p) {
            do {
                let found = try JSONDecoder().decode(LaminaProject.self, from: Data(String(cString: text).utf8))
                guard found.version <= LaminaProject.currentVersion else {
                    throw SlicerError.load("Das Projekt stammt aus einer neueren Version von Lamina. Bitte die App aktualisieren.")
                }
                guard found.objects.allSatisfy({ (0..<count).contains($0.mesh) }) else {
                    throw SlicerError.load("Das Projekt ist unvollständig.")
                }
                project = found
            } catch {
                sl_3mf_destroy(p)
                if error is SlicerError { throw error }
                throw SlicerError.load("Das Lamina-Projekt konnte nicht gelesen werden.")
            }
        } else {
            project = nil
        }
        entries = (0..<count).map { i in
            Entry(id: i,
                  name: String(cString: sl_3mf_object_name(p, Int32(i))),
                  plate: Int(sl_3mf_object_plate(p, Int32(i))),
                  triangleCount: Int(sl_3mf_object_triangle_count(p, Int32(i))))
        }
    }

    deinit { sl_3mf_destroy(ptr) }

    /// Plattennummern, die im Projekt vorkommen (aufsteigend)
    public var plates: [Int] { Array(Set(entries.map(\.plate))).sorted() }

    public func mesh(at index: Int) throws -> MeshModel {
        guard let m = sl_3mf_create_mesh(ptr, Int32(index)) else {
            throw SlicerError.load("Objekt \(index + 1) konnte nicht gelesen werden.")
        }
        return MeshModel(owning: m)
    }
}
