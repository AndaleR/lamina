import BambuLAN
import Foundation
import Network

/// Schritt-für-Schritt-Diagnose der Druckerverbindung (MQTT 8883, FTPS 990, TLS-Varianten).
public enum BambuDiagnostics {
    public struct Line: Identifiable, Sendable {
        public let id = UUID()
        public let ok: Bool?      // nil = Info
        public let text: String
        public init(ok: Bool?, text: String) { self.ok = ok; self.text = text }
    }

    public static func run(config: BambuPrinterConfig, accessCode: String,
                           report: @escaping @Sendable (Line) -> Void) async {
        let host = config.host.trimmingCharacters(in: .whitespaces)
        let ftp = config.ftpPort, mqtt = config.mqttPort
        if config.connection != .direct {
            report(Line(ok: nil, text: "Verbindung über \(config.connection.title) (\(host))"))
        }

        // 1. Ports
        for (port, name) in [(mqtt, "MQTT"), (ftp, "FTPS"), (6000, "Datei-Tunnel")] {
            let ok = await tcpReachable(host: host, port: UInt16(port))
            report(Line(ok: ok, text: "Port \(port) (\(name)): \(ok ? "offen" : "nicht erreichbar")"))
        }

        // 1b. Port 21 und unverschlüsselte Begrüßung auf 990
        let p21 = await tcpReachable(host: host, port: 21)
        report(Line(ok: nil, text: "Port 21 (FTP): \(p21 ? "offen" : "geschlossen")"))
        let plain = await plainGreeting(host: host, port: UInt16(ftp))
        report(Line(ok: nil, text: "Port \(ftp) unverschlüsselt: \(plain)"))

        // 2. TLS 1.2 über Secure Transport (bisheriges Verfahren)
        let st = await Task.detached { () -> (Bool, String) in
            var info = [CChar](repeating: 0, count: 300)
            let cap = info.count
            let rc = bl_tls_probe(host, Int32(ftp), 8, &info, cap)
            return (Int(rc) == Int(BL_OK), String(cString: info))
        }.value
        report(Line(ok: st.0, text: "FTPS-TLS 1.2 (Secure Transport): \(st.1)"))

        // 3. TLS über Network.framework (1.2 oder 1.3)
        let nw = NWFTP(host: host, port: UInt16(ftp))
        let greeting = await nw.connect()
        guard greeting.ok else {
            report(Line(ok: false, text: "FTPS-TLS (Network.framework): \(greeting.text)"))
            return
        }
        report(Line(ok: true, text: "FTPS-TLS (Network.framework): \(await nw.tlsVersion) – \(greeting.text)"))

        // 4. Anmeldung
        let user = await nw.command("USER bblp")
        let pass = await nw.command("PASS \(accessCode)")
        let loginOK = pass.hasPrefix("230")
        report(Line(ok: loginOK, text: "Anmeldung: \(user.prefix(40)) / \(loginOK ? "230 angemeldet" : pass)"))
        guard loginOK else { await nw.close(); return }

        _ = await nw.command("PBSZ 0")
        let prot = await nw.command("PROT P")
        report(Line(ok: prot.hasPrefix("200"), text: "PROT P: \(prot)"))
        _ = await nw.command("TYPE I")
        let pwd = await nw.command("PWD")
        report(Line(ok: nil, text: "Verzeichnis: \(pwd)"))

        // 5. Test-Upload über Network.framework (Datenkanal mit Sitzungs-Wiederverwendung?)
        let pasv = await nw.command("PASV")
        guard pasv.hasPrefix("227"), let dataPort = parsePASV(pasv) else {
            report(Line(ok: false, text: "PASV: \(pasv)"))
            await nw.close()
            return
        }
        let up = await nw.uploadTest(port: dataPort, name: "lamina_test.txt",
                                     data: Data("Lamina Verbindungstest\n".utf8))
        report(Line(ok: up.hasPrefix("226") || up.hasPrefix("250"), text: "Test-Upload: \(up)"))
        _ = await nw.command("DELE lamina_test.txt")
        await nw.close()
    }

    static func parsePASV(_ s: String) -> UInt16? {
        guard let a = s.firstIndex(of: "("), let b = s.firstIndex(of: ")") else { return nil }
        let n = s[s.index(after: a)..<b].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 6 else { return nil }
        return UInt16(n[4] * 256 + n[5])
    }

