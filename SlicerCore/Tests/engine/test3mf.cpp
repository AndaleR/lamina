// Test: 3MF laden, Objekte auflisten, erstes Objekt slicen
#include "slicer_engine.h"
#include <cstdio>
#include <fstream>
#include <iterator>
#include <vector>
int main(int argc, char** argv) {
    for (int a = 1; a < argc; ++a) {
        std::ifstream f(argv[a], std::ios::binary);
        std::vector<uint8_t> d((std::istreambuf_iterator<char>(f)), {});
        char err[256] = {0};
        sl_3mf* m = sl_3mf_load(d.data(), d.size(), err, sizeof err);
        if (!m) { std::printf("%s: FEHLER %s\n", argv[a], err); continue; }
        std::printf("%s: %d Objekte\n", argv[a], sl_3mf_object_count(m));
        for (int i = 0; i < sl_3mf_object_count(m); ++i) {
            sl_mesh* mesh = sl_3mf_create_mesh(m, i);
            float mn[3], mx[3]; sl_mesh_bounds(mesh, mn, mx);
            std::printf("  [Platte %d] %-45s %7zu Dreiecke  %.1f x %.1f x %.1f mm\n", sl_3mf_object_plate(m, i),
                sl_3mf_object_name(m, i), sl_mesh_triangle_count(mesh), mx[0]-mn[0], mx[1]-mn[1], mx[2]-mn[2]);
            if (i == 0) {
                sl_settings s; sl_settings_default(&s);
                sl_slicer* sl = sl_slicer_create();
                double t[16] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 128-(mn[0]+mx[0])/2, 128-(mn[1]+mx[1])/2, -mn[2], 1};
                sl_slicer_add_object(sl, mesh, t);
                int r = sl_slicer_run(sl, &s, "", "");
                std::printf("    Slice: rc=%d Schichten=%d Zeit=%.0f min %s\n", r, sl_result_layer_count(sl),
                    sl_result_print_time(sl)/60, sl_slicer_error(sl));
                sl_slicer_destroy(sl);
            }
            sl_mesh_destroy(mesh);
        }
        sl_3mf_destroy(m);
    }
}
