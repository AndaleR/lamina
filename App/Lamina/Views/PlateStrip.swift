import SlicerKit
import SwiftUI

/// Leiste mit allen Platten; zeigt, welche schon gedruckt sind
struct PlateStrip: View {
    @Bindable var model: AppModel
    @State private var renaming: Plate?
    @State private var newName = ""

    var body: some View {
        // Nur so breit wie nötig; bei vielen Platten zum Schieben
        ViewThatFits(in: .horizontal) {
            row.glass(radius: 22)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) { row }
                    .onAppear { proxy.scrollTo(model.plate.id, anchor: .center) }
                    .onChange(of: model.plate.id) { _, id in withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) } }
            }
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .glass(radius: 22)
        }
        .disabled(model.isSlicing)
        .opacity(model.isSlicing ? 0.6 : 1)
        .sensoryFeedback(.success, trigger: model.plates.filter { $0.print?.state == .printed }.count) { old, new in new > old }
        .alert("Platte umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { p in
            TextField("Name", text: $newName)
            Button("Sichern") {
                let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { p.name = n }
            }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    private var row: some View {
        HStack(spacing: 6) {
            ForEach(model.plates) { p in
                chip(p).id(p.id)
            }
            Button { withAnimation(.snappy) { model.addPlate() } } label: {
                Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Neue Platte")
        }
        .padding(5)
    }

    @ViewBuilder private func chip(_ p: Plate) -> some View {
        if p.id == model.plate.id {
            // Gewählte Platte: noch einmal tippen zeigt die Aktionen
            Menu { actions(p) } label: { label(p, selected: true) }
                .buttonStyle(PressStyle())
        } else {
            Button { withAnimation(.snappy(duration: 0.25)) { model.selectPlate(p.id) } } label: { label(p, selected: false) }
                .buttonStyle(PressStyle())
                .contextMenu { actions(p) }
        }
    }

    @ViewBuilder private func actions(_ p: Plate) -> some View {
        if p.print?.state != .printed {
            Button { p.print = .manual() } label: { Label("Als gedruckt markieren", systemImage: "checkmark.circle") }
        }
        if p.print != nil {
            Button { p.print = nil } label: { Label("Markierung entfernen", systemImage: "circle.dashed") }
        }
        Divider()
        Button { newName = p.name; renaming = p } label: { Label("Umbenennen", systemImage: "pencil") }
        Button { withAnimation(.snappy) { model.duplicatePlate(p) } } label: { Label("Duplizieren", systemImage: "plus.square.on.square") }
        Button(role: .destructive) { withAnimation(.snappy) { model.deletePlate(p) } } label: {
            Label("Platte entfernen", systemImage: "trash")
        }
    }

    private func label(_ p: Plate, selected: Bool) -> some View {
        HStack(spacing: 9) {
            PlateThumbnail(plate: p, settings: model.settings) { model.filamentColor($0) }
                .frame(width: 38, height: 38)
                .overlay(alignment: .bottomTrailing) { stateBadge(p.print?.state).offset(x: 5, y: 5) }
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text(status(p)).font(.caption2).foregroundStyle(stateColor(p.print?.state)).lineLimit(1)
            }
            .frame(maxWidth: 110, alignment: .leading)
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .frame(height: 52)
        .background(Color.white.opacity(selected ? 0.16 : 0.0001), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func status(_ p: Plate) -> String {
        switch p.print?.state {
        case .sent: return "Gesendet"
        case .printing: return "Druckt"
        case .printed: return "Gedruckt"
        case .failed: return "Abgebrochen"
        case nil: return p.objects.isEmpty ? "Leer" : p.objects.count == 1 ? "1 Objekt" : "\(p.objects.count) Objekte"
        }
    }

    private func stateColor(_ s: PlatePrint.State?) -> Color {
        switch s {
        case .printed: return Theme.success
        case .failed: return Theme.danger
        case .sent, .printing: return Theme.info
        case nil: return Theme.textSecondary
        }
    }

    @ViewBuilder private func stateBadge(_ s: PlatePrint.State?) -> some View {
        if let s {
            let symbol = s == .printed ? "checkmark.circle.fill" : s == .failed ? "xmark.circle.fill" : "clock.fill"
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white, stateColor(s))
                .background(Circle().fill(Theme.panel).padding(-1.5))
                .transition(.scale.combined(with: .opacity))
        }
    }
}

/// Platte von oben: jedes Objekt als Fläche in seiner Farbe
private struct PlateThumbnail: View {
    let plate: Plate
    let settings: SliceSettings
    let color: (Int) -> String

    var body: some View {
        // Außerhalb der Zeichenfläche lesen, damit Änderungen beobachtet werden
        let items = plate.objects.map { (lo: $0.worldMin, hi: $0.worldMax, color: Color(uiColor: SceneCoordinator.displayColor(hex: color($0.filament)))) }
        Canvas { ctx, size in
            let k = min(size.width / settings.bedSizeX, size.height / settings.bedSizeY)
            let w = settings.bedSizeX * k, h = settings.bedSizeY * k
            let ox = (size.width - w) / 2, oy = (size.height - h) / 2
            let bed = Path(roundedRect: CGRect(x: ox, y: oy, width: w, height: h), cornerRadius: 6)
            ctx.fill(bed, with: .color(.white.opacity(0.2)))
            ctx.clip(to: bed)
            for i in items {
                let r = CGRect(x: ox + (i.lo.x - settings.bedOriginX) * k, y: oy + h - (i.hi.y - settings.bedOriginY) * k,
                               width: max(2, (i.hi.x - i.lo.x) * k), height: max(2, (i.hi.y - i.lo.y) * k))
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(i.color))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 1.5), with: .color(.white.opacity(0.55)), lineWidth: 0.75)
            }
        }
    }
}
