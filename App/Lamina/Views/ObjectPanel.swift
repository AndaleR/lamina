import SlicerKit
import SwiftUI

struct ObjectPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            if model.objects.isEmpty {
                Card {
                    EmptyState(symbol: "cube.transparent", title: "Noch keine Objekte",
                               text: "Ziehe STL- oder 3MF-Dateien auf die Platte oder importiere sie über das Plus links.")
                }
            } else {
                Card("Auf der Platte", symbol: "square.grid.3x3.topleft.filled",
                     trailing: AnyView(Text("\(model.objects.count)").font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textSecondary))) {
                    VStack(spacing: 6) {
                        ForEach(model.objects) { o in
                            ObjectRow(object: o, model: model)
                        }
                    }
                    if !model.allObjectsFit {
                        Notice(text: "Rot markierte Objekte liegen außerhalb des Bauraums.", tint: Theme.danger)
                    }
                    HStack(spacing: 8) {
                        Button { model.arrange() } label: { Label("Anordnen", systemImage: "square.grid.2x2") }
                            .buttonStyle(SecondaryButtonStyle())
                        Spacer()
                        Button(role: .destructive) { model.deleteAll() } label: {
                            Label("Alle entfernen", systemImage: "trash")
                        }
                        .buttonStyle(SecondaryButtonStyle(tint: Theme.danger))
                    }
                }
            }

            if !model.objects.isEmpty && model.filamentCount > 1 {
                colorChangeCard
            }

            if let o = model.selected {
                SelectedObjectCards(object: o, model: model)
            }
        }
    }
}

private extension ObjectPanel {
    var topHeight: Double { model.objects.map(\.size.z).max() ?? 0 }

