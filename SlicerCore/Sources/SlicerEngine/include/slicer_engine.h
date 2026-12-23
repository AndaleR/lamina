// Lamina – Slice-Kern (C-Schnittstelle)
// Reines C, damit Swift das Modul direkt importieren kann (ohne C++-Interop).
// Einheiten: Millimeter, Grad, °C, mm/s, mm³/s. Bett-Ursprung vorne links, Z nach oben.

#ifndef SLICER_ENGINE_H
#define SLICER_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sl_mesh sl_mesh;
typedef struct sl_slicer sl_slicer;

enum {
    SL_PATH_OUTER_WALL = 0,
    SL_PATH_INNER_WALL = 1,
    SL_PATH_SOLID_INFILL = 2,
    SL_PATH_SPARSE_INFILL = 3,
    SL_PATH_SUPPORT = 4,
    SL_PATH_SUPPORT_INTERFACE = 5,
    SL_PATH_SKIRT_BRIM = 6,
    SL_PATH_PRIME_TOWER = 7,
    SL_PATH_OVERHANG = 8,       // Wandstück, das weit übersteht (nur in der Vorschau)
    SL_PATH_BRIDGE = 9,         // Brücke, auch die erste geschlossene Schicht über dem Infill
    SL_PATH_GAP_FILL = 10,      // schmale Lücken zwischen Bahnen
    SL_PATH_TOP = 11,           // sichtbare Oberseite
    SL_PATH_IRONING = 12,
    SL_PATH_TYPE_COUNT = 13
};

enum {
    SL_INFILL_GRID = 0,
    SL_INFILL_LINES = 1,
    SL_INFILL_TRIANGLES = 2,
    SL_INFILL_HONEYCOMB = 3,
    SL_INFILL_GYROID = 4,
    SL_INFILL_CUBIC = 5,
    SL_INFILL_CONCENTRIC = 6
};

enum { SL_SEAM_NEAREST = 0, SL_SEAM_ALIGNED = 1, SL_SEAM_REAR = 2, SL_SEAM_RANDOM = 3 };

enum {
    SL_RUN_OK = 0,
    SL_RUN_CANCELLED = 1,
    SL_RUN_OTHER_FIRST = 2, // Druck muss mit einem anderen Filament beginnen, siehe sl_slicer_first_filament
    SL_RUN_ERROR = -1
};

typedef struct sl_settings {
    // Drucker
    double bed_size_x, bed_size_y, max_height;
    double nozzle_diameter, filament_diameter, filament_density; // g/cm³

    // Qualität
    double layer_height, first_layer_height;
    double line_width, first_layer_line_width;
    int wall_count, top_layers, bottom_layers;

    // Infill
    double infill_density;      // 0…1
    int infill_pattern;         // SL_INFILL_*

    // Stützen
    int support_enabled;
    int support_buildplate_only;
    double support_threshold_angle; // Grad zur Horizontalen; flacher braucht Stütze
    double support_xy_distance;
    int support_z_gap_layers;
    double support_density;     // 0…1
    int support_interface_layers;

    // Haftung
    double brim_width;
    int skirt_loops;
    double skirt_distance;

    // Temperaturen
    double nozzle_temp, first_layer_nozzle_temp;
    double bed_temp, first_layer_bed_temp;

    // Kühlung
    int fan_start_layer;        // 0-basiert
    double fan_speed;           // 0…1 (Maximum)
    double fan_min_speed;       // 0…1 (bei langen Schichten)
    double fan_cooling_layer_time; // s: darunter wird der Lüfter von min bis max hochgefahren
    double min_layer_time;      // s: darunter wird langsamer gedruckt
    double min_print_speed;     // mm/s

    // Geschwindigkeiten
    double speed_outer_wall, speed_inner_wall;
    double speed_sparse_infill, speed_solid_infill;
    double speed_support, speed_first_layer, speed_travel;
    double max_volumetric_speed;

    // Beschleunigungen (mm/s², 0 = kein M204 ausgeben)
    double accel_default, accel_outer_wall, accel_inner_wall;
    double accel_sparse_infill, accel_travel, accel_first_layer;

    // Retraction
    double retract_length, retract_speed, retract_min_travel, z_hop;
    double wipe_distance;       // mm: beim Rückzug über die letzte Linie zurückfahren (0 = aus)

    double flow_ratio;

    // Brücken und Überhänge
    double bridge_speed;             // mm/s
    double bridge_flow;              // Faktor
    int overhang_slowdown;           // überstehende Wände langsamer drucken
    double overhang_speed[5];        // bei 25, 50, 75, 100 % Überstand und ganz in der Luft; 0 = nicht bremsen
    double overhang_fan_speed;       // 0…1, <0 = Lüfter nicht ändern
    double overhang_fan_threshold;   // Überstand (0…1), ab dem dieser Lüfterwert gilt
    double elephant_foot;            // mm, um die die erste Schicht eingerückt wird

    // Feinheiten
    int thin_features;               // dünne Wände und schmale Lücken mit angepasster Bahnbreite füllen
    double speed_gap;                // mm/s
    int seam_position;               // SL_SEAM_*
    double speed_top;                // sichtbare Oberseiten, 0 = wie massive Flächen
    double accel_top;                // mm/s², 0 = Standardwert
    int ironing;                     // Oberseiten bügeln
    double ironing_flow;             // Anteil 0…1
    double ironing_spacing;          // mm
    double ironing_speed;            // mm/s
    double hole_offset;              // mm, um die Löcher rundum vergrößert werden

    // Baumstützen
    int support_tree;                // statt gerader Stützen
    double tree_diameter;            // mm, Ast unter der Spitze
    double tree_branch_angle;        // Grad, größte Neigung der Äste
    double tree_widening_angle;      // Grad, um die Äste nach unten dicker werden

    // Kennungen für Bambu-Drucker (leer lassen für generische Drucker)
    char filament_type[16];        // z. B. "PLA"
    char printer_model[48];        // z. B. "Bambu Lab X2D"
    char printer_settings_id[64];  // z. B. "Bambu Lab X2D 0.4 nozzle"
} sl_settings;

