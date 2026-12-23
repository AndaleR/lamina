import Foundation

/// Version, Quellcode und Lizenz der App
public enum LaminaInfo {
    /// Version mit Build-Nummer, z. B. „1.0.19“
    public static let version: String = {
        let i = Bundle.main.infoDictionary
        let v = i?["CFBundleShortVersionString"] as? String ?? "0"
        let b = i?["CFBundleVersion"] as? String ?? "0"
        return "\(v).\(b)"
    }()

    public static let sourceURL = URL(string: "https://github.com/AndaleR/lamina")!

    /// Vollständiger Text der GNU AGPL 3.0
    public static func licenseText() -> String {
        guard let url = Bundle.module.url(forResource: "AGPL-3.0", withExtension: "txt"),
              let t = try? String(contentsOf: url, encoding: .utf8) else { return "https://www.gnu.org/licenses/agpl-3.0.html" }
        return t
    }
}
