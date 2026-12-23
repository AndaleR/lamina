import SceneKit
import SlicerKit
import SwiftUI

/// 3D-Ansicht von Druckbett, Objekten und Werkzeugwegen (SceneKit, Metal).
struct PlateSceneView: UIViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> SceneCoordinator { SceneCoordinator(model: model) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero)
        context.coordinator.setup(view: v)
        return v
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        // Alle hier gelesenen Eigenschaften des Modells werden von SwiftUI beobachtet.
        context.coordinator.sync()
    }
}

@MainActor
final class SceneCoordinator: NSObject, UIGestureRecognizerDelegate {
    let model: AppModel
    private weak var view: SCNView?
    private let scene = SCNScene()
    /// Wandelt Bett-Koordinaten (Z oben) in SceneKit-Koordinaten (Y oben) um.
    private let world = SCNNode()
    private let bedNode = SCNNode()
    private let objectsRoot = SCNNode()
    private let pathsRoot = SCNNode()
    private let ring = SCNNode()
    private let cameraNode = SCNNode()
    private let keyLight = SCNNode()

    private var objectNodes: [UUID: SCNNode] = [:]
    private var geometryCache: [ObjectIdentifier: SCNGeometry] = [:]

    private var builtResult: SliceResult? // starke Referenz, damit die Identität eindeutig bleibt
    private var builtHidden: Set<PathKind> = []
    private var builtByFilament = false
    private var layerNodes: [SCNNode?] = []
    private var buildTask: Task<Void, Never>?

    private var lastBed = SIMD4<Double>(0, 0, 0, -1)
    private var lastCameraToken = -1
    private var cameraPlaced = false
    private var ringRadius: CGFloat = 0

    private var pan: UIPanGestureRecognizer!
    private var dragOffset = SIMD2<Double>(0, 0)

    init(model: AppModel) { self.model = model }

    // MARK: Aufbau

    func setup(view v: SCNView) {
        view = v
        v.scene = scene
        // Durchsichtig: der Hintergrund liegt hinter der ganzen App
        v.backgroundColor = .clear
        v.isOpaque = false
        scene.background.contents = UIColor.clear
        scene.lightingEnvironment.contents = SceneCoordinator.backdrop()
        scene.lightingEnvironment.intensity = 1.6
        v.antialiasingMode = .multisampling4X
        v.autoenablesDefaultLighting = false
        v.allowsCameraControl = true
        v.preferredFramesPerSecond = 60

        world.eulerAngles.x = -.pi / 2
        scene.rootNode.addChildNode(world)
        world.addChildNode(bedNode)
        world.addChildNode(objectsRoot)
        world.addChildNode(pathsRoot)
        world.addChildNode(ring)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 520
        ambient.light?.color = UIColor(red: 0.78, green: 0.83, blue: 0.95, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        // Hauptlicht von oben mit weichen Schatten
        let key = SCNLight()
        key.type = .directional
        key.intensity = 1700
        key.color = UIColor(red: 1.0, green: 0.97, blue: 0.92, alpha: 1)
        key.castsShadow = true
        key.shadowMode = .forward
        key.shadowRadius = 8
        key.shadowSampleCount = 12
        key.shadowColor = UIColor(white: 0, alpha: 0.55)
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.zNear = 1
        key.zFar = 1500
        key.automaticallyAdjustsShadowProjection = false
        keyLight.light = key
        keyLight.eulerAngles = SCNVector3(-1.05, 0.55, 0)
        scene.rootNode.addChildNode(keyLight)

        // Kühles Gegenlicht für Kanten
        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.intensity = 650
        rim.light?.color = UIColor(red: 0.55, green: 0.7, blue: 1.0, alpha: 1)
        rim.eulerAngles = SCNVector3(-0.5, .pi * 0.85, 0)
        scene.rootNode.addChildNode(rim)

        let cam = SCNCamera()
        cam.zNear = 1
        cam.zFar = 5000
        cam.fieldOfView = 45
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)
        v.pointOfView = cameraNode

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        v.addGestureRecognizer(tap)
        pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        v.addGestureRecognizer(pan)
        // Auf einem Objekt: Objekt schieben. Daneben: Kamera drehen.
        for g in v.gestureRecognizers ?? [] where g !== pan && g !== tap { g.require(toFail: pan) }
    }