typedef struct sl_path_info {
    uint32_t first_point;   // Index in das Punkt-Array der Schicht
    uint32_t point_count;
    int32_t type;           // SL_PATH_*
    int32_t closed;
    int32_t filament;       // 0-basiert
    float width;            // Bahnbreite in mm
} sl_path_info;

void sl_settings_default(sl_settings* settings);

// ---------- Meshes ----------
sl_mesh* sl_mesh_load_stl(const uint8_t* data, size_t length, char* error, size_t error_capacity);
void sl_mesh_destroy(sl_mesh* mesh);
size_t sl_mesh_triangle_count(const sl_mesh* mesh);
const float* sl_mesh_vertices(const sl_mesh* mesh); // 9 floats pro Dreieck
const float* sl_mesh_normals(const sl_mesh* mesh);  // 3 floats pro Dreieck
// Farben eines Modells: 1 = einfarbig. Bei mehreren liefert sl_mesh_color_vertices die Dreiecke einer Farbe (9 floats je Dreieck).
int sl_mesh_color_count(const sl_mesh* mesh);
const float* sl_mesh_color_vertices(const sl_mesh* mesh, int color, size_t* triangle_count);
void sl_mesh_bounds(const sl_mesh* mesh, float out_min[3], float out_max[3]);
// Bounding-Box nach Transformation (4x4, spaltenweise wie simd/SceneKit)
void sl_mesh_transformed_bounds(const sl_mesh* mesh, const double transform[16], double out_min[3], double out_max[3]);

// ---------- 3MF ----------
// Liest ein 3MF (auch Bambu-Studio-Projekte). Jedes Bauteil der Build-Liste wird ein Objekt.
typedef struct sl_3mf sl_3mf;
sl_3mf* sl_3mf_load(const uint8_t* data, size_t length, char* error, size_t error_capacity);
void sl_3mf_destroy(sl_3mf* file);
int sl_3mf_object_count(const sl_3mf* file);
const char* sl_3mf_object_name(const sl_3mf* file, int index);
int sl_3mf_object_plate(const sl_3mf* file, int index);   // 0 = unbekannt
size_t sl_3mf_object_triangle_count(const sl_3mf* file, int index);
// Farbe eines Modells, wie sie in der Datei steht: „#RRGGBB“ (leer = unbekannt), Material (leer = unbekannt)
// und Nummer in der Farbliste der Datei (ab 0)
const char* sl_3mf_color_hex(const sl_3mf* file, int index, int color);
const char* sl_3mf_color_material(const sl_3mf* file, int index, int color);
int sl_3mf_color_id(const sl_3mf* file, int index, int color);
sl_mesh* sl_3mf_create_mesh(const sl_3mf* file, int index); // mit sl_mesh_destroy freigeben
// Von Lamina gesichertes Projekt: Inhalt von Metadata/lamina_project.json, sonst NULL.
// Die Objekte sind dann die unveränderten Netze in der gesicherten Reihenfolge.
const char* sl_3mf_project(const sl_3mf* file);

