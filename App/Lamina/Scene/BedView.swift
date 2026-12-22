import SceneKit
import SlicerKit
import UIKit

/// Die Druckplatte als Modell: Blech mit Grifflasche, Oberfläche je nach Plattentyp, Raster und Beschriftung.
@MainActor
enum BedView {
    private struct Style {
        var base: UIColor
        var light: UIColor        // Aufhellung in der Mitte
        var speckle: UIColor?     // Körnung der Pulverbeschichtung
        var line: UIColor
        var edge: UIColor
        var roughness: CGFloat
        var metalness: CGFloat
        var grain: CGFloat        // Stärke der fühlbaren Struktur
        var name: String
    }

    private static func style(_ b: BedType) -> Style {
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
        switch b {
        case .texturedPEI:
            return Style(base: c(0.135, 0.122, 0.105), light: c(0.215, 0.19, 0.155), speckle: c(0.95, 0.76, 0.46), line: c(1, 0.9, 0.74),
                         edge: c(0.62, 0.5, 0.32), roughness: 0.78, metalness: 0.25, grain: 0.55, name: "Texturiertes PEI")
        case .highTemp:
            return Style(base: c(0.105, 0.115, 0.135), light: c(0.17, 0.185, 0.215), speckle: nil, line: c(0.82, 0.9, 1),
                         edge: c(0.5, 0.54, 0.6), roughness: 0.36, metalness: 0.2, grain: 0.06, name: "Glattes PEI")
        case .cool:
            return Style(base: c(0.095, 0.135, 0.165), light: c(0.15, 0.215, 0.255), speckle: c(0.6, 0.85, 1), line: c(0.75, 0.93, 1),
                         edge: c(0.42, 0.56, 0.64), roughness: 0.6, metalness: 0.1, grain: 0.2, name: "Cool Plate")
        case .superTack:
            return Style(base: c(0.09, 0.145, 0.13), light: c(0.145, 0.23, 0.205), speckle: c(0.55, 0.95, 0.8), line: c(0.75, 1, 0.92),
                         edge: c(0.4, 0.6, 0.54), roughness: 0.66, metalness: 0.08, grain: 0.25, name: "Cool Plate SuperTack")
        case .engineering:
            return Style(base: c(0.15, 0.15, 0.165), light: c(0.235, 0.235, 0.26), speckle: c(1, 1, 1), line: c(0.95, 0.95, 1),
                         edge: c(0.6, 0.6, 0.64), roughness: 0.5, metalness: 0.15, grain: 0.15, name: "Engineering Plate")
        }
    }

