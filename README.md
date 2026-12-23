# Lamina – 3D-Druck-Slicer für das iPad


Native iPad-App (SwiftUI + SceneKit) mit eigenem Slice-Kern in C++ (Polygon-Operationen über Clipper2)
für alle aktuellen Bambu-Lab-Drucker, mit Direktdruck im LAN und Anbindung an Bambuddy.

## Funktionen

- STL- und 3MF-Import (auch mehrteilige Bambu-Studio-Projekte mit Platten)
- Mehrere Objekte: verschieben (Zahlen oder Finger), drehen, skalieren, duplizieren, automatisch anordnen
- Slicen auf allen CPU-Kernen, Wände, Top/Bottom, Infill (Gitter, Linien, Dreiecke, Wabe, Gyroid, Kubisch, Konzentrisch), Stützen, Skirt/Brim, Rückzug mit Wischen und Z-Hop
- Brücken und Überhänge mit eigener Richtung, Geschwindigkeit und Kühlung nach Profil, Elefantenfuß-Ausgleich
- Dünne Wände und schmale Lücken mit angepasster Bahnbreite, wählbare Nahtposition, Lochausgleich
- Gleichmäßige Oberseiten, auf Wunsch gebügelt
- Gerade Stützen oder Baumstützen
- Mehrfarbige 3MF-Dateien aus Bambu Studio, OrcaSlicer und PrusaSlicer: Teile, bemalte Flächen und Umfärbe-Bereiche behalten ihre Farben, jede lässt sich einer Spule zuordnen
- Mehrere Platten nebeneinander (auch aus 3MF-Projekten), gedruckte Platten werden markiert
- Projekte sichern und öffnen (3MF, die Objekte lesen auch andere Slicer)
- Rückgängig/Wiederholen, Fläche antippen und auflegen
- **Alle Bambu-Lab-Drucker** (A1 mini, A1, A2L, P1P, P1S, P2S, P3C, X1, X1 Carbon, X1E, X2D, H2S, H2D,
  H2D Pro, H2C, H3C) mit 0,2/0,4/0,6/0,8-mm-Düsen
- Original-Profile aus Bambu Studio: Prozess-Voreinstellungen (0.08–0.28 mm), alle Filamente des Druckers
  (Bambu, generisch, Fremdhersteller), Plattentypen mit passenden Betttemperaturen
- Zusätzlich die Filament-Bibliothek von OrcaSlicer (Polymaker, JAYO, COEX, addnorth u. a.), ohne Doppelte
- Eigene Filamentprofile aus Bambu Studio oder OrcaSlicer importieren (.json, .bbsflmt, .orca_filament, .zip)
- Start-, End-, Schichtwechsel- und Zeitraffer-G-Code des jeweiligen Druckers, ausgewertet wie in Bambu Studio
  (`{if …}`, `[variable]`, Ausdrücke) – geprüft gegen eine echte X2D-Datei aus Bambu Studio 2.09
- Druckauftrag als `.gcode.3mf` mit vollständigen Metadaten (Modell-ID, Filament, Projekteinstellungen)
- Mehrere Drucker speichern; senden direkt im LAN oder über **Bambuddy** (Proxy oder Warteschlange)
- Störungen im Klartext (deutsche Texte aus Bambu Studio), Filament nach einem Fehler erneut einziehen
- Druckansicht mit Live-Kamera (H.264 über RTSPS bzw. Einzelbilder bei A1/P1), Fortschritt, Pause, Stopp und Licht
- Schichtvorschau, Zeit- und Filamentschätzung, G-Code-Export

## Projekt öffnen

`Lamina.xcodeproj` in Xcode öffnen, Schema „Lamina“, iPad-Simulator oder iPad wählen, ausführen.
Zum Slicen großer Modelle das Schema auf **Release** stellen (der C++-Kern ist im Debug-Modus langsam).

## Drucker einrichten

