import SwiftUI

/// Erster Bildschirm: Datei öffnen oder mit der Kugel ausprobieren
struct StartScreen: View {
    let model: AppModel
    @Binding var importing: Bool
    @State private var shown = false
    @State private var showAbout = false
    @State private var session = AppModel.savedSession

    var body: some View {
        VStack(spacing: 30) {
            VStack(spacing: 10) {
                Text("Was möchtest du drucken?")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                Text("Öffne ein Modell oder zieh es einfach auf die Platte.")
                    .font(.title3)
                    .foregroundStyle(Theme.textSecondary)
            }
            .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                StartTile(title: "Datei öffnen", text: "STL, 3MF oder Projekt", prominent: true) {
                    importing = true
                } art: {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.white)
                        .symbolRenderingMode(.hierarchical)
                }
                StartTile(title: "Testobjekt", text: "Eine Kugel zum Ausprobieren", prominent: false) {
                    Task { await model.loadSample() }
                } art: { LayeredBall().frame(width: 74, height: 74) }
            }

            if model.history.canUndo {
                // Nach „Platte leeren“ oder dem Entfernen des letzten Objekts
                Button { withAnimation(.smooth) { model.history.undo() } } label: {
                    Label("Rückgängig", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
                .keyboardShortcut("z", modifiers: .command)
            }

            if let session, !model.history.canUndo {
                Button { Task { await model.resumeSession() } } label: {
                    Label("Weitermachen: \(session)", systemImage: "clock.arrow.circlepath").lineLimit(1)
                }
                .buttonStyle(SecondaryButtonStyle(tint: Theme.accent))
            }

            if !model.recentFiles.isEmpty {
                VStack(spacing: 10) {
                    Text("Zuletzt geöffnet").font(.subheadline).foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 8) {
                        ForEach(model.recentFiles.prefix(4)) { f in
                            Button {
                                Task { await model.importFiles([f.url]) }
                            } label: {
                                Label((f.name as NSString).deletingPathExtension,
                                      systemImage: f.name.lowercased().hasSuffix("3mf") ? "shippingbox" : "cube")
                                    .lineLimit(1)
                                    .frame(maxWidth: 170)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
            }

            Button("Über Lamina, Lizenzen und Quellcode") { showAbout = true }
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .hoverEffect()
        }
        .padding(24)
        .sheet(isPresented: $showAbout) { AboutView() }
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.97)
        .onAppear { withAnimation(.smooth(duration: 0.6)) { shown = true } }
    }
}

private struct StartTile<Art: View>: View {
    let title: String
    let text: String
    let prominent: Bool
    let action: () -> Void
    @ViewBuilder let art: () -> Art

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                art().frame(height: 84, alignment: .topLeading)
                Spacer(minLength: 16)
                Text(title).font(.system(.title2, design: .rounded).weight(.bold)).foregroundStyle(.white)
                Text(text).font(.subheadline)
                    .foregroundStyle(.white.opacity(prominent ? 0.9 : 0.6))
                    .padding(.top, 3)
            }
            .padding(22)
            .frame(width: 250, height: 200, alignment: .leading)
            .background(prominent ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.cardRaised.opacity(0.92)),
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.12)))
        }
        .buttonStyle(PressStyle())
        .hoverEffect(.lift)
    }
}

/// Kugel aus einzelnen Schichten
struct LayeredBall: View {
    var body: some View {
        Canvas { ctx, size in
            let n = 9, h = size.height / CGFloat(n), r = size.width / 2
            for i in 0..<n {
                let y = (CGFloat(i) + 0.5) * h
                let half = sqrt(max(0, r * r - (y - r) * (y - r)))
                let rect = CGRect(x: r - half, y: y - h * 0.36, width: half * 2, height: h * 0.72)
                let t = Double(i) / Double(n - 1)
                ctx.fill(Path(roundedRect: rect, cornerRadius: h * 0.36),
                         with: .color(Color(.sRGB, red: 1.0 - 0.12 * t, green: 0.68 - 0.36 * t, blue: 0.3 - 0.25 * t)))
            }
        }
    }
}

/// Gibt beim Drücken leicht nach
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? 0.05 : 0)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}