// Schreibt ein 3MF. Jedes Netz steht einmal in der Datei, items verweisen darauf (transforms: je 16 Werte, spaltenweise).
// *out mit sl_free freigeben. Rückgabe 0 = in Ordnung.
int sl_3mf_write(const sl_mesh* const* meshes, const char* const* names, int mesh_count,
                 const int32_t* item_meshes, const double* item_transforms, int item_count,
                 const char* project_json, uint8_t** out, size_t* out_length);

// ---------- ZIP ----------
// Liest alle Einträge mit der Endung suffix (z. B. ".json"). *out mit sl_free freigeben.
// Format: name<0x1F>inhalt, Einträge getrennt durch 0x1E.
int sl_zip_extract(const uint8_t* data, size_t length, const char* suffix,
                   char** out, size_t* out_length, char* error, size_t error_capacity);

// ---------- Slicer ----------
sl_slicer* sl_slicer_create(void);
void sl_slicer_destroy(sl_slicer* slicer);
void sl_slicer_clear_objects(sl_slicer* slicer);
// Kopiert das Mesh mit angewandter Transformation; das Mesh darf danach freigegeben werden.
void sl_slicer_add_object(sl_slicer* slicer, const sl_mesh* mesh, const double transform[16]);

// ---- Mehrere Filamente (eine Düse, Wechsel über das AMS) ----
#define SL_MAX_FILAMENTS 16
typedef struct sl_filament {
    double nozzle_temp, first_layer_nozzle_temp;
    double density, max_volumetric_speed, flow_ratio;
    int fan_start_layer;
    double fan_speed, fan_min_speed, fan_cooling_layer_time;
    double min_layer_time, min_print_speed;
    double retract_length_toolchange;   // mm
    double change_time_s;               // Laden + Entladen (Zeitschätzung)
    const char* start_gcode;            // Vorlagen, dürfen NULL sein
    const char* end_gcode;
    // Drucker mit zwei Düsen
    int nozzle;                         // Düse in der Reihenfolge des Druckerprofils (0, 1)
    int nozzle_id;                      // Nummer im G-Code (M104 T…), -1 = nicht angeben
    const sl_settings* settings;        // alle Druckwerte für dieses Filament, NULL = wie sl_settings
    double min_x, max_x, max_z;         // Reichweite der Düse, 0 = keine Grenze
    double prime_mm3;                   // Menge am Reinigungsturm
    double preheat_delta;               // °C, um die beim Vorheizen niedriger geheizt wird
    double switch_time_s;               // reiner Düsenwechsel, Filament bleibt geladen
} sl_filament;
// Alle verwendeten Filamente. Filament 0 ist beim Start geladen. Ohne Aufruf (oder count < 2)
// wird mit dem einen Filament aus sl_settings gedruckt.
// flush_mm3: count*count Werte, Zeile = altes, Spalte = neues Filament.
void sl_slicer_set_filaments(sl_slicer* slicer, const sl_filament* filaments, int count,
                             const double* flush_mm3, const char* change_filament_gcode);
// Reinigungsturm drucken (nur mit mehreren Filamenten)
void sl_slicer_set_prime_tower(sl_slicer* slicer, int enabled);
// Filament des zuletzt hinzugefügten Objekts
// Mehrfarbiges Objekt: Filament je Farbe des Modells
void sl_slicer_set_last_object_filaments(sl_slicer* slicer, const int32_t* filament_of_color, int count);
// Nach SL_RUN_OTHER_FIRST: Filament, das in der ersten Schicht gebraucht wird
int sl_slicer_first_filament(const sl_slicer* slicer);
void sl_slicer_set_last_object_filament(sl_slicer* slicer, int filament);
// Ab Höhe z (mm, Unterkante der Schicht) werden alle Objekte mit diesem Filament gedruckt
void sl_slicer_add_color_change(sl_slicer* slicer, double z, int filament);
// Spülmenge in mm³ nach der Formel von Bambu Studio (Farben als 0xRRGGBB)
double sl_flush_volume(uint32_t from_rgb, uint32_t to_rgb, double nozzle_volume, int dual_dataset);

// G-Code-Vorlagen des Druckers (Bambu-Studio-Syntax). Alle Felder dürfen NULL sein.
// vars: eine Variable pro Zeile: name<TAB>wert1<0x1F>wert2…
typedef struct sl_gcode_context {
    const char* vars;
    const char* layer_change_gcode;
    const char* time_lapse_gcode;
    const char* filament_start_gcode;
    const char* filament_end_gcode;
    const char* machine_limits_gcode;  // fertige Zeilen (M201/M203/M204/M205)
    int spaghetti_detector;            // M981 ein/aus
} sl_gcode_context;
void sl_slicer_set_gcode_context(sl_slicer* slicer, const sl_gcode_context* context);