    var colorChangeCard: some View {
        Card("Farbwechsel nach Höhe", symbol: "paintpalette") {
            if !model.settings.supportsMulticolor {
                Notice(text: "Mehrfarbiger Druck wird für dieses Druckermodell noch nicht unterstützt.")
            }
            if model.colorChanges.isEmpty {
                Text("Ab einer Höhe mit einem anderen Filament weiterdrucken, zum Beispiel für farbige Schrift auf einem Schild. In der Vorschau geht das auch direkt an der gewählten Schicht.")
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.colorChanges) { c in
                VStack(spacing: 8) {
                    NumberRow(title: "Ab Höhe", value: Binding(
                        get: { c.z },
                        set: { v in update(c.id) { $0.z = v } }),
                        unit: "mm", step: model.settings.layerHeight, range: 0.05...max(0.1, model.settings.maxHeight))
                    HStack(spacing: 8) {
                        FilamentSwatch(hex: model.filamentColor(c.filament), size: 18)
                        MenuRow(title: "Filament", selection: Binding(
                            get: { min(c.filament, model.filamentCount - 1) },
                            set: { v in update(c.id) { $0.filament = v } }),
                            options: Array(0..<model.filamentCount), label: { model.filamentName($0) })
                        Button(role: .destructive) {
                            model.colorChanges.removeAll { $0.id == c.id }
                        } label: { Image(systemName: "trash") }
                            .foregroundStyle(Theme.danger)
                    }
                    if c.z >= topHeight {
                        Text("Liegt über dem höchsten Objekt und hat keine Wirkung.")
                            .font(.caption).foregroundStyle(Theme.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                RowDivider()
            }
            Button {
                let z = model.colorChanges.last.map { min(topHeight, $0.z + 2) } ?? topHeight / 2
                let next = model.colorChanges.last?.filament == 1 ? 0 : 1
                model.addColorChange(z: (z * 100).rounded() / 100, filament: next)
            } label: { Label("Farbwechsel hinzufügen", systemImage: "plus") }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
        }
    }

    func update(_ id: UUID, _ change: (inout ColorChange) -> Void) {
        guard let i = model.colorChanges.firstIndex(where: { $0.id == id }) else { return }
        change(&model.colorChanges[i])
    }
}

private struct ObjectRow: View {
    let object: PlateObject
    let model: AppModel

    var body: some View {
        let selected = object.id == model.selectedID
        let fits = object.fits(bedX: model.settings.bedSizeX, bedY: model.settings.bedSizeY,
                               maxZ: model.settings.maxHeight)
        Button {
            model.selectedID = object.id
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.06)))
                        .frame(width: 36, height: 36)
                    Image(systemName: selected ? "cube.fill" : "cube")
                        .foregroundStyle(selected ? .white : Theme.textSecondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(object.name).font(.subheadline.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                    Text(String(format: "%.1f × %.1f × %.1f mm", object.size.x, object.size.y, object.size.z))
                        .font(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if model.filamentCount > 1 {
                    FilamentSwatch(hex: model.filamentColor(object.filament), size: 16)
                }
                if !fits {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                }
            }
            .padding(8)
            .background(selected ? Theme.accent.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.5) : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

private struct SelectedObjectCards: View {
    @Bindable var object: PlateObject
    let model: AppModel

    var body: some View {
        Card("Ausgewählt", symbol: "scope") {
            InputField(title: "Name", text: $object.name, capitalization: .sentences, monospaced: false)
            if model.filamentCount > 1 {
                HStack(spacing: 8) {
                    FilamentSwatch(hex: model.filamentColor(object.filament), size: 18)
                    MenuRow(title: "Filament", selection: Binding(
                        get: { min(object.filament, model.filamentCount - 1) },
                        set: { object.filament = $0; model.objectChanged() }),
                        options: Array(0..<model.filamentCount), label: { model.filamentName($0) })
                }
            }
            HStack(spacing: 8) {
                StatTile(value: String(format: "%.1f", object.size.x), label: "Breite mm", symbol: "arrow.left.and.right")
                StatTile(value: String(format: "%.1f", object.size.y), label: "Tiefe mm", symbol: "arrow.up.and.down")
                StatTile(value: String(format: "%.1f", object.size.z), label: "Höhe mm", symbol: "arrow.up.to.line")
            }
            HStack(spacing: 8) {
                Button { model.duplicateSelected() } label: { Label("Duplizieren", systemImage: "plus.square.on.square") }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button(role: .destructive) { model.deleteSelected() } label: { Label("Entfernen", systemImage: "trash") }
                    .buttonStyle(SecondaryButtonStyle(tint: Theme.danger))
            }
        }

        Card("Position", symbol: "move.3d") {
            NumberRow(title: "X (Mitte)", value: bind(\.position.x), unit: "mm", step: 1, range: -500...1000, digits: 1)
            NumberRow(title: "Y (Mitte)", value: bind(\.position.y), unit: "mm", step: 1, range: -500...1000, digits: 1)
            HStack(spacing: 8) {
                Button {
                    object.position = model.bedCenter
                    model.objectChanged()
                } label: { Label("Bettmitte", systemImage: "scope") }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button {
                    model.moveMode.toggle()
                } label: {
                    Label(model.moveMode ? "Verschieben aktiv" : "Mit dem Finger",
                          systemImage: "hand.draw")
                }
                .buttonStyle(SecondaryButtonStyle(tint: model.moveMode ? Theme.accent : .white))
            }
        }

        Card("Drehung", symbol: "rotate.3d") {
            rotationRow("X", \.rotation.x)
            rotationRow("Y", \.rotation.y)
            rotationRow("Z", \.rotation.z)
            Button {
                object.rotation = .zero
                model.objectChanged()
            } label: { Label("Drehung zurücksetzen", systemImage: "arrow.counterclockwise") }
                .buttonStyle(SecondaryButtonStyle())
        }

        Card("Größe", symbol: "arrow.up.left.and.arrow.down.right") {
            NumberRow(title: "Skalierung", value: Binding(
                get: { object.scale * 100 },
                set: { object.scale = max(1, $0) / 100; model.objectChanged() }),
                unit: "%", step: 5, range: 1...2000, digits: 1)
            HStack(spacing: 6) {
                ForEach([50, 100, 150, 200], id: \.self) { p in
                    Button("\(p) %") {
                        object.scale = Double(p) / 100
                        model.objectChanged()
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: Int((object.scale * 100).rounded()) == p ? Theme.accent : .white))
                }
            }
            ValueRow(title: "Dreiecke", value: object.mesh.triangleCount.formatted())
        }
    }

    private func bind(_ kp: ReferenceWritableKeyPath<PlateObject, Double>) -> Binding<Double> {
        Binding(get: { object[keyPath: kp] }, set: { object[keyPath: kp] = $0; model.objectChanged() })
    }

    @ViewBuilder
    private func rotationRow(_ axis: String, _ kp: ReferenceWritableKeyPath<PlateObject, Double>) -> some View {
        HStack(spacing: 8) {
            NumberRow(title: axis, value: bind(kp), unit: "°", step: 15, range: -360...360, digits: 1)
            Button {
                var v = object[keyPath: kp] + 90
                if v > 180 { v -= 360 }
                object[keyPath: kp] = v
                model.objectChanged()
            } label: {
                Image(systemName: "rotate.right")
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .background(Theme.accent.opacity(0.12), in: Circle())
        }
    }
}
