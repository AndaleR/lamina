import Foundation
import simd
import SlicerEngine

/// Arbeitsstand einer Platte. Liegt als JSON in einer normalen 3MF-Datei; andere Programme sehen nur die Objekte.
public struct LaminaProject: Codable, Sendable {
    public static let currentVersion = 3

    public struct Item: Codable, Sendable {
        public var name: String
        /// Netz in der Datei; Kopien teilen sich eines
        public var mesh: Int
        public var x: Double, y: Double
        /// Grad um X, Y, Z
        public var rotation: [Double]
        public var scale: Double
        public var filament: Int
        /// Platte (ab 0); fehlt in Projekten der Version 1
        public var plate: Int?
        /// Mehrfarbige Modelle: Filament je Farbe des Netzes und die ursprünglichen Farben
        public var colors: [Int]?
        public var modelColors: [ModelColor]?

        public init(name: String, mesh: Int, x: Double, y: Double, rotation: [Double], scale: Double, filaments: [Int],
                    modelColors: [ModelColor], plate: Int) {
            self.name = name
            self.mesh = mesh
            self.x = x
            self.y = y
            self.rotation = rotation
            self.scale = scale
            filament = filaments.first ?? 0
            colors = filaments
            self.modelColors = modelColors.isEmpty ? nil : modelColors
            self.plate = plate
        }
    }

    public struct Change: Codable, Sendable {
        public var z: Double
        public var filament: Int
    }

    public struct PlateInfo: Codable, Sendable {
        public var name: String
        public var changes: [Change]
        public var print: PlatePrint?

        public init(name: String, colorChanges: [ColorChange], print: PlatePrint?) {
            self.name = name
            changes = colorChanges.map { Change(z: $0.z, filament: $0.filament) }
            self.print = print
        }

        public var colorChanges: [ColorChange] { changes.map { ColorChange(z: $0.z, filament: $0.filament) } }
    }

    public var version = LaminaProject.currentVersion
    public var settings: SliceSettings
    public var objects: [Item]
    /// Nur in Version 1; seitdem stehen die Farbwechsel bei den Platten
    private var changes: [Change]?
    private var plates: [PlateInfo]?
    public var name: String?
    /// Farben, denen schon eine Spule zugeordnet ist
    public var matchedColors: [String]?

    public init(name: String?, settings: SliceSettings, objects: [Item], plates: [PlateInfo], matchedColors: [String]) {
        self.matchedColors = matchedColors
        self.name = name
        self.settings = settings
        self.objects = objects
        self.plates = plates
    }

    public var allPlates: [PlateInfo] {
        if let plates, !plates.isEmpty { return plates }
        var p = PlateInfo(name: "Platte 1", colorChanges: [], print: nil)
        p.changes = changes ?? []
        return [p]
    }

    /// Unveränderter Inhalt ergibt denselben Text
    public func json() throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return String(decoding: try e.encode(self), as: UTF8.self)
    }

    /// Schreibt die 3MF-Datei. transforms: Lage der Objekte auf dem Bett, für andere Programme.
    public func write(meshes: [MeshModel], transforms: [simd_double4x4]) throws -> Data {
        guard !meshes.isEmpty, transforms.count == objects.count else { throw SlicerError.load("Die Platte ist leer.") }
        let json = try self.json()
        let names: [UnsafeMutablePointer<CChar>?] = meshes.indices.map { i in
            strdup(objects.first { $0.mesh == i }?.name ?? "")
        }
        defer { names.forEach { free($0) } }
        let pointers: [OpaquePointer?] = meshes.map { $0.ptr }
        let cNames: [UnsafePointer<CChar>?] = names.map { $0.map { UnsafePointer($0) } }
        let items = objects.map { Int32($0.mesh) }
        let matrices = transforms.flatMap(\.flatColumns)
        var out: UnsafeMutablePointer<UInt8>?
        var length = 0
        let rc = withExtendedLifetime(meshes) {
            sl_3mf_write(pointers, cNames, Int32(meshes.count), items, matrices, Int32(items.count), json, &out, &length)
        }
        guard rc == 0, let out else { throw SlicerError.load("Das Projekt konnte nicht gesichert werden.") }
        defer { sl_free(out) }
        return Data(bytes: out, count: length)
    }
}
