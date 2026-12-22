import Foundation
import SlicerEngine

public enum InfillPattern: Int, Codable, CaseIterable, Identifiable, Sendable {
    case grid = 0, lines = 1, triangles = 2, honeycomb = 3, gyroid = 4, cubic = 5, concentric = 6
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .grid: return "Gitter"
        case .lines: return "Linien"
        case .triangles: return "Dreiecke"
        case .honeycomb: return "Wabe"
        case .gyroid: return "Gyroid"
        case .cubic: return "Kubisch"
        case .concentric: return "Konzentrisch"
        }
    }
}

/// Wo jede Wandlinie beginnt und endet
public enum SeamPosition: Int, Codable, CaseIterable, Identifiable, Sendable {
    case nearest = 0, aligned = 1, rear = 2, random = 3
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .nearest: return "Kürzester Weg"
        case .aligned: return "Ausgerichtet"
        case .rear: return "Hinten"
        case .random: return "Verteilt"
        }
    }
}

/// Alle Einstellungen eines Slice-Vorgangs. Codable für die Speicherung.
/// Drucker, Prozess und Filament kommen aus den Bambu-Profilen; die Zahlenwerte
/// darunter sind die (änderbaren) Werte daraus.
public struct SliceSettings: Codable, Equatable, Sendable {
    // Profilauswahl
    public var printerModel = "Bambu Lab X2D"
    public var nozzle = "0.4"
    public var processProfile = "0.20mm Standard @BBL X2D"
    public var filamentProfile = "Bambu PLA Basic @BBL X2D 0.4 nozzle"
    public var bedType = BedType.texturedPEI

    // Drucker
    public var bedOriginX = 0.0, bedOriginY = 0.0
    public var bedSizeX = 256.0, bedSizeY = 256.0, maxHeight = 260.0
    public var nozzleDiameter = 0.4, filamentDiameter = 1.75, filamentDensity = 1.26

    // Qualität
    public var layerHeight = 0.2, firstLayerHeight = 0.2
    public var lineWidth = 0.45, firstLayerLineWidth = 0.5
    public var wallCount = 2, topLayers = 5, bottomLayers = 3

    // Infill
    public var infillDensity = 0.15
    public var infillPattern = InfillPattern.grid

    // Stützen
    public var supportEnabled = false
    /// Äste, die sich verzweigen, statt gerader Säulen
    public var supportTree = false
    public var supportBuildplateOnly = false
    public var supportThresholdAngle = 30.0
    public var supportXYDistance = 0.35
    public var supportZGapLayers = 1
    public var supportDensity = 0.15
    public var supportInterfaceLayers = 2

    // Haftung
    public var brimWidth = 0.0
    public var skirtLoops = 0
    public var skirtDistance = 2.0

    // Filament
    public var filamentType = "PLA"
    public var filamentVendor = "Bambu Lab"
    public var filamentColor = "#000000"
    public var filamentTrayId = "GFA00"
    public var nozzleTemp = 220.0, firstLayerNozzleTemp = 220.0
    public var bedTemp = 55.0, firstLayerBedTemp = 55.0
    public var fanStartLayer = 1
    public var fanSpeed = 1.0
    public var fanMinSpeed = 1.0
    public var fanCoolingLayerTime = 100.0
    public var minLayerTime = 4.0
    public var minPrintSpeed = 20.0
    public var maxVolumetricSpeed = 21.0
    public var flowRatio = 0.98

    /// Weitere Filamente für mehrfarbige Drucke
    public var extraFilaments: [ExtraFilament] = []
    /// Düse des Hauptfilaments bei Druckern mit zwei Düsen; nil = Hauptdüse
    public var filamentNozzle: Int?
    /// Reinigungsturm bei mehreren Filamenten (mit zwei Düsen immer)
    public var primeTower = false