    /// Verbindet ohne TLS und wartet 8 s auf Daten vom Server
    static func plainGreeting(host: String, port: UInt16) async -> String {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let done = OnceFlag()
            conn.stateUpdateHandler = { state in
                if case .ready = state {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, isComplete, _ in
                        guard done.set() else { return }
                        conn.cancel()
                        if let data, !data.isEmpty {
                            let hex = data.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
                            let txt = String(decoding: data.prefix(80), as: UTF8.self)
                                .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
                            cont.resume(returning: "\(data.count) Bytes: \(txt) [\(hex)]")
                        } else {
                            cont.resume(returning: isComplete ? "Verbindung vom Drucker geschlossen" : "keine Daten")
                        }
                    }
                } else if case .failed(let e) = state, done.set() {
                    cont.resume(returning: "Fehler \(e)")
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                if done.set() { conn.cancel(); cont.resume(returning: "8 s lang keine Daten (Server wartet auf den Client)") }
            }
        }
    }

    static func tcpReachable(host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { cont in
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let done = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if done.set() { conn.cancel(); cont.resume(returning: true) }
                case .failed, .waiting:
                    if done.set() { conn.cancel(); cont.resume(returning: false) }
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if done.set() { conn.cancel(); cont.resume(returning: false) }
            }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private var flag = false
    private let lock = NSLock()
    func set() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}

/// Minimaler FTPS-Client auf Network.framework (implizites TLS)
actor NWFTP {
    let host: String
    private var conn: NWConnection?
    private var buffer = Data()
    private(set) var tlsVersion = "?"

    let port: UInt16

    init(host: String, port: UInt16 = 990) { self.host = host; self.port = port }

    static func tlsParameters(host: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(sec, true)
        sec_protocol_options_set_tls_server_name(sec, "bambu-\(host)")
        sec_protocol_options_set_verify_block(sec, { _, _, complete in complete(true) }, .global())
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }

    func connect() async -> (ok: Bool, text: String) {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 990, using: Self.tlsParameters(host: host))
        conn = c
        let ready: String? = await withCheckedContinuation { cont in
            let done = OnceFlag()
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: if done.set() { cont.resume(returning: nil) }
                case .failed(let e): if done.set() { cont.resume(returning: "\(e)") }
                case .waiting(let e): if done.set() { cont.resume(returning: "wartet: \(e)") }
                default: break
                }
            }
            c.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                if done.set() { cont.resume(returning: "Zeitlimit beim TLS-Handshake") }
            }
        }
        if let ready { return (false, ready) }
        if let meta = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            let v = sec_protocol_metadata_get_negotiated_tls_protocol_version(meta.securityProtocolMetadata)
            tlsVersion = v == .TLSv13 ? "TLS 1.3" : (v == .TLSv12 ? "TLS 1.2" : "TLS ?")
        }
        let g = await readReply()
        return g.isEmpty ? (false, "keine Begrüßung") : (true, g)
    }

    private func receiveChunk() async -> Data? {
        guard let conn else { return nil }
        return await withCheckedContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
                cont.resume(returning: error == nil ? data : nil)
            }
        }
    }

    func readReply() async -> String {
        var last = ""
        var first = ""
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let r = buffer.range(of: Data([0x0A])) {
                let line = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                buffer.removeSubrange(..<r.upperBound)
                if first.isEmpty { first = String(line.prefix(3)) }
                last = line
                if line.count >= 4, line.hasPrefix(first), line[line.index(line.startIndex, offsetBy: 3)] == " " {
                    return line
                }
                continue
            }
            guard let d = await receiveChunk(), !d.isEmpty else { break }
            buffer.append(d)
        }
        return last.isEmpty ? "" : last
    }

    func command(_ cmd: String) async -> String {
        guard let conn else { return "keine Verbindung" }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            conn.send(content: Data((cmd + "\r\n").utf8), completion: .contentProcessed { _ in cont.resume() })
        }
        let r = await readReply()
        return r.isEmpty ? "keine Antwort" : r
    }

    func uploadTest(port: UInt16, name: String, data: Data) async -> String {
        let dc = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!,
                              using: Self.tlsParameters(host: host))
        guard let conn else { return "keine Verbindung" }
        // STOR senden, parallel Daten-TLS aufbauen
        conn.send(content: Data("STOR \(name)\r\n".utf8), completion: .contentProcessed { _ in })
        let ready: String? = await withCheckedContinuation { cont in
            let done = OnceFlag()
            dc.stateUpdateHandler = { state in
                switch state {
                case .ready: if done.set() { cont.resume(returning: nil) }
                case .failed(let e): if done.set() { cont.resume(returning: "\(e)") }
                default: break
                }
            }
            dc.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                if done.set() { cont.resume(returning: "Zeitlimit") }
            }
        }
        if let ready {
            dc.cancel()
            let r = await readReply()
            return "Datenkanal-TLS: \(ready) | Server: \(r)"
        }
        let r150 = await readReply()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            dc.send(content: data, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { _ in cont.resume() })
        }
        dc.cancel()
        let fin = await readReply()
        return "\(r150) → \(fin.isEmpty ? "keine Bestätigung" : fin)"
    }

    func close() {
        conn?.send(content: Data("QUIT\r\n".utf8), completion: .contentProcessed { _ in })
        conn?.cancel()
        conn = nil
    }
}
