import Foundation
import simd
import SlicerEngine

public enum SlicerError: LocalizedError {
    case load(String)
    case slice(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .load(let m): return m
        case .slice(let m): return m
        case .cancelled: return "Slicen abgebrochen."
        }
    }
}

/// Unveränderliches Dreiecksnetz aus einer STL-Datei (Speicher liegt im C++-Kern).
public final class MeshModel: @unchecked Sendable {
    let ptr: OpaquePointer

    public let triangleCount: Int
    /// Farben, in denen das Modell angelegt ist (Teile oder Bemalung); 1 = einfarbig
    public var colorCount: Int { Int(sl_mesh_color_count(ptr)) }
    public let boundsMin: SIMD3<Float>
    public let boundsMax: SIMD3<Float>

    public init(stlData: Data) throws {
        let capacity = 256
        var err = [CChar](repeating: 0, count: capacity)
        let p: OpaquePointer? = stlData.withUnsafeBytes { raw -> OpaquePointer? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return sl_mesh_load_stl(base, raw.count, &err, capacity)
        }
        guard let p else {
            let msg = String(cString: err)
            throw SlicerError.load(msg.isEmpty ? "STL-Datei konnte nicht gelesen werden." : msg)
        }
        ptr = p
        triangleCount = Int(sl_mesh_triangle_count(p))
        var mn = [Float](repeating: 0, count: 3)
        var mx = [Float](repeating: 0, count: 3)
        sl_mesh_bounds(p, &mn, &mx)
        boundsMin = SIMD3(mn[0], mn[1], mn[2])
        boundsMax = SIMD3(mx[0], mx[1], mx[2])
    }

    /// Übernimmt ein vom C-Kern erzeugtes Mesh
    init(owning p: OpaquePointer) {
        ptr = p
        triangleCount = Int(sl_mesh_triangle_count(p))
        var mn = [Float](repeating: 0, count: 3)
        var mx = [Float](repeating: 0, count: 3)
        sl_mesh_bounds(p, &mn, &mx)
        boundsMin = SIMD3(mn[0], mn[1], mn[2])
        boundsMax = SIMD3(mx[0], mx[1], mx[2])
    }

    deinit { sl_mesh_destroy(ptr) }

    public var center: SIMD3<Float> { (boundsMin + boundsMax) * 0.5 }
    public var size: SIMD3<Float> { boundsMax - boundsMin }

    /// 9 Floats pro Dreieck (drei Ecken)
    public var vertices: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: sl_mesh_vertices(ptr), count: triangleCount * 9)
    }

    /// 3 Floats pro Dreieck
    public var normals: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: sl_mesh_normals(ptr), count: triangleCount * 3)
    }

    /// Dreiecke einer Farbe, 9 Floats je Dreieck
    public func vertices(ofColor c: Int) -> UnsafeBufferPointer<Float> {
        var n = 0
        let p = sl_mesh_color_vertices(ptr, Int32(c), &n)
        return UnsafeBufferPointer(start: p, count: p == nil ? 0 : n * 9)
    }

    /// Bounding-Box nach Anwendung einer Transformation (Bett-Koordinaten)
    public func bounds(transformedBy m: simd_double4x4) -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        var t = m.flatColumns
        var mn = [Double](repeating: 0, count: 3)
        var mx = [Double](repeating: 0, count: 3)
        sl_mesh_transformed_bounds(ptr, &t, &mn, &mx)
        return (SIMD3(mn[0], mn[1], mn[2]), SIMD3(mx[0], mx[1], mx[2]))
    }
}

extension simd_double4x4 {
    /// Spaltenweise, wie vom C-Kern erwartet
    var flatColumns: [Double] {
        [columns.0.x, columns.0.y, columns.0.z, columns.0.w,
         columns.1.x, columns.1.y, columns.1.z, columns.1.w,
         columns.2.x, columns.2.y, columns.2.z, columns.2.w,
         columns.3.x, columns.3.y, columns.3.z, columns.3.w]
    }
}
