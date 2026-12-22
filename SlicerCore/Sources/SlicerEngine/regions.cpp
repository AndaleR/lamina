// Lamina – Wände, Infill, Top/Bottom, Stützen, Skirt/Brim, Reihenfolge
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
Paths64 fillLines(const Paths64& region, double angleDeg, double spacingMM, double offsetMM = 0.0) {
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
    const int64_t off = toI(std::fmod(std::fmod(offsetMM, spacingMM) + spacingMM, spacingMM));
    int64_t y = static_cast<int64_t>(std::floor(static_cast<double>(b.top - off) / sp)) * sp + off;
    while (y < b.top) y += sp;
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


// Linienenden in Linienrichtung verlängern (damit Füllung an Wände anbindet)
Paths64 extendEnds(Paths64 lines, double eMM) {
    const double e = eMM * SCALE;
    for (auto& l : lines) {
        if (l.size() < 2) continue;
        auto ext = [&](Point64& p, const Point64& q) {
            const double dx = static_cast<double>(p.x - q.x), dy = static_cast<double>(p.y - q.y);
            const double d = std::hypot(dx, dy);
            if (d < 1) return;
            p.x += static_cast<int64_t>(std::llround(dx / d * e));
            p.y += static_cast<int64_t>(std::llround(dy / d * e));
        };
        ext(l.front(), l[1]);
        ext(l.back(), l[l.size() - 2]);
    }
    return lines;
}

// Offene Polylinien am Bereich beschneiden
Paths64 clipOpen(const Paths64& lines, const Paths64& region) {
    if (lines.empty() || region.empty()) return {};
    Clipper64 clip;
    clip.AddOpenSubject(lines);
    clip.AddClip(region);
    Paths64 closedOut, openOut;
    clip.Execute(ClipType::Intersection, FillRule::EvenOdd, closedOut, openOut);
    Paths64 res;
    for (auto& l : openOut) {
        if (l.size() < 2) continue;
        if (Distance(l.front(), l.back()) < 0.05 * SCALE && l.size() == 2) continue;
        res.push_back(std::move(l));
    }
    return res;
}

// Wabenmuster: globales Raster, Kantenlänge e
Paths64 honeycombLines(const Paths64& region, double e) {
    if (region.empty() || e <= 0) return {};
    const Rect64 b = GetBounds(region);
    const double x0 = static_cast<double>(b.left) / SCALE - 2 * e;
    const double x1 = static_cast<double>(b.right) / SCALE + 2 * e;
    const double y0 = static_cast<double>(b.top) / SCALE - 3 * e;
    const double y1 = static_cast<double>(b.bottom) / SCALE + 3 * e;
    const double dx = 0.8660254037844386 * e;
    const long jmin = static_cast<long>(std::floor(x0 / dx));
    const long jmax = static_cast<long>(std::ceil(x1 / dx));
    const long rmin = static_cast<long>(std::floor(y0 / (1.5 * e)));
    const long rmax = static_cast<long>(std::ceil(y1 / (1.5 * e)));
    Paths64 lines;
    for (long r = rmin; r <= rmax; ++r) {
        const double base = r * 1.5 * e;
        Path64 zig;
        for (long j = jmin; j <= jmax; ++j) {
            const bool top = (((j + r) % 2) + 2) % 2 == 1;
            const double x = j * dx, y = base + (top ? 0.0 : 0.5 * e);
            zig.push_back(Point64(toI(x), toI(y)));
            if (!top) // senkrechte Kante nach unten
                lines.push_back({Point64(toI(x), toI(y)), Point64(toI(x), toI(y + e))});
        }
        lines.push_back(std::move(zig));
    }
    return clipOpen(lines, region);
}

// Gyroid-Schnitt bei Höhe z (Periode P in mm), exakte Lösung der Gleichung
// sin x cos y + sin y cos z + sin z cos x = 0 in Zweigen
Paths64 gyroidLines(const Paths64& region, double P, double z) {
    if (region.empty() || P <= 0) return {};
    const double k = 2.0 * kPi / P;
    const double zc = std::cos(z * k), zs = std::sin(z * k);
    const Rect64 b = GetBounds(region);
    const double ax0 = static_cast<double>(b.left) / SCALE - P, ax1 = static_cast<double>(b.right) / SCALE + P;
    const double ay0 = static_cast<double>(b.top) / SCALE - P, ay1 = static_cast<double>(b.bottom) / SCALE + P;
    const double step = P / 16.0;
    Paths64 lines;
    const bool alongX = std::fabs(zs) <= std::fabs(zc);
    // u = Laufrichtung, v = Gegenrichtung
    const double u0 = alongX ? ax0 : ay0, u1 = alongX ? ax1 : ay1;
    const double v0 = alongX ? ay0 : ax0, v1 = alongX ? ay1 : ax1;
    for (int branch = 0; branch < 2; ++branch) {
        const long kmin = static_cast<long>(std::floor(((v0 * k) - 2 * kPi) / (2 * kPi)));
        const long kmax = static_cast<long>(std::ceil(((v1 * k) + 2 * kPi) / (2 * kPi)));
        for (long kk = kmin; kk <= kmax; ++kk) {
            Path64 path;
            for (double u = u0; u <= u1 + step; u += step) {
                const double t = u * k;
                double v;
                if (alongX) {
                    double A = std::sin(t), c = zc, B = -zs * std::cos(t);
                    if (c < 0) { A = -A; c = -c; B = -B; }
                    const double R = std::sqrt(A * A + c * c);
                    const double psi = std::atan2(A, c);
                    const double as = std::asin(std::clamp(B / R, -1.0, 1.0));
                    v = (branch == 0 ? as - psi : kPi - as - psi) + 2 * kPi * kk;
                } else {
                    double A = std::cos(t), s = zs, B = -zc * std::sin(t);
                    if (s < 0) { A = -A; s = -s; B = -B; }
                    const double R = std::sqrt(A * A + s * s);
                    const double th = std::atan2(s, A);
                    const double as = std::asin(std::clamp(B / R, -1.0, 1.0));
                    v = (branch == 0 ? as - th : kPi - as - th) + 2 * kPi * kk;
                }
                const double vm = v / k;
                if (vm < v0 - P || vm > v1 + P) { if (path.size() > 1) lines.push_back(path); path.clear(); continue; }
                path.push_back(alongX ? Point64(toI(u), toI(vm)) : Point64(toI(vm), toI(u)));
            }
            if (path.size() > 1) lines.push_back(std::move(path));
        }
    }
    Paths64 res = clipOpen(lines, region);
    for (auto& l : res) l = SimplifyPath(l, 0.02 * SCALE);
    return res;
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

void generateLayerPaths(std::vector<Layer>& layers, size_t li, const sl_settings& s, int parts) {
    Layer& L = layers[li];
    const double w = L.w;
    std::vector<ToolPath> out;
    Point64 pos(0, 0);

    // --- Skirt & Brim (nur erste Schicht)
    if (li == 0 && (parts & PART_BASE)) {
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
    if (!L.support.empty() && (parts & PART_BASE)) {
        const double sp = w / std::clamp(s.support_density, 0.05, 1.0);
        Paths64 region = L.support;
        if (li == 0) { // erste Schicht dichter für Haftung
            orderLines(fillLines(region, 0, w * 1.5), SL_PATH_SUPPORT, w * 4, region, pos, out);
        } else {
            orderLines(fillLines(region, 0, sp), SL_PATH_SUPPORT, sp * 1.6, region, pos, out);
        }
    }
    if (!L.supportIface.empty() && (parts & PART_BASE)) {
        orderLines(fillLines(L.supportIface, 90, w * 1.2), SL_PATH_SUPPORT_INTERFACE, w * 3,
                   L.supportIface, pos, out);
    }

    if (!(parts & PART_MODEL)) { L.paths = std::move(out); return; }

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

        // Linienabstand nebeneinanderliegender Bahnen (Slic3r-Modell): Bahnen mit
        // gerundeten Flanken überlappen um h·(1−π/4), sonst bleiben Rillen
        const double sp = w - L.h * (1.0 - kPi / 4.0);
        std::vector<Paths64> walls;
        for (int k = 0; k < std::max(1, s.wall_count); ++k) {
            Paths64 loop = offset(island, -(w * 0.5 + k * sp));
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

        // Infill-Bereich: Innenkante der innersten Wand plus halber Linienabstand, 15 % Überlappung
        const double innerEdge = w + (walls.size() - 1) * sp;
        const double inset = innerEdge + sp * 0.5 - w * 0.15;
        Paths64 fillArea = offset(island, -inset);
        if (fillArea.empty()) continue;

        Paths64 sparse = internal.empty() ? Paths64{} : Intersect(fillArea, internal, FillRule::NonZero);
        Paths64 solid = Difference(fillArea, sparse, FillRule::NonZero);
        solid = opening(solid, w * 0.45);
        sparse = Difference(fillArea, solid, FillRule::NonZero);

        // Füll-Linien reichen bis in die innerste Wand (15 % Überlappung, wie Bambu Studio)
        // und ein Stück in angrenzendes Vollinfill, damit sie dort anbinden.
        Paths64 sparseFill = sparse;
        if (!sparse.empty()) {
            const Paths64 reach = offset(island, -(innerEdge - w * 0.15));
            sparseFill = Intersect(offset(sparse, w * 0.5), reach, FillRule::NonZero);
        }

        if (!solid.empty()) {
            const double ang = (li % 2 == 0) ? 45.0 : 135.0;
            // Enden bis 15 % in die Wand führen; Bahnen parallel zur Wand bleiben unverändert
            const Paths64 solidReach = Intersect(offset(solid, w * 0.6),
                                                 offset(island, -(innerEdge - w * 0.15)), FillRule::NonZero);
            Paths64 sl = clipOpen(extendEnds(fillLines(solid, ang, sp), w), solidReach);
            orderLines(std::move(sl), SL_PATH_SOLID_INFILL, w * 3.0, solid, pos, out);
        }
        const double dens = std::clamp(s.infill_density, 0.0, 1.0);
        if (!sparse.empty() && dens > 0.001) {
            if (dens >= 0.99) {
                const double ang = (li % 2 == 0) ? 45.0 : 135.0;
                orderLines(fillLines(sparse, ang, sp), SL_PATH_SPARSE_INFILL, w * 3.0, sparse, pos, out);
            } else {
                Paths64 lines;
                switch (s.infill_pattern) {
                    case SL_INFILL_LINES: {
                        lines = fillLines(sparseFill, (li % 2 == 0) ? 45.0 : 135.0, w / dens);
                        break;
                    }
                    case SL_INFILL_TRIANGLES: {
                        for (double a : {0.0, 60.0, 120.0}) {
                            Paths64 p = fillLines(sparseFill, a, 3.0 * w / dens);
                            lines.insert(lines.end(), p.begin(), p.end());
                        }
                        break;
                    }
                    case SL_INFILL_HONEYCOMB: {
                        lines = honeycombLines(sparseFill, 1.1547005 * w / dens);
                        orderLines(std::move(lines), SL_PATH_SPARSE_INFILL, 0.05, sparse, pos, out);
                        lines.clear();
                        break;
                    }
                    case SL_INFILL_GYROID: {
                        lines = gyroidLines(sparseFill, 2.4 * w / dens, L.z);
                        break;
                    }
                    case SL_INFILL_CUBIC: {
                        const double sp = 3.0 * w / dens;
                        for (double a : {0.0, 60.0, 120.0}) {
                            Paths64 p = fillLines(sparseFill, a, sp, L.z);
                            lines.insert(lines.end(), p.begin(), p.end());
                        }
                        break;
                    }
                    case SL_INFILL_CONCENTRIC: {
                        const double sp = w / dens;
                        Paths64 loops;
                        double d = w * 0.5;
                        for (int n = 0; n < 400; ++n, d += sp) {
                            Paths64 lp = offset(sparse, -d);
                            if (lp.empty()) break;
                            lp = SimplifyPaths(lp, 0.01 * SCALE);
                            loops.insert(loops.end(), lp.begin(), lp.end());
                        }
                        orderLoops(std::move(loops), SL_PATH_SPARSE_INFILL, false, pos, out);
                        break;
                    }
                    default: { // Grid
                        for (double a : {45.0, 135.0}) {
                            Paths64 p = fillLines(sparseFill, a, 2.0 * w / dens);
                            lines.insert(lines.end(), p.begin(), p.end());
                        }
                        break;
                    }
                }
                if (!lines.empty()) orderLines(std::move(lines), SL_PATH_SPARSE_INFILL, 0, sparse, pos, out);
            }
        }
    }

    L.paths = std::move(out);
}

} // namespace sw
