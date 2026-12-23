// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SlicerCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SlicerKit", targets: ["SlicerKit"])
    ],
    targets: [
        // C++-Kern (Clipper2 + Slicer). Öffentlich ist nur die C-Schnittstelle in include/.
        .target(
            name: "SlicerEngine",
            path: "Sources/SlicerEngine",
            exclude: ["clipper2/LICENSE-Clipper2.txt"],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("clipper2"),
                .define("NDEBUG", .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedLibrary("z") // zlib für 3MF (ZIP)
            ]
        ),
        // Bambu-Lab-LAN: FTPS-Upload + MQTT (C, Secure Transport wegen TLS-Sitzungs-Wiederverwendung)
        .target(
            name: "BambuLAN",
            path: "Sources/BambuLAN",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        // Swift-Schicht über der C-Schnittstelle
        .target(
            name: "SlicerKit",
            dependencies: ["SlicerEngine", "BambuLAN"],
            path: "Sources/SlicerKit",
            resources: [
                // Druckerprofile aus Bambu Studio (AGPL-3.0), erzeugt mit Tools/gen_bambu_profiles.py
                .copy("Resources/error_texts.bin"),
                .copy("Resources/AGPL-3.0.txt"),
                .copy("Resources/bambu_profiles.json")
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
