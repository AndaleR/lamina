import Foundation
import simd
import SlicerEngine

/// Ein Objekt auf dem Bett: Mesh + Transformation in Bett-Koordinaten (mm, Z nach oben).
public struct SliceObject: Sendable {
    public let mesh: MeshModel
    public let transform: simd_double4x4
    /// Filament je Farbe des Modells (0 = Hauptfilament, danach SliceSettings.extraFilaments)
    public let filaments: [Int]
    public init(mesh: MeshModel, transform: simd_double4x4, filaments: [Int] = [0]) {
        self.mesh = mesh
        self.transform = transform
        self.filaments = filaments.isEmpty ? [0] : filaments
    }
}

/// Die erste Schicht braucht ein anderes Filament als das erste im Plan
private struct OtherFirstFilament: Error { let position: Int }

public enum PathKind: Int, CaseIterable, Sendable {
    case outerWall = 0, innerWall, solidInfill, sparseInfill, support, supportInterface, skirtBrim, primeTower, overhang, bridge,
         gapFill, topSurface, ironing

    public var title: String {
        switch self {
        case .outerWall: return "Außenwand"
        case .innerWall: return "Innenwand"
        case .solidInfill: return "Massive Fläche"
        case .sparseInfill: return "Infill"
        case .support: return "Stütze"
        case .supportInterface: return "Stützen-Kontakt"
        case .skirtBrim: return "Skirt/Brim"
        case .primeTower: return "Reinigungsturm"
        case .overhang: return "Überhang"
        case .bridge: return "Brücke"
        case .gapFill: return "Lückenfüllung"
        case .topSurface: return "Oberseite"
        case .ironing: return "Bügeln"
        }
    }
}

/// Ein Werkzeugweg für die Vorschau
public struct PreviewPath: Sendable {
    public let kind: PathKind
    public let closed: Bool
    /// Position in FilamentPlan.used
    public let filament: Int
    /// Bahnbreite in mm
    public let width: Float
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
    /// Verwendete Filamente (beim Slicen festgelegt)
    public let plan: FilamentPlan
    /// Verbrauch je Filament aus `plan`, einschließlich Spülen
    public let usedGrams: [Double]
    public let usedMeters: [Double]
    /// Davon beim Filamentwechsel gespült
    public let flushGrams: Double
    public let filamentChanges: Int

    fileprivate init(ptr: OpaquePointer, plan: FilamentPlan) {
        self.ptr = ptr
        self.plan = plan
        let n = Int(sl_result_filament_count(ptr))
        usedGrams = (0..<n).map { sl_result_filament_used_g(ptr, Int32($0)) }
        usedMeters = (0..<n).map { sl_result_filament_used_mm(ptr, Int32($0)) / 1000 }
        flushGrams = sl_result_flush_g(ptr)
        filamentChanges = Int(sl_result_filament_changes(ptr))
        layerCount = Int(sl_result_layer_count(ptr))
        printTime = sl_result_print_time(ptr)
        filamentMeters = sl_result_filament_mm(ptr) / 1000
        filamentGrams = sl_result_filament_g(ptr)
        warnings = String(cString: sl_slicer_warnings(ptr))
            .split(separator: "\n").map(String.init) + plan.warnings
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
        public init(plan: FilamentPlan) {
            let all = plan.used.map(\.settings)
            let s = all[0] // ein Plan enthält immer mindestens ein Filament
            filamentType = s.filamentType
            filamentColor = s.filamentColor
            filamentTrayId = s.filamentTrayId
            nozzleDiameter = s.nozzleDiameter
            supportUsed = s.supportEnabled
            bedType = s.bedType.packageCode
            if let r = s.resolvedProfile {
                printerModelId = r.model.modelId
                dualNozzle = r.extruderCount > 1
                projectSettingsJSON = r.projectSettingsJSON(for: all)
            }
        }
    }

