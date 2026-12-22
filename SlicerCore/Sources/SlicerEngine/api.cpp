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
    std::vector<int> objectFilament;                 // je Objekt
    std::vector<std::pair<double, int>> colorChanges; // Höhe, Filament
    FilamentSet filaments;
    bool wantTower = false;
    std::vector<uint32_t> layerMask;
    double flushG = 0;
    std::vector<double> usedG; // je Filament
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
    s->bridge_speed = 50; s->bridge_flow = 1; s->overhang_slowdown = 1;
    s->overhang_speed[0] = 0; s->overhang_speed[1] = 50; s->overhang_speed[2] = 30;
    s->overhang_speed[3] = 10; s->overhang_speed[4] = 10;
    s->overhang_fan_speed = 1.0; s->overhang_fan_threshold = 0.5;
    s->elephant_foot = 0.15;
    s->thin_features = 1; s->speed_gap = 250;
    s->seam_position = SL_SEAM_ALIGNED;
    s->speed_top = 200; s->accel_top = 2000;
    s->ironing = 0; s->ironing_flow = 0.10; s->ironing_spacing = 0.15; s->ironing_speed = 30;
    s->hole_offset = 0;
    s->support_tree = 0; s->tree_diameter = 2; s->tree_branch_angle = 45; s->tree_widening_angle = 5;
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
extern "C" void sl_slicer_clear_objects(sl_slicer* s) {
    s->objects.clear();
    s->objectFilament.clear();
    s->colorChanges.clear();
}
extern "C" void sl_slicer_add_object(sl_slicer* s, const sl_mesh* m, const double t[16]) {
    s->objects.push_back(buildIndexedMesh(m->m, t));
    s->objectFilament.push_back(0);
}
extern "C" void sl_slicer_set_last_object_filament(sl_slicer* s, int f) {
    if (!s->objectFilament.empty()) s->objectFilament.back() = std::max(0, f);
}
extern "C" void sl_slicer_set_prime_tower(sl_slicer* s, int enabled) { s->wantTower = enabled != 0; }
extern "C" void sl_slicer_add_color_change(sl_slicer* s, double z, int f) {
    s->colorChanges.push_back({z, std::max(0, f)});
    std::stable_sort(s->colorChanges.begin(), s->colorChanges.end(),
                     [](const auto& a, const auto& b) { return a.first < b.first; });
}
extern "C" void sl_slicer_set_filaments(sl_slicer* s, const sl_filament* f, int count,
                                        const double* flush, const char* change) {
    s->filaments = FilamentSet{};
    count = std::clamp(count, 0, SL_MAX_FILAMENTS);
    if (!f || count < 2) return;
    for (int i = 0; i < count; ++i) {
        Filament x;
        x.p = f[i];
        x.start = f[i].start_gcode ? f[i].start_gcode : "";
        x.end = f[i].end_gcode ? f[i].end_gcode : "";
        x.p.start_gcode = x.p.end_gcode = nullptr; // Texte sind kopiert
        if (f[i].settings) { x.s = *f[i].settings; x.hasSettings = true; }
        x.p.settings = nullptr;
        s->filaments.list.push_back(std::move(x));
    }
    s->filaments.flush.assign(static_cast<size_t>(count) * count, 0.0);
    if (flush) for (size_t i = 0; i < s->filaments.flush.size(); ++i) s->filaments.flush[i] = std::max(0.0, flush[i]);
    s->filaments.change = change ? change : "";
}

