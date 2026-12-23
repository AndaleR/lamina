// Lamina – Farben im Modell: bemalte Dreiecke lesen und Querschnitte nach Filament aufteilen
#include "engine.hpp"
#include "delaunay.hpp"

#include <algorithm>
#include <unordered_map>
#include <unordered_set>

namespace sw {

// ---------------------------------------------------------------- Format der bemalten Dreiecke
//
// Hexadezimal, das letzte Zeichen zuerst. Je Knoten vier Bit: unten die Zahl geteilter Seiten (0 = Blatt),
// oben beim Blatt der Zustand (3 = steht im nächsten Zeichen, 15 dort = noch eins weiter), sonst die besondere Seite.
// Die Kinder folgen in umgekehrter Reihenfolge. Aufteilung wie TriangleSelector::perform_split in Bambu Studio.

namespace {

struct Nibbles {
    const std::string& s;
    size_t pos; // Zeichen vor pos sind noch ungelesen
    bool bad = false;
    explicit Nibbles(const std::string& c) : s(c), pos(c.size()) {}
    int next() {
        if (pos == 0) { bad = true; return 0; }
        const char c = s[--pos];
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        bad = true;
        return 0;
    }
    int state(int code) {
        if ((code >> 2) != 3) return code >> 2;
        const int n = next();
        return n == 15 ? next() + 18 : n + 3;
    }
};

struct V3 { float x, y, z; };
V3 mid(const V3& a, const V3& b) { return {(a.x + b.x) * 0.5f, (a.y + b.y) * 0.5f, (a.z + b.z) * 0.5f}; }

void walk(Nibbles& in, const V3& a, const V3& b, const V3& c, int depth, const std::function<void(const float*, int)>& emit) {
    const int code = in.next();
    if (in.bad || depth > 40) { in.bad = true; return; }
    const int sides = code & 3;
    if (sides == 0) {
        const int st = in.state(code);
        if (in.bad) return;
        const float t[9] = {a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z};
        emit(t, st);
        return;
    }
    const int sp = sides == 3 ? 0 : code >> 2;
    if (sp > 2) { in.bad = true; return; }
    const V3 src[3] = {a, b, c};
    const V3 v0 = src[sp], v1 = src[(sp + 1) % 3], v2 = src[(sp + 2) % 3];
    if (sides == 1) {
        const V3 m = mid(v2, v1);
        walk(in, m, v2, v0, depth + 1, emit);
        walk(in, v0, v1, m, depth + 1, emit);
    } else if (sides == 2) {
        const V3 m01 = mid(v1, v0), m20 = mid(v0, v2);
        walk(in, v1, v2, m20, depth + 1, emit);
        walk(in, m01, v1, m20, depth + 1, emit);
        walk(in, v0, m01, m20, depth + 1, emit);
    } else {
        const V3 m01 = mid(v1, v0), m12 = mid(v2, v1), m20 = mid(v0, v2);
        walk(in, m01, m12, m20, depth + 1, emit);
        walk(in, m12, v2, m20, depth + 1, emit);
        walk(in, m01, v1, m12, depth + 1, emit);
        walk(in, v0, m01, m20, depth + 1, emit);
    }
}

} // namespace

bool decodePaint(const std::string& code, const float t[9], const std::function<void(const float*, int)>& emit) {
    if (code.empty()) return false;
    Nibbles in(code);
    struct Leaf { float p[9]; int s; };
    std::vector<Leaf> leaves; // erst vollständig lesen: eine beschädigte Angabe darf keine Fläche verschlucken
    walk(in, {t[0], t[1], t[2]}, {t[3], t[4], t[5]}, {t[6], t[7], t[8]}, 0, [&](const float* p, int s) {
        Leaf l;
        std::copy(p, p + 9, l.p);
        l.s = s;
        leaves.push_back(l);
    });
    if (in.bad) return false;
    for (const auto& l : leaves) emit(l.p, l.s);
    return true;
}

std::string paintCode(int state) {
    static const char* hex = "0123456789ABCDEF";
    if (state < 3) return std::string(1, hex[state << 2]);
    if (state < 18) return std::string{hex[state - 3], 'C'};
    return std::string{hex[(state - 18) & 15], 'F', 'C'};
}

std::string remapPaint(const std::string& code, const std::vector<int>& map) {
    Nibbles in(code);
    std::string rev; // in Leserichtung
    static const char* hex = "0123456789ABCDEF";
    int open = 1; // noch zu lesende Knoten
    while (open > 0 && !in.bad) {
        const int c = in.next();
        --open;
        if (c & 3) { rev += hex[c]; open += (c & 3) + 1; continue; }
        const int st = in.state(c);
        std::string p = paintCode(st >= 0 && st < static_cast<int>(map.size()) ? map[st] : 0);
        rev.append(p.rbegin(), p.rend());
    }
    if (in.bad) return {};
    return std::string(rev.rbegin(), rev.rend());
}

void buildDisplay(Mesh& m) {
    m.display.clear();
    if (m.slots <= 1) return;
    m.display.resize(static_cast<size_t>(m.slots));
    size_t next = 0; // paint ist nach Dreieck sortiert
    for (size_t t = 0; t < m.tris.size() / 9; ++t) {
        const int base = m.slotOf(t);
        const float* p = &m.tris[t * 9];
        bool done = false;
        if (next < m.paint.size() && m.paint[next].first == t) {
            done = decodePaint(m.paint[next].second, p, [&](const float* q, int st) {
                const int slot = st > 0 && st <= m.slots ? st - 1 : base;
                m.display[slot].insert(m.display[slot].end(), q, q + 9);
            });
            ++next;
        }
        if (!done) m.display[base].insert(m.display[base].end(), p, p + 9);
    }
}

std::vector<ColorPart> buildParts(const Mesh& m, const double t[16], int object) {
    std::vector<ColorPart> out;
    const size_t nv = m.volumes(), nt = m.tris.size() / 9;
    auto index = [&](const std::vector<float>& tris) {
        Mesh q;
        q.tris = tris;
        return buildIndexedMesh(q, t);
    };
    if (nv == 1) {
        ColorPart p;
        p.mesh = buildIndexedMesh(m, t);
        out.push_back(std::move(p));
    } else {
        std::vector<std::vector<float>> split(nv);
        for (size_t i = 0; i < nt; ++i) {
            auto& v = split[m.volumeOf[i]];
            v.insert(v.end(), m.tris.begin() + static_cast<long>(i * 9), m.tris.begin() + static_cast<long>(i * 9 + 9));
        }
        for (const auto& v : split) { ColorPart p; p.mesh = index(v); out.push_back(std::move(p)); }
    }
    std::vector<bool> painted(nv, false);
    for (const auto& p : m.paint) painted[m.volumeOf.empty() ? 0 : m.volumeOf[p.first]] = true;
    for (size_t v = 0; v < nv; ++v) { out[v].object = object; out[v].slot = m.volumeSlot.empty() ? 0 : m.volumeSlot[v]; }
    size_t next = 0;
    if (!m.paint.empty())
        for (size_t i = 0; i < nt; ++i) {
            const size_t v = m.volumeOf.empty() ? 0 : m.volumeOf[i];
            const bool here = next < m.paint.size() && m.paint[next].first == i;
            if (painted[v]) {
                auto add = [&](const float* q, int st) {
                    ColorPart::Face f;
                    for (int k = 0; k < 3; ++k)
                        for (int a = 0; a < 3; ++a)
                            f.p[k * 3 + a] = t[a] * q[k * 3] + t[4 + a] * q[k * 3 + 1] + t[8 + a] * q[k * 3 + 2] + t[12 + a];
                    f.slot = st > 0 && st <= m.slots ? st - 1 : out[v].slot;
                    out[v].faces.push_back(f);
                };
                if (!here || !decodePaint(m.paint[next].second, &m.tris[i * 9], add)) add(&m.tris[i * 9], 0);
            }
            if (here) ++next;
        }
    for (const auto& mod : m.modifiers) {
        ColorPart p;
        p.mesh = index(mod.tris);
        p.slot = mod.slot;
        p.object = object;
        p.modifier = true;
        out.push_back(std::move(p));
    }
    return out;
}

// ---------------------------------------------------------------- Querschnitte aufteilen

namespace {

struct Seg { double ax, ay, bx, by; int f; };

// Farbe an einer Stelle des Rands: die der nächsten bemalten Strecke, sonst die Grundfarbe
class SegIndex {
public:
    SegIndex(const std::vector<Seg>& segs, int base) : segs_(segs), base_(base) {
        for (size_t i = 0; i < segs.size(); ++i) {
            const Seg& s = segs[i];
            for (int64_t x = cell(std::min(s.ax, s.bx) - TOL); x <= cell(std::max(s.ax, s.bx) + TOL); ++x)
                for (int64_t y = cell(std::min(s.ay, s.by) - TOL); y <= cell(std::max(s.ay, s.by) + TOL); ++y)
                    grid_[key(x, y)].push_back(static_cast<uint32_t>(i));
        }
    }
    int at(double x, double y) const {
        auto it = grid_.find(key(cell(x), cell(y)));
        if (it == grid_.end()) return base_;
        double best = TOL * TOL;
        int f = base_;
        for (uint32_t i : it->second) {
            const Seg& s = segs_[i];
            const double dx = s.bx - s.ax, dy = s.by - s.ay, l = dx * dx + dy * dy;
            const double u = l > 0 ? std::clamp(((x - s.ax) * dx + (y - s.ay) * dy) / l, 0.0, 1.0) : 0;
            const double ex = s.ax + u * dx - x, ey = s.ay + u * dy - y, d = ex * ex + ey * ey;
            if (d < best) { best = d; f = s.f; }
        }
        return f;
    }
private:
    static constexpr double TOL = 20; // µm
    static int64_t cell(double v) { return static_cast<int64_t>(std::floor(v / 1000.0)); }
    static uint64_t key(int64_t x, int64_t y) { return (static_cast<uint64_t>(x + (1LL << 30)) << 32) | static_cast<uint32_t>(y + (1LL << 30)); }
    const std::vector<Seg>& segs_;
    int base_;
    std::unordered_map<uint64_t, std::vector<uint32_t>> grid_;
};

// Jede Stelle bekommt die Farbe des nächsten Randpunkts (Voronoi-Zellen gleicher Farbe zusammengefasst)
void splitByContour(const Paths64& slice, const std::vector<Seg>& segs, int base, std::vector<Paths64>& out) {
    out[base] = slice;
    if (segs.empty() || slice.empty()) return;
    const SegIndex index(segs, base);
    std::vector<Point64> pts;
    std::vector<int> col;
    std::unordered_set<uint64_t> seen;
    auto add = [&](double x, double y, int f) {
        const Point64 p(std::llround(x), std::llround(y));
        if (seen.insert((static_cast<uint64_t>(p.x + (1LL << 31)) << 32) ^ static_cast<uint64_t>(p.y + (1LL << 31))).second) { pts.push_back(p); col.push_back(f); }
    };
    const double step = 0.15 * SCALE;
    bool mixed = false;
    int first = -1;
    for (const auto& c : slice)
        for (size_t i = 0; i < c.size(); ++i) {
            const double ax = static_cast<double>(c[i].x), ay = static_cast<double>(c[i].y);
            const double dx = static_cast<double>(c[(i + 1) % c.size()].x) - ax, dy = static_cast<double>(c[(i + 1) % c.size()].y) - ay;
            const double len = std::hypot(dx, dy);
            if (len < 0.5) continue;
            // Proben in der Mitte der Abschnitte: an den Ecken stoßen oft zwei Farben aneinander
            const int n = std::max(1, static_cast<int>(std::ceil(len / step)));
            double lastT = 0;
            int lastF = -1;
            for (int k = 0; k < n; ++k) {
                const double t = (k + 0.5) / n;
                const int f = index.at(ax + dx * t, ay + dy * t);
                if (lastF >= 0 && f != lastF) { // Übergang genau eingrenzen
                    double lo = lastT, hi = t;
                    while ((hi - lo) * len > 8) {
                        const double m = (lo + hi) / 2;
                        (index.at(ax + dx * m, ay + dy * m) == lastF ? lo : hi) = m;
                    }
                    add(ax + dx * lo, ay + dy * lo, lastF);
                    add(ax + dx * hi, ay + dy * hi, f);
                }
                add(ax + dx * t, ay + dy * t, f);
                // Nahe an die Enden, damit die Grenze an Ecken sitzt
                if (len > 60) {
                    if (k == 0) add(ax + dx * 12 / len, ay + dy * 12 / len, index.at(ax + dx * 25 / len, ay + dy * 25 / len));
                    if (k == n - 1) add(ax + dx * (1 - 12 / len), ay + dy * (1 - 12 / len), index.at(ax + dx * (1 - 25 / len), ay + dy * (1 - 25 / len)));
                }
                if (first < 0) first = f;
                mixed = mixed || f != first;
                lastT = t; lastF = f;
            }
        }
    if (pts.empty()) return;
    if (!mixed) { if (first != base) std::swap(out[base], out[first]); return; }

    const size_t real = pts.size();
    const Rect64 box = GetBounds(slice);
    const double bx = (static_cast<double>(box.left) + static_cast<double>(box.right)) / 2;
    const double by = (static_cast<double>(box.top) + static_cast<double>(box.bottom)) / 2;
    const double far = 6.0 * std::hypot(static_cast<double>(box.right - box.left), static_cast<double>(box.bottom - box.top)) + 1000;
    const Delaunay d(std::move(pts));
    auto colorOf = [&](int v) { return v < static_cast<int>(real) ? col[static_cast<size_t>(v)] : -1; };
    std::vector<Point64> centre(d.tris.size());
    for (size_t t = 0; t < d.tris.size(); ++t) {
        if (!d.tris[t].alive) continue;
        const Point64 &a = d.pts[d.tris[t].v[0]], &b = d.pts[d.tris[t].v[1]], &c = d.pts[d.tris[t].v[2]];
        const double x1 = static_cast<double>(b.x - a.x), y1 = static_cast<double>(b.y - a.y);
        const double x2 = static_cast<double>(c.x - a.x), y2 = static_cast<double>(c.y - a.y);
        const double det = 2 * (x1 * y2 - y1 * x2), q1 = x1 * x1 + y1 * y1, q2 = x2 * x2 + y2 * y2;
        double x = static_cast<double>(a.x) + (det != 0 ? (y2 * q1 - y1 * q2) / det : (x1 + x2) / 3);
        double y = static_cast<double>(a.y) + (det != 0 ? (x1 * q2 - x2 * q1) / det : (y1 + y2) / 3);
        const double r = std::hypot(x - bx, y - by);
        if (r > far) { // weit draußen genügt die Richtung
            const double gx = static_cast<double>(a.x) + (x1 + x2) / 3, gy = static_cast<double>(a.y) + (y1 + y2) / 3;
            const double vx = x - gx, vy = y - gy, l = std::max(1e-9, std::hypot(vx, vy));
            if (std::hypot(gx - bx, gy - by) < far) { x = gx + vx / l * far; y = gy + vy / l * far; }
            else { x = bx + (x - bx) / r * far; y = by + (y - by) / r * far; }
        }
        centre[t] = Point64(std::llround(x), std::llround(y));
    }
    Paths64 rest = slice;
    for (int f = 0; f < static_cast<int>(out.size()); ++f) {
        if (f == base || std::find(col.begin(), col.end(), f) == col.end()) continue;
        Paths64 loops;
        std::vector<bool> used(d.tris.size(), false);
        auto exitOf = [&](size_t t) {
            for (int e = 0; e < 3; ++e) {
                const auto& T = d.tris[t];
                if (colorOf(T.v[(e + 1) % 3]) == f && colorOf(T.v[(e + 2) % 3]) != f) return T.n[e];
            }
            return -1;
        };
        for (size_t t0 = 0; t0 < d.tris.size(); ++t0) {
            if (!d.tris[t0].alive || used[t0]) continue;
            Path64 loop;
            for (int t = static_cast<int>(t0); t >= 0 && !used[static_cast<size_t>(t)];) {
                const int nx = exitOf(static_cast<size_t>(t));
                if (nx < 0) break;
                used[static_cast<size_t>(t)] = true;
                loop.push_back(centre[static_cast<size_t>(t)]);
                t = nx;
            }
            if (loop.size() >= 3) loops.push_back(std::move(loop));
        }
        loops = SimplifyPaths(loops, 0.015 * SCALE);
        Paths64 region = Intersect(loops, rest, FillRule::EvenOdd);
        // Splitter, die niemand drucken kann, bleiben bei der Grundfarbe
        region = Intersect(region, offset(opening(region, 0.08), 0.03), FillRule::NonZero);
        if (region.empty()) continue;
        rest = Difference(rest, region, FillRule::NonZero);
        out[f] = std::move(region);
    }
    out[base] = std::move(rest);
}

// Stück einer Fläche zwischen zwei Höhen, von oben gesehen
Path64 band(const double p[9], double lo, double hi) {
    std::vector<std::array<double, 3>> poly{{p[0], p[1], p[2]}, {p[3], p[4], p[5]}, {p[6], p[7], p[8]}}, next;
    for (int side = 0; side < 2; ++side) {
        const double z = side ? hi : lo, sg = side ? -1 : 1;
        next.clear();
        for (size_t i = 0; i < poly.size(); ++i) {
            const auto &a = poly[i], &b = poly[(i + 1) % poly.size()];
            const double da = (a[2] - z) * sg, db = (b[2] - z) * sg;
            if (da >= 0) next.push_back(a);
            if ((da > 0 && db < 0) || (da < 0 && db > 0)) {
                const double t = da / (da - db);
                next.push_back({a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, z});
            }
        }
        poly.swap(next);
    }
    Path64 r;
    for (const auto& q : poly) r.push_back(Point64(std::llround(q[0] * SCALE), std::llround(q[1] * SCALE)));
    if (r.size() < 3) return {};
    if (Area(r) < 0) std::reverse(r.begin(), r.end());
    return r;
}

} // namespace

std::vector<std::vector<Paths64>> colorSlices(const ColorPart& part, const std::vector<Paths64>& slices,
                                              const std::vector<double>& planes, const std::vector<int>& filamentOf, int filaments,
                                              const sl_settings& s, const std::atomic<bool>& cancel) {
    const size_t n = slices.size(), nf = static_cast<size_t>(filaments);
    const int base = filamentOf[part.slot];
    std::vector<std::vector<Paths64>> out(n, std::vector<Paths64>(nf));
    std::vector<std::vector<uint32_t>> cross(n), up(n), down(n);
    for (uint32_t i = 0; i < part.faces.size(); ++i) {
        const double* p = part.faces[i].p;
        const double lo = std::min({p[2], p[5], p[8]}), hi = std::max({p[2], p[5], p[8]});
        size_t li = static_cast<size_t>(std::lower_bound(planes.begin(), planes.end(), lo) - planes.begin());
        if (filamentOf[part.faces[i].slot] != base)
            for (size_t k = li; k < n && planes[k] <= hi; ++k) cross[k].push_back(i);
        // Flächen, die man von oben oder unten sieht (flacher als etwa 80°)
        const double ux = p[3] - p[0], uy = p[4] - p[1], uz = p[5] - p[2], vx = p[6] - p[0], vy = p[7] - p[1], vz = p[8] - p[2];
        const double nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
        if (std::fabs(nz) < 0.17 * std::sqrt(nx * nx + ny * ny + nz * nz)) continue;
        // Oberseite gehört zur letzten Schicht darunter, Unterseite zur ersten darüber
        for (size_t k = li; k <= n; ++k) {
            if (nz > 0 && k > 0) up[k - 1].push_back(i);
            if (nz < 0 && k < n) down[k].push_back(i);
            if (k >= n || planes[k] > hi) break;
        }
    }
    std::vector<std::vector<Paths64>> tops(n), bottoms(n); // [Schicht][Filament], leer = nichts Sichtbares
    parallelFor(n, [&](size_t li) {
        if (slices[li].empty()) return;
        std::vector<Seg> segs;
        for (uint32_t i : cross[li]) {
            const auto& f = part.faces[i];
            double x[2], y[2];
            int c = 0;
            for (int k = 0; k < 3 && c < 2; ++k) {
                const double *a = &f.p[k * 3], *b = &f.p[((k + 1) % 3) * 3];
                if ((a[2] >= planes[li]) == (b[2] >= planes[li])) continue;
                const double t = (planes[li] - a[2]) / (b[2] - a[2]);
                x[c] = (a[0] + (b[0] - a[0]) * t) * SCALE;
                y[c++] = (a[1] + (b[1] - a[1]) * t) * SCALE;
            }
            if (c == 2) segs.push_back({x[0], y[0], x[1], y[1], filamentOf[f.slot]});
        }
        splitByContour(slices[li], segs, base, out[li]);
        auto project = [&](const std::vector<uint32_t>& list, double lo, double hi, std::vector<Paths64>& to) {
            if (list.empty()) return;
            to.assign(nf, {});
            for (uint32_t i : list) {
                Path64 q = band(part.faces[i].p, lo, hi);
                if (!q.empty()) to[filamentOf[part.faces[i].slot]].push_back(std::move(q));
            }
            bool any = false;
            for (auto& q : to) {
                if (q.empty()) continue;
                // kleine Fugen zwischen Dreiecken schließen, schmale Treppenstufen weglassen
                q = offset(opening(offset(Union(q, FillRule::NonZero), 0.01), s.line_width * 0.5), 0.01);
                any = any || !q.empty();
            }
            if (!any) to.clear();
        };
        const double far = 1e9;
        project(up[li], planes[li], li + 1 < n ? planes[li + 1] : far, tops[li]);
        project(down[li], li > 0 ? planes[li - 1] : -far, planes[li], bottoms[li]);
    }, cancel);
    if (cancel) return out;

    // Decken und Böden: die Farbe reicht so tief wie die geschlossenen Schichten
    std::vector<std::vector<Paths64>> result(n);
    parallelFor(n, [&](size_t li) {
        result[li] = std::move(out[li]);
        if (slices[li].empty()) return;
        std::vector<Paths64> over(nf);
        bool any = false;
        const Paths64 inside = offset(slices[li], -1.5 * s.line_width);
        auto put = [&](const std::vector<Paths64>& src, bool visible) {
            if (src.empty()) return;
            for (size_t f = 0; f < nf; ++f) {
                if (src[f].empty()) continue;
                const Paths64 a = Intersect(src[f], visible ? slices[li] : inside, FillRule::NonZero);
                if (a.empty()) continue;
                for (size_t g = 0; g < nf; ++g) if (g != f && !over[g].empty()) over[g] = Difference(over[g], a, FillRule::NonZero);
                over[f] = Union(over[f], a, FillRule::NonZero);
                any = true;
            }
        };
        const size_t t = static_cast<size_t>(std::max(1, s.top_layers)), b = static_cast<size_t>(std::max(1, s.bottom_layers));
        for (size_t k = std::max(t, b) - 1; k >= 1; --k) {
            if (k < b && li >= k) put(bottoms[li - k], false);
            if (k < t && li + k < n) put(tops[li + k], false);
        }
        put(bottoms[li], true);
        put(tops[li], true);
        if (!any) return;
        for (size_t f = 0; f < nf; ++f)
            for (size_t g = 0; g < nf; ++g)
                if (g != f && !over[g].empty() && !result[li][f].empty()) result[li][f] = Difference(result[li][f], over[g], FillRule::NonZero);
        for (size_t f = 0; f < nf; ++f)
            if (!over[f].empty()) result[li][f] = Union(result[li][f], over[f], FillRule::NonZero);
    }, cancel);
    return result;
}

} // namespace sw
