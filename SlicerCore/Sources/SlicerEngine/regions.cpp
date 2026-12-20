// Schichtwerk – Wände, Infill, Top/Bottom, Stützen, Skirt/Brim, Reihenfolge
#include "engine.hpp"

#include <algorithm>
#include <limits>

namespace sw {

// ---------------------------------------------------------------- Geometrie-Helfer

Paths64 offset(const Paths64& p, double deltaMM, JoinType jt) {
    if (p.empty()) return {};
    if (deltaMM == 0.0) return p;
    return InflatePaths(p, deltaMM * SCALE, jt, EndType::Polygon, 2.0, 0.01 * SCALE);
}

Paths64 opening(const Paths64& p, double r) {
    if (p.empty() || r <= 0) return p;
    return offset(offset(p, -r), r);
}

namespace {

std::vector<Paths64> splitIslands(const Paths64& p) {
    std::vector<Paths64> out;
    if (p.empty()) return out;
    PolyTree64 tree;
    Clipper64 c;
    c.AddSubject(p);
    c.Execute(ClipType::Union, FillRule::NonZero, tree);
    std::function<void(const PolyPath64&)> walk = [&](const PolyPath64& node) {
        for (size_t i = 0; i < node.Count(); ++i) {
            const PolyPath64* outer = node.Child(i);
            Paths64 island;
            island.push_back(outer->Polygon());
            for (size_t j = 0; j < outer->Count(); ++j) {
                const PolyPath64* hole = outer->Child(j);
                island.push_back(hole->Polygon());
                walk(*hole); // Inseln innerhalb von Löchern
            }
            out.push_back(std::move(island));
        }
    };
    walk(tree);
    return out;
}

bool insideRegion(const Point64& pt, const Paths64& region) {
    int inside = 0;
    for (const auto& path : region) {
        const auto r = PointInPolygon(pt, path);
        if (r == PointInPolygonResult::IsOn) return true;
        if (r == PointInPolygonResult::IsInside) ++inside;
    }
    return (inside % 2) == 1;
}

inline Point64 rotatePt(const Point64& p, double c, double s) {
    const double x = static_cast<double>(p.x), y = static_cast<double>(p.y);
    return Point64(std::llround(x * c - y * s), std::llround(x * s + y * c));
}

// Parallele Linien (in globalem Raster, damit Schichten übereinander passen)
Paths64 fillLines(const Paths64& region, double angleDeg, double spacingMM) {
    if (region.empty() || spacingMM <= 0) return {};
    const double a = angleDeg * kPi / 180.0;
    const double c = std::cos(-a), s = std::sin(-a);
    Paths64 rot;
    rot.reserve(region.size());
    for (const auto& path : region) {
        Path64 rp;
        rp.reserve(path.size());
        for (const auto& pt : path) rp.push_back(rotatePt(pt, c, s));
        rot.push_back(std::move(rp));
    }
    const Rect64 b = GetBounds(rot);
    const int64_t sp = std::max<int64_t>(1, toI(spacingMM));
    // Rect64: top = minimales y, bottom = maximales y
    int64_t y = static_cast<int64_t>(std::floor(static_cast<double>(b.top) / sp)) * sp;
    if (y < b.top) y += sp;
    Paths64 lines;
    for (; y <= b.bottom; y += sp)
        lines.push_back({Point64(b.left - 100, y), Point64(b.right + 100, y)});
    if (lines.empty()) return {};

    Clipper64 clip;
    clip.AddOpenSubject(lines);
    clip.AddClip(rot);
    Paths64 closedOut, openOut;
    clip.Execute(ClipType::Intersection, FillRule::EvenOdd, closedOut, openOut);

    const double c2 = std::cos(a), s2 = std::sin(a);
    Paths64 result;
    result.reserve(openOut.size());
    for (const auto& l : openOut) {
        if (l.size() < 2) continue;
        Path64 rp;
        rp.reserve(l.size());
        for (const auto& pt : l) rp.push_back(rotatePt(pt, c2, s2));
        if (Distance(rp.front(), rp.back()) < 0.05 * SCALE) continue; // Krümel
        result.push_back(std::move(rp));
    }
    return result;
}

// Linien nach nächstem Nachbarn sortieren; nahe Enden zu Zickzack verbinden
void orderLines(Paths64 lines, int type, double connectMM, const Paths64& region,
                Point64& pos, std::vector<ToolPath>& out) {
    if (lines.empty()) return;
    std::vector<bool> used(lines.size(), false);
    const double connect = connectMM * SCALE;
    ToolPath current;
    current.type = type;
    current.closed = false;
    for (size_t n = 0; n < lines.size(); ++n) {
        double best = std::numeric_limits<double>::max();
        size_t bi = 0;
        bool flip = false;
        for (size_t i = 0; i < lines.size(); ++i) {
            if (used[i]) continue;
            const double d1 = DistanceSqr(pos, lines[i].front());
            const double d2 = DistanceSqr(pos, lines[i].back());
            if (d1 < best) { best = d1; bi = i; flip = false; }
            if (d2 < best) { best = d2; bi = i; flip = true; }
        }
        used[bi] = true;
        Path64 l = std::move(lines[bi]);
        if (flip) std::reverse(l.begin(), l.end());
        bool join = false;
        if (!current.pts.empty() && connect > 0 && std::sqrt(best) <= connect) {
            const Point64 mid((current.pts.back().x + l.front().x) / 2,
                              (current.pts.back().y + l.front().y) / 2);
            join = insideRegion(mid, region);
        }
        if (!join && !current.pts.empty()) {
            out.push_back(std::move(current));
            current = ToolPath();
            current.type = type;
            current.closed = false;
        }
        current.pts.insert(current.pts.end(), l.begin(), l.end());
        pos = current.pts.back();
    }
    if (!current.pts.empty()) out.push_back(std::move(current));
}

// Geschlossene Schleifen sortieren, Startpunkt wählen
void orderLoops(Paths64 loops, int type, bool rearSeam, Point64& pos, std::vector<ToolPath>& out) {
    std::vector<bool> used(loops.size(), false);
    for (size_t n = 0; n < loops.size(); ++n) {
        double best = std::numeric_limits<double>::max();
        size_t bi = 0, bp = 0;
        for (size_t i = 0; i < loops.size(); ++i) {
            if (used[i] || loops[i].size() < 3) continue;
            for (size_t k = 0; k < loops[i].size(); ++k) {
                const double d = DistanceSqr(pos, loops[i][k]);
                if (d < best) { best = d; bi = i; bp = k; }
            }
        }
        if (best == std::numeric_limits<double>::max()) break;
        used[bi] = true;
        Path64& loop = loops[bi];
        size_t start = bp;
        if (rearSeam) { // Naht hinten (größtes Y), ruhig und reproduzierbar
            for (size_t k = 0; k < loop.size(); ++k) {
                if (loop[k].y > loop[start].y || (loop[k].y == loop[start].y && loop[k].x < loop[start].x)) start = k;
            }
        }
        ToolPath tp;
        tp.type = type;
        tp.closed = true;
        tp.pts.reserve(loop.size());
        for (size_t k = 0; k < loop.size(); ++k) tp.pts.push_back(loop[(start + k) % loop.size()]);
        pos = tp.pts.front();
        out.push_back(std::move(tp));
    }
}

Paths64 intersectAll(const std::vector<Layer>& layers, long from, long to) {
    // Schnittmenge der Querschnitte [from, to]; leer, wenn ein Index außerhalb liegt
    if (from < 0 || to >= static_cast<long>(layers.size()) || from > to) return {};
    Paths64 acc = layers[from].slice;
    for (long j = from + 1; j <= to && !acc.empty(); ++j)
        acc = Intersect(acc, layers[j].slice, FillRule::NonZero);
    return acc;
}

} // namespace

// ---------------------------------------------------------------- Stützen

void computeSupports(std::vector<Layer>& layers, const sl_settings& s,
                     const std::atomic<bool>& cancel, const std::function<void(double)>& progress) {
    const size_t L = layers.size();
    if (!s.support_enabled || L < 2) return;
    const double angle = std::clamp(s.support_threshold_angle, 1.0, 89.0) * kPi / 180.0;
    const long g = std::max(0, s.support_z_gap_layers);
    const double xy = std::max(0.0, s.support_xy_distance);

    parallelFor(L, [&](size_t l) {
        if (l == 0) return;
        const double d = layers[l].h / std::tan(angle);
        const Paths64 below = offset(layers[l - 1].slice, d);
        // Kritische Bereiche (über die erlaubte Stufe d hinaus) …
        const Paths64 critical = opening(Difference(layers[l].slice, below, FillRule::NonZero), 0.005);
        if (critical.empty()) return;
        // … auf die volle Stufe zur Schicht darunter erweitern, damit die Streifen
        // benachbarter Schichten lückenlos zu einer Stützfläche verschmelzen.
        const Paths64 step = Difference(layers[l].slice, layers[l - 1].slice, FillRule::NonZero);
        layers[l].overhang = Intersect(step, offset(critical, d + 0.05), FillRule::NonZero);
    }, cancel);
    if (cancel) return;
    progress(0.3);

    // Sperrbereich: Modell in dieser Schicht und g Schichten darunter (Abstand nach unten)
    std::vector<Paths64> block(L);
    parallelFor(L, [&](size_t l) {
        Paths64 u = layers[l].slice;
        for (long j = 1; j <= g && static_cast<long>(l) - j >= 0; ++j)
            u.insert(u.end(), layers[l - j].slice.begin(), layers[l - j].slice.end());
        block[l] = offset(Union(u, FillRule::NonZero), xy);
    }, cancel);
    if (cancel) return;

    std::vector<Paths64> cumulative;
    if (s.support_buildplate_only) {
        cumulative.resize(L);
        Paths64 acc;
        for (size_t l = 0; l < L; ++l) {
            acc = Union(acc, layers[l].slice, FillRule::NonZero);
            cumulative[l] = offset(acc, xy);
        }
    }
    progress(0.5);

    std::vector<Paths64> raw(L); // ungeöffnete Stützfläche zur Weitergabe nach unten
    for (long l = static_cast<long>(L) - 2; l >= 0; --l) {
        if (cancel) return;
        Paths64 src = raw[l + 1];
        const long ohl = l + 1 + g;
        if (ohl < static_cast<long>(L))
            src.insert(src.end(), layers[ohl].overhang.begin(), layers[ohl].overhang.end());
        if (src.empty()) continue;
        Paths64 sup = Union(src, FillRule::NonZero);
        sup = Difference(sup, block[l], FillRule::NonZero);
        if (s.support_buildplate_only) sup = Difference(sup, cumulative[l], FillRule::NonZero);
        raw[l] = SimplifyPaths(sup, 0.01 * SCALE);
        layers[l].support = opening(raw[l], layers[l].w * 0.5); // nur druckbare Bereiche
        if (l % 16 == 0) progress(0.5 + 0.4 * (1.0 - static_cast<double>(l) / L));
    }

    const long ifaceN = std::max(0, s.support_interface_layers);
    if (ifaceN > 0) {
        parallelFor(L, [&](size_t l) {
            if (layers[l].support.empty()) return;
            Paths64 oh;
            for (long k = 1; k <= ifaceN; ++k) {
                const long idx = static_cast<long>(l) + g + k;
                if (idx >= static_cast<long>(L)) break;
                oh.insert(oh.end(), layers[idx].overhang.begin(), layers[idx].overhang.end());
            }
            if (oh.empty()) return;
            Paths64 iface = Intersect(layers[l].support, oh, FillRule::NonZero);
            if (iface.empty()) return;
            layers[l].supportIface = iface;
            layers[l].support = Difference(layers[l].support, iface, FillRule::NonZero);
        }, cancel);
    }
    progress(1.0);
}

// ---------------------------------------------------------------- Werkzeugwege einer Schicht

void generateLayerPaths(std::vector<Layer>& layers, size_t li, const sl_settings& s) {
    Layer& L = layers[li];
    const double w = L.w;
    std::vector<ToolPath> out;
    Point64 pos(0, 0);

    // --- Skirt & Brim (nur erste Schicht)
    if (li == 0) {
        Paths64 outer;
        for (const auto& isl : splitIslands(L.slice)) outer.push_back(isl.front());
        Paths64 base = Union(outer, L.support, FillRule::NonZero);
        if (s.skirt_loops > 0 && !base.empty()) {
            Paths64 loops;
            const double d0 = std::max(0.0, s.brim_width) + std::max(0.5, s.skirt_distance) + w * 0.5;
            for (int i = s.skirt_loops - 1; i >= 0; --i) {
                Paths64 l = offset(base, d0 + i * w, JoinType::Round);
                loops.insert(loops.end(), l.begin(), l.end());
            }
            orderLoops(loops, SL_PATH_SKIRT_BRIM, false, pos, out);
        }
        const int brimLoops = static_cast<int>(std::floor(std::max(0.0, s.brim_width) / w + 0.5));
        for (int i = brimLoops - 1; i >= 0; --i) {
            Paths64 l = offset(Union(outer, FillRule::NonZero), w * 0.5 + i * w, JoinType::Round);
            orderLoops(l, SL_PATH_SKIRT_BRIM, false, pos, out);
        }
    }

    // --- Stützen
    if (!L.support.empty()) {
        const double sp = w / std::clamp(s.support_density, 0.05, 1.0);
        Paths64 region = L.support;
        if (li == 0) { // erste Schicht dichter für Haftung
            orderLines(fillLines(region, 0, w * 1.5), SL_PATH_SUPPORT, w * 4, region, pos, out);
        } else {
            orderLines(fillLines(region, 0, sp), SL_PATH_SUPPORT, sp * 1.6, region, pos, out);
        }
    }
    if (!L.supportIface.empty()) {
        orderLines(fillLines(L.supportIface, 90, w * 1.2), SL_PATH_SUPPORT_INTERFACE, w * 3,
                   L.supportIface, pos, out);
    }

    // --- Was liegt darüber/darunter? (für Top/Bottom)
    const long n = static_cast<long>(layers.size());
    const long l = static_cast<long>(li);
    const int top = std::max(0, s.top_layers);
    const int bottom = std::max(0, s.bottom_layers);
    Paths64 internal;
    if (top == 0 && bottom == 0) {
        internal = L.slice;
    } else {
        const Paths64 above = top > 0 ? intersectAll(layers, l + 1, l + top) : L.slice;
        const Paths64 below = bottom > 0 ? intersectAll(layers, l - bottom, l - 1) : L.slice;
        if (!above.empty() && !below.empty()) internal = Intersect(above, below, FillRule::NonZero);
    }
    (void)n;

    // --- Inseln
    std::vector<Paths64> islands = splitIslands(L.slice);
    std::vector<bool> done(islands.size(), false);
    for (size_t cnt = 0; cnt < islands.size(); ++cnt) {
        // nächste Insel
        double best = std::numeric_limits<double>::max();
        size_t bi = 0;
        for (size_t i = 0; i < islands.size(); ++i) {
            if (done[i]) continue;
            for (const auto& pt : islands[i].front()) {
                const double d = DistanceSqr(pos, pt);
                if (d < best) { best = d; bi = i; }
            }
        }
        done[bi] = true;
        const Paths64& island = islands[bi];

        std::vector<Paths64> walls;
        for (int k = 0; k < std::max(1, s.wall_count); ++k) {
            Paths64 loop = offset(island, -(w * 0.5 + k * w));
            if (loop.empty()) break;
            walls.push_back(SimplifyPaths(loop, 0.005 * SCALE));
        }
        if (walls.empty()) {
            // Sehr schmale Struktur: wenigstens eine Linie in der Mitte versuchen
            Paths64 thin = offset(island, -w * 0.3);
            if (!thin.empty()) orderLoops(thin, SL_PATH_OUTER_WALL, true, pos, out);
            continue;
        }
        for (long k = static_cast<long>(walls.size()) - 1; k >= 1; --k)
            orderLoops(walls[k], SL_PATH_INNER_WALL, false, pos, out);
        orderLoops(walls[0], SL_PATH_OUTER_WALL, true, pos, out);

        // Infill-Bereich: innerste Wand minus halbe Linie, 15 % Überlappung
        const double inset = walls.size() * w + w * 0.5 - w * 0.15;
        Paths64 fillArea = offset(island, -inset);
        if (fillArea.empty()) continue;

        Paths64 sparse = internal.empty() ? Paths64{} : Intersect(fillArea, internal, FillRule::NonZero);
        Paths64 solid = Difference(fillArea, sparse, FillRule::NonZero);
        solid = opening(solid, w * 0.45);
        sparse = Difference(fillArea, solid, FillRule::NonZero);

        if (!solid.empty()) {
            const double ang = (li % 2 == 0) ? 45.0 : 135.0;
            orderLines(fillLines(solid, ang, w), SL_PATH_SOLID_INFILL, w * 3.0, solid, pos, out);
        }
        const double dens = std::clamp(s.infill_density, 0.0, 1.0);
        if (!sparse.empty() && dens > 0.001) {
            if (dens >= 0.99) {
                const double ang = (li % 2 == 0) ? 45.0 : 135.0;
                orderLines(fillLines(sparse, ang, w), SL_PATH_SPARSE_INFILL, w * 3.0, sparse, pos, out);
            } else {
                Paths64 lines;
                switch (s.infill_pattern) {
                    case SL_INFILL_LINES: {
                        lines = fillLines(sparse, (li % 2 == 0) ? 45.0 : 135.0, w / dens);
                        break;
                    }
                    case SL_INFILL_TRIANGLES: {
                        for (double a : {0.0, 60.0, 120.0}) {
                            Paths64 p = fillLines(sparse, a, 3.0 * w / dens);
                            lines.insert(lines.end(), p.begin(), p.end());
                        }
                        break;
                    }
                    default: { // Grid
                        for (double a : {45.0, 135.0}) {
                            Paths64 p = fillLines(sparse, a, 2.0 * w / dens);
                            lines.insert(lines.end(), p.begin(), p.end());
                        }
                        break;
                    }
                }
                orderLines(std::move(lines), SL_PATH_SPARSE_INFILL, 0, sparse, pos, out);
            }
        }
    }

    L.paths = std::move(out);
}

} // namespace sw