    // Geschwindigkeiten (mm/s)
    public var speedOuterWall = 200.0, speedInnerWall = 300.0
    public var speedSparseInfill = 270.0, speedSolidInfill = 250.0
    public var speedSupport = 150.0, speedFirstLayer = 50.0, speedTravel = 500.0

    // Brücken, Überhänge, erste Schicht
    public var bridgeSpeed = 50.0
    /// Überstehende Wände langsamer drucken (Stufen aus dem Profil)
    public var overhangSlowdown = true
    /// Einrücken der ersten Schicht gegen den „Elefantenfuß“ (mm)
    public var elephantFoot = 0.15

    // Feinheiten
    /// Dünne Wände und schmale Lücken mit angepasster Bahnbreite drucken
    public var thinFeatures = true
    public var seamPosition = SeamPosition.aligned
    /// Oberseiten nach dem Drucken mit der heißen Düse glätten
    public var ironing = false
    public var speedTopSurface = 200.0
    /// Löcher rundum so viel größer schneiden (mm)
    public var holeOffset = 0.0

    // Beschleunigungen (mm/s², 0 = Standardwert)
    public var accelDefault = 10000.0, accelOuterWall = 5000.0, accelInnerWall = 0.0
    public var accelSparseInfill = 0.0, accelTravel = 10000.0, accelFirstLayer = 500.0

    // Retraction
    public var retractLength = 0.8, retractSpeed = 30.0, retractMinTravel = 1.0, zHop = 0.4
    public var wipeDistance = 2.0

    // Eigener Start-/End-G-Code (nil = Vorlage des Druckerprofils)
    public var startGcodeOverride: String?
    public var endGcodeOverride: String?

    public init() {}

    /// Ausgangseinstellungen für ein Druckermodell mit Standardprofilen
    public static func standard(printer: String = "Bambu Lab X2D", nozzle: String = "0.4") -> SliceSettings {
        var s = SliceSettings()
        s.selectPrinter(printer, nozzle: nozzle, keepFilament: false)
        return s
    }

