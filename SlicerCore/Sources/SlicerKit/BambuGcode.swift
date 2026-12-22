import Foundation
import SlicerEngine

/// Vorlagen und Variablen für die G-Code-Erzeugung eines Druckers
public struct GcodeContext: Sendable {
    public var vars = ""
    public var start = ""
    public var end = ""
    public var layerChange = ""
    public var timeLapse = ""
    public var filamentStart = ""
    public var filamentEnd = ""
    public var filamentChange = ""
    public var machineLimits = ""
    public var spaghettiDetector = false
    public init() {}
}

extension ResolvedProfile {
    /// Alle Profilwerte zusammengeführt (wie Bambu Studio sie für die Vorlagen bereitstellt),
    /// mit den in der App geänderten Werten überschrieben.
    func templateValues(_ s: SliceSettings) -> [String: [String]] {
        var cfg: [String: [String]] = [:]
        for (k, v) in BambuProfiles.shared.projectDefaults {
            if let pv = ProfileValue(any: v) { cfg[k] = pv.values }
        }
        for k in machine.keys { cfg[k] = resolved(machine, k, variantKey: "printer_extruder_variant") }
        for k in process.keys { cfg[k] = resolved(process, k, variantKey: "print_extruder_variant") }
        for k in filament.keys { cfg[k] = resolved(filament, k, variantKey: "filament_extruder_variant") }

        func num(_ d: Double) -> String {
            d == d.rounded() && abs(d) < 1e9 ? String(Int(d)) : String(format: "%g", d)
        }
        let ext = extruder
        let n = extruderCount

        // Werte aus der App
        cfg["nozzle_temperature"] = [num(s.nozzleTemp)]
        cfg["nozzle_temperature_initial_layer"] = [num(s.firstLayerNozzleTemp)]
        cfg["first_layer_temperature"] = [num(s.firstLayerNozzleTemp)]
        cfg[s.bedType.tempKey] = [num(s.bedTemp)]
        cfg[s.bedType.tempKey + "_initial_layer"] = [num(s.firstLayerBedTemp)]
        cfg["bed_temperature"] = [num(s.bedTemp)]
        cfg["bed_temperature_initial_layer"] = [num(s.firstLayerBedTemp)]
        cfg["bed_temperature_initial_layer_single"] = [num(s.firstLayerBedTemp)]
        cfg["curr_bed_type"] = [s.bedType.rawValue]
        cfg["filament_type"] = [s.filamentType]
        cfg["filament_max_volumetric_speed"] = [num(s.maxVolumetricSpeed)]
        cfg["filament_flow_ratio"] = [String(format: "%.3f", s.flowRatio)]
        cfg["filament_density"] = [num(s.filamentDensity)]
        cfg["filament_colour"] = [s.filamentColor]
        cfg["fan_max_speed"] = [num(s.fanSpeed * 100)]
        cfg["fan_min_speed"] = [num(s.fanMinSpeed * 100)]
        cfg["close_fan_the_first_x_layers"] = [String(s.fanStartLayer)]
        cfg["layer_height"] = [num(s.layerHeight)]
        cfg["initial_layer_print_height"] = [num(s.firstLayerHeight)]
        cfg["printer_settings_id"] = [variant.machine]
        cfg["print_settings_id"] = [s.processProfile]
        cfg["filament_settings_id"] = [BambuProfiles.displayName(s.filamentProfile)]
        cfg["printer_model"] = [model.name]

        // Werte, die Bambu Studio beim Slicen berechnet (ein Filament, Hauptextruder)
        var flushTemp = filamentDouble("filament_flush_temp") ?? 0
        if flushTemp <= 0 { flushTemp = filamentDouble("nozzle_temperature_range_high") ?? max(240, s.nozzleTemp) }
        var flushSpeed = filamentDouble("filament_flush_volumetric_speed") ?? 0
        if flushSpeed <= 0 { flushSpeed = s.maxVolumetricSpeed }
        let chamber = (cfg["chamber_temperatures"] ?? ["0"]).compactMap { Double($0) }.max() ?? 0
        let physical = cfg["physical_extruder_map"] ?? (0..<n).map { String($0) }
        let physicalId = physical.indices.contains(ext) ? physical[ext] : "0"
        let exhaust = (filamentDouble("during_print_exhaust_fan_speed") ?? 0) * 255 / 100
        let outerWallVol = min(s.maxVolumetricSpeed, s.speedOuterWall * s.lineWidth * s.layerHeight)
        // erstes Filament je Düse, nach der Nummerierung des Druckers geordnet
        let perExtruder: [String] = (0..<n).map { $0 == physicalMap[ext] ? "0" : "-1" }

        let computed: [String: [String]] = [
            "flush_temperatures": [num(flushTemp)],
            "flush_volumetric_speeds": [num(flushSpeed)],
            "overall_chamber_temperature": [num(chamber)],
            "is_all_bbl_filament": [s.filamentVendor == "Bambu Lab" ? "1" : "0"],
            "hold_chamber_temp_for_flat_print": ["0"],
            "min_vitrification_temperature": [filament("temperature_vitrification") ?? "0"],
            "initial_no_support_filament_id": ["0"], "initial_filament_id": ["0"],
            "initial_extruder": ["0"], "initial_no_support_extruder": ["0"],
            "current_extruder": ["0"], "current_filament_id": ["0"],
            "current_nozzle_id": [String(ext)], "initial_nozzle_id": [String(ext)],
            "initial_no_support_nozzle_id": [String(ext)], "initial_tool": ["0"],
            "nozzle_diameter_at_nozzle_id": cfg["nozzle_diameter"] ?? [s.nozzle],
            "first_non_support_filaments": perExtruder, "first_filaments": perExtruder,
            "filament_map": [String(ext + 1)],
            "initial_no_support_hotend": ["-1"],
            "most_used_physical_extruder_id": [physicalId], "curr_physical_extruder_id": [physicalId],
            "enable_prime_tower": ["0"], // Lamina druckt keinen Reinigungsturm
            "spiral_mode": ["0"], "timelapse_type": ["0"], "has_timelapse_safe_pos": ["0"],
            "timelapse_inline_photo": ["0"], "timelapse_pos_x": ["0"], "timelapse_pos_y": ["0"],
            "farthest_point_timelapse_enabled": [machine("farthest_point_timelapse") ?? "0"],
            "max_additional_fan": [filament("additional_cooling_fan_speed") ?? "0"],
            "outer_wall_volumetric_speed": [num(outerWallVol)],
            "wipe_tower_center_pos_valid": ["0"], "in_head_wrap_detect_zone": ["0"], "clear_to_x0": ["0"],
            "long_retraction_when_cut": ["0"], "long_retraction_when_ec": ["0"],
            "has_tpu_in_first_layer": [s.filamentType == "TPU" ? "1" : "0"],
            "during_print_exhaust_fan_speed_num": [String(Int(exhaust.rounded()))],
        ]
        cfg.merge(computed) { _, new in new }
        return cfg
    }

