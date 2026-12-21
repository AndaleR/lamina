// Lamina – C-Schnittstelle, STL-Import, Ablaufsteuerung
#include "engine.hpp"
#include <cstdlib>
#include "templ.hpp"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <sstream>
#include <thread>

using namespace sw;

struct sl_slicer {
    std::vector<IndexedMesh> objects;
    std::vector<Layer> layers;
    std::vector<std::vector<float>> previewPts;
    std::vector<std::vector<sl_path_info>> previewInfo;
    std::string gcode, error, warnings;
    GcodeStats stats;
    double filamentG = 0;
    std::atomic<float> progress{0};
    std::atomic<bool> cancel{false};
    GcodeContext context;
};

// ---------------------------------------------------------------- Parallelisierung

void sw::parallelFor(size_t n, const std::function<void(size_t)>& fn, const std::atomic<bool>& cancel) {
    if (n == 0) return;
    const unsigned hw = std::max(1u, std::thread::hardware_concurrency());
    const unsigned nt = static_cast<unsigned>(std::min<size_t>(hw, n));
    std::atomic<size_t> next{0};
    std::exception_ptr err;
    std::mutex errMutex;
    auto worker = [&] {
        while (!cancel) {
            const size_t i = next.fetch_add(1);
            if (i >= n) break;
            try { fn(i); } catch (...) {
                std::lock_guard<std::mutex> g(errMutex);
                if (!err) err = std::current_exception();
                break;
            }
        }
    };
    std::vector<std::thread> threads;
    for (unsigned t = 1; t < nt; ++t) threads.emplace_back(worker);
    worker();
    for (auto& t : threads) t.join();
    if (err) std::rethrow_exception(err);
}

// ---------------------------------------------------------------- Einstellungen

extern "C" void sl_settings_default(sl_settings* s) {
    std::memset(s, 0, sizeof(*s));
    // Bambu Lab X2D, Hauptdüse 0,4 mm, PLA
    s->bed_size_x = 256; s->bed_size_y = 256; s->max_height = 260;
    s->nozzle_diameter = 0.4; s->filament_diameter = 1.75; s->filament_density = 1.24;
    s->layer_height = 0.2; s->first_layer_height = 0.2;
    s->line_width = 0.42; s->first_layer_line_width = 0.5;
    s->wall_count = 2; s->top_layers = 5; s->bottom_layers = 3;
    s->infill_density = 0.15; s->infill_pattern = SL_INFILL_GRID;
    s->support_enabled = 0; s->support_buildplate_only = 0;
    s->support_threshold_angle = 30; s->support_xy_distance = 0.35;
    s->support_z_gap_layers = 1; s->support_density = 0.15; s->support_interface_layers = 2;
    s->brim_width = 0; s->skirt_loops = 0; s->skirt_distance = 2;
    s->nozzle_temp = 220; s->first_layer_nozzle_temp = 220;
    s->bed_temp = 55; s->first_layer_bed_temp = 55;
    s->fan_start_layer = 1; s->fan_speed = 1.0; s->fan_min_speed = 1.0; s->fan_cooling_layer_time = 0;
    s->min_layer_time = 8; s->min_print_speed = 20;
    s->speed_outer_wall = 200; s->speed_inner_wall = 300;
    s->speed_sparse_infill = 270; s->speed_solid_infill = 250;
    s->speed_support = 150; s->speed_first_layer = 50; s->speed_travel = 500;
    s->max_volumetric_speed = 21;
    s->accel_default = 10000; s->accel_outer_wall = 5000; s->accel_inner_wall = 0;
    s->accel_sparse_infill = 0; s->accel_travel = 10000; s->accel_first_layer = 500;
    s->retract_length = 0.8; s->retract_speed = 30; s->retract_min_travel = 1.0; s->z_hop = 0.4;
    s->wipe_distance = 2.0;
    s->flow_ratio = 0.98;
    std::snprintf(s->filament_type, sizeof s->filament_type, "%s", "PLA");
}

// ---------------------------------------------------------------- Meshes