    // Tolerant: fehlende oder unlesbare Schlüssel (z. B. nach App-Updates) bekommen Standardwerte.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d<T: Decodable>(_ k: CodingKeys, _ cur: T) -> T {
            (try? c.decode(T.self, forKey: k)) ?? cur
        }
        var s = SliceSettings()
        s.printerModel = d(.printerModel, s.printerModel); s.nozzle = d(.nozzle, s.nozzle)
        s.processProfile = d(.processProfile, s.processProfile)
        s.filamentProfile = d(.filamentProfile, s.filamentProfile)
        s.bedType = d(.bedType, s.bedType)
        s.bedOriginX = d(.bedOriginX, s.bedOriginX); s.bedOriginY = d(.bedOriginY, s.bedOriginY)
        s.bedSizeX = d(.bedSizeX, s.bedSizeX); s.bedSizeY = d(.bedSizeY, s.bedSizeY)
        s.maxHeight = d(.maxHeight, s.maxHeight)
        s.nozzleDiameter = d(.nozzleDiameter, s.nozzleDiameter)
        s.filamentDiameter = d(.filamentDiameter, s.filamentDiameter)
        s.filamentDensity = d(.filamentDensity, s.filamentDensity)
        s.layerHeight = d(.layerHeight, s.layerHeight); s.firstLayerHeight = d(.firstLayerHeight, s.firstLayerHeight)
        s.lineWidth = d(.lineWidth, s.lineWidth); s.firstLayerLineWidth = d(.firstLayerLineWidth, s.firstLayerLineWidth)
        s.wallCount = d(.wallCount, s.wallCount); s.topLayers = d(.topLayers, s.topLayers)
        s.bottomLayers = d(.bottomLayers, s.bottomLayers)
        s.infillDensity = d(.infillDensity, s.infillDensity); s.infillPattern = d(.infillPattern, s.infillPattern)
        s.supportEnabled = d(.supportEnabled, s.supportEnabled)
        s.supportBuildplateOnly = d(.supportBuildplateOnly, s.supportBuildplateOnly)
        s.supportThresholdAngle = d(.supportThresholdAngle, s.supportThresholdAngle)
        s.supportXYDistance = d(.supportXYDistance, s.supportXYDistance)
        s.supportZGapLayers = d(.supportZGapLayers, s.supportZGapLayers)
        s.supportDensity = d(.supportDensity, s.supportDensity)
        s.supportInterfaceLayers = d(.supportInterfaceLayers, s.supportInterfaceLayers)
        s.brimWidth = d(.brimWidth, s.brimWidth); s.skirtLoops = d(.skirtLoops, s.skirtLoops)
        s.skirtDistance = d(.skirtDistance, s.skirtDistance)
        s.filamentType = d(.filamentType, s.filamentType); s.filamentVendor = d(.filamentVendor, s.filamentVendor)
        s.filamentColor = d(.filamentColor, s.filamentColor); s.filamentTrayId = d(.filamentTrayId, s.filamentTrayId)
        s.nozzleTemp = d(.nozzleTemp, s.nozzleTemp); s.firstLayerNozzleTemp = d(.firstLayerNozzleTemp, s.firstLayerNozzleTemp)
        s.bedTemp = d(.bedTemp, s.bedTemp); s.firstLayerBedTemp = d(.firstLayerBedTemp, s.firstLayerBedTemp)
        s.fanStartLayer = d(.fanStartLayer, s.fanStartLayer); s.fanSpeed = d(.fanSpeed, s.fanSpeed)
        s.fanMinSpeed = d(.fanMinSpeed, s.fanMinSpeed); s.fanCoolingLayerTime = d(.fanCoolingLayerTime, s.fanCoolingLayerTime)
        s.minLayerTime = d(.minLayerTime, s.minLayerTime); s.minPrintSpeed = d(.minPrintSpeed, s.minPrintSpeed)
        s.maxVolumetricSpeed = d(.maxVolumetricSpeed, s.maxVolumetricSpeed); s.flowRatio = d(.flowRatio, s.flowRatio)
        s.extraFilaments = d(.extraFilaments, s.extraFilaments)
        s.filamentNozzle = d(.filamentNozzle, s.filamentNozzle); s.primeTower = d(.primeTower, s.primeTower)
        s.speedOuterWall = d(.speedOuterWall, s.speedOuterWall); s.speedInnerWall = d(.speedInnerWall, s.speedInnerWall)
        s.speedSparseInfill = d(.speedSparseInfill, s.speedSparseInfill)
        s.speedSolidInfill = d(.speedSolidInfill, s.speedSolidInfill)
        s.speedSupport = d(.speedSupport, s.speedSupport); s.speedFirstLayer = d(.speedFirstLayer, s.speedFirstLayer)
        s.speedTravel = d(.speedTravel, s.speedTravel)
        s.accelDefault = d(.accelDefault, s.accelDefault); s.accelOuterWall = d(.accelOuterWall, s.accelOuterWall)
        s.accelInnerWall = d(.accelInnerWall, s.accelInnerWall); s.accelSparseInfill = d(.accelSparseInfill, s.accelSparseInfill)
        s.accelTravel = d(.accelTravel, s.accelTravel); s.accelFirstLayer = d(.accelFirstLayer, s.accelFirstLayer)
        s.retractLength = d(.retractLength, s.retractLength); s.retractSpeed = d(.retractSpeed, s.retractSpeed)
        s.retractMinTravel = d(.retractMinTravel, s.retractMinTravel); s.zHop = d(.zHop, s.zHop)
        s.wipeDistance = d(.wipeDistance, s.wipeDistance)
        s.startGcodeOverride = d(.startGcodeOverride, s.startGcodeOverride)
        s.endGcodeOverride = d(.endGcodeOverride, s.endGcodeOverride)
        s.bridgeSpeed = d(.bridgeSpeed, s.bridgeSpeed); s.overhangSlowdown = d(.overhangSlowdown, s.overhangSlowdown)
        s.elephantFoot = d(.elephantFoot, s.elephantFoot)
        s.supportTree = d(.supportTree, s.supportTree); s.thinFeatures = d(.thinFeatures, s.thinFeatures)
        s.seamPosition = d(.seamPosition, s.seamPosition); s.ironing = d(.ironing, s.ironing)
        s.speedTopSurface = d(.speedTopSurface, s.speedTopSurface); s.holeOffset = d(.holeOffset, s.holeOffset)
        // Vor Build 15 gespeichert
        if !c.contains(.seamPosition), let r = s.resolvedProfile { s.applySurfaceValues(r) }
        // Vor Build 14 gespeichert: Werte aus den gewählten Profilen nachtragen
        if !c.contains(.bridgeSpeed), let r = s.resolvedProfile { s.applySpanValues(r) }
        self = s
    }

    /// Werte für Brücken, Überhänge und erste Schicht aus dem Prozess- und Filamentprofil
    private mutating func applySpanValues(_ r: ResolvedProfile) {
        applyBridgeSpeed(r)
        overhangSlowdown = (r.process("enable_overhang_speed") ?? "1") != "0"
        elephantFoot = r.processDouble("elefant_foot_compensation") ?? elephantFoot
    }

    /// Naht, Oberseite und Lochausgleich aus dem Prozessprofil
    private mutating func applySurfaceValues(_ r: ResolvedProfile) {
        switch r.process("seam_position") ?? "aligned" {
        case "nearest": seamPosition = .nearest
        case "back": seamPosition = .rear
        case "random": seamPosition = .random
        default: seamPosition = .aligned
        }
        ironing = (r.process("ironing_type") ?? "no ironing") != "no ironing"
        speedTopSurface = r.processDouble("top_surface_speed") ?? speedSolidInfill
        // Einen selbst ermittelten Wert nicht mit der 0 der Profile überschreiben
        if let v = r.processDouble("xy_hole_compensation"), v != 0 { holeOffset = v }
    }

    /// Manche Filamente bringen eigene Geschwindigkeiten für Brücken und Überhänge mit
    private static func filamentRulesSpans(_ r: ResolvedProfile) -> Bool {
        r.filament("override_process_overhang_speed") == "1"
    }

    private mutating func applyBridgeSpeed(_ r: ResolvedProfile) {
        let own = Self.filamentRulesSpans(r) ? r.filamentDouble("filament_bridge_speed") : nil
        bridgeSpeed = own ?? r.processDouble("bridge_speed") ?? bridgeSpeed
    }

    // MARK: Profile

    public var resolvedProfile: ResolvedProfile? {
        ResolvedProfile(model: printerModel, nozzle: nozzle, process: processProfile, filament: filamentProfile,
                        nozzleIndex: filamentNozzle)
    }

    public var printerModelInfo: BambuPrinterModel? { BambuProfiles.shared.model(named: printerModel) }

    /// „Bambu Lab X2D 0.4 nozzle“
    public var printerSettingsId: String { printerModelInfo?.variant(nozzle)?.machine ?? "\(printerModel) \(nozzle) nozzle" }

    /// Filamentprofil ohne Drucker-Zusatz, z. B. „Bambu PLA Basic“
    public var filamentTitle: String { BambuProfiles.title(filamentProfile) }

    /// Herkunft des Filamentprofils (Bambu Studio, OrcaSlicer oder eigenes)
    public var filamentSource: FilamentChoice.Source { BambuProfiles.source(filamentProfile) }

    /// Prozessprofil ohne Drucker-Zusatz, z. B. „0.20mm Standard“
    public var processTitle: String { processProfile.components(separatedBy: " @").first ?? processProfile }

    /// Wechselt Drucker und/oder Düse und übernimmt dessen Standardprofile.
    /// Ein Filament gleichen Namens bleibt erhalten, wenn es für den neuen Drucker existiert.
    public mutating func selectPrinter(_ model: String, nozzle: String? = nil, keepFilament: Bool = true) {
        let profiles = BambuProfiles.shared
        guard let m = profiles.model(named: model) else { return }
        let wanted = nozzle ?? self.nozzle
        guard let v = m.variant(wanted) else { return }
        let oldFilament = filamentTitle
        let oldFilamentKey = filamentProfile
        let oldProcessTitle = processTitle
        let printerChanged = printerModel != m.name
        printerModel = m.name
        self.nozzle = v.nozzle
        if printerChanged { filamentNozzle = nil }
        if !m.supports(bedType) { bedType = BedType(rawValue: m.defaultBedType) ?? .texturedPEI }

        guard let r = ResolvedProfile(model: m.name, nozzle: v.nozzle, process: v.defaultProcess,
                                      filament: v.defaultFilament) else { return }
        let area = r.printableArea
        bedOriginX = area.min.x; bedOriginY = area.min.y
        bedSizeX = area.max.x - area.min.x; bedSizeY = area.max.y - area.min.y
        maxHeight = r.printableHeight
        nozzleDiameter = Double(v.nozzle) ?? 0.4
        retractLength = r.machineDouble("retraction_length") ?? retractLength
        retractSpeed = r.machineDouble("retraction_speed") ?? retractSpeed
        retractMinTravel = r.machineDouble("retraction_minimum_travel") ?? retractMinTravel
        zHop = r.machineDouble("z_hop") ?? zHop
        wipeDistance = r.machine("wipe") == "1" ? (r.machineDouble("wipe_distance") ?? 2) : 0

        // gleichnamigen Prozess bevorzugen (z. B. „0.20mm Standard“)
        let proc = v.processes.first { ($0.components(separatedBy: " @").first ?? "") == oldProcessTitle }
        applyProcess(proc ?? v.defaultProcess)

        var sameFilament: String?
        if keepFilament {
            if profiles.isFilament(oldFilamentKey, availableIn: v) {
                sameFilament = oldFilamentKey
            } else {
                sameFilament = v.filaments.first { BambuProfiles.title($0) == oldFilament }
            }
        }
        let pla = v.filaments.first { $0.hasPrefix("Bambu PLA Basic") }
        applyFilament(sameFilament ?? pla ?? v.defaultFilament)

        // weitere Filamente auf Profile des neuen Druckers umstellen
        extraFilaments = extraFilaments.map { old in
            var e = old
            if !profiles.isFilament(e.profile, availableIn: v) {
                e.profile = v.filaments.first { BambuProfiles.title($0) == old.title } ?? pla ?? v.defaultFilament
            }
            if printerChanged { e.tray = nil; e.nozzle = nil }
            return e
        }
    }

    /// Übernimmt Qualität, Wände, Infill und Geschwindigkeiten eines Prozessprofils.
    public mutating func applyProcess(_ name: String) {
        processProfile = name
        guard let r = resolvedProfile else { return }
        let nd = nozzleDiameter
        func width(_ key: String) -> Double? {
            guard let s = r.process(key) else { return nil }
            if s.hasSuffix("%"), let p = parseNumber(s) { return nd * p / 100 }
            return parseNumber(s).flatMap { $0 > 0 ? $0 : nil }
        }
        layerHeight = r.processDouble("layer_height") ?? layerHeight
        firstLayerHeight = r.processDouble("initial_layer_print_height") ?? firstLayerHeight
        lineWidth = width("inner_wall_line_width") ?? width("line_width") ?? lineWidth
        firstLayerLineWidth = width("initial_layer_line_width") ?? firstLayerLineWidth
        if let w = r.processDouble("wall_loops") { wallCount = Int(w) }
        if let t = r.processDouble("top_shell_layers") { topLayers = Int(t) }
        if let b = r.processDouble("bottom_shell_layers") { bottomLayers = Int(b) }
        if let d = r.processDouble("sparse_infill_density") { infillDensity = d / 100 }
        switch r.process("sparse_infill_pattern") ?? "" {
        case "line", "zig-zag", "rectilinear", "alignedrectilinear": infillPattern = .lines
        case "triangles", "tri-hexagon", "stars": infillPattern = .triangles
        case "honeycomb", "3dhoneycomb": infillPattern = .honeycomb
        case "gyroid": infillPattern = .gyroid
        case "cubic", "adaptivecubic", "supportcubic", "lightning": infillPattern = .cubic
        case "concentric": infillPattern = .concentric
        default: infillPattern = .grid
        }
        speedOuterWall = r.processDouble("outer_wall_speed") ?? speedOuterWall
        speedInnerWall = r.processDouble("inner_wall_speed") ?? speedInnerWall
        speedSparseInfill = r.processDouble("sparse_infill_speed") ?? speedSparseInfill
        speedSolidInfill = r.processDouble("internal_solid_infill_speed") ?? speedSolidInfill
        speedSupport = r.processDouble("support_speed") ?? speedSupport
        speedFirstLayer = r.processDouble("initial_layer_speed") ?? speedFirstLayer
        speedTravel = r.processDouble("travel_speed") ?? speedTravel
        // Beschleunigungen; Prozentwerte beziehen sich auf die Standardbeschleunigung
        accelDefault = r.processDouble("default_acceleration") ?? accelDefault
        func accel(_ key: String, _ cur: Double) -> Double {
            guard let raw = r.process(key) else { return cur }
            let v = parseNumber(raw) ?? cur
            return raw.trimmingCharacters(in: .whitespaces).hasSuffix("%") ? accelDefault * v / 100 : v
        }
        accelOuterWall = accel("outer_wall_acceleration", accelOuterWall)
        accelInnerWall = accel("inner_wall_acceleration", accelInnerWall)
        accelSparseInfill = accel("sparse_infill_acceleration", accelSparseInfill)
        accelTravel = accel("travel_acceleration", accelTravel)
        accelFirstLayer = accel("initial_layer_acceleration", accelFirstLayer)
        applySpanValues(r)
        applySurfaceValues(r)
        supportThresholdAngle = r.processDouble("support_threshold_angle").flatMap { $0 > 0 ? $0 : nil } ?? supportThresholdAngle
        supportXYDistance = r.processDouble("support_object_xy_distance") ?? supportXYDistance
        if let z = r.processDouble("support_top_z_distance"), layerHeight > 0 {
            supportZGapLayers = max(0, Int((z / layerHeight).rounded()))
        }
        if let i = r.processDouble("support_interface_top_layers") { supportInterfaceLayers = Int(i) }
        if let sp = r.processDouble("support_base_pattern_spacing"), sp > 0 {
            supportDensity = min(0.5, max(0.05, lineWidth / (sp + lineWidth)))
        }
    }

    /// Übernimmt Temperaturen, Kühlung, Volumenstrom und Rückzug eines Filamentprofils.
    public mutating func applyFilament(_ name: String) {
        filamentProfile = name
        guard let r = resolvedProfile else { return }
        filamentType = r.filament("filament_type") ?? filamentType
        filamentVendor = r.filament("filament_vendor") ?? ""
        filamentTrayId = r.filament("filament_id") ?? ""
        if let c = r.filament("default_filament_colour"), c.hasPrefix("#") { filamentColor = String(c.prefix(7)) }
        nozzleTemp = r.filamentDouble("nozzle_temperature") ?? nozzleTemp
        firstLayerNozzleTemp = r.filamentDouble("nozzle_temperature_initial_layer") ?? nozzleTemp
        fanSpeed = (r.filamentDouble("fan_max_speed") ?? fanSpeed * 100) / 100
        fanMinSpeed = min(fanSpeed, (r.filamentDouble("fan_min_speed") ?? fanMinSpeed * 100) / 100)
        fanCoolingLayerTime = r.filamentDouble("fan_cooling_layer_time") ?? fanCoolingLayerTime
        minLayerTime = r.filamentDouble("slow_down_layer_time") ?? minLayerTime
        minPrintSpeed = r.filamentDouble("slow_down_min_speed") ?? minPrintSpeed
        if let n = r.filamentDouble("close_fan_the_first_x_layers") { fanStartLayer = Int(n) }
        maxVolumetricSpeed = r.filamentDouble("filament_max_volumetric_speed") ?? maxVolumetricSpeed
        flowRatio = r.filamentDouble("filament_flow_ratio") ?? flowRatio
        filamentDensity = r.filamentDouble("filament_density") ?? filamentDensity
        filamentDiameter = r.filamentDouble("filament_diameter") ?? filamentDiameter
        // Rückzug: Filamentwert, sonst Druckerwert
        retractLength = r.filamentDouble("filament_retraction_length") ?? r.machineDouble("retraction_length") ?? retractLength
        retractSpeed = r.filamentDouble("filament_retraction_speed") ?? r.machineDouble("retraction_speed") ?? retractSpeed
        zHop = r.filamentDouble("filament_z_hop") ?? r.machineDouble("z_hop") ?? zHop
        applyBridgeSpeed(r)
        applyBedType(bedType)
    }

    /// Setzt den Plattentyp und übernimmt die Betttemperaturen des Filaments dafür.
    public mutating func applyBedType(_ bed: BedType) {
        bedType = bed
        guard let r = resolvedProfile else { return }
        if let t = r.filamentDouble(bed.tempKey), t > 0 { bedTemp = t }
        if let t = r.filamentDouble(bed.tempKey + "_initial_layer"), t > 0 { firstLayerBedTemp = t }
    }

    /// true, wenn das Filament für diesen Plattentyp keine Temperatur kennt (nicht empfohlen)
    public var bedTypeUnsuitable: Bool {
        guard let r = resolvedProfile, let t = r.filamentDouble(bedType.tempKey) else { return false }
        return t <= 0
    }

    // MARK: Engine

    var cValue: sl_settings {
        var s = sl_settings()
        sl_settings_default(&s)
        s.bed_size_x = bedOriginX + bedSizeX; s.bed_size_y = bedOriginY + bedSizeY; s.max_height = maxHeight
        s.nozzle_diameter = nozzleDiameter; s.filament_diameter = filamentDiameter
        s.filament_density = filamentDensity
        s.layer_height = layerHeight; s.first_layer_height = firstLayerHeight
        s.line_width = lineWidth; s.first_layer_line_width = firstLayerLineWidth
        s.wall_count = Int32(wallCount); s.top_layers = Int32(topLayers); s.bottom_layers = Int32(bottomLayers)
        s.infill_density = infillDensity; s.infill_pattern = Int32(infillPattern.rawValue)
        s.support_enabled = supportEnabled ? 1 : 0
        s.support_buildplate_only = supportBuildplateOnly ? 1 : 0
        s.support_threshold_angle = supportThresholdAngle
        s.support_xy_distance = supportXYDistance
        s.support_z_gap_layers = Int32(supportZGapLayers)
        s.support_density = supportDensity
        s.support_interface_layers = Int32(supportInterfaceLayers)
        s.brim_width = brimWidth; s.skirt_loops = Int32(skirtLoops); s.skirt_distance = skirtDistance
        s.nozzle_temp = nozzleTemp; s.first_layer_nozzle_temp = firstLayerNozzleTemp
        s.bed_temp = bedTemp; s.first_layer_bed_temp = firstLayerBedTemp
        s.fan_start_layer = Int32(fanStartLayer); s.fan_speed = fanSpeed
        s.fan_min_speed = fanMinSpeed; s.fan_cooling_layer_time = fanCoolingLayerTime
        s.min_layer_time = minLayerTime; s.min_print_speed = minPrintSpeed
        s.speed_outer_wall = speedOuterWall; s.speed_inner_wall = speedInnerWall
        s.speed_sparse_infill = speedSparseInfill; s.speed_solid_infill = speedSolidInfill
        s.speed_support = speedSupport; s.speed_first_layer = speedFirstLayer; s.speed_travel = speedTravel
        s.accel_default = accelDefault; s.accel_outer_wall = accelOuterWall; s.accel_inner_wall = accelInnerWall
        s.accel_sparse_infill = accelSparseInfill; s.accel_travel = accelTravel; s.accel_first_layer = accelFirstLayer
        s.max_volumetric_speed = maxVolumetricSpeed
        s.retract_length = retractLength; s.retract_speed = retractSpeed
        s.retract_min_travel = retractMinTravel; s.z_hop = zHop
        s.wipe_distance = wipeDistance
        s.flow_ratio = flowRatio
        s.bridge_speed = bridgeSpeed
        s.overhang_slowdown = overhangSlowdown ? 1 : 0
        s.elephant_foot = elephantFoot
        s.thin_features = thinFeatures ? 1 : 0
        s.seam_position = Int32(seamPosition.rawValue)
        s.ironing = ironing ? 1 : 0
        s.speed_top = speedTopSurface
        s.hole_offset = holeOffset
        s.support_tree = supportTree ? 1 : 0
        if let r = resolvedProfile {
            func positive(_ key: String) -> Double? { r.processDouble(key).flatMap { $0 > 0 ? $0 : nil } }
            if let v = positive("gap_infill_speed") { s.speed_gap = v }
            if let v = positive("top_surface_acceleration") {
                let percent = r.process("top_surface_acceleration")?.hasSuffix("%") == true
                s.accel_top = percent ? accelDefault * v / 100 : min(v, accelDefault > 0 ? accelDefault : v)
            }
            if let v = positive("ironing_flow") { s.ironing_flow = v / 100 }
            if let v = positive("ironing_spacing") { s.ironing_spacing = v }
            if let v = positive("ironing_speed") { s.ironing_speed = v }
            if let v = positive("tree_support_branch_diameter") { s.tree_diameter = v }
            if let v = positive("tree_support_branch_angle") { s.tree_branch_angle = v }
            if let v = r.processDouble("tree_support_branch_diameter_angle") { s.tree_widening_angle = v }
            let own = Self.filamentRulesSpans(r)
            func speed(_ key: String) -> Double {
                (own ? r.filamentDouble("filament_" + key) : nil) ?? r.processDouble(key) ?? 0
            }
            s.overhang_speed = (speed("overhang_1_4_speed"), speed("overhang_2_4_speed"), speed("overhang_3_4_speed"),
                                speed("overhang_4_4_speed"), speed("overhang_totally_speed"))
            if let f = r.processDouble("bridge_flow"), f > 0 { s.bridge_flow = f }
            let cool = (r.filament("enable_overhang_bridge_fan") ?? "1") != "0"
            s.overhang_fan_speed = cool ? (r.filamentDouble("overhang_fan_speed") ?? 100) / 100 : -1
            s.overhang_fan_threshold = (r.filamentDouble("overhang_fan_threshold") ?? 50) / 100
        }
        setCString(&s.filament_type, filamentType)
        setCString(&s.printer_model, printerModel)
        setCString(&s.printer_settings_id, printerSettingsId)
        return s
    }
}

/// Schreibt einen String in ein C-char-Array (als Tupel importiert)
func setCString<T>(_ field: inout T, _ value: String) {
    withUnsafeMutableBytes(of: &field) { buf in
        for i in 0..<buf.count { buf[i] = 0 }
        let bytes = Array(value.utf8.prefix(max(0, buf.count - 1)))
        for (i, b) in bytes.enumerated() { buf[i] = b }
    }
}