    private func resetCamera() {
        let s = model.settings
        let bx = Float(s.bedSizeX), by = Float(s.bedSizeY)
        let ox = Float(s.bedOriginX), oy = Float(s.bedOriginY)
        var center = SCNVector3(ox + bx / 2, 0, -(oy + by / 2))
        var distance = max(bx, by) * 1.3
        if !model.objects.isEmpty {
            // Objekte ins Bild rücken, die Platte bleibt als Bezug sichtbar
            let lo = model.objects.map(\.worldMin), hi = model.objects.map(\.worldMax)
            let x0 = lo.map(\.x).min() ?? 0, x1 = hi.map(\.x).max() ?? 0
            let y0 = lo.map(\.y).min() ?? 0, y1 = hi.map(\.y).max() ?? 0
            let z1 = hi.map(\.z).max() ?? 0
            center = SCNVector3(Float(x0 + x1) / 2, Float(z1) * 0.4, -Float(y0 + y1) / 2)
            distance = min(max(bx, by) * 1.3, max(150, Float(max(x1 - x0, y1 - y0, z1)) * 1.8 + 90))
        }
        let first = !cameraPlaced
        cameraPlaced = true
        // Beim ersten Mal aus der Ferne heranfahren, sonst weich überblenden
        func pose(_ p: SCNVector3) -> simd_float4x4 {
            let n = SCNNode()
            n.position = p
            n.look(at: center)
            return n.simdTransform
        }
        if first { cameraNode.simdTransform = pose(SCNVector3(center.x, center.y + distance * 1.5, center.z + distance * 1.6)) }
        view?.pointOfView = cameraNode
        SCNTransaction.begin()
        SCNTransaction.animationDuration = first ? 1.1 : 0.7
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cameraNode.simdTransform = pose(SCNVector3(center.x, center.y + distance * 0.72, center.z + distance))
        SCNTransaction.commit()
        view?.defaultCameraController.interactionMode = .orbitTurntable
        view?.defaultCameraController.inertiaEnabled = true
        view?.defaultCameraController.target = center
    }

    private func rebuildBed() {
        bedNode.childNodes.forEach { $0.removeFromParentNode() }
        let st = model.settings
        let ox = Float(st.bedOriginX), oy = Float(st.bedOriginY)
        let bx = Float(st.bedSizeX), by = Float(st.bedSizeY)

        BedView.build(into: bedNode, origin: SIMD2(ox, oy), size: SIMD2(bx, by), height: Float(st.maxHeight), type: st.bedType)

        // Schattenbereich an das Bett anpassen
        keyLight.light?.orthographicScale = CGFloat(max(bx, by) * 0.75)
        // entlang der Lichtrichtung zurückversetzt, damit die Platte im Schattenbereich liegt
        let f = keyLight.simdWorldFront
        let mid = SIMD3<Float>(ox + bx / 2, 0, -(oy + by / 2))
        keyLight.simdPosition = mid - f * 600
    }