    /// Vorlagen und Variablen für den Slice-Kern
    public func gcodeContext(for s: SliceSettings) -> GcodeContext { gcodeContext(for: [s]) }

    /// Mehrere Filamente: das erste liefert Drucker- und Prozesswerte
    func gcodeContext(for all: [SliceSettings]) -> GcodeContext {
        var c = GcodeContext()
        guard let s = all.first else { return c }
        var lines: [String] = []
        for (k, v) in templateValues(all) {
            if v.contains(where: { $0.contains("\n") || $0.contains("\t") }) { continue }
            lines.append(k + "\t" + v.joined(separator: "\u{1F}"))
        }
        c.vars = lines.joined(separator: "\n")
        c.start = s.startGcodeOverride ?? startTemplate
        c.end = s.endGcodeOverride ?? endTemplate
        c.layerChange = layerChangeTemplate
        c.timeLapse = timeLapseTemplate
        c.filamentStart = filamentStartTemplate
        // Werkzeugwechsler (P3C, H3C): Bambu Studio ordnet das virtuelle Werkzeug 0 automatisch zu
        if machine("handle_hotend_as_extruder") == "1" { c.filamentStart += "\n;VT0 H-1" }
        c.filamentEnd = filamentEndTemplate
        c.filamentChange = changeFilamentTemplate
        c.machineLimits = machineLimitsGcode
        c.spaghettiDetector = model.hasSpaghettiDetector
        return c
    }

