// Schichtwerk – Mesh-Indizierung und Schnitt mit einer Z-Ebene
#include "engine.hpp"

#include <unordered_map>

namespace sw {

namespace {

struct QKey {
    int64_t x, y, z;
    bool operator==(const QKey& o) const { return x == o.x && y == o.y && z == o.z; }
};

struct QKeyHash {
    size_t operator()(const QKey& k) const {
        uint64_t h = static_cast<uint64_t>(k.x) * 0x9E3779B97F4A7C15ULL;
        h ^= static_cast<uint64_t>(k.y) * 0xC2B2AE3D27D4EB4FULL + (h << 6) + (h >> 2);
        h ^= static_cast<uint64_t>(k.z) * 0x165667B19E3779F9ULL + (h << 6) + (h >> 2);
        return static_cast<size_t>(h);
    }
};

inline uint64_t edgeKey(uint32_t a, uint32_t b) {
    if (a > b) std::swap(a, b);
    return (static_cast<uint64_t>(a) << 32) | b;
}

} // namespace

IndexedMesh buildIndexedMesh(const Mesh& m, const double t[16]) {
    IndexedMesh out;
    const size_t triCount = m.tris.size() / 9;
    std::unordered_map<QKey, uint32_t, QKeyHash> lookup;
    lookup.reserve(triCount * 2);
    out.v.reserve(triCount * 3);
    out.idx.reserve(triCount * 3);
    out.minz = 1e300;
    out.maxz = -1e300;

    // Spiegelung (negative Determinante) dreht die Umlaufrichtung – für EvenOdd egal.
    for (size_t i = 0; i < triCount; ++i) {
        uint32_t ids[3];
        for (int k = 0; k < 3; ++k) {
            const float* p = &m.tris[i * 9 + k * 3];
            const double x = t[0] * p[0] + t[4] * p[1] + t[8] * p[2] + t[12];
            const double y = t[1] * p[0] + t[5] * p[1] + t[9] * p[2] + t[13];
            const double z = t[2] * p[0] + t[6] * p[1] + t[10] * p[2] + t[14];
            // Auf 0,1 µm quantisieren, damit identische Ecken verschmelzen
            QKey key{std::llround(x * 1e4), std::llround(y * 1e4), std::llround(z * 1e4)};
            auto it = lookup.find(key);
            if (it == lookup.end()) {
                const uint32_t id = static_cast<uint32_t>(out.v.size() / 3);
                lookup.emplace(key, id);
                out.v.push_back(key.x / 1e4);
                out.v.push_back(key.y / 1e4);
                out.v.push_back(key.z / 1e4);
                out.minz = std::min(out.minz, key.z / 1e4);
                out.maxz = std::max(out.maxz, key.z / 1e4);
                ids[k] = id;
            } else {
                ids[k] = it->second;
            }
        }
        if (ids[0] == ids[1] || ids[1] == ids[2] || ids[0] == ids[2]) continue; // entartet
        out.idx.insert(out.idx.end(), ids, ids + 3);
    }
    if (out.idx.empty()) { out.minz = out.maxz = 0; }
    return out;
}

Paths64 sliceMesh(const IndexedMesh& mesh, const std::vector<uint32_t>& tris, double z) {
    struct Seg { uint64_t e[2]; Point64 p[2]; bool used = false; };
    std::vector<Seg> segs;
    segs.reserve(tris.size());

    auto crossPoint = [&](uint32_t a, uint32_t b) {
        if (a > b) std::swap(a, b); // feste Reihenfolge → bitgleiche Punkte in Nachbardreiecken
        const double* pa = &mesh.v[a * 3];
        const double* pb = &mesh.v[b * 3];
        const double tt = (z - pa[2]) / (pb[2] - pa[2]);
        const double x = pa[0] + (pb[0] - pa[0]) * tt;
        const double y = pa[1] + (pb[1] - pa[1]) * tt;
        return Point64(std::llround(x * SCALE), std::llround(y * SCALE));
    };

    for (uint32_t t : tris) {
        const uint32_t* id = &mesh.idx[t * 3];
        bool above[3];
        int nAbove = 0;
        for (int k = 0; k < 3; ++k) {
            above[k] = mesh.v[id[k] * 3 + 2] >= z; // Ecke auf der Ebene zählt als "oben"
            nAbove += above[k];
        }
        if (nAbove == 0 || nAbove == 3) continue;
        Seg s;
        int n = 0;
        for (int k = 0; k < 3 && n < 2; ++k) {
            const uint32_t a = id[k], b = id[(k + 1) % 3];
            if (above[k] != above[(k + 1) % 3]) {
                s.e[n] = edgeKey(a, b);
                s.p[n] = crossPoint(a, b);
                ++n;
            }
        }
        if (n == 2) segs.push_back(s);
    }
    if (segs.empty()) return {};

    // Kante → Segmente
    std::unordered_map<uint64_t, std::vector<uint32_t>> byEdge;
    byEdge.reserve(segs.size() * 2);
    for (uint32_t i = 0; i < segs.size(); ++i) {
        byEdge[segs[i].e[0]].push_back(i);
        byEdge[segs[i].e[1]].push_back(i);
    }

    auto nextSeg = [&](uint64_t edge, uint32_t from) -> int64_t {
        auto it = byEdge.find(edge);
        if (it == byEdge.end()) return -1;
        for (uint32_t c : it->second)
            if (c != from && !segs[c].used) return c;
        return -1;
    };

    Paths64 loops;
    std::vector<Path64> open;
    for (uint32_t i = 0; i < segs.size(); ++i) {
        if (segs[i].used) continue;
        segs[i].used = true;
        Path64 path{segs[i].p[0], segs[i].p[1]};
        const uint64_t startEdge = segs[i].e[0];
        uint64_t edge = segs[i].e[1];
        uint32_t cur = i;
        bool closed = false;
        while (true) {
            if (edge == startEdge) { closed = true; break; }
            const int64_t nx = nextSeg(edge, cur);
            if (nx < 0) break;
            Seg& s = segs[nx];
            s.used = true;
            const int side = (s.e[0] == edge) ? 1 : 0;
            edge = s.e[side];
            path.push_back(s.p[side]);
            cur = static_cast<uint32_t>(nx);
        }
        if (closed) {
            path.pop_back(); // letzter Punkt = erster Punkt
            if (path.size() >= 3) loops.push_back(std::move(path));
        } else {
            open.push_back(std::move(path));
        }
    }

    // Offene Ketten (nicht-mannigfaltige Meshes): verbinden, wenn die Lücken klein sind
    const double maxGap = 2.0 * SCALE; // 2 mm
    while (!open.empty()) {
        Path64 cur = std::move(open.back());
        open.pop_back();
        bool grown = true;
        while (grown) {
            grown = false;
            double best = maxGap;
            int bestIdx = -1;
            bool reverse = false;
            for (size_t j = 0; j < open.size(); ++j) {
                const double d1 = Distance(cur.back(), open[j].front());
                const double d2 = Distance(cur.back(), open[j].back());
                if (d1 < best) { best = d1; bestIdx = static_cast<int>(j); reverse = false; }
                if (d2 < best) { best = d2; bestIdx = static_cast<int>(j); reverse = true; }
            }
            const double closeGap = Distance(cur.back(), cur.front());
            if (bestIdx >= 0 && best < closeGap) {
                Path64 add = std::move(open[bestIdx]);
                open.erase(open.begin() + bestIdx);
                if (reverse) std::reverse(add.begin(), add.end());
                cur.insert(cur.end(), add.begin(), add.end());
                grown = true;
            }
        }
        if (cur.size() >= 3 && Distance(cur.back(), cur.front()) <= maxGap) loops.push_back(std::move(cur));
    }
    return loops;
}

} // namespace sw
