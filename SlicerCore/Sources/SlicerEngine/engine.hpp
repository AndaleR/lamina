// Lamina – interne Strukturen des Slice-Kerns
#pragma once

#include "clipper2/clipper.h"
#include "include/slicer_engine.h"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

namespace sw {

using namespace Clipper2Lib;

constexpr double SCALE = 1000.0; // 1 Einheit = 1 µm
constexpr double kPi = 3.14159265358979323846;

inline int64_t toI(double mm) { return static_cast<int64_t>(std::llround(mm * SCALE)); }
inline double toMM(int64_t v) { return static_cast<double>(v) / SCALE; }

struct Mesh {
    std::vector<float> tris;    // 9 pro Dreieck
    std::vector<float> normals; // 3 pro Dreieck
    float mn[3] = {0, 0, 0};
    float mx[3] = {0, 0, 0};

    // Farben: ein Netz kann aus mehreren Teilen bestehen, Dreiecke können bemalt sein
    std::vector<uint16_t> volumeOf;                        // je Dreieck; leer = ein Teil
    std::vector<uint8_t> volumeSlot;                       // Farbe je Teil; leer = 0
    std::vector<std::pair<uint32_t, std::string>> paint;   // bemalte Dreiecke im Format von Bambu Studio (Zustand = Farbe + 1)
    int slots = 1;
    struct Modifier { std::vector<float> tris; uint8_t slot = 0; };
    std::vector<Modifier> modifiers;                       // färben um, was in ihnen liegt
    std::vector<std::vector<float>> display;               // Dreiecke je Farbe, nur bei slots > 1

