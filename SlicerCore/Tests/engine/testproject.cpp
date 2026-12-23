// Test: Projekt schreiben, wieder lesen und mit dem Original vergleichen (STL-Dateien als Argumente)
#include "slicer_engine.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>
static std::vector<uint8_t> file(const char* p) { std::ifstream f(p, std::ios::binary); return {(std::istreambuf_iterator<char>(f)), {}}; }
// Mehrfarbiges 3MF: Farben müssen Schreiben und Lesen überstehen
static int colors(const char* path) {
    auto d = file(path); char err[256] = {0};
    sl_3mf* f = sl_3mf_load(d.data(), d.size(), err, sizeof err);
    if (!f) { std::printf("%s: %s\n", path, err); return 1; }
    sl_mesh* m = sl_3mf_create_mesh(f, 0);
    const sl_mesh* list[2] = {m, m}; const char* names[2] = {"A", "B"}; const int32_t items[2] = {0, 1};
    double t[32] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1, 1,0,0,0, 0,1,0,0, 0,0,1,0, 50,0,0,1};
    uint8_t* out = nullptr; size_t n = 0; int bad = 0;
    if (sl_3mf_write(list, names, 2, items, t, 2, "{}", &out, &n)) return 1;
    std::ofstream("farbprojekt.3mf", std::ios::binary).write((char*)out, (std::streamsize)n);
    sl_3mf* g = sl_3mf_load(out, n, err, sizeof err);
    if (!g || sl_3mf_object_count(g) != 2) { std::printf("%s: %d Objekte %s\n", path, g ? sl_3mf_object_count(g) : -1, err); return 1; }
    for (int i = 0; i < 2; ++i) {
        sl_mesh* b = sl_3mf_create_mesh(g, i);
        if (sl_mesh_color_count(b) != sl_mesh_color_count(m)) { std::printf("%s: %d statt %d Farben\n", path, sl_mesh_color_count(b), sl_mesh_color_count(m)); ++bad; }
        for (int c = 0; c < sl_mesh_color_count(m); ++c) {
            size_t x, y; const float *p = sl_mesh_color_vertices(m, c, &x), *q = sl_mesh_color_vertices(b, c, &y);
            if (x != y || (x && std::memcmp(p, q, x * 36))) { std::printf("%s: Farbe %d weicht ab (%zu/%zu)\n", path, c, x, y); ++bad; }
        }
        sl_mesh_destroy(b);
    }
    std::printf("%s: %d Farben %s\n", path, sl_mesh_color_count(m), bad ? "FEHLER" : "in Ordnung");
    sl_free(out); sl_mesh_destroy(m); sl_3mf_destroy(f); sl_3mf_destroy(g);
    return bad;
}
int main(int argc, char** argv) {
    if (argc > 1 && std::strstr(argv[1], ".3mf")) { int r = 0; for (int a = 1; a < argc; ++a) r += colors(argv[a]); return r; }
    int bad = 0;
    std::vector<const sl_mesh*> meshes; std::vector<const char*> names; std::vector<int32_t> items; std::vector<double> tr;
    char err[256] = {0};
    for (int a = 1; a < argc; ++a) {
        auto d = file(argv[a]);
        const sl_mesh* m = sl_mesh_load_stl(d.data(), d.size(), err, sizeof err);
        if (!m) { std::printf("%s %s\n", argv[a], err); return 1; }
        meshes.push_back(m); names.push_back(a == 1 ? "Teil <1> & \"Ü\"" : "Teil");
        for (int k = 0; k < 2; ++k) { // zwei Kopien, die zweite gedreht
            items.push_back(a - 1);
            const double t[2][16] = {{1,0,0,0, 0,1,0,0, 0,0,1,0, 100.0 + a,50,3,1}, {0,2,0,0, -2,0,0,0, 0,0,2,0, 20,30.5,-1,1}};
            tr.insert(tr.end(), t[k], t[k] + 16);
        }
    }
    const char* json = "{\"version\":1,\"text\":\"Größe\"}";
    for (const char* j : {json, (const char*)nullptr}) {
        uint8_t* out = nullptr; size_t n = 0;
        if (sl_3mf_write(meshes.data(), names.data(), (int)meshes.size(), items.data(), tr.data(), (int)items.size(), j, &out, &n)) { std::puts("Schreiben fehlgeschlagen"); return 1; }
        std::ofstream(j ? "projekt.3mf" : "ohne.3mf", std::ios::binary).write((char*)out, (std::streamsize)n);
        sl_3mf* f = sl_3mf_load(out, n, err, sizeof err);
        if (!f) { std::printf("Lesen: %s\n", err); return 1; }
        const int want = j ? (int)meshes.size() : (int)items.size();
        if (sl_3mf_object_count(f) != want) { std::printf("%d statt %d Objekte\n", sl_3mf_object_count(f), want); ++bad; }
        const char* back = sl_3mf_project(f);
        if (j ? !back || std::strcmp(back, j) : back != nullptr) { std::puts("Projektdaten falsch"); ++bad; }
        for (int i = 0; i < want; ++i) {
            const sl_mesh* o = meshes[j ? i : items[i]];
            sl_mesh* m = sl_3mf_create_mesh(f, i);
            float a0[3], a1[3]; double b0[3], b1[3];
            sl_mesh_bounds(m, a0, a1);
            const double id[16] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
            sl_mesh_transformed_bounds(o, j ? id : &tr[16 * i], b0, b1);
            for (int k = 0; k < 3; ++k) if (std::abs(a0[k] - b0[k]) > 1e-4 || std::abs(a1[k] - b1[k]) > 1e-4) { std::printf("Maße falsch: %d\n", i); ++bad; break; }
            const size_t c = sl_mesh_triangle_count(o);
            std::printf("%s: %zu / %zu Dreiecke%s\n", sl_3mf_object_name(f, i), sl_mesh_triangle_count(m), c,
                        j && sl_mesh_triangle_count(m) == c && !std::memcmp(sl_mesh_vertices(m), sl_mesh_vertices(o), c * 36) ? ", bitgleich" : "");
            sl_mesh_destroy(m);
        }
        std::printf("Datei: %zu Bytes\n", n);
        sl_3mf_destroy(f); sl_free(out);
    }
    std::puts(bad ? "FEHLER" : "in Ordnung");
    return bad;
}