    /// Hintergrund mit sanftem Verlauf
    static func backdrop() -> UIImage {
        let size = CGSize(width: 16, height: 512)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor(red: 0.105, green: 0.118, blue: 0.15, alpha: 1).cgColor,
                          UIColor(red: 0.047, green: 0.055, blue: 0.071, alpha: 1).cgColor]
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                  locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
        }
    }

    /// Filamentfarbe für die Darstellung (sehr dunkle Farben etwas aufhellen)
    static func displayColor(hex: String) -> UIColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count >= 6, let v = UInt32(s.prefix(6), radix: 16) else {
            return UIColor(red: 1, green: 0.48, blue: 0.1, alpha: 1)
        }
        var r = CGFloat((v >> 16) & 0xFF) / 255, g = CGFloat((v >> 8) & 0xFF) / 255, b = CGFloat(v & 0xFF) / 255
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        if lum < 0.3 {
            let lift = 0.3 - lum
            r += lift; g += lift; b += lift
        }
        return UIColor(red: min(1, r), green: min(1, g), blue: min(1, b), alpha: 1)
    }

    // MARK: Abgleich mit dem Modell

    func sync() {
        guard view != nil else { return }
        let st = model.settings
        let bed = SIMD4(st.bedSizeX, st.bedSizeY, st.maxHeight,
                        Double(BedType.allCases.firstIndex(of: st.bedType) ?? 0))
        if bed != lastBed {
            lastBed = bed
            rebuildBed()
        }
        if model.cameraResetToken != lastCameraToken {
            lastCameraToken = model.cameraResetToken
            resetCamera()
        }

        syncObjects()
        syncRing()
        syncPreview()
    }

    private func syncObjects() {
        let objs = model.objects
        let selected = model.selectedID
        let inPreview = model.mode == .preview
        let showModels = !inPreview || model.showModelsInPreview
        let s = model.settings

        let ids = Set(objs.map(\.id))
        for (id, node) in objectNodes where !ids.contains(id) {
            node.removeFromParentNode()
            objectNodes[id] = nil
        }
        // Nicht mehr verwendete Geometrien freigeben
        let meshIDs = Set(objs.map { ObjectIdentifier($0.mesh) })
        geometryCache = geometryCache.filter { meshIDs.contains($0.key) }

        for o in objs {
            let node: SCNNode
            if let n = objectNodes[o.id] {
                node = n
            } else {
                let key = ObjectIdentifier(o.mesh)
                let base = geometryCache[key] ?? SceneCoordinator.meshGeometry(o.mesh)
                geometryCache[key] = base
                guard let geo = base.copy() as? SCNGeometry else { continue }
                geo.materials = o.colors.map { _ in
                    let mat = SCNMaterial()
                    mat.lightingModel = .physicallyBased
                    mat.roughness.contents = 0.5
                    mat.metalness.contents = 0.0
                    mat.isDoubleSided = true
                    mat.shaderModifiers = [.surface: SceneCoordinator.heightColors]
                    return mat
                }
                node = SCNNode(geometry: geo)
                node.name = o.id.uuidString
                objectsRoot.addChildNode(node)
                objectNodes[o.id] = node
                // Neues Objekt landet sanft auf der Platte
                node.simdTransform = SceneCoordinator.toFloat(o.transform)
                let drop = CASpringAnimation(keyPath: "position.z")
                drop.fromValue = node.position.z + 45
                drop.toValue = node.position.z
                drop.damping = 14; drop.stiffness = 120
                drop.duration = drop.settlingDuration
                node.addAnimation(drop, forKey: "drop")
            }
            node.simdTransform = SceneCoordinator.toFloat(o.transform)
            node.isHidden = !showModels
            node.opacity = inPreview ? 0.25 : 1.0

            let fits = o.fits(bedX: s.bedSizeX, bedY: s.bedSizeY, maxZ: s.maxHeight)
            for (i, mat) in (node.geometry?.materials ?? []).enumerated() {
                let filament = o.colors.indices.contains(i) ? o.colors[i] : o.filament
                mat.diffuse.contents = fits ? SceneCoordinator.displayColor(hex: model.filamentColor(filament))
                                            : UIColor(red: 0.85, green: 0.18, blue: 0.2, alpha: 1)
                applyHeightColors(mat, active: fits)
                // Mehrfarbige Modelle beim Auswählen kaum tönen, sonst stimmen die Farben nicht mehr
                let glow: CGFloat = o.colors.count > 1 ? 0.25 : 1
                mat.emission.contents = (o.id == selected && !inPreview)
                    ? UIColor(red: 0.30 * glow, green: 0.12 * glow, blue: 0.0, alpha: 1) : UIColor.black
            }
            node.castsShadow = !inPreview
        }
    }

    /// Färbt das Modell oberhalb der Farbwechsel um (bis zu vier Wechsel)
    nonisolated static let heightColors = """
    #pragma arguments
    float z1;
    float z2;
    float z3;
    float z4;
    float3 k1;
    float3 k2;
    float3 k3;
    float3 k4;
    #pragma body
    float hh = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
    if (hh >= z1) { _surface.diffuse.rgb = k1; }
    if (hh >= z2) { _surface.diffuse.rgb = k2; }
    if (hh >= z3) { _surface.diffuse.rgb = k3; }
    if (hh >= z4) { _surface.diffuse.rgb = k4; }
    """

    /// sRGB nach linear, wie es der Shader und Eckpunktfarben erwarten
    nonisolated static func linear(_ v: CGFloat) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }

    private func applyHeightColors(_ mat: SCNMaterial?, active: Bool) {
        let changes = active ? Array(model.colorChanges.sorted { $0.z < $1.z }.suffix(4)) : []
        for i in 0..<4 {
            let on = i < changes.count
            mat?.setValue(NSNumber(value: on ? Float(changes[i].z) : 1_000_000), forKey: "z\(i + 1)")
            var c = SCNVector3(0, 0, 0)
            if on {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                SceneCoordinator.displayColor(hex: model.filamentColor(changes[i].filament)).getRed(&r, green: &g, blue: &b, alpha: &a)
                c = SCNVector3(SceneCoordinator.linear(r), SceneCoordinator.linear(g), SceneCoordinator.linear(b))
            }
            mat?.setValue(NSValue(scnVector3: c), forKey: "k\(i + 1)")
        }
    }

    /// Ring auf der Platte um das ausgewählte Objekt
    private func syncRing() {
        guard model.mode == .prepare, let o = model.selected else {
            ring.isHidden = true
            return
        }
        ring.isHidden = false
        let r = CGFloat(hypot(o.size.x, o.size.y) / 2 * 0.86 + 5)
        if abs(ringRadius - r) > 0.05 {
            ringRadius = r
            let g = SCNTube(innerRadius: r - 1.1, outerRadius: r, height: 0.3)
            g.radialSegmentCount = 96
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = UIColor(red: 1, green: 0.52, blue: 0.15, alpha: 1)
            g.materials = [m]
            ring.geometry = g
            ring.eulerAngles.x = .pi / 2
            ring.castsShadow = false
        }
        ring.position = SCNVector3(o.position.x, o.position.y, 0.25)
    }

    private func syncPreview() {
        let inPreview = model.mode == .preview
        pathsRoot.isHidden = !inPreview
        guard let result = model.result else {
            clearPaths()
            return
        }
        let hidden = model.hiddenKinds
        let byFilament = model.previewByFilament && result.plan.isMulti
        if builtResult !== result || builtHidden != hidden || builtByFilament != byFilament {
            clearPaths()
            builtResult = result
            builtHidden = hidden
            builtByFilament = byFilament
            layerNodes = Array(repeating: nil, count: result.layerCount)
            startBuilding(result: result, hidden: hidden)
        }
        let current = min(model.previewLayer, max(0, result.layerCount - 1))
        let only = model.onlyCurrentLayer
        for (i, n) in layerNodes.enumerated() {
            guard let n else { continue }
            n.isHidden = only ? (i != current) : (i > current)
        }
    }

    private func clearPaths() {
        buildTask?.cancel()
        buildTask = nil
        pathsRoot.childNodes.forEach { $0.removeFromParentNode() }
        layerNodes = []
        builtResult = nil
    }

    /// Baut die Schichten im Hintergrund auf, aktuelle Schicht zuerst sichtbar.
    private func startBuilding(result: SliceResult, hidden: Set<PathKind>) {
        let count = result.layerCount
        let width = Float(model.settings.lineWidth)
        let firstWidth = Float(model.settings.firstLayerLineWidth)
        let filamentColors: [SIMD4<Float>]? = builtByFilament ? result.plan.used.map { u in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            SceneCoordinator.displayColor(hex: u.settings.filamentColor).getRed(&r, green: &g, blue: &b, alpha: &a)
            return SceneCoordinator.strandColor(SIMD4(Float(r), Float(g), Float(b), 1))
        } : nil
        buildTask = Task { [weak self] in
            let batch = 12
            var start = 0
            var segments = 0
            while start < count {
                if Task.isCancelled { return }
                let range = start..<min(count, start + batch)
                // Bahnen als plastische Stränge; ab einer Obergrenze wieder als Linien (Speicher)
                let ribbons = segments < SceneCoordinator.ribbonSegmentBudget
                let meshes = await Task.detached(priority: .userInitiated) {
                    range.map { li -> LayerLines in
                        let z = Float(result.layerZ(li))
                        let h = li == 0 ? z : z - Float(result.layerZ(li - 1))
                        return SceneCoordinator.layerLines(result: result, layer: li, hidden: hidden, filamentColors: filamentColors,
                                                           ribbonWidth: ribbons ? (li == 0 ? firstWidth : width) : nil,
                                                           ribbonHeight: max(0.04, h))
                    }
                }.value
                guard let self, !Task.isCancelled, self.builtResult === result else { return }
                for (offset, lm) in meshes.enumerated() {
                    let li = range.lowerBound + offset
                    guard lm.points.count >= 2 else { continue }
                    segments += lm.points.count / 2
                    let geo = lm.indices.isEmpty
                        ? SceneCoordinator.lineGeometry(points: lm.points, colors: lm.colors, color: .white)
                        : SceneCoordinator.ribbonGeometry(lm)
                    let node = SCNNode(geometry: geo)
                    node.name = "layer\(li)"
                    self.pathsRoot.addChildNode(node)
                    if li < self.layerNodes.count { self.layerNodes[li] = node }
                }
                self.syncVisibility()
                start += batch
            }
        }
    }

    private func syncVisibility() {
        guard let result = model.result else { return }
        let current = min(model.previewLayer, max(0, result.layerCount - 1))
        let only = model.onlyCurrentLayer
        for (i, n) in layerNodes.enumerated() {
            n?.isHidden = only ? (i != current) : (i > current)
        }
    }

    // MARK: Gesten

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard let v = view, model.mode == .prepare else { return }
        if model.layingFlat {
            layFlat(at: g.location(in: v), in: v)
            return
        }
        if let id = objectID(at: g.location(in: v), in: v) {
            model.selectedID = id
            // Angetippte Farbe gleich zum Tauschen auswählen
            if let hit = hitTest(g.location(in: v), in: v), let o = model.selected, o.modelColors.indices.contains(hit.geometryIndex) {
                model.pickedColor = o.modelColors[hit.geometryIndex].id
            }
        } else {
            model.selectedID = nil
        }
    }

    /// Angetippte Fläche nach unten drehen
    private func layFlat(at p: CGPoint, in v: SCNView) {
        guard let hit = hitTest(p, in: v), let id = hit.node.name.flatMap({ UUID(uuidString: $0) }),
              let o = model.objects.first(where: { $0.id == id }) else {
            model.layingFlat = false
            return
        }
        var n = SIMD3<Double>(hit.simdLocalNormal)
        // Bei verdrehten Dreiecken zeigt die Normale nach innen: immer die sichtbare Seite nehmen
        let eye = (v.pointOfView ?? cameraNode).simdWorldPosition
        if simd_dot(hit.simdWorldNormal, hit.simdWorldCoordinates - eye) > 0 { n = -n }
        model.selectedID = id
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.45
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        model.layFlat(o, normal: n)
        sync()
        SCNTransaction.commit()
    }

    private func hitTest(_ p: CGPoint, in v: SCNView) -> SCNHitTestResult? {
        v.hitTest(p, options: [
            .searchMode: SCNHitTestSearchMode.closest.rawValue,
            .rootNode: objectsRoot,
            .ignoreHiddenNodes: true
        ]).first
    }

    private func objectID(at p: CGPoint, in v: SCNView) -> UUID? {
        hitTest(p, in: v)?.node.name.flatMap { UUID(uuidString: $0) }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan, let v = view else { return true }
        guard model.mode == .prepare else { return false }
        let p = pan.location(in: v), t = pan.translation(in: v)
        guard let id = objectID(at: CGPoint(x: p.x - t.x, y: p.y - t.y), in: v) else { return false }
        model.selectedID = id
        return true
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let v = view, let obj = model.selected, let bedPt = bedPoint(at: g.location(in: v), in: v) else {
            if g.state != .changed { model.history.paused = false }
            return
        }
        switch g.state {
        case .began:
            model.history.paused = true
            dragOffset = obj.position - bedPt
        case .changed:
            obj.position = bedPt + dragOffset
        case .ended, .cancelled:
            obj.position = bedPt + dragOffset
            model.objectChanged()
            model.history.paused = false
        default:
            break
        }
    }

    /// Schnittpunkt des Sehstrahls mit der Bettebene (Z = 0), in mm
    private func bedPoint(at p: CGPoint, in v: SCNView) -> SIMD2<Double>? {
        let near = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let far = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let a = world.simdConvertPosition(SIMD3(near.x, near.y, near.z), from: nil)
        let b = world.simdConvertPosition(SIMD3(far.x, far.y, far.z), from: nil)
        let dz = b.z - a.z
        guard abs(dz) > 1e-6 else { return nil }
        let t = -a.z / dz
        guard t > 0 else { return nil }
        let hit = a + (b - a) * t
        return SIMD2(Double(hit.x), Double(hit.y))
    }

    // MARK: Geometrie-Helfer

    struct LayerLines: Sendable {
        var points: [SIMD3<Float>] = []
        var colors: [SIMD4<Float>] = []
        /// Bahnbreite je Segment
        var widths: [Float] = []
        // Strang-Darstellung (leer = Linien)
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var vertexColors: [SIMD4<Float>] = []
        var indices: [UInt32] = []
    }

    /// Ab so vielen Segmenten werden weitere Schichten als Linien gezeichnet (Speicher)
    nonisolated static let ribbonSegmentBudget = 1_200_000

    /// Farbe eines Strangs für die Eckpunkte: linear und etwas heller, weil die Stränge sich gegenseitig abdunkeln
    nonisolated static func strandColor(_ s: SIMD4<Float>) -> SIMD4<Float> {
        var c = SIMD3(linear(CGFloat(s.x)), linear(CGFloat(s.y)), linear(CGFloat(s.z))) * 1.7
        // gemeinsam begrenzen, sonst verschiebt sich der Farbton (Gelb wurde grünlich)
        c /= max(1, c.max())
        return SIMD4(c.x, c.y, c.z, 1)
    }

    nonisolated static func color(for kind: PathKind) -> SIMD4<Float> {
        switch kind {
        case .outerWall: return SIMD4(1.0, 0.48, 0.10, 1)
        case .innerWall: return SIMD4(1.0, 0.80, 0.27, 1)
        case .solidInfill: return SIMD4(0.93, 0.30, 0.42, 1)
        case .sparseInfill: return SIMD4(0.62, 0.36, 0.95, 1)
        case .support: return SIMD4(0.22, 0.83, 0.60, 1)
        case .supportInterface: return SIMD4(0.35, 0.71, 1.0, 1)
        case .skirtBrim: return SIMD4(0.70, 0.72, 0.78, 1)
        case .primeTower: return SIMD4(0.45, 0.62, 0.68, 1)
        case .overhang: return SIMD4(0.10, 0.62, 1.0, 1)
        case .bridge: return SIMD4(0.20, 0.86, 0.92, 1)
        case .gapFill: return SIMD4(0.98, 0.95, 0.55, 1)
        case .topSurface: return SIMD4(0.98, 0.42, 0.62, 1)
        case .ironing: return SIMD4(1.0, 0.72, 0.80, 1)
        }
    }

    nonisolated static func layerLines(result: SliceResult, layer: Int, hidden: Set<PathKind>,
                                       filamentColors: [SIMD4<Float>]? = nil,
                                       ribbonWidth: Float? = nil, ribbonHeight: Float = 0.2) -> LayerLines {
        var out = LayerLines()
        let z = Float(result.layerZ(layer))
        for path in result.paths(layer: layer) where !hidden.contains(path.kind) {
            let c = filamentColors.flatMap { $0.indices.contains(path.filament) ? $0[path.filament] : nil } ?? strandColor(color(for: path.kind))
            let pts = path.points
            guard pts.count >= 2 else { continue }
            let before = out.points.count
            for k in 1..<pts.count {
                out.points.append(SIMD3(pts[k - 1].x, pts[k - 1].y, z))
                out.points.append(SIMD3(pts[k].x, pts[k].y, z))
                out.colors.append(c); out.colors.append(c)
            }
            if path.closed, let f = pts.first, let l = pts.last {
                out.points.append(SIMD3(l.x, l.y, z)); out.points.append(SIMD3(f.x, f.y, z))
                out.colors.append(c); out.colors.append(c)
            }
            if let w = ribbonWidth {
                out.widths.append(contentsOf: repeatElement(path.width > 0 ? path.width : w, count: (out.points.count - before) / 2))
            }
        }
        if ribbonWidth != nil { buildRibbons(&out, height: ribbonHeight) }
        return out
    }

    /// Jedes Segment als Strang mit gewölbtem Querschnitt (Seite, Schulter, Oberseite),
    /// damit Schichten plastisch und undurchsichtig wirken
    nonisolated static func buildRibbons(_ out: inout LayerLines, height: Float) {
        let n = out.points.count / 2
        out.vertices.reserveCapacity(n * 4)
        out.normals.reserveCapacity(n * 4)
        out.vertexColors.reserveCapacity(n * 4)
        out.indices.reserveCapacity(n * 18)
        let up = SIMD3<Float>(0, 0, 1)
        for i in 0..<n {
            let a = out.points[2 * i], b = out.points[2 * i + 1]
            var d = SIMD2(b.x - a.x, b.y - a.y)
            let len = simd_length(d)
            if len < 1e-4 { continue }
            d /= len
            let side = SIMD3(-d.y, d.x, 0)          // links
            let hw = out.widths[i] * 0.48
            let c = out.colors[2 * i]
            // Querschnitt: links Mitte, links oben, rechts oben, rechts Mitte
            let offs: [(Float, Float)] = [(-hw, -height * 0.5), (-hw * 0.55, 0), (hw * 0.55, 0), (hw, -height * 0.5)]
            let nrm: [SIMD3<Float>] = [side, simd_normalize(side * 0.6 + up), simd_normalize(-side * 0.6 + up), -side]
            let base = UInt32(out.vertices.count)
            for p in [a, b] {
                for k in 0..<4 {
                    out.vertices.append(p + side * -offs[k].0 + SIMD3(0, 0, offs[k].1))
                    out.normals.append(nrm[k])
                    out.vertexColors.append(c)
                }
            }
            // Vierecke zwischen benachbarten Querschnittspunkten (a: base+k, b: base+4+k)
            for k in 0..<3 {
                let a0 = base + UInt32(k), a1 = base + UInt32(k + 1)
                let b0 = base + 4 + UInt32(k), b1 = base + 4 + UInt32(k + 1)
                out.indices += [a0, b0, b1, a0, b1, a1]
            }
        }
    }

    static func ribbonGeometry(_ lm: LayerLines) -> SCNGeometry {
        func source<T>(_ arr: [T], _ sem: SCNGeometrySource.Semantic, comps: Int) -> SCNGeometrySource {
            let data = arr.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: sem, vectorCount: arr.count,
                                     usesFloatComponents: true, componentsPerVector: comps,
                                     bytesPerComponent: MemoryLayout<Float>.size,
                                     dataOffset: 0, dataStride: MemoryLayout<T>.stride)
        }
        let element = SCNGeometryElement(indices: lm.indices, primitiveType: .triangles)
        let geo = SCNGeometry(sources: [source(lm.vertices, .vertex, comps: 3),
                                        source(lm.normals, .normal, comps: 3),
                                        source(lm.vertexColors, .color, comps: 4)],
                              elements: [element])
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = UIColor.white
        m.isDoubleSided = true
        geo.materials = [m]
        return geo
    }

    /// Liniensegmente (je zwei Punkte) mit optionalen Vertex-Farben
    static func lineGeometry(points: [SIMD3<Float>], colors: [SIMD4<Float>]?, color: UIColor) -> SCNGeometry {
        let posData = points.withUnsafeBufferPointer { Data(buffer: $0) }
        let stride3 = MemoryLayout<SIMD3<Float>>.stride
        let posSrc = SCNGeometrySource(data: posData, semantic: .vertex, vectorCount: points.count,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: MemoryLayout<Float>.size,
                                       dataOffset: 0, dataStride: stride3)
        var sources = [posSrc]
        if let colors, colors.count == points.count {
            let colData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            sources.append(SCNGeometrySource(data: colData, semantic: .color, vectorCount: colors.count,
                                             usesFloatComponents: true, componentsPerVector: 4,
                                             bytesPerComponent: MemoryLayout<Float>.size,
                                             dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride))
        }
        let indices = (0..<UInt32(points.count)).map { $0 }
        let element = SCNGeometryElement(indices: indices, primitiveType: .line)
        let geo = SCNGeometry(sources: sources, elements: [element])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        geo.materials = [m]
        return geo
    }

    /// Mehrfarbiges Modell: ein Element je Farbe, damit jede ihr eigenes Material bekommt
    static func coloredGeometry(_ mesh: MeshModel) -> SCNGeometry {
        var pos: [Float] = [], nor: [Float] = []
        var elements: [SCNGeometryElement] = []
        pos.reserveCapacity(mesh.triangleCount * 9)
        nor.reserveCapacity(mesh.triangleCount * 9)
        for c in 0..<mesh.colorCount {
            let v = mesh.vertices(ofColor: c)
            let first = UInt32(pos.count / 3)
            pos.append(contentsOf: v)
            for t in stride(from: 0, to: v.count, by: 9) {
                let a = SIMD3(v[t], v[t + 1], v[t + 2]), b = SIMD3(v[t + 3], v[t + 4], v[t + 5]), d = SIMD3(v[t + 6], v[t + 7], v[t + 8])
                let n = simd_cross(b - a, d - a), l = simd_length(n)
                let u = l > 0 ? n / l : SIMD3<Float>(0, 0, 1)
                for _ in 0..<3 { nor.append(u.x); nor.append(u.y); nor.append(u.z) }
            }
            // Eine Farbe kann nur innen vorkommen: dann ein leeres Dreieck, damit die Zählung stimmt
            let indices = v.isEmpty ? [0, 0, 0] : Array(first..<UInt32(pos.count / 3))
            elements.append(SCNGeometryElement(indices: indices, primitiveType: .triangles))
        }
        func source(_ a: [Float], _ s: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data: a.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: s, vectorCount: a.count / 3,
                              usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
                              dataOffset: 0, dataStride: MemoryLayout<Float>.size * 3)
        }
        return SCNGeometry(sources: [source(pos, .vertex), source(nor, .normal)], elements: elements)
    }

    static func meshGeometry(_ mesh: MeshModel) -> SCNGeometry {
        if mesh.colorCount > 1 { return coloredGeometry(mesh) }
        let n = mesh.triangleCount
        let v = mesh.vertices
        let nm = mesh.normals
        let posData = Data(buffer: v) // bereits 3 Floats pro Ecke, dicht gepackt
        var normals = [Float](repeating: 0, count: n * 9)
        for t in 0..<n {
            for k in 0..<3 {
                normals[t * 9 + k * 3] = nm[t * 3]
                normals[t * 9 + k * 3 + 1] = nm[t * 3 + 1]
                normals[t * 9 + k * 3 + 2] = nm[t * 3 + 2]
            }
        }
        let fs = MemoryLayout<Float>.size
        let posSrc = SCNGeometrySource(data: posData, semantic: .vertex, vectorCount: n * 3,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: fs, dataOffset: 0, dataStride: fs * 3)
        let norData = normals.withUnsafeBufferPointer { Data(buffer: $0) }
        let norSrc = SCNGeometrySource(data: norData, semantic: .normal, vectorCount: n * 3,
                                       usesFloatComponents: true, componentsPerVector: 3,
                                       bytesPerComponent: fs, dataOffset: 0, dataStride: fs * 3)
        let indices = (0..<UInt32(n * 3)).map { $0 }
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        return SCNGeometry(sources: [posSrc, norSrc], elements: [element])
    }

    static func toFloat(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }
}
