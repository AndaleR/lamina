import SlicerKit
import SwiftUI

/// Version, Quellcode, Lizenz und Herkunft fremder Bestandteile (Langfassung: NOTICE.md)
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private struct Part: Identifiable {
        let name: String, license: String, text: String, url: String
        var id: String { name }
    }

    private let parts = [
        Part(name: "Bambu Studio", license: "AGPL-3.0, Bambu Lab und Mitwirkende",
             text: "Drucker-, Prozess- und Filamentprofile, G-Code-Vorlagen, Messwerte und Formel für die Spülmengen, deutsche Fehlertexte. Die Abläufe beim Filamentwechsel und das Format bemalter Flächen sind danach nachgebaut.",
             url: "https://github.com/bambulab/BambuStudio"),
        Part(name: "OrcaSlicer", license: "AGPL-3.0, OrcaSlicer-Projekt",
             text: "Filamentbibliothek (Einträge mit „Orca/“).",
             url: "https://github.com/OrcaSlicer/OrcaSlicer"),
        Part(name: "PrusaSlicer und Slic3r", license: "AGPL-3.0, Prusa Research, Alessandro Ranellucci und Mitwirkende",
             text: "Grundlage von Bambu Studio und OrcaSlicer.",
             url: "https://github.com/prusa3d/PrusaSlicer"),
        Part(name: "Clipper2", license: "Boost Software License 1.0, Angus Johnson",
             text: "Berechnungen mit Flächen und Umrissen.",
             url: "https://github.com/AngusJohnson/Clipper2")
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Version", value: LaminaInfo.version)
                    Link(destination: LaminaInfo.sourceURL) {
                        Label("Quellcode auf GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    NavigationLink { LicenseText() } label: {
                        Label("Lizenztext (AGPL-3.0)", systemImage: "doc.text")
                    }
                } footer: {
                    Text("© 2026 Andreas Rinnerer. Lamina ist freie Software unter der GNU Affero General Public License, Version 3. Du darfst den Quellcode ansehen, ändern und unter derselben Lizenz weitergeben. Es gibt keine Gewährleistung.")
                }
                Section {
                    ForEach(parts) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Link(p.name, destination: URL(string: p.url)!).font(.headline)
                            Text(p.license).font(.caption).foregroundStyle(Theme.textSecondary)
                            Text(p.text).font(.subheadline)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Bestandteile anderer Projekte")
                } footer: {
                    Text("Lamina ist ein unabhängiges Projekt und steht in keiner Verbindung zu Bambu Lab. Produktnamen sind Marken ihrer Inhaber und dienen nur der Beschreibung.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.panel)
            .tint(Theme.accent)
            .navigationTitle("Über Lamina")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .largeSheet()
    }
}

private struct LicenseText: View {
    @State private var lines: [String] = []

    var body: some View {
        ScrollView {
            // Absatzweise, damit der lange Text sofort erscheint
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
            }
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: 680, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.panel)
        .navigationTitle("GNU AGPL 3.0")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if lines.isEmpty { lines = LaminaInfo.licenseText().components(separatedBy: "\n\n") } }
    }
}
