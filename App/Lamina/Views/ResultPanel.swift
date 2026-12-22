import SlicerKit
import SwiftUI

struct ResultPanel: View {
    @Bindable var model: AppModel
    @Binding var exporting: Bool
    @Binding var sending: Bool

    var body: some View {
        VStack(spacing: 12) {
            if let r = model.result {
                summary(r)
                actions
                if !r.warnings.isEmpty {
                    Card("Hinweise", symbol: "exclamationmark.bubble") {
                        ForEach(r.warnings, id: \.self) { Notice(text: $0) }
                    }
                }
                legend
            } else {
                Card {
                    EmptyState(symbol: "square.3.layers.3d.down.right", title: "Noch nicht gesliced",
                               text: "Lege Objekte auf die Platte und tippe oben auf „Slicen“.")
                }
            }
        }
    }

    private func summary(_ r: SliceResult) -> some View {
        Card("Druckauftrag", symbol: "clock.badge.checkmark") {
            if model.resultIsStale {
                Notice(text: "Objekte oder Einstellungen wurden geändert – bitte neu slicen.",
                       symbol: "arrow.triangle.2.circlepath")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(formatTime(r.printTime))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("geschätzte Druckzeit")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 8) {
                StatTile(value: String(format: "%.0f g", r.filamentGrams), label: "Filament", symbol: "scalemass")
                StatTile(value: String(format: "%.2f m", r.filamentMeters), label: "Länge", symbol: "ruler")
                StatTile(value: "\(r.layerCount)", label: "Schichten", symbol: "square.3.layers.3d")
            }
            FilamentUseRows(result: r)
            if r.plan.isMulti && r.filamentChanges > 30 && r.flushGrams > 5 {
                Notice(text: "Jeder Farbwechsel spült Filament. Einfarbige Objekte einzeln nacheinander zu drucken spart hier viel Material und Zeit.",
                       symbol: "leaf", tint: Theme.info)
            }
            ValueRow(title: "Drucker", value: "\(model.settings.printerModelInfo?.shortName ?? "") · \(model.settings.nozzle) mm")
            ValueRow(title: "G-Code", value: ByteCountFormatter.string(fromByteCount: Int64(r.gcode.count), countStyle: .file))
        }
    }

    private var actions: some View {
        Card("Ausgabe", symbol: "paperplane") {
            Button { sending = true } label: {
                Label("An \(model.printer?.name ?? "Drucker") senden", systemImage: "paperplane.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.resultIsStale || !model.printerReady)

            Button { exporting = true } label: {
                Label("G-Code exportieren", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(model.resultIsStale)

            if !model.printerReady {
                Text("Zum direkten Drucken zuerst im Reiter „Drucker“ die Verbindung einrichten.")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            } else if let p = model.printer {
                Label(p.connection.title, systemImage: p.connection.symbol)
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private var legend: some View {
        Card("Vorschau", symbol: "eye") {
            ToggleRow(title: "Nur aktuelle Schicht", isOn: $model.onlyCurrentLayer)
            ToggleRow(title: "Modelle einblenden", isOn: $model.showModelsInPreview)
            if model.result?.plan.isMulti ?? false {
                ToggleRow(title: "Nach Filament einfärben", isOn: $model.previewByFilament)
            }
            RowDivider()
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(PathKind.allCases, id: \.self) { kind in
                    let visible = !model.hiddenKinds.contains(kind)
                    Button {
                        if visible { model.hiddenKinds.insert(kind) } else { model.hiddenKinds.remove(kind) }
                    } label: {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(swatch(kind))
                                .frame(width: 14, height: 14)
                                .opacity(visible ? 1 : 0.25)
                            Text(kind.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(visible ? .white : Theme.textTertiary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: visible ? "eye" : "eye.slash")
                                .font(.caption2)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(8)
                        .background(Color.white.opacity(visible ? 0.06 : 0.02),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func swatch(_ k: PathKind) -> Color {
        let c = SceneCoordinator.color(for: k)
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}

/// Verbrauch je Filament und Aufwand für Farbwechsel
struct FilamentUseRows: View {
    let result: SliceResult

    var body: some View {
        ForEach(Array(result.plan.used.enumerated()), id: \.offset) { i, u in
            HStack(spacing: 10) {
                FilamentSwatch(hex: u.settings.filamentColor, size: 16)
                Text(u.settings.filamentTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Text(String(format: "%.1f g", result.usedGrams.indices.contains(i) ? result.usedGrams[i] : 0))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.textSecondary)
            }
        }
        if result.plan.isMulti {
            ValueRow(title: "Farbwechsel", value: String(format: "%d (%.1f g gespült)", result.filamentChanges, result.flushGrams))
        }
    }
}

func formatTime(_ t: TimeInterval) -> String {
    let s = Int(t.rounded())
    let h = s / 3600, m = (s % 3600) / 60
    return h > 0 ? "\(h) h \(m) min" : "\(m) min \(s % 60) s"
}