void sw::finishMesh(Mesh& m) {
    const size_t n = m.tris.size() / 9;
    m.normals.resize(n * 3);
    for (int k = 0; k < 3; ++k) { m.mn[k] = 1e30f; m.mx[k] = -1e30f; }
    for (size_t i = 0; i < n; ++i) {
        const float* p = &m.tris[i * 9];
        const float ux = p[3] - p[0], uy = p[4] - p[1], uz = p[5] - p[2];
        const float vx = p[6] - p[0], vy = p[7] - p[1], vz = p[8] - p[2];
        float nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
        const float len = std::sqrt(nx * nx + ny * ny + nz * nz);
        if (len > 0) { nx /= len; ny /= len; nz /= len; }
        m.normals[i * 3] = nx; m.normals[i * 3 + 1] = ny; m.normals[i * 3 + 2] = nz;
        for (int v = 0; v < 3; ++v)
            for (int k = 0; k < 3; ++k) {
                m.mn[k] = std::min(m.mn[k], p[v * 3 + k]);
                m.mx[k] = std::max(m.mx[k], p[v * 3 + k]);
            }
    }
    if (n == 0) for (int k = 0; k < 3; ++k) { m.mn[k] = m.mx[k] = 0; }
}

static void setErr(char* err, size_t cap, const char* msg) {
    if (err && cap > 0) { std::strncpy(err, msg, cap - 1); err[cap - 1] = 0; }
}

extern "C" sl_mesh* sl_mesh_load_stl(const uint8_t* data, size_t len, char* err, size_t cap) {
    if (!data || len < 15) { setErr(err, cap, "Datei ist leer oder zu klein."); return nullptr; }
    auto mesh = new sl_mesh();
    Mesh& m = mesh->m;
    bool binary = false;
    uint32_t count = 0;
    if (len >= 84) {
        std::memcpy(&count, data + 80, 4);
        if (84ull + 50ull * count == len) binary = true;
    }
    const bool startsSolid = len >= 5 && std::strncmp(reinterpret_cast<const char*>(data), "solid", 5) == 0;
    if (!binary && !startsSolid && len >= 84 && 84ull + 50ull * count <= len) binary = true;

    try {
        if (binary) {
            m.tris.resize(static_cast<size_t>(count) * 9);
            for (uint32_t i = 0; i < count; ++i) {
                std::memcpy(&m.tris[i * 9], data + 84 + i * 50 + 12, 36); // little endian float
            }
        } else {
            std::string text(reinterpret_cast<const char*>(data), len);
            std::istringstream in(text);
            std::string tok;
            std::vector<float> v;
            while (in >> tok) {
                if (tok == "vertex") {
                    float x, y, z;
                    if (!(in >> x >> y >> z)) break;
                    v.push_back(x); v.push_back(y); v.push_back(z);
                }
            }
            v.resize(v.size() / 9 * 9);
            m.tris = std::move(v);
        }
    } catch (...) {
        delete mesh;
        setErr(err, cap, "STL-Datei konnte nicht gelesen werden.");
        return nullptr;
    }
    // NaN/Inf aussortieren
    std::vector<float> clean;
    clean.reserve(m.tris.size());
    for (size_t i = 0; i + 9 <= m.tris.size(); i += 9) {
        bool ok = true;
        for (int k = 0; k < 9; ++k) ok = ok && std::isfinite(m.tris[i + k]);
        if (ok) clean.insert(clean.end(), m.tris.begin() + i, m.tris.begin() + i + 9);
    }
    m.tris = std::move(clean);
    if (m.tris.empty()) {
        delete mesh;
        setErr(err, cap, "Keine Dreiecke in der STL-Datei gefunden.");
        return nullptr;
    }
    finishMesh(m);
    return mesh;
}

