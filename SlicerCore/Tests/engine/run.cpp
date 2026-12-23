// Kommandozeilen-Test für den Slice-Kern (Linux/macOS):
//   run out.gcode preview.txt [--support] [--brim W] [--skirt] modell.stl@x,y[,rotZ] ...
#include "slicer_engine.h"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

static std::vector<uint8_t> readFile(const char* p) {
    std::ifstream f(p, std::ios::binary);
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)), {});
}

int main(int argc, char** argv) {
    if (argc < 4) { std::fprintf(stderr, "usage\n"); return 2; }
    sl_settings s;
    sl_settings_default(&s);
    sl_slicer* sl = sl_slicer_create();
    std::vector<sl_mesh*> meshes;
    std::string ctxDir;
    int item3mf = 0, shift = 0;
    int objFil = 0, multi = 0;
    bool tower = false;
    std::string nozzles;
    auto rd = [](const std::string& p) { auto v = readFile(p.c_str()); return std::string(v.begin(), v.end()); };
    for (int i = 3; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--support") { s.support_enabled = 1; continue; }
        if (a == "--tree") { s.support_enabled = 1; s.support_tree = 1; continue; }
        if (a == "--iron") { s.ironing = 1; continue; }
        if (a == "--seam") { s.seam_position = std::atoi(argv[++i]); continue; }
        if (a == "--holes") { s.hole_offset = std::atof(argv[++i]); continue; }
        if (a == "--ctx") { ctxDir = argv[++i]; continue; }
        if (a == "--item") { item3mf = std::atoi(argv[++i]); continue; }
        if (a == "--shift") { shift = std::atoi(argv[++i]); continue; }
        if (a == "--fil") { objFil = std::atoi(argv[++i]); continue; }
        if (a == "--tower") { tower = true; continue; }
        if (a == "--nozzles") { nozzles = argv[++i]; continue; } // je Filament eine Ziffer, z. B. 10
        if (a == "--multi") { multi = std::atoi(argv[++i]); continue; }
        if (a == "--change") {
            double z = 0; int f = 0;
            std::sscanf(argv[++i], "%lf,%d", &z, &f);
            sl_slicer_add_color_change(sl, z, f);
            continue;
        }
        if (a == "--buildplate") { s.support_buildplate_only = 1; continue; }
        if (a == "--skirt") { s.skirt_loops = 2; continue; }
        if (a == "--brim") { s.brim_width = std::atof(argv[++i]); continue; }
        if (a == "--infill") { s.infill_pattern = std::atoi(argv[++i]); continue; }
        if (a == "--density") { s.infill_density = std::atof(argv[++i]); continue; }
        size_t at = a.find('@');
        std::string path = a.substr(0, at);
        double x = 128, y = 128, rz = 0;
        if (at != std::string::npos) std::sscanf(a.c_str() + at + 1, "%lf,%lf,%lf", &x, &y, &rz);
        auto data = readFile(path.c_str());
        char err[256];
        sl_mesh* m = sl_mesh_load_stl(data.data(), data.size(), err, sizeof err);
        std::vector<int32_t> map;
        if (path.size() > 4 && path.compare(path.size() - 4, 4, ".3mf") == 0) { // Nummer des Objekts mit --item
            sl_3mf* f3 = sl_3mf_load(data.data(), data.size(), err, sizeof err);
            if (!f3) { std::fprintf(stderr, "Fehler %s: %s\n", path.c_str(), err); return 1; }
            m = sl_3mf_create_mesh(f3, item3mf);
            for (int c = 0; c < sl_mesh_color_count(m); ++c) {
                size_t nc;
                sl_mesh_color_vertices(m, c, &nc);
                std::printf("  Farbe %d: Nr. %d %s %s, %zu Dreiecke\n", c, sl_3mf_color_id(f3, item3mf, c), sl_3mf_color_hex(f3, item3mf, c), sl_3mf_color_material(f3, item3mf, c), nc);
                map.push_back((c + shift) % std::max(1, multi));
            }
            sl_3mf_destroy(f3);
        }
        if (!m) { std::fprintf(stderr, "Fehler %s: %s\n", path.c_str(), err); return 1; }
        float mn[3], mx[3];
        sl_mesh_bounds(m, mn, mx);
        const double c = std::cos(rz * M_PI / 180), sn = std::sin(rz * M_PI / 180);
        // Mittelpunkt auf (x,y), Unterseite auf z=0
        const double cx = (mn[0] + mx[0]) / 2, cy = (mn[1] + mx[1]) / 2;
        double t[16] = {c, sn, 0, 0, -sn, c, 0, 0, 0, 0, 1, 0,
                        x - (c * cx - sn * cy), y - (sn * cx + c * cy), -mn[2], 1};
        sl_slicer_add_object(sl, m, t);
        if (map.size() > 1) sl_slicer_set_last_object_filaments(sl, map.data(), static_cast<int>(map.size()));
        else sl_slicer_set_last_object_filament(sl, objFil);
        std::printf("%s: %zu Dreiecke\n", path.c_str(), sl_mesh_triangle_count(m));
        meshes.push_back(m);
    }
    auto t0 = std::chrono::steady_clock::now();
    std::string startT = "; START\nM190 S{bed_temp}\nM109 S{first_layer_nozzle_temp}\n", endT = "; END\nG1 Z{safe_z}\n";
    std::string vars, lc, tl, fs, fe, lim;
    if (!ctxDir.empty()) {
        startT = rd(ctxDir + "/start.tpl"); endT = rd(ctxDir + "/end.tpl");
        vars = rd(ctxDir + "/vars.txt"); lc = rd(ctxDir + "/layer.tpl"); tl = rd(ctxDir + "/tl.tpl");
        fs = rd(ctxDir + "/fs.tpl"); fe = rd(ctxDir + "/fe.tpl"); lim = rd(ctxDir + "/limits.txt");
        sl_gcode_context c = {vars.c_str(), lc.c_str(), tl.c_str(), fs.c_str(), fe.c_str(), lim.c_str(), 1};
        sl_slicer_set_gcode_context(sl, &c);
    }
    std::string cf;
    if (multi > 1) {
        cf = ctxDir.empty() ? "T[next_extruder]\nG1 Z{max_layer_z + 3.0} F1200\n" : rd(ctxDir + "/cf.tpl");
        const uint32_t colors[4] = {0x000000, 0xFFFFFF, 0xC12E1F, 0x0A2989};
        std::vector<sl_filament> fl(multi);
        std::vector<double> flush(multi * multi, 0.0);
        for (int i = 0; i < multi; ++i) {
            fl[i] = {};
            sl_filament q = {s.nozzle_temp + 5 * i, s.first_layer_nozzle_temp + 5 * i, 1.24, s.max_volumetric_speed, s.flow_ratio,
                     s.fan_start_layer, s.fan_speed, s.fan_min_speed, s.fan_cooling_layer_time, s.min_layer_time,
                     s.min_print_speed, 2.0, 55, fs.c_str(), fe.c_str(),
                     0, -1, nullptr, 0, 0, 0, 30, 10, 5};
            fl[i] = q;
            if (!nozzles.empty()) {
                fl[i].nozzle = nozzles[i] - '0';
                fl[i].nozzle_id = 1 - fl[i].nozzle; // X2D/H2D: physical_extruder_map 1,0
                if (fl[i].nozzle == 1) { fl[i].min_x = 20.5; fl[i].max_x = 256; }
            }
            for (int k = 0; k < multi; ++k) flush[i * multi + k] = i == k ? 0 : sl_flush_volume(colors[i % 4], colors[k % 4], 92, 1);
        }
        sl_slicer_set_prime_tower(sl, tower);
        sl_slicer_set_filaments(sl, fl.data(), multi, flush.data(), cf.c_str());
    }
    int r = sl_slicer_run(sl, &s, startT.c_str(), endT.c_str());
    auto t1 = std::chrono::steady_clock::now();
    std::printf("run=%d err='%s' warn='%s' %.0f ms\n", r, sl_slicer_error(sl), sl_slicer_warnings(sl),
                std::chrono::duration<double, std::milli>(t1 - t0).count());
    if (r != SL_RUN_OK) return 1;
    size_t len;
    const char* g = sl_result_gcode(sl, &len);
    std::ofstream(argv[1]).write(g, len);
    std::printf("Schichten %d, Zeit %.1f min, Filament %.2f m / %.1f g, G-Code %.1f MB\n",
                sl_result_layer_count(sl), sl_result_print_time(sl) / 60, sl_result_filament_mm(sl) / 1000,
                sl_result_filament_g(sl), len / 1e6);
    for (int f = 0; f < sl_result_filament_count(sl); ++f)
        std::printf("  Filament %d: %.0f mm, %.2f g\n", f, sl_result_filament_used_mm(sl, f), sl_result_filament_used_g(sl, f));
    std::printf("  Wechsel %d, davon gespült %.2f g\n", sl_result_filament_changes(sl), sl_result_flush_g(sl));
    std::ofstream pv(argv[2]);
    for (int l = 0; l < sl_result_layer_count(sl); ++l) {
        size_t pc, ptc;
        const sl_path_info* pi = sl_result_layer_paths(sl, l, &pc);
        const float* pts = sl_result_layer_points(sl, l, &ptc);
        pv << "L " << sl_result_layer_z(sl, l) << "\n";
        for (size_t k = 0; k < pc; ++k) {
            pv << "P " << pi[k].type << " " << pi[k].closed * 1 + 10 * pi[k].filament;
            for (uint32_t j = 0; j < pi[k].point_count; ++j)
                pv << " " << pts[(pi[k].first_point + j) * 2] << " " << pts[(pi[k].first_point + j) * 2 + 1];
            pv << "\n";
        }
    }
    for (auto m : meshes) sl_mesh_destroy(m);
    sl_slicer_destroy(sl);
    return 0;
}
