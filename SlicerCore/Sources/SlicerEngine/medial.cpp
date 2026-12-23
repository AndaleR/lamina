// Lamina – Mittellinien schmaler Flächen mit örtlicher Breite (für dünne Wände und Lücken zwischen Bahnen)
//
// Der Rand wird dicht abgetastet und trianguliert (Delaunay). Die Umkreismittelpunkte benachbarter Dreiecke
// im Inneren bilden die Mittelachse, der Umkreisdurchmesser ist die Breite an dieser Stelle.
#include "engine.hpp"
#include "delaunay.hpp"
#include "region_index.hpp"

#include <algorithm>
#include <array>
#include <map>

namespace sw {

namespace {

struct Node {
    double x = 0, y = 0, w = 0;
    std::vector<int> to;
    bool alive = false;
};

double dist(const Node& a, const Node& b) { return std::hypot(a.x - b.x, a.y - b.y); }

} // namespace

std::vector<ThinLine> medialLines(const Paths64& region, double minW, double maxW) {
    std::vector<ThinLine> out;
    // Rand abtasten
    const double step = std::clamp(minW * 0.6, 0.06, 0.15) * SCALE;
    std::vector<Point64> pts;
    std::vector<std::array<int, 3>> origin; // Kontur, laufende Nummer, Punkte der Kontur
    for (size_t c = 0; c < region.size(); ++c) {
        const Path64& p = region[c];
        if (p.size() < 3) continue;
        const size_t first = pts.size();
        for (size_t i = 0; i < p.size(); ++i) {
            const Point64 a = p[i], b = p[(i + 1) % p.size()];
            const double dx = static_cast<double>(b.x - a.x), dy = static_cast<double>(b.y - a.y);
            const int n = std::max(1, static_cast<int>(std::ceil(std::hypot(dx, dy) / step)));
            for (int k = 0; k < n; ++k) {
                const Point64 q(a.x + std::llround(dx * k / n), a.y + std::llround(dy * k / n));
                if (pts.size() > first && pts.back() == q) continue;
                pts.push_back(q);
                origin.push_back({static_cast<int>(c), static_cast<int>(pts.size() - first - 1), 0});
            }
        }
        for (size_t k = first; k < pts.size(); ++k) origin[k][2] = static_cast<int>(pts.size() - first);
    }
    if (pts.size() < 3 || pts.size() > 60000) return out;
    // Doppelte Punkte (Berührungen) entfernen
    {
        std::vector<int> idx(pts.size());
        for (size_t i = 0; i < idx.size(); ++i) idx[i] = static_cast<int>(i);
        std::sort(idx.begin(), idx.end(), [&](int a, int b) { return pts[a].x != pts[b].x ? pts[a].x < pts[b].x : pts[a].y != pts[b].y ? pts[a].y < pts[b].y : a < b; });
        std::vector<char> drop(pts.size(), 0);
        for (size_t i = 1; i < idx.size(); ++i) if (pts[idx[i]] == pts[idx[i - 1]]) drop[idx[i]] = 1;
        size_t k = 0;
        for (size_t i = 0; i < pts.size(); ++i) if (!drop[i]) { pts[k] = pts[i]; origin[k] = origin[i]; ++k; }
        pts.resize(k);
        origin.resize(k);
    }
    if (pts.size() < 3) return out;
    const int np = static_cast<int>(pts.size());
    const Delaunay D(pts);

    // Umkreise der Dreiecke, deren Mittelpunkt innen liegt
    const RegionIndex inside(region);
    std::vector<Node> nodes(D.tris.size());
    for (size_t t = 0; t < D.tris.size(); ++t) {
        const auto& T = D.tris[t];
        if (!T.alive || T.v[0] >= np || T.v[1] >= np || T.v[2] >= np) continue;
        const Point64 a = D.pts[T.v[0]], b = D.pts[T.v[1]], c = D.pts[T.v[2]];
        const double bx = static_cast<double>(b.x - a.x), by = static_cast<double>(b.y - a.y);
        const double cx = static_cast<double>(c.x - a.x), cy = static_cast<double>(c.y - a.y);
        const double d = 2 * (bx * cy - by * cx);
        if (std::fabs(d) < 1e-6) continue;
        const double ux = (cy * (bx * bx + by * by) - by * (cx * cx + cy * cy)) / d;
        const double uy = (bx * (cx * cx + cy * cy) - cx * (bx * bx + by * by)) / d;
        const double r = std::hypot(ux, uy);
        if (r * 2 > maxW * 1.5 * SCALE) continue;
        const Point64 m(a.x + std::llround(ux), a.y + std::llround(uy));
        if (!inside.inside(m)) continue;
        nodes[t] = {static_cast<double>(a.x) + ux, static_cast<double>(a.y) + uy, 2 * r, {}, true};
    }
    // Verbindungen quer zu Kanten zwischen nicht benachbarten Randpunkten
    auto neighbours = [&](int a, int b) {
        if (origin[a][0] != origin[b][0]) return false;
        const int n = origin[a][2], d = std::abs(origin[a][1] - origin[b][1]);
        return std::min(d, n - d) <= 1;
    };
    for (size_t t = 0; t < D.tris.size(); ++t) {
        if (!nodes[t].alive) continue;
        for (int e = 0; e < 3; ++e) {
            const int o = D.tris[t].n[e];
            if (o < 0 || static_cast<size_t>(o) <= t || !nodes[o].alive) continue;
            if (neighbours(D.tris[t].v[(e + 1) % 3], D.tris[t].v[(e + 2) % 3])) continue;
            nodes[t].to.push_back(o);
            nodes[o].to.push_back(static_cast<int>(t));
        }
    }

    auto unlink = [&](int a, int b) {
        auto& v = nodes[a].to;
        v.erase(std::remove(v.begin(), v.end(), b), v.end());
    };
    // Stummel in die Ecken entfernen: kürzeste zuerst, solange an der Gabelung noch etwas übrig bleibt
    for (int round = 0; round < 6; ++round) {
        struct Spur { double len; std::vector<int> chain; };
        std::vector<Spur> spurs;
        for (size_t i = 0; i < nodes.size(); ++i) {
            if (!nodes[i].alive || nodes[i].to.size() != 1) continue;
            Spur s{0, {static_cast<int>(i)}};
            int prev = static_cast<int>(i), at = nodes[i].to[0];
            for (;;) {
                s.len += dist(nodes[prev], nodes[at]);
                s.chain.push_back(at);
                if (nodes[at].to.size() != 2 || s.len > 3 * maxW * SCALE) break;
                const int next = nodes[at].to[0] == prev ? nodes[at].to[1] : nodes[at].to[0];
                prev = at;
                at = next;
            }
            if (nodes[at].to.size() >= 3 && s.len <= 0.85 * nodes[at].w) spurs.push_back(std::move(s));
        }
        if (spurs.empty()) break;
        std::sort(spurs.begin(), spurs.end(), [](const Spur& a, const Spur& b) { return a.len < b.len; });
        std::map<int, int> count; // Stummel je Gabelung
        for (const auto& sp : spurs) ++count[sp.chain.back()];
        bool changed = false;
        for (const auto& sp : spurs) {
            const int fork = sp.chain.back();
            // Hängt an der Gabelung noch ein längerer Ast, sind alle Stummel nur Ecken. Sonst bleiben zwei stehen.
            const int longer = static_cast<int>(nodes[fork].to.size()) - count[fork];
            --count[fork];
            if (longer < 1 && nodes[fork].to.size() < 3) continue;
            for (size_t k = 0; k + 1 < sp.chain.size(); ++k) {
                unlink(sp.chain[k + 1], sp.chain[k]);
                nodes[sp.chain[k]].to.clear();
                nodes[sp.chain[k]].alive = false;
            }
            changed = true;
        }
        if (!changed) break;
    }

    // Linienzüge ablaufen
    auto emit = [&](const std::vector<int>& chain, bool closed) {
        ThinLine line;
        line.closed = closed;
        auto flush = [&] {
            if (line.pts.size() >= 2) out.push_back(line);
            line.pts.clear();
            line.w.clear();
            line.closed = false;
        };
        for (size_t k = 0; k < chain.size(); ++k) {
            const Node& n = nodes[chain[k]];
            const double w = n.w / SCALE;
            if (w < minW) { flush(); continue; }
            const Point64 p(std::llround(n.x), std::llround(n.y));
            if (!line.pts.empty() && k + 1 < chain.size() && Distance(line.pts.back(), p) < 0.1 * SCALE) continue;
            line.pts.push_back(p);
            line.w.push_back(std::min(w, maxW));
        }
        if (line.pts.size() < 3) line.closed = false;
        flush();
    };
    for (size_t i = 0; i < nodes.size(); ++i) {
        if (!nodes[i].alive || nodes[i].to.empty() || nodes[i].to.size() == 2) continue;
        while (!nodes[i].to.empty()) {
            std::vector<int> chain{static_cast<int>(i)};
            int at = static_cast<int>(i);
            while (!nodes[at].to.empty()) {
                const int next = nodes[at].to.back();
                unlink(at, next);
                unlink(next, at);
                chain.push_back(next);
                at = next;
                if (nodes[at].to.size() != 1) break; // Ende oder Gabelung
            }
            emit(chain, false);
        }
    }
    for (size_t i = 0; i < nodes.size(); ++i) { // reine Ringe
        if (!nodes[i].alive || nodes[i].to.size() != 2) continue;
        std::vector<int> chain{static_cast<int>(i)};
        int at = static_cast<int>(i);
        while (!nodes[at].to.empty()) {
            const int next = nodes[at].to.back();
            unlink(at, next);
            unlink(next, at);
            if (next == static_cast<int>(i)) break;
            chain.push_back(next);
            at = next;
        }
        if (chain.size() > 2) emit(chain, true);
    }

    // Zitterfreie, kurze Punktlisten: Punkte weglassen, die kaum etwas ändern
    for (auto& l : out) {
        Path64 p{l.pts.front()};
        std::vector<double> w{l.w.front()};
        size_t anchor = 0;
        for (size_t k = 1; k + 1 < l.pts.size(); ++k) {
            const Point64 &a = l.pts[anchor], &b = l.pts[k + 1];
            const double dx = static_cast<double>(b.x - a.x), dy = static_cast<double>(b.y - a.y), len = std::hypot(dx, dy);
            bool keep = len < 1;
            for (size_t q = anchor + 1; q <= k && !keep; ++q) {
                const double ex = static_cast<double>(l.pts[q].x - a.x), ey = static_cast<double>(l.pts[q].y - a.y);
                const double t = (ex * dx + ey * dy) / (len * len);
                keep = std::fabs(ex * dy - ey * dx) / len > 0.012 * SCALE
                    || std::fabs(l.w[q] - (l.w[anchor] + (l.w[k + 1] - l.w[anchor]) * t)) > 0.03;
            }
            if (keep) { p.push_back(l.pts[k]); w.push_back(l.w[k]); anchor = k; }
        }
        p.push_back(l.pts.back());
        w.push_back(l.w.back());
        l.pts = std::move(p);
        l.w = std::move(w);
    }
    return out;
}

} // namespace sw