extern "C" void sl_mesh_destroy(sl_mesh* m) { delete m; }
extern "C" size_t sl_mesh_triangle_count(const sl_mesh* m) { return m ? m->m.tris.size() / 9 : 0; }
extern "C" const float* sl_mesh_vertices(const sl_mesh* m) { return m ? m->m.tris.data() : nullptr; }
extern "C" const float* sl_mesh_normals(const sl_mesh* m) { return m ? m->m.normals.data() : nullptr; }
extern "C" void sl_mesh_bounds(const sl_mesh* m, float mn[3], float mx[3]) {
    for (int k = 0; k < 3; ++k) { mn[k] = m->m.mn[k]; mx[k] = m->m.mx[k]; }
}
extern "C" void sl_mesh_transformed_bounds(const sl_mesh* mesh, const double t[16], double mn[3], double mx[3]) {
    for (int k = 0; k < 3; ++k) { mn[k] = 1e300; mx[k] = -1e300; }
    const auto& tris = mesh->m.tris;
    for (size_t i = 0; i + 3 <= tris.size(); i += 3) {
        const double p[3] = {tris[i], tris[i + 1], tris[i + 2]};
        for (int k = 0; k < 3; ++k) {
            const double v = t[k] * p[0] + t[4 + k] * p[1] + t[8 + k] * p[2] + t[12 + k];
            mn[k] = std::min(mn[k], v);
            mx[k] = std::max(mx[k], v);
        }
    }
}

// ---------------------------------------------------------------- Slicer

extern "C" sl_slicer* sl_slicer_create(void) { return new sl_slicer(); }
extern "C" void sl_slicer_destroy(sl_slicer* s) { delete s; }
extern "C" void sl_slicer_clear_objects(sl_slicer* s) { s->objects.clear(); }
extern "C" void sl_slicer_add_object(sl_slicer* s, const sl_mesh* m, const double t[16]) {
    s->objects.push_back(buildIndexedMesh(m->m, t));
}
extern "C" float sl_slicer_progress(const sl_slicer* s) { return s->progress.load(); }
extern "C" void sl_slicer_cancel(sl_slicer* s) { s->cancel = true; }
extern "C" const char* sl_slicer_error(const sl_slicer* s) { return s->error.c_str(); }
extern "C" const char* sl_slicer_warnings(const sl_slicer* s) { return s->warnings.c_str(); }

