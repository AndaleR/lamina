import SlicerKit
import SwiftUI

/// Auswahl der Objekte aus einem 3MF-Projekt (nach Platten gruppiert)
struct ThreeMFPicker: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let p = model.pending3MF {
                List {
                    ForEach(p.file.plates, id: \.self) { plate in
                        Section {
                            ForEach(p.file.entries.filter { $0.plate == plate }) { entry in
                                Toggle(isOn: binding(for: entry.id)) {
                                    VStack(alignment: .leading) {
                                        Text(entry.name)
                                        Text("\(entry.triangleCount.formatted()) Dreiecke")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .tint(Theme.accent)
                                .listRowBackground(Theme.card)
                            }
                        } header: {
                            HStack {
                                Text(plate == 0 ? "Objekte" : "Platte \(plate)")
                                Spacer()
                                Button("Nur diese Platte") { selectPlate(plate) }
                                    .font(.caption)
                                    .textCase(nil)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.panel)
                .navigationTitle(p.fileName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Abbrechen") { model.pending3MF = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Importieren (\(p.selection.count))") {
                            Task { await model.confirm3MF() }
                        }
                        .disabled(p.selection.isEmpty)
                    }
                    ToolbarItem(placement: .bottomBar) {
                        HStack {
                            Button("Alle") { model.pending3MF?.selection = Set(p.file.entries.map(\.id)) }
                            Spacer()
                            Button("Keine") { model.pending3MF?.selection = [] }
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func binding(for id: Int) -> Binding<Bool> {
        Binding(
            get: { model.pending3MF?.selection.contains(id) ?? false },
            set: { on in
                if on { model.pending3MF?.selection.insert(id) } else { model.pending3MF?.selection.remove(id) }
            })
    }

    private func selectPlate(_ plate: Int) {
        guard let p = model.pending3MF else { return }
        model.pending3MF?.selection = Set(p.file.entries.filter { $0.plate == plate }.map(\.id))
    }
}
