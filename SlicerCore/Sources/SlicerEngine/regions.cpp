// Lamina – Wände, Infill, Top/Bottom, Stützen, Skirt/Brim, Reihenfolge
#include "engine.hpp"

#include <algorithm>
#include <limits>
#include <memory>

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

// ---------------------------------------------------------------- Brücken und Überhänge

// Schnelle Abfragen an eine Fläche: innen oder außen, Abstand zum Rand (bis 1 mm)
class RegionIndex {
public:
    explicit RegionIndex(const Paths64& region) {
        size_t total = 0;
        for (const auto& p : region) total += p.size();
        if (!total) return;
        const Rect64 b = GetBounds(region);
        x0_ = b.left; y0_ = b.top;
        nx_ = static_cast<size_t>((b.right - b.left) / CELL) + 1;
        ny_ = static_cast<size_t>((b.bottom - b.top) / CELL) + 1;
        edges_.reserve(total);
        rows_.resize(ny_);
        cells_.resize(nx_ * ny_);
        for (const auto& p : region)
            for (size_t i = 0; i < p.size(); ++i) {
                const Point64 &a = p[i], &c = p[(i + 1) % p.size()];
                if (a == c) continue;
                const uint32_t id = static_cast<uint32_t>(edges_.size());
                edges_.push_back({a, c});
                const size_t r0 = row(std::min(a.y, c.y)), r1 = row(std::max(a.y, c.y));
                const size_t c0 = col(std::min(a.x, c.x)), c1 = col(std::max(a.x, c.x));
                for (size_t r = r0; r <= r1; ++r) {
                    rows_[r].push_back(id);
                    for (size_t q = c0; q <= c1; ++q) {
                        // lange schräge Kanten nur in die Zellen legen, die sie wirklich berühren
                        if (r1 > r0 && c1 > c0 && c1 - c0 + r1 - r0 > 4 && cellDistance(edges_.back(), q, r) > CELL) continue;
                        cells_[r * nx_ + q].push_back(id);
                    }
                }
            }
    }
    bool inside(const Point64& p) const {
        if (edges_.empty() || p.y < y0_ || p.y >= y0_ + static_cast<int64_t>(ny_) * CELL) return false;
        bool in = false;
        for (const uint32_t id : rows_[row(p.y)]) {
            const auto& e = edges_[id];
            if ((e.a.y > p.y) == (e.b.y > p.y)) continue;
            const double x = static_cast<double>(e.a.x) + static_cast<double>(p.y - e.a.y)
                           * static_cast<double>(e.b.x - e.a.x) / static_cast<double>(e.b.y - e.a.y);
            if (x > static_cast<double>(p.x)) in = !in;
        }
        return in;
    }
    // Abstand zum Rand in mm, höchstens 1
    double distance(const Point64& p) const {
        double best = static_cast<double>(CELL) * static_cast<double>(CELL);
        if (edges_.empty()) return 1.0;
        const int64_t cx = floorDiv(p.x - x0_), cy = floorDiv(p.y - y0_);
        for (int64_t r = cy - 1; r <= cy + 1; ++r)
            for (int64_t q = cx - 1; q <= cx + 1; ++q) {
                if (r < 0 || q < 0 || r >= static_cast<int64_t>(ny_) || q >= static_cast<int64_t>(nx_)) continue;
                for (const uint32_t id : cells_[static_cast<size_t>(r) * nx_ + static_cast<size_t>(q)])
                    best = std::min(best, edgeSqr(edges_[id], static_cast<double>(p.x), static_cast<double>(p.y)));
            }
        return std::sqrt(best) / SCALE;
    }

private:
    static constexpr int64_t CELL = 1000; // 1 mm
    struct Edge { Point64 a, b; };
    static int64_t floorDiv(int64_t v) { return v >= 0 ? v / CELL : -((-v + CELL - 1) / CELL); }
    size_t row(int64_t y) const { return std::min(ny_ - 1, static_cast<size_t>((y - y0_) / CELL)); }
    size_t col(int64_t x) const { return std::min(nx_ - 1, static_cast<size_t>((x - x0_) / CELL)); }
    static double edgeSqr(const Edge& e, double px, double py) {
        const double ax = static_cast<double>(e.a.x), ay = static_cast<double>(e.a.y);
        const double dx = static_cast<double>(e.b.x) - ax, dy = static_cast<double>(e.b.y) - ay;
        const double t = std::clamp(((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy), 0.0, 1.0);
        const double ex = ax + t * dx - px, ey = ay + t * dy - py;
        return ex * ex + ey * ey;
    }
    double cellDistance(const Edge& e, size_t q, size_t r) const {
        return std::sqrt(edgeSqr(e, static_cast<double>(x0_) + (static_cast<double>(q) + 0.5) * CELL,
                                 static_cast<double>(y0_) + (static_cast<double>(r) + 0.5) * CELL));
    }
    int64_t x0_ = 0, y0_ = 0;
    size_t nx_ = 0, ny_ = 0;
    std::vector<Edge> edges_;
    std::vector<std::vector<uint32_t>> rows_, cells_;
};

// Überstand der Wände über die Schicht darunter bestimmen; Strecken werden dabei bei Bedarf geteilt
void gradeWalls(std::vector<ToolPath>& paths, size_t first, const RegionIndex& below, double w) {
    const double step = 0.3 * SCALE;
    for (size_t i = first; i < paths.size(); ++i) {
        ToolPath& tp = paths[i];
        const size_t n = tp.pts.size();
        if (n < 2) continue;
        auto gradeAt = [&](double x, double y) -> uint8_t {
            const Point64 p(std::llround(x), std::llround(y));
            const double d = below.distance(p);
            const double out = below.inside(p) ? -d : d;       // Mitte der Linie gegen den Rand darunter
            const double f = (out + w * 0.5) / w;
            if (f >= 1.0) return GRADE_AIR;
            const int g = static_cast<int>(std::lround(f * 8));
            return static_cast<uint8_t>(g < 3 ? 0 : std::min(g, 8)); // unter einem Drittel hält die Linie sicher
        };
        Path64 pts;
        std::vector<uint8_t> grade;
        bool any = false;
        for (size_t k = 0; k < (tp.closed ? n : n - 1); ++k) {
            const Point64 a = tp.pts[k], b = tp.pts[(k + 1) % n];
            const double dx = static_cast<double>(b.x - a.x), dy = static_cast<double>(b.y - a.y);
            const int parts = std::max(1, static_cast<int>(std::ceil(std::hypot(dx, dy) / step)));
            int last = -1;
            for (int q = 0; q < parts; ++q) {
                const double t = (q + 0.5) / parts;
                const uint8_t g = gradeAt(static_cast<double>(a.x) + dx * t, static_cast<double>(a.y) + dy * t);
                if (g != last) {
                    pts.push_back(q == 0 ? a : Point64(a.x + std::llround(dx * q / parts), a.y + std::llround(dy * q / parts)));
                    grade.push_back(g);
                    last = g;
                }
                any = any || g;
            }
        }
        if (!any) continue;
        if (!tp.closed) { pts.push_back(tp.pts.back()); grade.push_back(0); }
        tp.pts = std::move(pts);
        tp.grade = std::move(grade);
        // Freie Strecken, die gerade von einem Halt zum nächsten laufen, sind Brücken
        const size_t m = tp.pts.size(), segs = tp.closed ? m : m - 1;
        size_t s0 = 0;
        while (s0 < segs && tp.grade[s0] == GRADE_AIR) ++s0;
        if (s0 == segs) continue; // Wand hängt rundum in der Luft
        for (size_t c = 0; c < segs;) {
            const size_t k = (s0 + c) % segs;
            if (tp.grade[k] != GRADE_AIR) { ++c; continue; }
            size_t e = c;
            double len = 0;
            while (e < segs && tp.grade[(s0 + e) % segs] == GRADE_AIR) {
                const size_t q = (s0 + e) % segs;
                len += Distance(tp.pts[q], tp.pts[(q + 1) % m]);
                ++e;
            }
            if (!tp.closed && (k == 0 || (s0 + e) % segs == 0)) { c = e; continue; }
            const double chord = Distance(tp.pts[k], tp.pts[(s0 + e) % m]);
            if (len > 0 && chord / len > 0.97)
                for (size_t q = c; q < e; ++q) tp.grade[(s0 + q) % segs] = GRADE_BRIDGE;
            c = e;
        }
    }
}

// Richtung, in der die meisten Linien an beiden Enden aufliegen, bei Gleichstand die kürzesten
double bridgeAngle(const Paths64& area, const Paths64& anchors, double w) {
    const RegionIndex hold(anchors);
    const Rect64 b = GetBounds(area);
    const double sp = std::max(w, static_cast<double>(std::max(b.right - b.left, b.bottom - b.top)) / SCALE / 30.0);
    double bestScore = -1, bestAngle = 45;
    // gerade und diagonale Richtungen zuerst, andere nur bei klarem Vorteil
    std::vector<int> angles{0, 90, 45, 135};
    for (int a = 5; a < 180; a += 5) if (a % 45) angles.push_back(a);
    for (const int a : angles) {
        double total = 0, held = 0, mean = 0;
        const Paths64 lines = fillLines(area, a, sp, sp * 0.5);
        if (lines.empty()) continue;
        for (const auto& l : lines) {
            const double len = Distance(l.front(), l.back());
            const double ux = static_cast<double>(l.back().x - l.front().x) / len, uy = static_cast<double>(l.back().y - l.front().y) / len;
            auto ends = [&](const Point64& p, double dir) {
                for (const double e : {0.35, 0.8})
                    if (hold.inside(Point64(p.x + std::llround(ux * dir * e * SCALE), p.y + std::llround(uy * dir * e * SCALE)))) return true;
                return false;
            };
            const int n = (ends(l.front(), -1) ? 1 : 0) + (ends(l.back(), 1) ? 1 : 0);
            total += len;
            held += n == 2 ? len : n == 1 ? 0.2 * len : 0;
        }
        mean = total / static_cast<double>(lines.size()) / SCALE;
        const double score = held / total - 0.002 * mean;
        if (score > bestScore + 0.02) { bestScore = score; bestAngle = a; }
    }
    return bestAngle;
}

// Linien der Schicht darunter möglichst quer überspannen
double angleOverInfill(const sl_settings& s, size_t li) {
    switch (s.infill_pattern) {
        case SL_INFILL_LINES: return (li % 2 == 0) ? 45.0 : 135.0; // darunter liegt die andere Richtung
        case SL_INFILL_TRIANGLES: case SL_INFILL_CUBIC: return 90.0;
        default: return 135.0;
    }
}

// Erste Schicht um c einrücken, ohne dünne Stege zu verlieren
Paths64 elephantFoot(const Paths64& slice, double c, double w) {
    if (c <= 0) return slice;
    const Paths64 wide = opening(slice, w * 0.75 + c);
    const Paths64 narrow = Difference(slice, offset(wide, 0.02), FillRule::NonZero);
    Paths64 r = offset(wide, -c);
    r = Union(r, narrow, FillRule::NonZero);
    return Intersect(r, slice, FillRule::NonZero);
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

void findInternal(std::vector<Layer>& layers, size_t li, const sl_settings& s) {
    // Was liegt darüber/darunter? (für Top/Bottom)
    Layer& L = layers[li];
    const long l = static_cast<long>(li);
    const int top = std::max(0, s.top_layers);
    const int bottom = std::max(0, s.bottom_layers);
    L.internal.clear();
    if (top == 0 && bottom == 0) { L.internal = L.slice; return; }
    const Paths64 above = top > 0 ? intersectAll(layers, l + 1, l + top) : L.slice;
    if (above.empty()) return;
    const Paths64 below = bottom > 0 ? intersectAll(layers, l - bottom, l - 1) : L.slice;
    if (!below.empty()) L.internal = Intersect(above, below, FillRule::NonZero);
}

void generateLayerPaths(std::vector<Layer>& layers, size_t li, const sl_settings& s, int parts,
                        const std::vector<Layer>* whole) {
    Layer& L = layers[li];
    const double w = L.w;
    const Paths64 slice = li == 0 ? elephantFoot(L.slice, s.elephant_foot, w) : L.slice;
    std::vector<ToolPath> out;
    Point64 pos(0, 0);

    // --- Skirt & Brim (nur erste Schicht)
    if (li == 0 && (parts & PART_BASE)) {
        Paths64 outer;
        for (const auto& isl : splitIslands(slice)) outer.push_back(isl.front());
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

    const Paths64& internal = L.internal;

    // --- Was hängt in der Luft?
    const Paths64* under = li > 0 ? &(whole ? *whole : layers)[li - 1].slice : nullptr;
    Paths64 air;                          // Fläche ohne etwas darunter
    std::unique_ptr<RegionIndex> below;   // nur, wenn Wände nennenswert überstehen
    if (under) {
        if (!opening(Difference(L.slice, offset(*under, w * 0.3), FillRule::NonZero), 0.01).empty()) {
            air = Difference(L.slice, *under, FillRule::NonZero);
            if (s.overhang_slowdown || s.overhang_fan_speed >= 0) below = std::make_unique<RegionIndex>(*under);
        }
    }
    const double dens = std::clamp(s.infill_density, 0.0, 1.0);

    // --- Inseln
    std::vector<Paths64> islands = splitIslands(slice);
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
        const size_t firstWall = out.size();
        for (long k = static_cast<long>(walls.size()) - 1; k >= 1; --k)
            orderLoops(walls[k], SL_PATH_INNER_WALL, false, pos, out);
        orderLoops(walls[0], SL_PATH_OUTER_WALL, true, pos, out);
        if (below) gradeWalls(out, firstWall, *below, w);

        // Infill-Bereich: Innenkante der innersten Wand plus halber Linienabstand, 15 % Überlappung
        const double innerEdge = w + (walls.size() - 1) * sp;
        const double inset = innerEdge + sp * 0.5 - w * 0.15;
        Paths64 fillArea = offset(island, -inset);
        if (fillArea.empty()) continue;

        Paths64 sparse = internal.empty() ? Paths64{} : Intersect(fillArea, internal, FillRule::NonZero);
        Paths64 solid = Difference(fillArea, sparse, FillRule::NonZero);
        solid = opening(solid, w * 0.45);
        sparse = Difference(fillArea, solid, FillRule::NonZero);

        // Brücken: Boden über Luft …
        if (!air.empty()) {
            const Paths64 open = opening(Intersect(fillArea, air, FillRule::NonZero), w * 0.75);
            for (const auto& a : splitIslands(open)) {
                const Paths64 anchors = Intersect(offset(a, 1.5), *under, FillRule::NonZero);
                const double ang = bridgeAngle(a, anchors, w);
                // … mit etwas Auflage auf beiden Seiten
                const Paths64 area = Intersect(offset(a, 1.5), fillArea, FillRule::NonZero);
                const Paths64 reach = Intersect(offset(area, w * 0.6), offset(island, -(innerEdge - w * 0.15)), FillRule::NonZero);
                orderLines(clipOpen(extendEnds(fillLines(area, ang, sp), w), reach), SL_PATH_BRIDGE, w * 3.0, area, pos, out);
                solid = Difference(solid, area, FillRule::NonZero);
                sparse = Difference(sparse, area, FillRule::NonZero);
            }
        }
        // … und die erste geschlossene Schicht über dem Infill, mit rundem Strang gespannt
        if (li > 0 && dens < 0.99 && !solid.empty() && !layers[li - 1].internal.empty()) {
            const double nd = s.nozzle_diameter, bsp = nd + 0.05;
            const Paths64 inner = offset(layers[li - 1].slice, -inset);
            Paths64 over = Intersect(Intersect(solid, layers[li - 1].internal, FillRule::NonZero), inner, FillRule::NonZero);
            over = opening(over, w * 1.5);
            for (const auto& a : splitIslands(over)) {
                const Paths64 area = Intersect(offset(a, 1.0), solid, FillRule::NonZero);
                const double ang = dens > 0.001 ? angleOverInfill(s, li)
                                                : bridgeAngle(a, Difference(layers[li - 1].slice, a, FillRule::NonZero), w);
                const Paths64 reach = Intersect(offset(area, w * 0.6), offset(island, -(innerEdge - w * 0.15)), FillRule::NonZero);
                const size_t first = out.size();
                orderLines(clipOpen(extendEnds(fillLines(area, ang, bsp), w), reach), SL_PATH_BRIDGE, nd * 3.0, area, pos, out);
                for (size_t k = first; k < out.size(); ++k) out[k].thick = true;
                solid = Difference(solid, area, FillRule::NonZero);
            }
        }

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