static int runImpl(sl_slicer* sl, const sl_settings& st, const std::string& startG, const std::string& endG) {
    auto& layers = sl->layers;
    auto setP = [&](double base, double span, double f) { sl->progress = static_cast<float>(base + span * f); };

    if (sl->objects.empty()) { sl->error = "Keine Objekte auf dem Druckbett."; return SL_RUN_ERROR; }
    if (st.layer_height <= 0.01 || st.first_layer_height <= 0.01 || st.line_width <= 0.05) {
        sl->error = "Ungültige Schichthöhe oder Linienbreite.";
        return SL_RUN_ERROR;
    }

    double maxZ = 0;
    for (const auto& o : sl->objects) {
        if (o.idx.empty()) continue;
        maxZ = std::max(maxZ, o.maxz);
        if (o.minz < -0.01) sl->warnings += "Ein Objekt ragt unter das Druckbett – unterer Teil wird abgeschnitten.\n";
    }
    if (maxZ <= 0) { sl->error = "Objekte haben keine Höhe."; return SL_RUN_ERROR; }
    if (maxZ > st.max_height + 0.01) sl->warnings += "Objekt ist höher als der Bauraum.\n";

    // Schichten anlegen
    {
        double z = st.first_layer_height;
        layers.push_back({});
        layers.back().z = z; layers.back().h = st.first_layer_height; layers.back().w = st.first_layer_line_width;
        while (z + st.layer_height * 0.5 < maxZ) {
            z += st.layer_height;
            Layer L;
            L.z = z; L.h = st.layer_height; L.w = st.line_width;
            layers.push_back(L);
        }
    }
    const size_t n = layers.size();

    std::vector<double> planes(n);
    for (size_t li = 0; li < n; ++li) planes[li] = layers[li].z - layers[li].h * 0.5;

    // Dreiecke den Schichten zuordnen
    std::vector<std::vector<std::vector<uint32_t>>> buckets(sl->objects.size(), std::vector<std::vector<uint32_t>>(n));
    for (size_t oi = 0; oi < sl->objects.size(); ++oi) {
        const auto& o = sl->objects[oi];
        for (uint32_t t = 0; t < o.idx.size() / 3; ++t) {
            double zmin = 1e300, zmax = -1e300;
            for (int k = 0; k < 3; ++k) {
                const double z = o.v[o.idx[t * 3 + k] * 3 + 2];
                zmin = std::min(zmin, z); zmax = std::max(zmax, z);
            }
            // Schnittebene der Schicht i liegt bei z_i - h_i/2
            size_t li = static_cast<size_t>(std::lower_bound(planes.begin(), planes.end(), zmin) - planes.begin());
            for (; li < n && planes[li] <= zmax; ++li) buckets[oi][li].push_back(t);
        }
    }
    if (sl->cancel) return SL_RUN_CANCELLED;
    setP(0, 0.05, 1);

    // 1) Schneiden
    std::atomic<size_t> done{0};
    parallelFor(n, [&](size_t li) {
        const double zc = layers[li].z - layers[li].h * 0.5;
        Paths64 all;
        for (size_t oi = 0; oi < sl->objects.size(); ++oi) {
            if (buckets[oi][li].empty()) continue;
            Paths64 loops = sliceMesh(sl->objects[oi], buckets[oi][li], zc);
            Paths64 u = Union(loops, FillRule::EvenOdd);
            all.insert(all.end(), u.begin(), u.end());
        }
        Paths64 u = Union(all, FillRule::NonZero);
        u = SimplifyPaths(u, 0.01 * SCALE);
        Paths64 cleaned;
        for (auto& p : u)
            if (std::fabs(Area(p)) > 0.01 * SCALE * SCALE && p.size() >= 3) cleaned.push_back(std::move(p));
        layers[li].slice = std::move(cleaned);
        setP(0.05, 0.25, static_cast<double>(++done) / n);
    }, sl->cancel);
    buckets.clear();
    if (sl->cancel) return SL_RUN_CANCELLED;

    // leere Schichten oben entfernen
    while (!layers.empty() && layers.back().slice.empty()) layers.pop_back();
    if (layers.empty()) { sl->error = "Beim Schneiden ist kein Querschnitt entstanden. Ist das Mesh geschlossen?"; return SL_RUN_ERROR; }

    // 2) Stützen
    computeSupports(layers, st, sl->cancel, [&](double f) { setP(0.30, 0.20, f); });
    if (sl->cancel) return SL_RUN_CANCELLED;

    // 3) Werkzeugwege
    done = 0;
    const size_t n2 = layers.size();
    parallelFor(n2, [&](size_t li) {
        generateLayerPaths(layers, li, st);
        setP(0.50, 0.35, static_cast<double>(++done) / n2);
    }, sl->cancel);
    if (sl->cancel) return SL_RUN_CANCELLED;

    // Bett-Grenzen prüfen
    {
        const int64_t bx = toI(st.bed_size_x), by = toI(st.bed_size_y);
        bool outside = false;
        for (const auto& L : layers) {
            for (const auto& tp : L.paths)
                for (const auto& p : tp.pts)
                    if (p.x < 0 || p.y < 0 || p.x > bx || p.y > by) { outside = true; break; }
            if (outside) break;
        }
        if (outside) sl->warnings += "Werkzeugwege liegen außerhalb des Druckbetts.\n";
    }

    // 4) G-Code
    sl->gcode = generateGcode(layers, st, startG, endG, sl->context, sl->stats);
    const double r = st.filament_diameter * 0.5;
    sl->filamentG = sl->stats.filament_mm * kPi * r * r / 1000.0 * st.filament_density;
    setP(0.85, 0.10, 1);

    // 5) Vorschau-Daten
    sl->previewPts.assign(layers.size(), {});
    sl->previewInfo.assign(layers.size(), {});
    for (size_t li = 0; li < layers.size(); ++li) {
        auto& pts = sl->previewPts[li];
        auto& info = sl->previewInfo[li];
        for (const auto& tp : layers[li].paths) {
            sl_path_info pi;
            pi.first_point = static_cast<uint32_t>(pts.size() / 2);
            pi.point_count = static_cast<uint32_t>(tp.pts.size());
            pi.type = tp.type;
            pi.closed = tp.closed ? 1 : 0;
            for (const auto& p : tp.pts) {
                pts.push_back(static_cast<float>(toMM(p.x)));
                pts.push_back(static_cast<float>(toMM(p.y)));
            }
            info.push_back(pi);
        }
        // Speicher sparen: Geometrie wird nicht mehr gebraucht
        layers[li].slice.clear(); layers[li].slice.shrink_to_fit();
        layers[li].overhang.clear(); layers[li].support.clear(); layers[li].supportIface.clear();
        layers[li].paths.clear(); layers[li].paths.shrink_to_fit();
    }
    setP(0, 1, 1);
    return SL_RUN_OK;
}

