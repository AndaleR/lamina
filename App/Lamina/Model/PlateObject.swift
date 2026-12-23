import Foundation
import Observation
import simd
import SlicerKit

/// Ein Objekt auf dem Druckbett. Position = Mitte der Grundfläche (mm), Unterseite liegt immer auf Z = 0.
@Observable
final class PlateObject: Identifiable {
    let id = UUID()
    var name: String
    let mesh: MeshModel

    /// Filament je Farbe des Modells (0 = Hauptfilament, danach SliceSettings.extraFilaments); einfarbig = ein Eintrag
    var colors: [Int]
    /// Farben, wie sie in der Datei festgelegt sind, passend zu `colors`; leer = keine Angabe
    var modelColors: [ModelColor] = []
    var filament: Int { colors.first ?? 0 }

    var position: SIMD2<Double>
    /// Drehung in Grad um X, Y, Z (Reihenfolge: X, dann Y, dann Z)
    var rotation: SIMD3<Double> = .zero { didSet { updateBase() } }
    /// Einheitliche Skalierung (1 = 100 %)
    var scale: Double = 1 { didSet { updateBase() } }

    /// Drehung + Skalierung um den Mesh-Mittelpunkt, ohne Verschiebung
    private(set) var baseTransform = matrix_identity_double4x4
    /// Bounding-Box von baseTransform
    private(set) var baseMin = SIMD3<Double>.zero
    private(set) var baseMax = SIMD3<Double>.zero

    init(name: String, mesh: MeshModel, position: SIMD2<Double>) {
        self.name = name
        self.mesh = mesh
        self.position = position
        colors = Array(repeating: 0, count: mesh.colorCount)
        updateBase()
    }

    func copy() -> PlateObject {
        let o = PlateObject(name: name, mesh: mesh, position: position + SIMD2(10, 10))
        o.rotation = rotation
        o.scale = scale
        o.colors = colors
        o.modelColors = modelColors
        return o
    }

    private func updateBase() {
        let c = SIMD3<Double>(mesh.center)
        let r = rotation * (.pi / 180)
        let m = Matrix.rotationZ(r.z) * Matrix.rotationY(r.y) * Matrix.rotationX(r.x)
            * Matrix.scale(max(0.001, scale)) * Matrix.translation(-c)
        baseTransform = m
        let b = mesh.bounds(transformedBy: m)
        baseMin = b.min
        baseMax = b.max
    }

    /// Vollständige Transformation in Bett-Koordinaten
    var transform: simd_double4x4 {
        let cx = (baseMin.x + baseMax.x) / 2
        let cy = (baseMin.y + baseMax.y) / 2
        return Matrix.translation(SIMD3(position.x - cx, position.y - cy, -baseMin.z)) * baseTransform
    }

    var size: SIMD3<Double> { baseMax - baseMin }

    var worldMin: SIMD3<Double> { SIMD3(position.x - size.x / 2, position.y - size.y / 2, 0) }
    var worldMax: SIMD3<Double> { SIMD3(position.x + size.x / 2, position.y + size.y / 2, size.z) }

    func fits(bedX: Double, bedY: Double, maxZ: Double) -> Bool {
        worldMin.x >= -0.01 && worldMin.y >= -0.01 &&
        worldMax.x <= bedX + 0.01 && worldMax.y <= bedY + 0.01 && worldMax.z <= maxZ + 0.01
    }
}

enum Matrix {
    static func translation(_ t: SIMD3<Double>) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(t.x, t.y, t.z, 1)
        return m
    }
    static func scale(_ s: Double) -> simd_double4x4 {
        simd_double4x4(diagonal: SIMD4(s, s, s, 1))
    }
    static func rotationX(_ a: Double) -> simd_double4x4 {
        let c = cos(a), s = sin(a)
        return simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)))
    }
    static func rotationY(_ a: Double) -> simd_double4x4 {
        let c = cos(a), s = sin(a)
        return simd_double4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
    }
    static func rotationZ(_ a: Double) -> simd_double4x4 {
        let c = cos(a), s = sin(a)
        return simd_double4x4(columns: (SIMD4(c, s, 0, 0), SIMD4(-s, c, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
    }

    /// Winkel (Grad um X, Y, Z), nach denen die Fläche mit der Normalen n flach auf dem Bett liegt
    static func rotation(laying n: SIMD3<Double>, current: simd_double4x4) -> SIMD3<Double> {
        func column(_ c: SIMD4<Double>) -> SIMD3<Double> { simd_normalize(SIMD3(c.x, c.y, c.z)) }
        let r = simd_double3x3(columns: (column(current.columns.0), column(current.columns.1), column(current.columns.2)))
        let w = simd_normalize(r * n)
        let down = SIMD3<Double>(0, 0, -1)
        // Zeigt die Fläche genau nach oben, ist die Drehachse frei wählbar
        let q = simd_dot(w, down) < -0.999999 ? simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) : simd_quatd(from: w, to: down)
        let m = simd_double3x3(q) * r
        // Zerlegung von Rz · Ry · Rx
        let sy = max(-1, min(1, -m.columns.0.z))
        var a = SIMD3<Double>(0, asin(sy), 0)
        if abs(sy) < 0.999999 {
            a.x = atan2(m.columns.1.z, m.columns.2.z)
            a.z = atan2(m.columns.0.y, m.columns.0.x)
        } else {
            a.z = atan2(-m.columns.1.x, m.columns.1.y)
        }
        // Rundungsreste entfernen (0,0001°)
        let deg = a * (180 / .pi)
        func clean(_ v: Double) -> Double { let x = (v * 1e4).rounded() / 1e4; return x == 0 ? 0 : x }
        return SIMD3(clean(deg.x), clean(deg.y), clean(deg.z))
    }
}