    size_t volumes() const { return volumeSlot.empty() ? 1 : volumeSlot.size(); }
    int slotOf(size_t tri) const { return volumeSlot.empty() ? 0 : volumeSlot[volumeOf.empty() ? 0 : volumeOf[tri]]; }
};

struct IndexedMesh {
    std::vector<double> v;      // xyz
    std::vector<uint32_t> idx;  // 3 pro Dreieck
    double minz = 0, maxz = 0;
};

struct ToolPath {
    int type = SL_PATH_OUTER_WALL;
    bool closed = false;
    Path64 pts;
    int filament = 0;
    bool thick = false;          // runder Strang mit Düsendurchmesser (frei gespannt)
    std::vector<float> width;    // je Strecke: Bahnbreite in mm; leer = Linienbreite der Schicht
    std::vector<uint8_t> grade;  // je Strecke ab pts[k]: Überstand, siehe GRADE_*; leer = nirgends
};

// Mittellinie einer schmalen Fläche, w = Breite (mm) je Punkt
struct ThinLine {
    Path64 pts;
    std::vector<double> w;
    bool closed = false;
};

// Überstand einer Wandstrecke in Achteln der Linienbreite (0…8), darüber:
constexpr uint8_t GRADE_AIR = 9;     // ganz in der Luft
constexpr uint8_t GRADE_BRIDGE = 10; // in der Luft, aber an beiden Enden gehalten
inline double gradeRatio(uint8_t g) { return g >= 8 ? 1.0 : g / 8.0; }

struct Layer {
    double z = 0;      // Oberkante
    double h = 0;      // Schichthöhe
    double w = 0;      // Linienbreite
    Paths64 slice;     // Querschnitt aller Objekte
    Paths64 internal;  // hier liegt oben und unten genug darüber/darunter: normales Infill
    Paths64 overhang;
    Paths64 support;
    Paths64 supportIface;
    Paths64 tree;      // Äste von Baumstützen
    std::vector<ToolPath> paths; // in Druckreihenfolge
};

struct GcodeStats {
    double time_s = 0;
    double filament_mm = 0;      // gesamt, mit Spülen
    std::vector<double> usedMM;  // je Filament, mit Spülen
    std::vector<double> flushMM; // je Filament, nur Spülen
    std::vector<int> sequence;   // geladene Filamente in Reihenfolge
};

struct Filament {
    sl_filament p{};
    std::string start, end;      // Vorlagen
    sl_settings s{};             // Druckwerte, wenn hasSettings
    bool hasSettings = false;
};

// Filamente eines Drucks; leer = ein Filament aus sl_settings
struct FilamentSet {
    std::vector<Filament> list;
    std::vector<double> flush;   // mm³, [alt * n + neu]
    std::string change;          // Vorlage für den Filamentwechsel
    bool tower = false;
    bool multi() const { return list.size() > 1; }
    bool twoNozzles() const {
        for (const auto& f : list) if (f.p.nozzle != list.front().p.nozzle) return true;
        return false;
    }
};

// Fehler, die der Benutzer beheben kann (z. B. fehlerhafte G-Code-Vorlage)
struct UserError : std::runtime_error {
    using std::runtime_error::runtime_error;
};

// Vorlagen und Variablen des Druckers für die G-Code-Erzeugung
struct GcodeContext {
    std::string vars;
    std::string layerChange, timeLapse, filamentStart, filamentEnd, machineLimits;
    bool spaghettiDetector = false;
};

// slicing.cpp
IndexedMesh buildIndexedMesh(const Mesh& m, const double t[16]);
Paths64 sliceMesh(const IndexedMesh& mesh, const std::vector<uint32_t>& tris, double z);

// color.cpp
// Zerlegt ein bemaltes Dreieck; emit bekommt 9 Koordinaten und den Zustand (0 = Farbe des Teils, sonst Farbe + 1)
bool decodePaint(const std::string& code, const float tri[9], const std::function<void(const float*, int)>& emit);
// Schreibt die Zustände um: map[Zustand] = neuer Zustand
std::string remapPaint(const std::string& code, const std::vector<int>& map);
std::string paintCode(int state);
// Füllt Mesh::display
void buildDisplay(Mesh& m);

// Ein Teil auf dem Bett
struct ColorPart {
    IndexedMesh mesh;
    int slot = 0;
    int object = 0;
    bool modifier = false;
    struct Face { double p[9]; int slot; };
    std::vector<Face> faces; // alle sichtbaren Flächen mit Farbe, nur bei bemalten Teilen
};
std::vector<ColorPart> buildParts(const Mesh& m, const double t[16], int object);
// Teilt die Querschnitte eines bemalten Teils nach Filament auf: Ergebnis [Schicht][Filament]
std::vector<std::vector<Paths64>> colorSlices(const ColorPart& part, const std::vector<Paths64>& slices,
                                              const std::vector<double>& planes, const std::vector<int>& filamentOf, int filaments,
                                              const sl_settings& s, const std::atomic<bool>& cancel);

// regions.cpp
void computeSupports(std::vector<Layer>& layers, const sl_settings& s,
                     const std::atomic<bool>& cancel, const std::function<void(double)>& progress);
enum LayerParts { PART_BASE = 1 /* Skirt, Brim, Stützen */, PART_MODEL = 2, PART_ALL = 3 };
// Nimmt winzige Flächen aus Layer::internal heraus: sie werden voll gefüllt. Nach findInternal für alle Schichten
// aufrufen, damit die Schicht darüber sie nicht für Infill hält und als Brücke mit zu viel Material druckt.
void solidifySmall(Layer& L, const sl_settings& s);
// Füllt Layer::internal; vor generateLayerPaths für alle Schichten aufrufen
void findInternal(std::vector<Layer>& layers, size_t li, const sl_settings& s);
// whole: alle Objekte zusammen (bei mehreren Filamenten), sonst layers selbst
void generateLayerPaths(std::vector<Layer>& layers, size_t li, const sl_settings& s, int parts = PART_ALL,
                        const std::vector<Layer>* whole = nullptr);
// Dreht die Außenwände aller Schichten so, dass ihre Naht an der gewünschten Stelle liegt
void placeSeams(std::vector<Layer>& layers, int mode);
// Vergrößert Löcher rundum um c mm
Paths64 growHoles(const Paths64& slice, double c);
std::vector<Paths64> splitIslands(const Paths64& p);
// tree.cpp: füllt Layer::tree und Layer::supportIface aus Layer::overhang
void growTrees(std::vector<Layer>& layers, const sl_settings& s,
               const std::atomic<bool>& cancel, const std::function<void(double)>& progress);
Paths64 offset(const Paths64& p, double deltaMM, JoinType jt = JoinType::Miter);
Paths64 opening(const Paths64& p, double r);

// medial.cpp: Mittellinien einer Insel (Außenrand und Löcher) für Breiten zwischen minW und maxW
std::vector<ThinLine> medialLines(const Paths64& region, double minW, double maxW);

// flush.cpp: gemessene Spülmenge (mm³) für ähnliche Farben, -1 = kein Messwert
int measuredFlush(uint32_t from, uint32_t to, bool dual);

// tower.cpp: fügt den Reinigungsturm in die fertigen Schichten ein
void addPrimeTower(std::vector<Layer>& layers, const sl_settings& s, const FilamentSet& filaments,
                   const std::vector<std::pair<double, double>>& exclude);

// gcode.cpp
std::vector<std::pair<double, double>> contextPoints(const std::string& vars, const char* key);
std::string generateGcode(const std::vector<Layer>& layers, const sl_settings& s,
                          const std::string& start, const std::string& end, const GcodeContext& ctx,
                          const FilamentSet& filaments, GcodeStats& stats);

// api.cpp: Normalen und Bounding-Box berechnen
void finishMesh(Mesh& m);

// Hilfsfunktion: parallel über [0,n)
void parallelFor(size_t n, const std::function<void(size_t)>& fn, const std::atomic<bool>& cancel);

} // namespace sw

struct sl_mesh {
    sw::Mesh m;
};