    /// Fügt Platte, Heizbett und Bodenlicht in root ein (Koordinaten des Betts, Oberfläche auf Z = 0)
    static func build(into root: SCNNode, origin: SIMD2<Float>, size: SIMD2<Float>, height: Float, type: BedType) {
        let st = style(type)
        let cx = origin.x + size.x / 2, cy = origin.y + size.y / 2

        // Lichtschein unter dem Bett, damit die Platte nicht im Leeren hängt
        let floor = SCNPlane(width: CGFloat(size.x) * 2.6, height: CGFloat(size.y) * 2.6)
        let fm = SCNMaterial()
        fm.lightingModel = .constant
        fm.diffuse.contents = floorGlow()
        fm.writesToDepthBuffer = false
        fm.blendMode = .alpha
        floor.materials = [fm]
        let floorNode = SCNNode(geometry: floor)
        floorNode.position = SCNVector3(cx, cy, -16)
        floorNode.castsShadow = false
        floorNode.renderingOrder = -10
        root.addChildNode(floorNode)

        // Heizbett
        let heat = SCNShape(path: roundedRect(CGSize(width: CGFloat(size.x) + 10, height: CGFloat(size.y) + 10), radius: 9), extrusionDepth: 7)
        heat.chamferRadius = 1.6
        heat.materials = [material(UIColor(red: 0.075, green: 0.082, blue: 0.1, alpha: 1), roughness: 0.55, metalness: 0.5)]
        let heatNode = SCNNode(geometry: heat)
        heatNode.position = SCNVector3(cx, cy, -5.4)
        root.addChildNode(heatNode)

        // Feine Lichtkante rundum
        let glow = SCNShape(path: roundedRect(CGSize(width: CGFloat(size.x) + 10.8, height: CGFloat(size.y) + 10.8), radius: 9.4), extrusionDepth: 0.7)
        let gm = SCNMaterial()
        gm.lightingModel = .constant
        gm.diffuse.contents = UIColor(red: 1, green: 0.48, blue: 0.1, alpha: 1)
        gm.transparency = 0.55
        glow.materials = [gm]
        let glowNode = SCNNode(geometry: glow)
        glowNode.position = SCNVector3(cx, cy, -5.2)
        glowNode.castsShadow = false
        root.addChildNode(glowNode)

        // Federstahlblech mit Grifflasche vorn
        let sheet = SCNShape(path: sheetPath(CGFloat(size.x) + 4, CGFloat(size.y) + 4), extrusionDepth: 1.3)
        sheet.chamferRadius = 0.35
        let face = material(st.base, roughness: st.roughness, metalness: st.metalness)
        let rim = material(st.edge, roughness: 0.32, metalness: 0.85)
        // Reihenfolge bei SCNShape: vorn, hinten, Seite, Fase vorn, Fase hinten
        sheet.materials = [face, face, rim, rim, rim]
        let sheetNode = SCNNode(geometry: sheet)
        sheetNode.position = SCNVector3(cx, cy, -0.72)
        root.addChildNode(sheetNode)

        // Bedruckte Oberfläche
        let top = SCNPlane(width: CGFloat(size.x), height: CGFloat(size.y))
        top.cornerRadius = 5
        top.cornerSegmentCount = 8
        let tm = material(.white, roughness: st.roughness, metalness: st.metalness)
        tm.diffuse.contents = surface(size: size, style: st)
        tm.diffuse.mipFilter = .linear
        tm.diffuse.maxAnisotropy = 16
        if st.grain > 0 {
            tm.normal.contents = grain
            tm.normal.intensity = st.grain
            tm.normal.wrapS = .repeat
            tm.normal.wrapT = .repeat
            tm.normal.mipFilter = .linear
            tm.normal.contentsTransform = SCNMatrix4MakeScale(size.x / 22, size.y / 22, 1)
        }
        top.materials = [tm]
        let topNode = SCNNode(geometry: top)
        topNode.position = SCNVector3(cx, cy, 0)
        topNode.castsShadow = false
        root.addChildNode(topNode)

        root.addChildNode(volume(origin: origin, size: size, height: height))
    }

    // MARK: Formen

    private static func material(_ c: UIColor, roughness: CGFloat, metalness: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = c
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        return m
    }