1. Am Drucker: Einstellungen → Netzwerk → LAN-only-Modus und Entwicklermodus einschalten.
2. X2D/H2D/P2S: „Gesendete Dateien extern speichern“ einschalten. Drucker neu starten.
3. In der App unter „Drucker“ IP-Adresse, Seriennummer und Zugangscode eintragen.

### Über Bambuddy

- **Proxy:** In Bambuddy einen virtuellen Drucker im Modus „Proxy“ anlegen. In Lamina als Adresse den
  Bambuddy-Server eintragen (von unterwegs z. B. über WireGuard), dazu Seriennummer und Zugangscode des echten
  Druckers. Bambuddy reicht FTPS (990) und MQTT (8883) an den Drucker durch.
- **Warteschlange:** virtueller Drucker im Modus „Warteschlange“ oder „Dateiverwaltung“; Seriennummer und
  Zugangscode des virtuellen Druckers eintragen. Der Auftrag landet in Bambuddy statt sofort zu drucken.

## Druckerprofile aktualisieren

Die Profile liegen in `SlicerCore/Sources/SlicerKit/Resources/bambu_profiles.json` und werden mit
`Tools/gen_bambu_profiles.py` aus dem Ordner `resources/profiles/BBL` von Bambu Studio erzeugt
(Bambu Studio ist AGPL-3.0 lizenziert):

```bash
python3 Tools/gen_bambu_profiles.py <BambuStudio>/resources/profiles/BBL \
  <exportierte Datei>/Metadata/project_settings.config \
  SlicerCore/Sources/SlicerKit/Resources/bambu_profiles.json \
  <OrcaSlicer>/resources/profiles/OrcaFilamentLibrary
```

Die deutschen Fehlertexte (`error_texts.bin`) erzeugt `Tools/gen_error_texts.py` aus `resources/hms` von Bambu Studio.

## Aufbau

```
SlicerCore/                    Swift-Package
  Sources/SlicerEngine/        C++-Kern + C-Schnittstelle (include/slicer_engine.h)
    slicing.cpp                Mesh-Indizierung, Schnitt mit Z-Ebenen
    medial.cpp                 Mittellinien für dünne Stellen
    tree.cpp                   Baumstützen
    color.cpp                  Farben im Modell: Bemalung lesen, Querschnitte aufteilen
    regions.cpp                Wände, Top/Bottom, Infill (Gitter, Linien, Dreiecke, Wabe, Gyroid, Kubisch, Konzentrisch), Stützen, Skirt/Brim
    gcode.cpp                  G-Code, Zeitschätzung, Lüfter, Wischen, Druckervorlagen
    templ.cpp                  Auswertung der Bambu-Studio-Vorlagen
    package.cpp                .gcode.3mf (ZIP, MD5, Metadaten)
    threemf.cpp                3MF-Import und Projekte
  Sources/BambuLAN/            FTPS-Upload und MQTT (Secure Transport)
  Sources/SlicerKit/           Swift-Schicht: Profile, Einstellungen, Slicen, Drucker
App/Lamina/               SwiftUI-App (Views/Theme.swift: Gestaltung)
Tools/gen_bambu_profiles.py    Erzeugt die Profildatei aus Bambu Studio
```

## Kern auf dem Mac testen (ohne App)

```bash
cd SlicerCore
clang++ -std=c++17 -O2 -I Sources/SlicerEngine/include -I Sources/SlicerEngine -I Sources/SlicerEngine/clipper2 \
  Tests/engine/run.cpp Sources/SlicerEngine/*.cpp Sources/SlicerEngine/clipper2/*.cpp -lz -o run
./run test.gcode preview.txt --support modell.stl@128,128
```

## Grenzen

- Mehrfarbdruck: Farben aus der Datei, ein Filament pro Objekt oder Farbwechsel ab einer Höhe, über das AMS oder mit beiden Düsen (X2D, H2D); kein eigenes Bemalen, nicht für P3C/H3C/H2C
- Kein Bemalen von Stützen und Nähten, keine Einstellungen je Objekt
- Bambuddy-Warteschlange über die REST-API (statt virtuellem Drucker) ist noch nicht eingebaut
