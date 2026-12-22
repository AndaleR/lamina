// Lamina – Baumstützen
//
// Unter den Überhängen beginnen Äste. Schicht für Schicht nach unten rücken sie zueinander, vereinen sich,
// werden dicker und weichen dem Modell aus. Wo der Weg zur Platte versperrt ist, enden sie auf dem Modell.
#include "engine.hpp"
#include "region_index.hpp"

#include <algorithm>
#include <array>
#include <limits>
#include <memory>
#include <unordered_map>

namespace sw {

namespace {

struct Branch {
    double x, y;       // mm
    double depth = 0;  // mm unter der Spitze
    double extra = 0;  // zusätzlicher Radius durch vereinte Äste
    bool toPlate = true;
};

// Nächster Randpunkt einer Fläche
bool nearestEdge(const Paths64& region, double x, double y, double& ox, double& oy) {
    double best = std::numeric_limits<double>::max();
    const double px = x * SCALE, py = y * SCALE;
    for (const auto& p : region)
        for (size_t i = 0, n = p.size(); i < n; ++i) {
            const Point64 &a = p[i], &b = p[i + 1 < n ? i + 1 : 0];
            const double ax = static_cast<double>(a.x), ay = static_cast<double>(a.y);
            const double dx = static_cast<double>(b.x) - ax, dy = static_cast<double>(b.y) - ay, l2 = dx * dx + dy * dy;
            const double t = l2 > 0 ? std::clamp(((px - ax) * dx + (py - ay) * dy) / l2, 0.0, 1.0) : 0;
            const double qx = ax + t * dx, qy = ay + t * dy, d = (qx - px) * (qx - px) + (qy - py) * (qy - py);
            if (d < best) { best = d; ox = qx / SCALE; oy = qy / SCALE; }
        }
    return best < std::numeric_limits<double>::max();
}

bool insideAny(const Paths64& region, double x, double y) {
    const Point64 p(toI(x), toI(y));
    int n = 0;
    for (const auto& r : region) if (PointInPolygon(p, r) == PointInPolygonResult::IsInside) ++n;
    return n % 2 == 1;
}

} // namespace

void growTrees(std::vector<Layer>& layers, const sl_settings& s,
               const std::atomic<bool>& cancel, const std::function<void(double)>& progress) {
    const long L = static_cast<long>(layers.size());
    const long g = std::max(0, s.support_z_gap_layers);
    const long ifaceN = std::max(0, s.support_interface_layers);
    const double xy = std::max(0.0, s.support_xy_distance);
    const double w = s.line_width;
    const double tipR = std::max(0.55, w * 1.15), baseR = std::max(tipR, s.tree_diameter * 0.5);
    const double widen = std::tan(std::clamp(s.tree_widening_angle, 0.0, 20.0) * kPi / 180.0);
    const double lean = std::tan(std::clamp(s.tree_branch_angle, 10.0, 65.0) * kPi / 180.0);
    constexpr double maxR = 5.0;
    auto radius = [&](const Branch& b) {
        const double r = b.depth < 2.0 ? tipR + (baseR - tipR) * b.depth / 2.0 : baseR + (b.depth - 2.0) * widen;
        return std::min(maxR, r + b.extra);
    };

    long topmost = -1;
    for (long l = 0; l < L; ++l) if (!layers[l].overhang.empty()) topmost = l;
    if (topmost < 0) return;

    // Modell mit Abstand nach unten (vereinfacht)
    std::vector<Paths64> solid(L), block(L);
    parallelFor(static_cast<size_t>(L), [&](size_t l) {
        Paths64 u = layers[l].slice;
        for (long j = 1; j <= g && static_cast<long>(l) - j >= 0; ++j)
            u.insert(u.end(), layers[l - j].slice.begin(), layers[l - j].slice.end());
        solid[l] = SimplifyPaths(Union(u, FillRule::NonZero), 0.04 * SCALE);
        block[l] = offset(solid[l], xy);
    }, cancel);
    if (cancel) return;
    progress(0.15);

    // Je Dicke: wo darf ein Ast nicht sein (hit), und von wo kommt er nicht mehr bis zur Platte (stuck)
    std::vector<double> classes;
    for (double r : {tipR, 1.0, 1.5, 2.2, 3.2, maxR})
        if (classes.empty() || r > classes.back() + 0.05) classes.push_back(r);
    std::vector<std::vector<Paths64>> hit(classes.size(), std::vector<Paths64>(L)), stuck = hit;
    parallelFor(classes.size(), [&](size_t c) {
        for (long l = 0; l < L && !cancel; ++l) {
            hit[c][l] = offset(solid[l], xy + classes[c]);
            if (l == 0) { stuck[c][l] = hit[c][l]; continue; }
            Paths64 a = offset(stuck[c][l - 1], -layers[l].h * lean);
            a.insert(a.end(), hit[c][l].begin(), hit[c][l].end());
            stuck[c][l] = SimplifyPaths(Union(a, FillRule::NonZero), 0.03 * SCALE);
        }
    }, cancel);
    if (cancel) return;
    progress(0.5);
    auto classOf = [&](double r) {
        size_t c = 0;
        while (c + 1 < classes.size() && classes[c] < r - 0.02) ++c;
        return c;
    };

    // Dach unter breiten Überhängen
    std::vector<Paths64> roof(L);
    if (ifaceN > 0)
        parallelFor(static_cast<size_t>(L), [&](size_t l) {
            Paths64 oh;
            for (long k = 1; k <= ifaceN; ++k) {
                const long i = static_cast<long>(l) + g + k;
                if (i >= L) break;
                oh.insert(oh.end(), layers[i].overhang.begin(), layers[i].overhang.end());
            }
            if (oh.empty()) return;
            const Paths64 wide = opening(Union(oh, FillRule::NonZero), 0.9);
            if (!wide.empty()) roof[l] = Difference(wide, block[l], FillRule::NonZero);
        }, cancel);
    if (cancel) return;

    // Ansatzpunkte: festes Raster, damit Schrägen über viele Schichten gleichmäßig getroffen werden, dazu die Ränder
    constexpr double grid = 4.0;
    struct Contact { double x, y, z; };
    std::unordered_map<int64_t, std::vector<Contact>> taken;
    auto cell = [&](double x, double y) { return (static_cast<int64_t>(std::floor(x / grid)) << 32) ^ (static_cast<int64_t>(std::floor(y / grid)) & 0xffffffff); };
    auto free = [&](double x, double y, double z, double d) {
        for (int i = -1; i <= 1; ++i)
            for (int j = -1; j <= 1; ++j) {
                const auto it = taken.find(cell(x + i * grid, y + j * grid));
                if (it == taken.end()) continue;
                for (const auto& c : it->second)
                    if (std::fabs(c.z - z) < 4 && std::hypot(c.x - x, c.y - y) < d) return false;
            }
        return true;
    };

    std::vector<Branch> branches;
    for (long l = topmost - 1 - g; l >= 0; --l) {
        if (cancel) return;
        const double h = layers[l].h, z = layers[l].z;
        const long ohl = l + 1 + g;
        if (ohl < L && !layers[ohl].overhang.empty()) {
            const Paths64& oh = layers[ohl].overhang;
            auto add = [&](double x, double y, double d) {
                if (!free(x, y, z, d)) return;
                Branch b{x, y, 0, 0, true};
                // Aus dem Abstandsbereich des Modells herausrücken, ohne den Überhang zu verlieren
                const Point64 p(toI(x), toI(y));
                const RegionIndex blocked(hit[0][l]);
                if (blocked.inside(p)) {
                    double nx, ny;
                    if (!nearestEdge(hit[0][l], x, y, nx, ny) || std::hypot(nx - x, ny - y) > 1.2) return;
                    b.x = nx; b.y = ny;
                }
                const RegionIndex st(stuck[0][l]);
                const Point64 q(toI(b.x), toI(b.y));
                if (st.inside(q) && st.distance(q) > 0.02) {
                    if (s.support_buildplate_only) return;
                    b.toPlate = false;
                }
                taken[cell(x, y)].push_back({x, y, z});
                branches.push_back(b);
            };
            const RegionIndex area(oh);
            const Rect64 bb = GetBounds(oh);
            for (double x = std::ceil(toMM(bb.left) / grid) * grid; x <= toMM(bb.right); x += grid)
                for (double y = std::ceil(toMM(bb.top) / grid) * grid; y <= toMM(bb.bottom); y += grid)
                    if (area.inside(Point64(toI(x), toI(y)))) add(x, y, grid * 0.6);
            for (const auto& p : offset(oh, -0.15)) {
                double run = 0;
                for (size_t i = 0; i < p.size(); ++i) {
                    const Point64 a = p[i], b = p[(i + 1) % p.size()];
                    const double len = Distance(a, b) / SCALE;
                    while (run <= len) {
                        const double t = len > 0 ? run / len : 0;
                        add(toMM(a.x) + (toMM(b.x) - toMM(a.x)) * t, toMM(a.y) + (toMM(b.y) - toMM(a.y)) * t, grid * 0.7);
                        run += 1.0;
                    }
                    run -= len;
                }
            }
        }
        if (branches.empty()) continue;

        // Vereinen und aufeinander zubewegen
        const double step = h * lean;
        std::vector<char> gone(branches.size(), 0);
        std::vector<std::array<double, 2>> aim(branches.size());
        for (size_t i = 0; i < branches.size(); ++i) {
            aim[i] = {branches[i].x, branches[i].y};
            if (gone[i]) continue;
            for (size_t j = i + 1; j < branches.size(); ++j) {
                if (gone[j] || branches[i].toPlate != branches[j].toPlate) continue;
                const double d = std::hypot(branches[i].x - branches[j].x, branches[i].y - branches[j].y);
                if (d > std::max(0.35, 1.2 * step)) continue;
                Branch &a = branches[i], &b = branches[j];
                const double ra = radius(a), rb = radius(b), f = rb * rb / (ra * ra + rb * rb);
                a.x += (b.x - a.x) * f; a.y += (b.y - a.y) * f;
                const double want = std::min(maxR, std::sqrt(ra * ra + 0.5 * rb * rb)); // tragender Querschnitt wächst mit
                a.depth = std::max(a.depth, b.depth);
                a.extra = std::max(a.extra, b.extra);
                const double r = radius(a);
                if (want > r) a.extra += std::min(want - r, 0.12);
                gone[j] = 1;
                aim[i] = {a.x, a.y};
            }
        }
        {
            size_t k = 0;
            for (size_t i = 0; i < branches.size(); ++i) if (!gone[i]) { branches[k] = branches[i]; aim[k] = aim[i]; ++k; }
            branches.resize(k);
            aim.resize(k);
        }
        // Gruppen in groben Feldern laufen zu ihrer gemeinsamen Mitte, tiefer unten in größeren Feldern
        struct Group { double x = 0, y = 0; int n = 0; };
        std::unordered_map<int64_t, Group> groups;
        auto groupOf = [&](const Branch& b) {
            const double size = b.depth < 8 ? 8.0 : 15.0;
            const int64_t gx = static_cast<int64_t>(std::floor(b.x / size)) + 4096, gy = static_cast<int64_t>(std::floor(b.y / size)) + 4096;
            return (gx << 20 | gy) * 4 + (b.depth < 8 ? 0 : 2) + (b.toPlate ? 1 : 0);
        };
        for (const auto& b : branches) { Group& q = groups[groupOf(b)]; q.x += b.x; q.y += b.y; ++q.n; }
        for (size_t i = 0; i < branches.size(); ++i) {
            const Branch& b = branches[i];
            if (b.depth < 0.8) continue; // Spitze erst gerade nach unten
            const Group& q = groups[groupOf(b)];
            double tx = q.x / q.n, ty = q.y / q.n;
            if (q.n < 2) { // allein im Feld: zum nächsten Nachbarn
                double best = 14 * 14;
                for (size_t k = 0; k < branches.size(); ++k) {
                    if (k == i || b.toPlate != branches[k].toPlate) continue;
                    const double dx = branches[k].x - b.x, dy = branches[k].y - b.y, d = dx * dx + dy * dy;
                    if (d < best) { best = d; tx = (branches[k].x + b.x) / 2; ty = (branches[k].y + b.y) / 2; }
                }
            }
            const double d = std::hypot(tx - b.x, ty - b.y);
            if (d < 1e-3 || d > z * lean) continue; // treffen sich vor der Platte nicht mehr
            const double m = std::min(step * 0.75, d);
            aim[i] = {b.x + (tx - b.x) / d * m, b.y + (ty - b.y) / d * m};
        }

        // Modell umgehen
        std::vector<std::unique_ptr<RegionIndex>> iHit(classes.size()), iStuck(classes.size());
        size_t keep = 0;
        for (size_t i = 0; i < branches.size(); ++i) {
            Branch b = branches[i];
            b.depth += h;
            const size_t c = classOf(radius(b));
            const Paths64& zone = b.toPlate ? stuck[c][l] : hit[c][l];
            auto& index = b.toPlate ? iStuck[c] : iHit[c];
            if (!index) index = std::make_unique<RegionIndex>(zone);
            double x = aim[i][0], y = aim[i][1];
            const double ox = b.x, oy = b.y;
            if (index->inside(Point64(toI(x), toI(y)))) {
                double nx = ox, ny = oy;
                const bool old = !index->inside(Point64(toI(ox), toI(oy)));
                if (old) { x = ox; y = oy; }
                else if (nearestEdge(zone, ox, oy, nx, ny) && std::hypot(nx - ox, ny - oy) <= step * 1.5 + 0.05) { x = nx; y = ny; }
                else if (insideAny(solid[l], ox, oy)) {
                    continue; // steht auf dem Modell
                } else {
                    // Durch das Dickerwerden im Rückstand: so weit wie möglich nach außen rücken
                    const double d = std::hypot(nx - ox, ny - oy);
                    const double m = std::min(1.0, step * 1.5 / std::max(d, 1e-6));
                    x = ox + (nx - ox) * m;
                    y = oy + (ny - oy) * m;
                }
            }
            if (insideAny(solid[l], x, y)) continue; // Mitte über dem Modell: Ast endet hier
            b.x = x; b.y = y;
            branches[keep++] = b;
        }
        branches.resize(keep);

        // Querschnitte dieser Schicht
        Paths64 discs;
        for (const auto& b : branches) {
            double r = radius(b);
            if (l < 8) r += static_cast<double>(8 - l) * h * 0.7; // Fuß für die Haftung
            const size_t steps = static_cast<size_t>(std::clamp(r * 9.0, 10.0, 26.0));
            discs.push_back(Ellipse(Point64(toI(b.x), toI(b.y)), r * SCALE, r * SCALE, steps));
        }
        if (discs.empty()) { layers[l].supportIface = roof[l]; continue; }
        Paths64 area = Difference(Union(discs, FillRule::NonZero), block[l], FillRule::NonZero);
        if (!roof[l].empty()) area = Difference(area, roof[l], FillRule::NonZero);
        layers[l].tree = opening(area, w * 0.45);
        layers[l].supportIface = roof[l];
        if (l % 16 == 0) progress(0.55 + 0.45 * (1.0 - static_cast<double>(l) / static_cast<double>(L)));
    }
    progress(1.0);
}

} // namespace sw