// Blockiert bis fertig. Aus einem Hintergrund-Thread aufrufen.
// start_gcode/end_gcode: Vorlagen in Bambu-Studio-Syntax ({if …}, [var], {ausdruck}).
int sl_slicer_run(sl_slicer* slicer, const sl_settings* settings,
                  const char* start_gcode, const char* end_gcode);
float sl_slicer_progress(const sl_slicer* slicer); // thread-sicher
void sl_slicer_cancel(sl_slicer* slicer);          // thread-sicher
const char* sl_slicer_error(const sl_slicer* slicer);
const char* sl_slicer_warnings(const sl_slicer* slicer);

// ---------- Ergebnis ----------
int sl_result_layer_count(const sl_slicer* slicer);
double sl_result_layer_z(const sl_slicer* slicer, int layer);
const sl_path_info* sl_result_layer_paths(const sl_slicer* slicer, int layer, size_t* count);
const float* sl_result_layer_points(const sl_slicer* slicer, int layer, size_t* point_count); // x,y-Paare
const char* sl_result_gcode(const sl_slicer* slicer, size_t* length);
double sl_result_print_time(const sl_slicer* slicer);   // Sekunden (Schätzung)
double sl_result_filament_mm(const sl_slicer* slicer);
double sl_result_filament_g(const sl_slicer* slicer);
int sl_result_filament_count(const sl_slicer* slicer);
double sl_result_filament_used_mm(const sl_slicer* slicer, int filament); // Druck + Spülen
double sl_result_filament_used_g(const sl_slicer* slicer, int filament);
double sl_result_flush_g(const sl_slicer* slicer);        // davon gespült
int sl_result_filament_changes(const sl_slicer* slicer);
uint32_t sl_result_layer_filament_mask(const sl_slicer* slicer, int layer);
// Reihenfolge der geladenen Filamente (0-basiert), beginnend mit dem ersten
const int* sl_result_filament_sequence(const sl_slicer* slicer, size_t* count);

// ---------- Vorlagen ----------
// Wertet eine Vorlage aus. Gibt 0 zurück und *out (mit sl_free freigeben) oder -1 und error.
int sl_template_expand(const char* tpl, const char* vars, char** out, char* error, size_t error_capacity);

// ---------- .gcode.3mf (Druckauftrag im Bambu-Format) ----------
typedef struct sl_package_filament {
    const char* type;
    const char* color;
    const char* tray_id;
    double used_m, used_g;
    int nozzle;                         // 0 oder 1
} sl_package_filament;

typedef struct sl_package_info {
    double print_time_s;
    double filament_g;
    double filament_m;
    double nozzle_diameter;
    int support_used;
    const char* filament_type;   // z. B. "PLA"
    const char* filament_color;  // z. B. "#FFFFFF"
    // Bambu-spezifisch (NULL erlaubt)
    const char* printer_model_id;       // X2D: "N6"
    const char* filament_tray_id;       // z. B. "GFL99" (Generic PLA)
    const char* project_settings_json;  // Inhalt von Metadata/project_settings.config
    double first_layer_time_s;
    double bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y;
    int layer_count;
    int dual_nozzle;                    // X2D: 1 (Direktantrieb + Bowden)
    const char* bed_type;               // plate_1.json: textured_plate, hot_plate, cool_plate …
    const char* object_name;
    // Mehrere Filamente (count < 2: es gelten die Einzelangaben oben)
    const sl_package_filament* filaments;
    int filament_count;
    const uint32_t* layer_masks;        // layer_count Einträge: Bit f = Filament f in dieser Schicht
    const int* filament_sequence;       // geladene Filamente in Reihenfolge, 0-basiert
    size_t filament_sequence_count;
    int nozzle;                         // Düse bei nur einem Filament (0 oder 1)
    const char* app_version;            // Version von Lamina, z. B. "1.0.19"
} sl_package_info;

// Verpackt G-Code als .gcode.3mf. *out mit sl_free freigeben. md5_hex: MD5 des G-Codes (Großbuchstaben).
int sl_package_gcode3mf(const char* gcode, size_t gcode_length, const sl_package_info* info,
                        uint8_t** out, size_t* out_length, char md5_hex[33]);
void sl_free(void* pointer);

#ifdef __cplusplus
}
#endif

#endif