// Spülmenge wie FlushVolCalculator in Bambu Studio (Formel ohne die Messwert-Tabellen)
extern "C" double sl_flush_volume(uint32_t from, uint32_t to, double nozzleVolume, int dual) {
    struct C { double r, g, b, h, s, v, lum; };
    auto conv = [](uint32_t c) {
        C o{};
        o.r = ((c >> 16) & 255) / 255.0; o.g = ((c >> 8) & 255) / 255.0; o.b = (c & 255) / 255.0;
        const double mx = std::max({o.r, o.g, o.b}), mn = std::min({o.r, o.g, o.b}), d = mx - mn;
        o.v = mx; o.s = mx > 0 ? d / mx : 0;
        if (d > 0) {
            if (mx == o.r) o.h = 60 * std::fmod((o.g - o.b) / d, 6.0);
            else if (mx == o.g) o.h = 60 * ((o.b - o.r) / d + 2);
            else o.h = 60 * ((o.r - o.g) / d + 4);
            if (o.h < 0) o.h += 360;
        }
        o.lum = o.r * 0.3 + o.g * 0.59 + o.b * 0.11;
        return o;
    };
    if (from == to) return 0;
    const int measured = measuredFlush(from & 0xFFFFFF, to & 0xFFFFFF, dual != 0);
    if (measured >= 0) return std::min(900.0, measured + (dual ? 0.0 : std::max(0.0, nozzleVolume)));
    const C a = conv(from), b = conv(to);
    const double ra = a.h * kPi / 180, rb = b.h * kPi / 180;
    double hs = std::min(1.2, std::hypot(std::cos(ra) * a.s * a.v - std::cos(rb) * b.s * b.v,
                                         std::sin(ra) * a.s * a.v - std::sin(rb) * b.s * b.v));
    double lumi;
    if (b.lum >= a.lum) lumi = std::pow(b.lum - a.lum, 0.7) * 560;
    else { lumi = (a.lum - b.lum) * 80; hs = std::min(0.67 * b.v + 0.33 * a.v, hs); }
    const double hf = 230 * hs;
    double vol = std::max(60.0, std::sqrt(hf * hf + lumi * lumi + hf * lumi)); // Dreieck mit 120°
    if (dual && a.lum > 180.0 / 255.0 && b.lum < 75.0 / 255.0) vol *= 1.3; // Hell nach Dunkel
    return std::min(900.0, vol + std::max(0.0, nozzleVolume));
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

    // Mehrere Filamente: Objekte nach Filament gruppieren, jede Gruppe bekommt eigene Querschnitte
    const bool multi = sl->filaments.multi();
    const int nf = multi ? static_cast<int>(sl->filaments.list.size()) : 1;
    for (int f : sl->objectFilament)
        if (multi && f >= nf) { sl->error = "Einem Objekt ist ein Filament zugewiesen, das es nicht gibt."; return SL_RUN_ERROR; }
    for (const auto& cc : sl->colorChanges)
        if (multi && cc.second >= nf) { sl->error = "Ein Farbwechsel verweist auf ein Filament, das es nicht gibt."; return SL_RUN_ERROR; }
    std::vector<int> groups; // verwendete Filamente der Objekte, aufsteigend
    if (multi)
        for (int f : sl->objectFilament)
            if (std::find(groups.begin(), groups.end(), f) == groups.end()) groups.push_back(f);
    std::sort(groups.begin(), groups.end());
    std::vector<std::vector<Paths64>> groupSlice; // [gruppe][schicht], nur bei mehreren Gruppen
    if (groups.size() > 1) groupSlice.assign(groups.size(), std::vector<Paths64>(n));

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
        auto clean = [](Paths64 u) {
            u = SimplifyPaths(u, 0.01 * SCALE);
            Paths64 r;
            for (auto& p : u)
                if (std::fabs(Area(p)) > 0.01 * SCALE * SCALE && p.size() >= 3) r.push_back(std::move(p));
            return r;
        };
        std::vector<Paths64> perGroup(groupSlice.size());
        for (size_t oi = 0; oi < sl->objects.size(); ++oi) {
            if (buckets[oi][li].empty()) continue;
            Paths64 loops = sliceMesh(sl->objects[oi], buckets[oi][li], zc);
            Paths64 u = Union(loops, FillRule::EvenOdd);
            all.insert(all.end(), u.begin(), u.end());
            // Überlappen sich Objekte verschiedener Farbe, gewinnt das spätere (nicht doppelt drucken)
            for (size_t g = 0; g < perGroup.size(); ++g) {
                if (groups[g] == sl->objectFilament[oi]) perGroup[g].insert(perGroup[g].end(), u.begin(), u.end());
                else if (!perGroup[g].empty()) perGroup[g] = Difference(Union(perGroup[g], FillRule::NonZero), u, FillRule::NonZero);
            }
        }
        for (size_t g = 0; g < perGroup.size(); ++g)
            groupSlice[g][li] = growHoles(clean(Union(perGroup[g], FillRule::NonZero)), st.hole_offset);
        Paths64 u = Union(all, FillRule::NonZero);
        u = SimplifyPaths(u, 0.01 * SCALE);
        Paths64 cleaned;
        for (auto& p : u)
            if (std::fabs(Area(p)) > 0.01 * SCALE * SCALE && p.size() >= 3) cleaned.push_back(std::move(p));
        layers[li].slice = growHoles(cleaned, st.hole_offset);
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
    if (groupSlice.empty()) {
        parallelFor(n2, [&](size_t li) { findInternal(layers, li, st); }, sl->cancel);
        if (sl->cancel) return SL_RUN_CANCELLED;
        parallelFor(n2, [&](size_t li) {
            generateLayerPaths(layers, li, st);
            for (auto& tp : layers[li].paths) tp.filament = groups.empty() ? 0 : groups.front();
            setP(0.50, 0.35, static_cast<double>(++done) / n2);
        }, sl->cancel);
        if (sl->cancel) return SL_RUN_CANCELLED;
    } else {
        // Skirt, Brim und Stützen gemeinsam (Filament 0), Modelle je Filament
        parallelFor(n2, [&](size_t li) { generateLayerPaths(layers, li, st, PART_BASE); }, sl->cancel);
        for (size_t g = 0; g < groups.size() && !sl->cancel; ++g) {
            std::vector<Layer> gl(n2);
            for (size_t li = 0; li < n2; ++li) {
                gl[li].z = layers[li].z; gl[li].h = layers[li].h; gl[li].w = layers[li].w;
                gl[li].slice = std::move(groupSlice[g][li]);
            }
            parallelFor(n2, [&](size_t li) { findInternal(gl, li, st); }, sl->cancel);
            if (sl->cancel) return SL_RUN_CANCELLED;
            parallelFor(n2, [&](size_t li) {
                generateLayerPaths(gl, li, st, PART_MODEL, &layers);
                setP(0.50, 0.35, static_cast<double>(++done) / (n2 * groups.size()));
            }, sl->cancel);
            for (size_t li = 0; li < n2; ++li)
                for (auto& tp : gl[li].paths) {
                    tp.filament = groups[g];
                    layers[li].paths.push_back(std::move(tp));
                }
        }
        if (sl->cancel) return SL_RUN_CANCELLED;
    }

    placeSeams(layers, st.seam_position);

    // Farbwechsel ab Höhe, danach je Schicht so ordnen, dass möglichst selten gewechselt wird
    if (multi) {
        int current = 0;
        for (size_t li = 0; li < n2; ++li) {
            Layer& L = layers[li];
            int over = -1;
            for (const auto& cc : sl->colorChanges)
                if (cc.first > 1e-6 && L.z - L.h >= cc.first - 1e-4) over = cc.second;
            if (over >= 0) for (auto& tp : L.paths) tp.filament = over;
            const int cur = current;
            std::stable_sort(L.paths.begin(), L.paths.end(), [&](const ToolPath& a, const ToolPath& b) {
                auto key = [&](int f) { return f == cur ? -1 : f; };
                return key(a.filament) < key(b.filament);
            });
            if (!L.paths.empty()) current = L.paths.back().filament;
        }
        if (layers.front().paths.empty() || layers.front().paths.front().filament != 0) {
            sl->error = "Die erste Schicht muss mit dem ersten Filament beginnen.";
            return SL_RUN_ERROR;
        }
    }
    if (multi) {
        // Reichweite der Düsen
        for (const auto& L : layers)
            for (const auto& tp : L.paths) {
                const sl_filament& f = sl->filaments.list[tp.filament].p;
                if (f.max_z > 0 && L.z > f.max_z + 1e-3) { sl->error = "Ein Objekt ist höher, als die gewählte Düse drucken kann."; return SL_RUN_ERROR; }
                if (f.max_x <= f.min_x) continue;
                for (const auto& p : tp.pts)
                    if (toMM(p.x) < f.min_x || toMM(p.x) > f.max_x) {
                        sl->error = "Ein Objekt liegt außerhalb der Reichweite seiner Düse. Bitte das Objekt zur Bettmitte schieben.";
                        return SL_RUN_ERROR;
                    }
            }
        sl->filaments.tower = sl->wantTower || sl->filaments.twoNozzles();
        if (sl->filaments.tower) addPrimeTower(layers, st, sl->filaments, contextPoints(sl->context.vars, "bed_exclude_area"));
    }
    sl->layerMask.assign(n2, 0);
    for (size_t li = 0; li < n2; ++li)
        for (const auto& tp : layers[li].paths) sl->layerMask[li] |= 1u << tp.filament;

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
    sl->gcode = generateGcode(layers, st, startG, endG, sl->context, sl->filaments, sl->stats);
    const double r = st.filament_diameter * 0.5;
    const double cm3 = kPi * r * r / 1000.0;
    if (multi) {
        sl->usedG.assign(nf, 0);
        for (int f = 0; f < nf; ++f) {
            const double dens = sl->filaments.list[f].p.density;
            sl->usedG[f] = sl->stats.usedMM[f] * cm3 * dens;
            sl->filamentG += sl->usedG[f];
            sl->flushG += sl->stats.flushMM[f] * cm3 * dens;
        }
    } else {
        sl->filamentG = sl->stats.filament_mm * cm3 * st.filament_density;
    }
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
            pi.filament = tp.filament;
            pi.width = static_cast<float>(tp.thick ? st.nozzle_diameter : layers[li].w);
            if (!tp.width.empty()) {
                float sum = 0;
                for (float x : tp.width) sum += x;
                pi.width = sum / static_cast<float>(tp.width.size());
            }
            if (!tp.grade.empty()) {
                // Wand mit Überhängen: in Stücke gleicher Art teilen, damit die Vorschau sie färben kann
                const size_t n = tp.pts.size(), segs = tp.closed ? n : n - 1;
                auto kind = [&](size_t k) { return tp.grade[k] >= 6 ? SL_PATH_OVERHANG : tp.type; };
                for (size_t k = 0; k < segs;) {
                    size_t e = k + 1;
                    while (e < segs && kind(e) == kind(k)) ++e;
                    pi.first_point = static_cast<uint32_t>(pts.size() / 2);
                    pi.point_count = static_cast<uint32_t>(e - k + 1);
                    pi.type = kind(k);
                    pi.closed = 0;
                    for (size_t q = k; q <= e; ++q) {
                        pts.push_back(static_cast<float>(toMM(tp.pts[q % n].x)));
                        pts.push_back(static_cast<float>(toMM(tp.pts[q % n].y)));
                    }
                    info.push_back(pi);
                    k = e;
                }
                continue;
            }
            for (const auto& p : tp.pts) {
                pts.push_back(static_cast<float>(toMM(p.x)));
                pts.push_back(static_cast<float>(toMM(p.y)));
            }
            info.push_back(pi);
        }
        // Speicher sparen: Geometrie wird nicht mehr gebraucht
        layers[li].slice.clear(); layers[li].slice.shrink_to_fit(); layers[li].internal.clear();
        layers[li].overhang.clear(); layers[li].support.clear(); layers[li].supportIface.clear(); layers[li].tree.clear();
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
    sl->flushG = 0;
    sl->usedG.clear();
    sl->layerMask.clear();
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

