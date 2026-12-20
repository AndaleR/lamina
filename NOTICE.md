# Hinweise zu Drittinhalten

Lamina steht unter der GNU Affero General Public License v3.0 (siehe `LICENSE`).

Die mitgelieferten Profile (`SlicerCore/Sources/SlicerKit/Resources/bambu_profiles.json`, erzeugt mit `Tools/gen_bambu_profiles.py`) enthalten Daten aus:

- **Bambu Studio** (Bambu Lab) – Drucker-, Prozess- und Filamentprofile sowie G-Code-Vorlagen, AGPL-3.0
- **OrcaSlicer** (OrcaSlicer-Projekt) – Filamentbibliothek (Präfix „Orca/“), AGPL-3.0

Die Template-Sprache (`SlicerCore/Sources/SlicerEngine/templ.*`) ist eine eigene Implementierung, die zu den Vorlagen von Bambu Studio/PrusaSlicer kompatibel ist.
Geometrie-Operationen nutzen **Clipper2** (Boost Software License 1.0).

Lamina ist ein unabhängiges Projekt und steht in keiner Verbindung zu Bambu Lab. „Bambu Lab“, „X2D“, „A1“ u. a. sind Marken ihrer Inhaber.
