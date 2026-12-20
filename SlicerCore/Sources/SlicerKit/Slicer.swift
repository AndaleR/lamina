import Foundation
import simd
import SlicerEngine

/// Ein Objekt auf dem Bett: Mesh + Transformation in Bett-Koordinaten (mm, Z nach oben).
public struct SliceObject: Sendable {
    public let mesh: MeshModel
    public let transform: simd_double4x4
    public init(mesh: MeshModel, transform: simd_double4x4) {
        self.mesh = mesh
        self.transform = transform
    }
}

public enum PathKind: Int, CaseIterable, Sendable {
    case outerWall = 0, innerWall, solidInfill, sparseInfill, support, supportInterface, skirtBrim

    public var title: String {
        switch self {
        case .outerWall: return "Außenwand"
        case .innerWall: return "Innenwand"
        case .solidInfill: return "Top/Bottom"
        case .sparseInfill: return "Infill"
        case .support: return "Stütze"
        case .supportInterface: return "Stützen-Kontakt"
        case .skirtBrim: return "Skirt/Brim"
        }
    }
}

/// Ein Werkzeugweg für die Vorschau
public struct PreviewPath: Sendable {
    public let kind: PathKind
    public let closed: Bool
    public let points: [SIMD2<Float>]
}

/// Ergebnis eines Slice-Vorgangs. Hält den C++-Speicher, bis es freigegeben wird.
public final class SliceResult: @unchecked Sendable {
    fileprivate let ptr: OpaquePointer

    public let layerCount: Int
    public let printTime: TimeInterval
    public let filamentMeters: Double
    public let filamentGrams: Double
    public let warnings: [String]
    public let gcode: Data

    fileprivate init(ptr: OpaquePointer) {
        self.ptr = ptr
        layerCount = Int(sl_result_layer_count(ptr))
        printTime = sl_result_print_time(ptr)
        filamentMeters = sl_result_filament_mm(ptr) / 1000
        filamentGrams = sl_result_filament_g(ptr)
        warnings = String(cString: sl_slicer_warnings(ptr))
            .split(separator: "\n").map(String.init)
        var len = 0
        if let p = sl_result_gcode(ptr, &len), len > 0 {
            gcode = Data(bytes: p, count: len)
        } else {
            gcode = Data()
        }
    }

    deinit { sl_slicer_destroy(ptr) }

    /// Angaben für die Druckdatei im Bambu-Format
    public struct PackageOptions: Sendable {
        public var filamentType = "PLA"
        public var filamentColor = "#000000"
        public var filamentTrayId = "GFL99"
        public var nozzleDiameter = 0.4
        public var supportUsed = false
        public var printerModelId = "N6"
        public var dualNozzle = true
        public var projectSettingsJSON: String?
        public var bboxMin = SIMD2<Double>(0, 0)
        public var bboxMax = SIMD2<Double>(0, 0)
        public var bedType = "textured_plate"
        public var objectName = "Lamina"
        public init() {}

        /// Alle Angaben aus den Einstellungen und dem Druckerprofil
        public init(settings s: SliceSettings) {
            filamentType = s.filamentType
            filamentColor = s.filamentColor
            filamentTrayId = s.filamentTrayId
            nozzleDiameter = s.nozzleDiameter
            supportUsed = s.supportEnabled
            bedType = s.bedType.packageCode
            if let r = s.resolvedProfile {
                printerModelId = r.model.modelId
                dualNozzle = r.extruderCount > 1
                projectSettingsJSON = r.projectSettingsJSON(for: s)
            }
        }
    }

    /// Verpackt den G-Code als .gcode.3mf (Druckauftrag im Bambu-Format).
    public func gcode3MF(_ o: PackageOptions) throws -> (data: Data, md5: String) {
        var out: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        var md5 = [CChar](repeating: 0, count: 33)
        let layers = layerCount
        let rc: Int32 = o.filamentType.withCString { ft in
            o.filamentColor.withCString { color in
                o.printerModelId.withCString { pmid in
                    o.filamentTrayId.withCString { tray in
                        (o.projectSettingsJSON ?? "").withCString { ps in
                          o.bedType.withCString { bed in
                            o.objectName.withCString { objName in
                            var info = sl_package_info(
                                print_time_s: printTime, filament_g: filamentGrams,
                                filament_m: filamentMeters, nozzle_diameter: o.nozzleDiameter,
                                support_used: o.supportUsed ? 1 : 0,
                                filament_type: ft, filament_color: color,
                                printer_model_id: pmid, filament_tray_id: tray, project_settings_json: ps,
                                first_layer_time_s: 60,
                                bbox_min_x: o.bboxMin.x, bbox_min_y: o.bboxMin.y,
                                bbox_max_x: o.bboxMax.x, bbox_max_y: o.bboxMax.y,
                                layer_count: Int32(layers), dual_nozzle: o.dualNozzle ? 1 : 0,
                                bed_type: bed, object_name: objName)
                            return gcode.withUnsafeBytes { raw in
                                sl_package_gcode3mf(raw.bindMemory(to: CChar.self).baseAddress, raw.count, &info,
                                                    &out, &outLen, &md5)
                            }
                            }
                          }
                        }
                    }
                }
            }
        }
        guard rc == 0, let out else { throw SlicerError.slice("Druckauftrag konnte nicht verpackt werden.") }
        defer { sl_free(out) }
        return (Data(bytes: out, count: outLen), String(cString: md5))
    }