extern "C" int sl_result_filament_count(const sl_slicer* s) {
    return s->filaments.multi() ? static_cast<int>(s->filaments.list.size()) : 1;
}
extern "C" double sl_result_filament_used_mm(const sl_slicer* s, int f) {
    return f >= 0 && f < static_cast<int>(s->stats.usedMM.size()) ? s->stats.usedMM[f] : 0;
}
extern "C" double sl_result_filament_used_g(const sl_slicer* s, int f) {
    if (!s->filaments.multi()) return f == 0 ? s->filamentG : 0;
    return f >= 0 && f < static_cast<int>(s->usedG.size()) ? s->usedG[f] : 0;
}
extern "C" double sl_result_flush_g(const sl_slicer* s) { return s->flushG; }
extern "C" int sl_result_filament_changes(const sl_slicer* s) {
    return std::max(0, static_cast<int>(s->stats.sequence.size()) - 1);
}
extern "C" uint32_t sl_result_layer_filament_mask(const sl_slicer* s, int l) {
    return l >= 0 && l < static_cast<int>(s->layerMask.size()) ? s->layerMask[l] : 0;
}
extern "C" const int* sl_result_filament_sequence(const sl_slicer* s, size_t* count) {
    if (count) *count = s->stats.sequence.size();
    return s->stats.sequence.data();
}
