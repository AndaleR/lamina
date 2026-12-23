# Hinweise zu Drittinhalten

Lamina, © 2026 Andreas Rinnerer, steht unter der GNU Affero General Public License v3.0 (siehe `LICENSE`).
Quellcode: https://github.com/AndaleR/lamina

Lamina hat einen eigenen Slice-Kern und eine eigene Oberfläche. Folgende Teile stammen aus anderen Projekten oder folgen ihnen.

## Übernommen

| Teil | Dateien | Herkunft | Lizenz |
|---|---|---|---|
| Drucker-, Prozess- und Filamentprofile, G-Code-Vorlagen | `SlicerCore/Sources/SlicerKit/Resources/bambu_profiles.json` (erzeugt mit `Tools/gen_bambu_profiles.py`) | Bambu Studio | AGPL-3.0 |
| Filamentbibliothek (Präfix „Orca/“) | ebenda | OrcaSlicer | AGPL-3.0 |
| Spülmengen: Messwerte und Berechnung | `SlicerCore/Sources/SlicerEngine/flush.cpp`, `sl_flush_volume` in `api.cpp` | Bambu Studio (`resources/flush`, `FlushVolPredictor.cpp`, `FlushVolCalculator`) | AGPL-3.0 |
| Deutsche Fehlertexte der Drucker | `SlicerCore/Sources/SlicerKit/Resources/error_texts.bin` (erzeugt mit `Tools/gen_error_texts.py`) | Bambu Studio (`resources/hms`) | AGPL-3.0 |
| Polygon-Operationen | `SlicerCore/Sources/SlicerEngine/clipper2/` | Clipper2, Angus Johnson | Boost Software License 1.0 |

Die übernommenen Daten sind umgeformt und zusammengefasst, die Berechnung der Spülmengen ist angepasst (Dezember 2026).

## Nach dem Vorbild von Bambu Studio neu geschrieben

- Format und Aufteilung bemalter Dreiecke (`color.cpp`, nach `TriangleSelector`)
- Ablauf des Filamentwechsels, Vorheizen und Abkühlen der Düsen, freier Fahrweg zum Wechsel (`gcode.cpp`, nach `GCode::set_extruder`, `PreCoolingInjector`, `get_path_of_change_filament`)
- Auswertung der G-Code-Vorlagen (`templ.*`), Aufbau der Druckdatei (`package.cpp`) und Druckerbefehle (`SlicerKit`)

Auch für diese Teile gilt die AGPL-3.0.

## Rechteinhaber

- Bambu Studio: Bambu Lab und Mitwirkende, https://github.com/bambulab/BambuStudio
- OrcaSlicer: OrcaSlicer-Projekt und Mitwirkende, https://github.com/OrcaSlicer/OrcaSlicer
- Beide bauen auf PrusaSlicer (Prusa Research, https://github.com/prusa3d/PrusaSlicer) und Slic3r (Alessandro Ranellucci) auf.
- Clipper2: Angus Johnson, https://github.com/AngusJohnson/Clipper2

## Marken

Lamina ist ein unabhängiges Projekt und steht in keiner Verbindung zu Bambu Lab. „Bambu Lab“, „X2D“, „A1“ u. a. sind Marken ihrer Inhaber und werden nur beschreibend verwendet.