extern "C" int sl_slicer_run(sl_slicer* sl, const sl_settings* st, const char* startG, const char* endG) {
    sl->layers.clear();
    sl->previewPts.clear();
    sl->previewInfo.clear();
    sl->gcode.clear();
    sl->error.clear();
    sl->warnings.clear();
    sl->stats = {};
    sl->filamentG = 0;
    sl->progress = 0;
    sl->cancel = false;
    try {
        const int r = runImpl(sl, *st, startG ? startG : "", endG ? endG : "");
        if (r != SL_RUN_OK) { sl->layers.clear(); sl->previewPts.clear(); sl->previewInfo.clear(); sl->gcode.clear(); }
        return r;
    } catch (const UserError& e) {
        sl->error = e.what();
    } catch (const std::exception& e) {
        sl->error = std::string("Interner Fehler: ") + e.what();
    } catch (...) {
        sl->error = "Unbekannter interner Fehler.";
    }
    sl->layers.clear();
    sl->previewPts.clear();
    sl->previewInfo.clear();
    sl->gcode.clear();
    return SL_RUN_ERROR;
}

extern "C" void sl_slicer_set_gcode_context(sl_slicer* sl, const sl_gcode_context* c) {
    sl->context = GcodeContext{};
    if (!c) return;
    auto str = [](const char* p) { return p ? std::string(p) : std::string(); };
    sl->context.vars = str(c->vars);
    sl->context.layerChange = str(c->layer_change_gcode);
    sl->context.timeLapse = str(c->time_lapse_gcode);
    sl->context.filamentStart = str(c->filament_start_gcode);
    sl->context.filamentEnd = str(c->filament_end_gcode);
    sl->context.machineLimits = str(c->machine_limits_gcode);
    sl->context.spaghettiDetector = c->spaghetti_detector != 0;
}

extern "C" int sl_template_expand(const char* tpl, const char* vars, char** out, char* error, size_t cap) {
    if (out) *out = nullptr;
    TemplateVars v;
    if (vars) v.parse(vars);
    std::string result, err;
    if (!expandTemplate(tpl ? tpl : "", v, result, err)) {
        if (error && cap) { std::snprintf(error, cap, "%s", err.c_str()); }
        return -1;
    }
    if (out) {
        *out = static_cast<char*>(std::malloc(result.size() + 1));
        if (!*out) return -1;
        std::memcpy(*out, result.c_str(), result.size() + 1);
    }
    return 0;
}

// ---------------------------------------------------------------- Ergebnis

extern "C" int sl_result_layer_count(const sl_slicer* s) { return static_cast<int>(s->previewInfo.size()); }
extern "C" double sl_result_layer_z(const sl_slicer* s, int l) {
    return (l >= 0 && l < static_cast<int>(s->layers.size())) ? s->layers[l].z : 0;
}
extern "C" const sl_path_info* sl_result_layer_paths(const sl_slicer* s, int l, size_t* count) {
    if (l < 0 || l >= static_cast<int>(s->previewInfo.size())) { *count = 0; return nullptr; }
    *count = s->previewInfo[l].size();
    return s->previewInfo[l].data();
}
extern "C" const float* sl_result_layer_points(const sl_slicer* s, int l, size_t* count) {
    if (l < 0 || l >= static_cast<int>(s->previewPts.size())) { *count = 0; return nullptr; }
    *count = s->previewPts[l].size() / 2;
    return s->previewPts[l].data();
}
extern "C" const char* sl_result_gcode(const sl_slicer* s, size_t* length) {
    if (length) *length = s->gcode.size();
    return s->gcode.c_str();
}
extern "C" double sl_result_print_time(const sl_slicer* s) { return s->stats.time_s; }
extern "C" double sl_result_filament_mm(const sl_slicer* s) { return s->stats.filament_mm; }
extern "C" double sl_result_filament_g(const sl_slicer* s) { return s->filamentG; }