    private static func roundedRect(_ s: CGSize, radius: CGFloat) -> UIBezierPath {
        let p = UIBezierPath(roundedRect: CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height), cornerRadius: radius)
        p.flatness = 0.15
        return p
    }

    /// Blech mit abgerundeten Ecken und einer Lasche zum Anfassen an der Vorderkante
    private static func sheetPath(_ w: CGFloat, _ h: CGFloat) -> UIBezierPath {
        let r: CGFloat = 6, x = w / 2, y = h / 2
        let tab = min(48, w * 0.2), deep: CGFloat = 9
        let p = UIBezierPath()
        p.move(to: CGPoint(x: -x + r, y: -y))
        p.addLine(to: CGPoint(x: -tab - 8, y: -y))
        p.addCurve(to: CGPoint(x: -tab + 4, y: -y - deep), controlPoint1: CGPoint(x: -tab - 1, y: -y), controlPoint2: CGPoint(x: -tab - 3, y: -y - deep))
        p.addLine(to: CGPoint(x: tab - 4, y: -y - deep))
        p.addCurve(to: CGPoint(x: tab + 8, y: -y), controlPoint1: CGPoint(x: tab + 3, y: -y - deep), controlPoint2: CGPoint(x: tab + 1, y: -y))
        p.addLine(to: CGPoint(x: x - r, y: -y))
        p.addQuadCurve(to: CGPoint(x: x, y: -y + r), controlPoint: CGPoint(x: x, y: -y))
        p.addLine(to: CGPoint(x: x, y: y - r))
        p.addQuadCurve(to: CGPoint(x: x - r, y: y), controlPoint: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: -x + r, y: y))
        p.addQuadCurve(to: CGPoint(x: -x, y: y - r), controlPoint: CGPoint(x: -x, y: y))
        p.addLine(to: CGPoint(x: -x, y: -y + r))
        p.addQuadCurve(to: CGPoint(x: -x + r, y: -y), controlPoint: CGPoint(x: -x, y: -y))
        p.close()
        p.flatness = 0.15
        return p
    }

    /// Bauraum: Kanten, die nach oben ausblenden, und Winkel in den oberen Ecken
    private static func volume(origin o: SIMD2<Float>, size s: SIMD2<Float>, height h: Float) -> SCNNode {
        var pts: [SIMD3<Float>] = [], col: [SIMD4<Float>] = []
        func seg(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ ca: Float, _ cb: Float) {
            pts += [a, b]
            col += [SIMD4(1, 0.55, 0.2, ca), SIMD4(1, 0.55, 0.2, cb)]
        }
        for (ix, iy) in [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)] {
            let p = SIMD3(o.x + ix * s.x, o.y + iy * s.y, 0)
            seg(p, p + SIMD3(0, 0, h * 0.35), 0.5, 0.0)
            let t = p + SIMD3(0, 0, h)
            let arm = min(s.x, s.y) * 0.07
            seg(t, t + SIMD3(ix == 0 ? arm : -arm, 0, 0), 0.4, 0.0)
            seg(t, t + SIMD3(0, iy == 0 ? arm : -arm, 0), 0.4, 0.0)
            seg(t, t - SIMD3(0, 0, arm), 0.4, 0.0)
        }
        let g = SceneCoordinator.lineGeometry(points: pts, colors: col, color: .white)
        g.firstMaterial?.blendMode = .alpha
        g.firstMaterial?.writesToDepthBuffer = false
        let n = SCNNode(geometry: g)
        n.castsShadow = false
        return n
    }

    // MARK: Bilder

    /// Oberfläche mit Raster, Maßzahlen und Beschriftung; oben im Bild ist hinten auf dem Bett
    private static func surface(size: SIMD2<Float>, style st: Style) -> UIImage {
        let w = CGFloat(size.x), h = CGFloat(size.y)
        let k = min(9, 2600 / max(w, h)) // Bildpunkte je mm
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: w * k, height: h * k), format: format).image { ctx in
            let g = ctx.cgContext
            // ab hier in mm, Ursprung vorne links
            g.translateBy(x: 0, y: h * k)
            g.scaleBy(x: k, y: -k)

            st.base.setFill()
            g.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [st.light.cgColor, st.light.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
                g.drawRadialGradient(grad, startCenter: CGPoint(x: w * 0.5, y: h * 0.55), startRadius: 0,
                                     endCenter: CGPoint(x: w * 0.5, y: h * 0.55), endRadius: max(w, h) * 0.72, options: [])
            }

            // Körnung
            if let sp = st.speckle {
                var rng = Lehmer(seed: 7)
                for _ in 0..<Int(w * h / 3.2) {
                    let r = 0.12 + rng.next() * 0.2
                    sp.withAlphaComponent(0.04 + rng.next() * 0.13).setFill()
                    g.fillEllipse(in: CGRect(x: rng.next() * w, y: rng.next() * h, width: r, height: r))
                }
            }

            // Raster: 10 mm fein, 50 mm kräftiger
            func stroke(_ alpha: CGFloat, _ width: CGFloat) {
                st.line.withAlphaComponent(alpha).setStroke()
                g.setLineWidth(width)
                g.strokePath()
            }
            for (step, skip, a, lw) in [(CGFloat(10), CGFloat?(50), CGFloat(0.075), CGFloat(0.16)), (50, nil, 0.2, 0.26)] {
                var v = step
                while v < max(w, h) - 0.5 {
                    if skip.map({ v.truncatingRemainder(dividingBy: $0) > 0.01 }) ?? true {
                        if v < w - 0.5 { g.move(to: CGPoint(x: v, y: 0)); g.addLine(to: CGPoint(x: v, y: h)) }
                        if v < h - 0.5 { g.move(to: CGPoint(x: 0, y: v)); g.addLine(to: CGPoint(x: w, y: v)) }
                    }
                    v += step
                }
                stroke(a, lw)
            }
            // Rand des druckbaren Bereichs
            g.addPath(UIBezierPath(roundedRect: CGRect(x: 1, y: 1, width: w - 2, height: h - 2), cornerRadius: 4.4).cgPath)
            stroke(0.3, 0.35)

            // Mitte
            let m = CGPoint(x: w / 2, y: h / 2)
            g.addEllipse(in: CGRect(x: m.x - 3.2, y: m.y - 3.2, width: 6.4, height: 6.4))
            g.move(to: CGPoint(x: m.x - 5.5, y: m.y)); g.addLine(to: CGPoint(x: m.x + 5.5, y: m.y))
            g.move(to: CGPoint(x: m.x, y: m.y - 5.5)); g.addLine(to: CGPoint(x: m.x, y: m.y + 5.5))
            UIColor(red: 1, green: 0.55, blue: 0.2, alpha: 0.6).setStroke()
            g.setLineWidth(0.4)
            g.strokePath()

            // Text: Grundlinie links bei (x, y)
            func text(_ s: String, x: CGFloat, y: CGFloat, height: CGFloat, weight: UIFont.Weight, alpha: CGFloat, right: Bool = false) {
                let base = UIFont.systemFont(ofSize: height, weight: weight)
                let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: height) } ?? base
                let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: st.line.withAlphaComponent(alpha)])
                let box = a.size()
                g.saveGState()
                g.translateBy(x: right ? x - box.width : x, y: y)
                g.scaleBy(x: 1, y: -1)
                a.draw(at: CGPoint(x: 0, y: -box.height))
                g.restoreGState()
            }
            var v: CGFloat = 50
            while v < w - 12 { text("\(Int(v))", x: v + 1, y: 1.6, height: 4.4, weight: .semibold, alpha: 0.42); v += 50 }
            v = 50
            while v < h - 12 { text("\(Int(v))", x: 2.2, y: v + 0.4, height: 4.4, weight: .semibold, alpha: 0.42); v += 50 }

            // Schriftzug vorn rechts
            let bx = w - 9
            text("Lamina", x: bx, y: 11.5, height: 11, weight: .bold, alpha: 0.5, right: true)
            text(st.name, x: bx, y: 6.5, height: 4.6, weight: .medium, alpha: 0.38, right: true)
        }
    }

    /// Weicher Schein in der Akzentfarbe, nach außen verschwindend
    private static func floorGlow() -> UIImage {
        let s: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let c = [UIColor(red: 1, green: 0.5, blue: 0.16, alpha: 0.2).cgColor,
                     UIColor(red: 0.8, green: 0.36, blue: 0.14, alpha: 0.09).cgColor,
                     UIColor(red: 0.5, green: 0.25, blue: 0.2, alpha: 0).cgColor]
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: c as CFArray, locations: [0, 0.5, 1]) {
                let m = CGPoint(x: s / 2, y: s / 2)
                ctx.cgContext.drawRadialGradient(g, startCenter: m, startRadius: 0, endCenter: m, endRadius: s / 2, options: [])
            }
        }
    }

    /// Kachelbare Normalenkarte für die körnige Oberfläche
    private static let grain: UIImage? = {
        let n = 256
        var rng = Lehmer(seed: 21)
        var field = (0..<n * n).map { _ in Float(rng.next()) }
        // zweimal weichzeichnen (mit Umlauf, damit die Kachel nahtlos ist)
        for _ in 0..<2 {
            let f = field
            for y in 0..<n {
                for x in 0..<n {
                    var sum: Float = 0
                    for dy in -1...1 { for dx in -1...1 { sum += f[((y + dy + n) % n) * n + (x + dx + n) % n] } }
                    field[y * n + x] = sum / 9
                }
            }
        }
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = (field[y * n + (x + 1) % n] - field[y * n + (x + n - 1) % n]) * 5
                let dy = (field[((y + 1) % n) * n + x] - field[((y + n - 1) % n) * n + x]) * 5
                let v = simd_normalize(SIMD3<Float>(-dx, dy, 1))
                let i = (y * n + x) * 4
                px[i] = UInt8(max(0, min(255, (v.x * 0.5 + 0.5) * 255)))
                px[i + 1] = UInt8(max(0, min(255, (v.y * 0.5 + 0.5) * 255)))
                px[i + 2] = UInt8(max(0, min(255, (v.z * 0.5 + 0.5) * 255)))
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }()

    /// Kleiner Zufallsgenerator mit fester Folge: Die Platte sieht immer gleich aus
    private struct Lehmer {
        private var s: UInt64
        init(seed: UInt64) { s = seed }
        mutating func next() -> CGFloat {
            s = s * 48271 % 2147483647
            return CGFloat(s) / 2147483647
        }
    }
}