    public func layerZ(_ layer: Int) -> Double { sl_result_layer_z(ptr, Int32(layer)) }

    public func paths(layer: Int) -> [PreviewPath] {
        var infoCount = 0
        var pointCount = 0
        guard let info = sl_result_layer_paths(ptr, Int32(layer), &infoCount),
              let pts = sl_result_layer_points(ptr, Int32(layer), &pointCount) else { return [] }
        var result: [PreviewPath] = []
        result.reserveCapacity(infoCount)
        for i in 0..<infoCount {
            let pi = info[i]
            let first = Int(pi.first_point)
            let count = Int(pi.point_count)
            guard first + count <= pointCount else { continue }
            var p: [SIMD2<Float>] = []
            p.reserveCapacity(count)
            for k in 0..<count {
                p.append(SIMD2(pts[(first + k) * 2], pts[(first + k) * 2 + 1]))
            }
            result.append(PreviewPath(kind: PathKind(rawValue: Int(pi.type)) ?? .innerWall,
                                      closed: pi.closed != 0, points: p))
        }
        return result
    }
}

/// Führt einen Slice-Vorgang aus. Fortschritt und Abbruch sind thread-sicher.
public final class SliceJob: @unchecked Sendable {
    private var ptr: OpaquePointer?
    private let lock = NSLock()

    public init() {}

    public var progress: Double {
        lock.lock(); defer { lock.unlock() }
        guard let ptr else { return 0 }
        return Double(sl_slicer_progress(ptr))
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        if let ptr { sl_slicer_cancel(ptr) }
    }

    /// Rechnet auf einem Hintergrund-Thread; der C++-Kern nutzt alle Kerne.
    public func run(objects: [SliceObject], settings: SliceSettings) async throws -> SliceResult {
        try await Task.detached(priority: .userInitiated) { [self] in
            let context = settings.resolvedProfile?.gcodeContext(for: settings) ?? GcodeContext()
            return try self.runBlocking(objects: objects, settings: settings, context: context)
        }.value
    }

    private func runBlocking(objects: [SliceObject], settings: SliceSettings, context: GcodeContext) throws -> SliceResult {
        guard let p = sl_slicer_create() else { throw SlicerError.slice("Speicher konnte nicht reserviert werden.") }
        lock.lock(); ptr = p; lock.unlock()
        var handedOver = false
        defer {
            lock.lock(); ptr = nil; lock.unlock()
            if !handedOver { sl_slicer_destroy(p) }
        }
        for o in objects {
            var t = o.transform.flatColumns
            sl_slicer_add_object(p, o.mesh.ptr, &t)
        }
        var cs = settings.cValue
        context.vars.withCString { vars in
            context.layerChange.withCString { lc in
                context.timeLapse.withCString { tl in
                    context.filamentStart.withCString { fs in
                        context.filamentEnd.withCString { fe in
                            context.machineLimits.withCString { lim in
                                var c = sl_gcode_context(vars: vars, layer_change_gcode: lc, time_lapse_gcode: tl,
                                                         filament_start_gcode: fs, filament_end_gcode: fe,
                                                         machine_limits_gcode: lim,
                                                         spaghetti_detector: context.spaghettiDetector ? 1 : 0)
                                sl_slicer_set_gcode_context(p, &c)
                            }
                        }
                    }
                }
            }
        }
        let rc = context.start.withCString { start in
            context.end.withCString { end in
                sl_slicer_run(p, &cs, start, end)
            }
        }
        // Anonyme C-Enums werden in Swift als Int-Konstanten importiert
        if Int(rc) == Int(SL_RUN_OK) {
            handedOver = true
            return SliceResult(ptr: p)
        } else if Int(rc) == Int(SL_RUN_CANCELLED) {
            throw SlicerError.cancelled
        } else {
            let msg = String(cString: sl_slicer_error(p))
            throw SlicerError.slice(msg.isEmpty ? "Slicen fehlgeschlagen." : msg)
        }
    }
}