    /// Verpackt den G-Code als .gcode.3mf (Druckauftrag im Bambu-Format).
    public func gcode3MF(_ o: PackageOptions) throws -> (data: Data, md5: String) {
        var out: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        var md5 = [CChar](repeating: 0, count: 33)
        let layers = layerCount
        // Angaben je Filament; die C-Texte leben bis nach dem Aufruf
        var texts: [UnsafeMutablePointer<CChar>?] = []
        defer { texts.forEach { free($0) } }
        func text(_ s: String) -> UnsafePointer<CChar>? {
            let p = strdup(s)
            texts.append(p)
            return p.map { UnsafePointer($0) }
        }
        var fils: [sl_package_filament] = []
        var masks: [UInt32] = []
        if plan.isMulti {
            for (i, u) in plan.used.enumerated() {
                fils.append(sl_package_filament(type: text(u.settings.filamentType), color: text(u.settings.filamentColor),
                                                tray_id: text(u.settings.filamentTrayId),
                                                used_m: usedMeters.indices.contains(i) ? usedMeters[i] : 0,
                                                used_g: usedGrams.indices.contains(i) ? usedGrams[i] : 0,
                                                nozzle: Int32(u.settings.resolvedProfile?.packageNozzle ?? 0)))
            }
            masks = (0..<layers).map { sl_result_layer_filament_mask(ptr, Int32($0)) }
        }
        var seqCount = 0
        let seq = sl_result_filament_sequence(ptr, &seqCount)
        let rc: Int32 = o.filamentType.withCString { ft in
            o.filamentColor.withCString { color in
                o.printerModelId.withCString { pmid in
                    o.filamentTrayId.withCString { tray in
                        (o.projectSettingsJSON ?? "").withCString { ps in
                          o.bedType.withCString { bed in
                            o.objectName.withCString { objName in
                            return LaminaInfo.version.withCString { ver in
                            fils.withUnsafeBufferPointer { filBuf in
                            masks.withUnsafeBufferPointer { maskBuf in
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
                                bed_type: bed, object_name: objName,
                                filaments: filBuf.baseAddress, filament_count: Int32(filBuf.count),
                                layer_masks: maskBuf.baseAddress,
                                filament_sequence: seq, filament_sequence_count: seqCount,
                                nozzle: Int32(plan.used.first?.settings.resolvedProfile?.packageNozzle ?? 0),
                                app_version: ver)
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
                                      closed: pi.closed != 0, filament: Int(pi.filament), width: pi.width, points: p))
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
    /// colorChanges: ab einer Höhe mit einem anderen Filament weiterdrucken.
    public func run(objects: [SliceObject], settings: SliceSettings,
                    colorChanges: [ColorChange] = []) async throws -> SliceResult {
        try await Task.detached(priority: .userInitiated) { [self] in
            let height = objects.map { $0.mesh.bounds(transformedBy: $0.transform).max.z }.max() ?? 0
            var plan = FilamentPlan(settings: settings, objectFilaments: objects.map(\.filaments),
                                    changes: colorChanges, height: height)
            do {
                return try self.runBlocking(objects: objects, plan: plan)
            } catch let e as OtherFirstFilament {
                // Welche Farbe unten liegt, weiß erst der Kern: mit ihr beginnen
                plan = FilamentPlan(settings: settings, objectFilaments: objects.map(\.filaments), changes: colorChanges,
                                    height: height, first: plan.used[e.position].index)
                do {
                    return try self.runBlocking(objects: objects, plan: plan)
                } catch is OtherFirstFilament {
                    throw SlicerError.slice("Die Farben der ersten Schicht konnten nicht bestimmt werden.")
                }
            }
        }.value
    }

    private func runBlocking(objects: [SliceObject], plan: FilamentPlan) throws -> SliceResult {
        let all = plan.used.map(\.settings)
        guard let settings = all.first else { throw SlicerError.slice("Kein Filament gewählt.") }
        let profile = settings.resolvedProfile
        let context = profile?.gcodeContext(for: all) ?? GcodeContext()
        guard let p = sl_slicer_create() else { throw SlicerError.slice("Speicher konnte nicht reserviert werden.") }
        lock.lock(); ptr = p; lock.unlock()
        var handedOver = false
        defer {
            lock.lock(); ptr = nil; lock.unlock()
            if !handedOver { sl_slicer_destroy(p) }
        }
        for (i, o) in objects.enumerated() {
            var t = o.transform.flatColumns
            sl_slicer_add_object(p, o.mesh.ptr, &t)
            let map = plan.objectFilaments[i].map { Int32($0) }
            sl_slicer_set_last_object_filaments(p, map, Int32(map.count))
        }
        if plan.isMulti {
            guard let profile, settings.supportsMulticolor, !context.filamentChange.isEmpty else {
                throw SlicerError.slice("Mehrfarbiger Druck wird für dieses Druckermodell noch nicht unterstützt.")
            }
            var texts: [UnsafeMutablePointer<CChar>?] = []
            defer { texts.forEach { free($0) } }
            func text(_ s: String) -> UnsafePointer<CChar>? {
                let c = strdup(s)
                texts.append(c)
                return c.map { UnsafePointer($0) }
            }
            let values = all.map(\.cValue)
            var list: [sl_filament] = all.map { s in
                let r = s.resolvedProfile ?? profile
                var f = sl_filament()
                f.nozzle_temp = s.nozzleTemp; f.first_layer_nozzle_temp = s.firstLayerNozzleTemp
                f.density = s.filamentDensity; f.max_volumetric_speed = s.maxVolumetricSpeed
                f.flow_ratio = s.flowRatio
                f.fan_start_layer = Int32(s.fanStartLayer); f.fan_speed = s.fanSpeed
                f.fan_min_speed = s.fanMinSpeed; f.fan_cooling_layer_time = s.fanCoolingLayerTime
                f.min_layer_time = s.minLayerTime; f.min_print_speed = s.minPrintSpeed
                f.retract_length_toolchange = r.toolchangeRetraction
                f.change_time_s = profile.filamentChangeTime
                f.start_gcode = text(r.filamentStartTemplate)
                f.end_gcode = text(r.filamentEndTemplate)
                f.nozzle = Int32(r.packageNozzle)
                f.nozzle_id = r.extruderCount > 1 ? Int32(r.physicalMap[r.extruder]) : -1
                let reach = r.nozzleReach
                f.min_x = reach.minX; f.max_x = reach.maxX; f.max_z = reach.maxZ
                f.prime_mm3 = r.filamentDouble("filament_prime_volume") ?? 30
                f.preheat_delta = r.filamentDouble("filament_preheat_temperature_delta") ?? 10
                f.switch_time_s = profile.machineDouble("machine_switch_extruder_time") ?? 5
                return f
            }
            let flush = profile.flushMatrix(all)
            sl_slicer_set_prime_tower(p, settings.primeTower ? 1 : 0)
            // Die Druckwerte werden im Kern kopiert
            values.withUnsafeBufferPointer { buf in
                for i in list.indices { list[i].settings = buf.baseAddress.map { $0 + i } }
                context.filamentChange.withCString { sl_slicer_set_filaments(p, list, Int32(list.count), flush, $0) }
            }
            for c in plan.changes { sl_slicer_add_color_change(p, c.z, Int32(c.filament)) }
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
            return SliceResult(ptr: p, plan: plan)
        } else if Int(rc) == Int(SL_RUN_CANCELLED) {
            throw SlicerError.cancelled
        } else if Int(rc) == Int(SL_RUN_OTHER_FIRST) {
            throw OtherFirstFilament(position: min(plan.used.count - 1, Int(sl_slicer_first_filament(p))))
        } else {
            let msg = String(cString: sl_slicer_error(p))
            throw SlicerError.slice(msg.isEmpty ? "Slicen fehlgeschlagen." : msg)
        }
    }
}
