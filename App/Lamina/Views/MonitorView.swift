import AVFoundation
import SlicerKit
import SwiftUI

/// Druckansicht: Kamerabild, Fortschritt, Pause und Stopp
struct MonitorView: View {
    @State var monitor: PrintMonitor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var confirmStop = false
    @State private var retry = 0

    private var s: JobStatus { monitor.status }
    /// Kamera und Status laufen nur, solange die App sichtbar ist
    private var live: Bool { phase != .background }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { g in
                let wide = g.size.width > g.size.height
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
                layout {
                    camera
                        .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : g.size.width * 9 / 16)
                    ScrollView { details.padding(.bottom, 16) }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(width: wide ? min(380, g.size.width * 0.36) : nil)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
        .background(LinearGradient(colors: [Color(hex: 0x1B2029), Theme.canvas], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .task(id: live) { if live { await monitor.watchStatus() } }
        .task(id: "\(live)-\(retry)") { if live { await monitor.watchCamera() } }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("Druck wirklich stoppen?", isPresented: $confirmStop) {
            Button("Druck stoppen", role: .destructive) { Task { await monitor.send(.stop) } }
            Button("Weiterdrucken", role: .cancel) {}
        } message: {
            Text("Der Druck wird abgebrochen und lässt sich nicht fortsetzen.")
        }
        .alert("Befehl nicht bestätigt", isPresented: Binding(get: { monitor.commandMessage != nil },
                                                              set: { if !$0 { monitor.commandMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((monitor.commandMessage ?? "") + "\nBitte am Drucker nachsehen.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(monitor.printer.name).font(.system(.title3, design: .rounded).weight(.bold))
                if let j = s.jobName {
                    Text(j).font(.subheadline).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
            Spacer()
            if let on = s.lightOn {
                Button { Task { await monitor.send(.light(on: !on, nodes: s.lightNodes)) } } label: {
                    Image(systemName: on ? "lightbulb.fill" : "lightbulb")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(on ? Theme.warning : .white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(PressStyle())
                .disabled(monitor.pending != nil)
                .accessibilityLabel(on ? "Licht ausschalten" : "Licht einschalten")
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Schließen")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Kamera

    private var camera: some View {
        ZStack {
            Color.black
            CameraSurface(monitor: monitor).opacity(monitor.cameraRunning ? 1 : 0.35)
            if !monitor.cameraRunning {
                VStack(spacing: 14) {
                    if let p = monitor.cameraProblem {
                        Image(systemName: "video.slash").font(.system(size: 34)).foregroundStyle(Theme.textSecondary)
                        Text(p).font(.subheadline).multilineTextAlignment(.center).frame(maxWidth: 380)
                        Button("Erneut versuchen") { retry += 1 }.buttonStyle(SecondaryButtonStyle())
                            .frame(maxWidth: 220)
                    } else {
                        ProgressView().controlSize(.large).tint(.white)
                        Text("Kamera wird verbunden").font(.subheadline).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(24)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .animation(.smooth(duration: 0.3), value: monitor.cameraRunning)
    }

    // MARK: Status

    private var details: some View {
        VStack(spacing: 12) {
            progressCard
            if let e = s.errorCode, s.isActive || s.state == "FAILED" {
                errorCard(e)
            }
            ForEach(otherAlerts) { a in
                Notice(text: PrinterErrors.text(a.code, serial: monitor.printer.serial).map { $0 + " (\(a.display))" }
                       ?? "Der Drucker meldet \(a.display). Näheres steht auf seinem Display.",
                       symbol: a.level <= 2 ? "exclamationmark.triangle.fill" : "info.circle.fill",
                       tint: a.level <= 2 ? Theme.danger : a.level == 3 ? Theme.warning : Theme.info)
            }
            if let p = monitor.statusProblem {
                Notice(text: p + " Neuer Versuch läuft.", symbol: "wifi.exclamationmark", tint: Theme.warning)
            }
            if s.isActive { controls }
            if !s.temperatures.isEmpty {
                Card("Temperaturen") {
                    ForEach(s.temperatures) { t in
                        ValueRow(title: t.name, value: temperature(t))
                    }
                }
            }
        }
    }

    /// Höchstens vier, ohne den schon genannten Fehler
    private var otherAlerts: [PrinterAlertCode] {
        let serial = monitor.printer.serial
        let main = s.errorCode.flatMap { PrinterErrors.text($0, serial: serial) }
        var seen = Set<String>()
        return Array(s.alerts.filter { a in
            let t = PrinterErrors.text(a.code, serial: serial)
            return (t == nil || t != main) && seen.insert(t ?? a.code).inserted
        }.prefix(4))
    }

    /// Fehler im Klartext, dazu die Handgriffe, die der Drucker dafür anbietet
    private func errorCard(_ code: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                    Text(PrinterErrors.text(code, serial: monitor.printer.serial)
                         ?? "Der Drucker meldet einen Fehler, zu dem Lamina keinen Text kennt. Näheres steht auf seinem Display.")
                        .font(.body.weight(.medium)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Fehlercode \(code)").font(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                if s.isPaused && PrinterErrors.canRetryFilament(code) {
                    HStack(spacing: 10) {
                        if PrinterErrors.asksForExtrusion(code) {
                            control("Filament kommt", "checkmark", busy: monitor.pending == .filamentDone) { Task { await monitor.send(.filamentDone) } }
                        }
                        control("Erneut versuchen", "arrow.clockwise", tint: Theme.accent, busy: monitor.pending == .retryFilament) {
                            Task { await monitor.send(.retryFilament) }
                        }
                    }
                    .disabled(monitor.pending != nil)
                }
            }
        }
    }

    private var progressCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(s.title).font(.headline)
                        .foregroundStyle(s.isPaused ? Theme.warning : s.state == "FAILED" ? Theme.danger
                                         : s.state == "FINISH" ? Theme.success : .white)
                    Spacer()
                    if let st = s.stage {
                        Text(st).font(.caption).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.trailing)
                    }
                }
                if s.isActive || s.state == "FINISH", let p = s.percent {
                    Text("\(p) %")
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(p)))
                    GeometryReader { g in
                        Capsule().fill(Color.white.opacity(0.1))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Theme.accentGradient).frame(width: g.size.width * Double(p) / 100)
                            }
                    }
                    .frame(height: 8)
                    .animation(.smooth, value: p)
                }
                if s.isActive {
                    if let m = s.remainingMinutes, m > 0 {
                        ValueRow(title: "Noch", value: duration(m))
                        ValueRow(title: "Fertig um", value: Date().addingTimeInterval(Double(m) * 60)
                            .formatted(date: m > 720 ? .abbreviated : .omitted, time: .shortened))
                    }
                    if let l = s.layer, let t = s.totalLayers, t > 0 {
                        ValueRow(title: "Schicht", value: "\(l) von \(t)")
                    }
                } else if s.state == "IDLE" {
                    Text("Gerade läuft kein Druck.").font(.subheadline).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if s.isPaused {
                control("Fortsetzen", "play.fill", busy: monitor.pending == .resume) { Task { await monitor.send(.resume) } }
            } else {
                control("Pause", "pause.fill", busy: monitor.pending == .pause) { Task { await monitor.send(.pause) } }
                    .disabled(!s.isRunning)
                    .opacity(s.isRunning ? 1 : 0.4)
            }
            control("Stopp", "stop.fill", tint: Theme.danger, busy: monitor.pending == .stop) { confirmStop = true }
        }
        .disabled(monitor.pending != nil)
    }

    private func control(_ title: String, _ symbol: String, tint: Color = .white, busy: Bool,
                         run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 10) {
                if busy { ProgressView().tint(tint) } else { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
    }

    private func temperature(_ t: JobStatus.Temperature) -> String {
        let v = "\(Int(t.value.rounded())) °C"
        guard let z = t.target, z > 0 else { return v }
        return v + " / \(Int(z.rounded())) °C"
    }

    private func duration(_ m: Int) -> String { m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }
}

/// Zeigt H.264-Video oder Einzelbilder
private struct CameraSurface: UIViewRepresentable {
    let monitor: PrintMonitor

    func makeUIView(context: Context) -> CameraUIView {
        let v = CameraUIView()
        monitor.showFrame = { [weak v] f in v?.show(f) }
        return v
    }

    func updateUIView(_ v: CameraUIView, context: Context) {
        monitor.showFrame = { [weak v] f in v?.show(f) }
    }
}

final class CameraUIView: UIView {
    private let video = AVSampleBufferDisplayLayer()
    private let still = UIImageView()
    private var waitForKey = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        video.videoGravity = .resizeAspect
        layer.addSublayer(video)
        still.contentMode = .scaleAspectFit
        addSubview(still)
    }

    required init?(coder: NSCoder) { fatalError("nicht verwendet") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        CATransaction.commit()
        still.frame = bounds
    }

    func show(_ f: CameraFrame) {
        switch f {
        case .jpeg(let d):
            if let i = UIImage(data: d) { still.image = i }
        case .video(let b, let key):
            still.image = nil
            let r = video.sampleBufferRenderer
            // Nach App-Wechsel oder Dekodierfehler erst beim nächsten vollständigen Bild weitermachen
            if r.status == .failed || r.requiresFlushToResumeDecoding {
                r.flush()
                waitForKey = true
            }
            if waitForKey && !key { return }
            waitForKey = false
            r.enqueue(b)
        }
    }
}
