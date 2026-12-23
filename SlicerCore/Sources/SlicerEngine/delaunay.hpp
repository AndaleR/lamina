#pragma once

#include "engine.hpp"

#include <algorithm>
#include <array>

namespace sw {

__extension__ typedef __int128 i128;

// Delaunay-Triangulierung mit exakten Vorzeichen (ganzzahlige Koordinaten)
class Delaunay {
public:
    struct Tri { std::array<int, 3> v; std::array<int, 3> n; bool alive; };
    std::vector<Point64> pts;
    std::vector<Tri> tris;

    explicit Delaunay(std::vector<Point64> p) : pts(std::move(p)) {
        const int n = static_cast<int>(pts.size());
        int64_t x0 = pts[0].x, x1 = x0, y0 = pts[0].y, y1 = y0;
        for (const auto& q : pts) { x0 = std::min(x0, q.x); x1 = std::max(x1, q.x); y0 = std::min(y0, q.y); y1 = std::max(y1, q.y); }
        const int64_t d = std::max<int64_t>({x1 - x0, y1 - y0, 1000}) * 16, cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
        pts.push_back(Point64(cx - 2 * d, cy - d));
        pts.push_back(Point64(cx + 2 * d, cy - d));
        pts.push_back(Point64(cx, cy + 2 * d));
        tris.push_back({{n, n + 1, n + 2}, {-1, -1, -1}, true});
        // Erst wenige, weit verteilte Punkte, dann immer dichter: hält die Hohlräume klein
        int step = 1;
        while (step < n) step *= 2;
        insert(0);
        for (; step >= 1; step /= 2)
            for (int i = step; i < n; i += 2 * step) insert(i);
    }

private:
    int last_ = 0;
    std::vector<int> cavity_, mark_;
    int stamp_ = 0;

    static int sign(i128 v) { return v > 0 ? 1 : v < 0 ? -1 : 0; }
    int orient(const Point64& a, const Point64& b, const Point64& c) const {
        return sign(static_cast<i128>(b.x - a.x) * (c.y - a.y) - static_cast<i128>(b.y - a.y) * (c.x - a.x));
    }
    bool inCircle(const Tri& t, const Point64& p) const {
        const Point64 &a = pts[t.v[0]], &b = pts[t.v[1]], &c = pts[t.v[2]];
        const i128 ax = a.x - p.x, ay = a.y - p.y, bx = b.x - p.x, by = b.y - p.y, cx = c.x - p.x, cy = c.y - p.y;
        const i128 al = ax * ax + ay * ay, bl = bx * bx + by * by, cl = cx * cx + cy * cy;
        return al * (bx * cy - by * cx) - bl * (ax * cy - ay * cx) + cl * (ax * by - ay * bx) > 0;
    }
    int locate(const Point64& p) {
        int t = last_;
        for (size_t guard = 0; guard < tris.size() * 2 + 16; ++guard) {
            const Tri& T = tris[t];
            int next = -1;
            for (int k = 0; k < 3; ++k) {
                const int e = static_cast<int>((guard + static_cast<size_t>(k)) % 3); // wechselnder Beginn verhindert Kreise
                if (T.n[e] >= 0 && orient(pts[T.v[(e + 1) % 3]], pts[T.v[(e + 2) % 3]], p) < 0) { next = T.n[e]; break; }
            }
            if (next < 0) return t;
            t = next;
        }
        return t;
    }
    void insert(int i) {
        const Point64 p = pts[i];
        const int start = locate(p);
        ++stamp_;
        mark_.resize(tris.size() + 64, 0);
        cavity_.assign(1, start);
        mark_[start] = stamp_;
        struct Edge { int a, b, out; };
        std::vector<Edge> rim;
        for (size_t q = 0; q < cavity_.size(); ++q) {
            const Tri T = tris[cavity_[q]];
            for (int e = 0; e < 3; ++e) {
                const int nb = T.n[e];
                if (nb >= 0 && mark_[nb] == stamp_) continue;
                if (nb >= 0 && inCircle(tris[nb], p)) { mark_[nb] = stamp_; cavity_.push_back(nb); continue; }
                rim.push_back({T.v[(e + 1) % 3], T.v[(e + 2) % 3], nb});
            }
        }
        // Ein Nachbar kann erst später in den Hohlraum gelangt sein: solche Kanten sind keine Randkanten
        rim.erase(std::remove_if(rim.begin(), rim.end(), [&](const Edge& e) { return e.out >= 0 && mark_[e.out] == stamp_; }), rim.end());
        for (int t : cavity_) tris[t].alive = false;
        const int base = static_cast<int>(tris.size());
        for (size_t k = 0; k < rim.size(); ++k) tris.push_back({{i, rim[k].a, rim[k].b}, {rim[k].out, -1, -1}, true});
        for (size_t k = 0; k < rim.size(); ++k) {
            const int t = base + static_cast<int>(k);
            if (rim[k].out >= 0)
                for (int e = 0; e < 3; ++e) {
                    Tri& o = tris[rim[k].out];
                    if (o.v[(e + 1) % 3] == rim[k].b && o.v[(e + 2) % 3] == rim[k].a) o.n[e] = t;
                }
            for (size_t m = 0; m < rim.size(); ++m) {
                if (rim[m].a == rim[k].b) tris[t].n[1] = base + static_cast<int>(m); // Kante (b, i)
                if (rim[m].b == rim[k].a) tris[t].n[2] = base + static_cast<int>(m); // Kante (i, a)
            }
        }
        mark_.resize(tris.size() + 64, 0);
        last_ = base;
    }
};

} // namespace sw