    /// Inhalt von Metadata/project_settings.config: vollständiger Satz wie aus Bambu Studio
    public func projectSettingsJSON(for s: SliceSettings) -> String? {
        var j = BambuProfiles.shared.projectDefaults
        for (k, v) in machine { j[k] = v.jsonObject }
        for (k, v) in process { j[k] = v.jsonObject }
        for (k, v) in filament { j[k] = v.jsonObject }

        // Listen je Extruder bei Druckern mit einer Düse kürzen
        if extruderCount == 1 {
            for k in ["extruder_ams_count", "extruder_nozzle_count", "extruder_nozzle_diameter", "extruder_nozzle_slot",
                      "extruder_nozzle_stats", "extruder_nozzle_stats_new", "extruder_nozzle_volume_type",
                      "flush_multiplier", "flush_multiplier_fast", "flush_volumes_matrix", "flush_volumes_vector",
                      "nozzle_volume_type", "wipe_tower_x", "wipe_tower_y"] {
                if let a = j[k] as? [Any], let f = a.first, machine[k] == nil { j[k] = [f] }
            }
        }
        func num(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(format: "%g", d) }
        // Listenwerte in allen Varianten überschreiben
        func setAll(_ key: String, _ value: String) {
            if let a = j[key] as? [Any] { j[key] = Array(repeating: value, count: max(1, a.count)) } else { j[key] = [value] }
        }
        j["name"] = "project_settings"
        j["from"] = "project"
        j["printer_settings_id"] = variant.machine
        j["print_settings_id"] = s.processProfile
        j["filament_settings_id"] = [BambuProfiles.displayName(s.filamentProfile)]
        j["filament_ids"] = [s.filamentTrayId]
        j["filament_colour"] = [s.filamentColor]
        j["filament_type"] = [s.filamentType]
        j["filament_map"] = [String(extruder + 1)]
        j["curr_bed_type"] = s.bedType.rawValue
        j["layer_height"] = num(s.layerHeight)
        j["initial_layer_print_height"] = num(s.firstLayerHeight)
        j["wall_loops"] = String(s.wallCount)
        j["top_shell_layers"] = String(s.topLayers)
        j["bottom_shell_layers"] = String(s.bottomLayers)
        j["sparse_infill_density"] = "\(Int((s.infillDensity * 100).rounded()))%"
        j["enable_support"] = s.supportEnabled ? "1" : "0"
        j["brim_width"] = num(s.brimWidth)
        j["skirt_loops"] = String(s.skirtLoops)
        setAll("nozzle_temperature", num(s.nozzleTemp))
        setAll("nozzle_temperature_initial_layer", num(s.firstLayerNozzleTemp))
        setAll(s.bedType.tempKey, num(s.bedTemp))
        setAll(s.bedType.tempKey + "_initial_layer", num(s.firstLayerBedTemp))
        setAll("filament_max_volumetric_speed", num(s.maxVolumetricSpeed))
        setAll("filament_flow_ratio", String(format: "%.3f", s.flowRatio))
        if let o = s.startGcodeOverride { j["machine_start_gcode"] = o }
        if let o = s.endGcodeOverride { j["machine_end_gcode"] = o }
        j["different_settings_to_system"] = ["", "", ""]
        guard let data = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }
}

extension SliceSettings {
    /// Prüft die Start-/End-Vorlage mit Beispielwerten. Gibt eine Fehlermeldung oder nil zurück.
    public func validateGcodeTemplates() -> String? {
        guard let r = resolvedProfile else { return nil }
        let ctx = r.gcodeContext(for: self)
        var vars = ctx.vars
        // Werte, die erst beim Slicen feststehen
        vars += "\nfirst_layer_print_min\t100\u{1F}100\nfirst_layer_print_max\t150\u{1F}150"
        vars += "\nfirst_layer_print_size\t50\u{1F}50\nfirst_layer_center_no_wipe_tower\t125\u{1F}125"
        vars += "\nmax_layer_z\t20\nmax_print_z\t20\nlayer_num\t0\nlayer_z\t0.2\ntotal_layer_count\t100"
        for (title, tpl) in [("Start-G-Code", ctx.start), ("End-G-Code", ctx.end)] {
            if let e = TemplateEngine.expand(tpl, vars: vars).error { return "\(title): \(e)" }
        }
        return nil
    }
}

/// Zugriff auf die Vorlagen-Auswertung des Slice-Kerns
public enum TemplateEngine {
    public static func expand(_ template: String, vars: String) -> (output: String?, error: String?) {
        var out: UnsafeMutablePointer<CChar>?
        var err = [CChar](repeating: 0, count: 512)
        let errCap = err.count
        let rc = template.withCString { t in
            vars.withCString { v in
                sl_template_expand(t, v, &out, &err, errCap)
            }
        }
        if rc != 0 { return (nil, String(cString: err)) }
        defer { sl_free(out) }
        return (out.map { String(cString: $0) } ?? "", nil)
    }
}

