// Lamina – Reinigungsturm: nach jedem Filament- oder Düsenwechsel wird die Düse hier angedrückt
#include "engine.hpp"

#include <algorithm>
#include <cmath>

namespace sw {

namespace {

constexpr double kClearance = 4.0; // mm Abstand zu Objekten
constexpr double kBrim = 4.0;      // mm

Point64 pt(double x, double y) { return Point64(toI(x), toI(y)); }

ToolPath rect(double x0, double y0, double x1, double y1, int filament) {
    ToolPath tp;
    tp.type = SL_PATH_PRIME_TOWER;
    tp.closed = true;
    tp.filament = filament;
    tp.pts = {pt(x0, y0), pt(x1, y0), pt(x1, y1), pt(x0, y1)};
    return tp;
}

// Schlangenlinie im Rechteck; alongX: Bahnen in X-Richtung
ToolPath snake(double x0, double y0, double x1, double y1, double spacing, bool alongX, int filament) {
    ToolPath tp;
    tp.type = SL_PATH_PRIME_TOWER;
    tp.filament = filament;
    const double span = alongX ? y1 - y0 : x1 - x0;
    const int n = std::max(1, static_cast<int>(std::floor(span / spacing + 1e-6)));
    const double first = (alongX ? y0 : x0) + (span - (n - 1) * spacing) / 2;
    for (int i = 0; i < n; ++i) {
        const double c = first + i * spacing;
        const bool back = i % 2;
        if (alongX) {
            tp.pts.push_back(pt(back ? x1 : x0, c));
            tp.pts.push_back(pt(back ? x0 : x1, c));
        } else {
            tp.pts.push_back(pt(c, back ? y1 : y0));
            tp.pts.push_back(pt(c, back ? y0 : y1));
        }
    }
    return tp;
}

} // namespace

void addPrimeTower(std::vector<Layer>& layers, const sl_settings& s, const FilamentSet& fs,
                   const std::vector<std::pair<double, double>>& exclude) {
    // Wechsel zählen
    int current = 0, maxChanges = 0, last = -1;
    for (size_t li = 0; li < layers.size(); ++li) {
        int c = 0;
        for (const auto& tp : layers[li].paths)
            if (tp.pts.size() >= 2 && tp.filament != current) { current = tp.filament; ++c; }
        maxChanges = std::max(maxChanges, c);
        if (c) last = static_cast<int>(li);
    }
    if (last < 0) return;

    const Layer& ref = layers[layers.size() > 1 ? 1 : 0];
    const double w = ref.w, h = ref.h;
    const double top = layers[last].z;
    const double width = top > 60 ? 35 : 25;
    const double innerW = width - 4 * w;
    const double bead = std::max(1e-3, (w - h) * h + kPi * h * h * 0.25);
    double prime = 30;
    for (const auto& f : fs.list) prime = std::max(prime, f.p.prime_mm3);
    const int rows = std::max(4, static_cast<int>(std::ceil(prime / (innerW * bead))));
    const double section = rows * w;
    const double depth = std::max(section * maxChanges + 4 * w, std::min(25.0, 10.0 + top * 0.06));

    // Erlaubter Bereich: Bett und Reichweite aller verwendeten Düsen
    double bx0 = 0, bx1 = s.bed_size_x, by0 = 0, by1 = s.bed_size_y;
    for (const auto& f : fs.list) {
        if (f.p.max_x <= f.p.min_x) continue;
        bx0 = std::max(bx0, f.p.min_x); bx1 = std::min(bx1, f.p.max_x);
    }
    const double edge = kBrim + 3;
    bx0 += edge; by0 += edge; bx1 -= edge; by1 -= edge;

    // Belegung in 1-mm-Zellen
    const int nx = static_cast<int>(std::ceil(s.bed_size_x)) + 1, ny = static_cast<int>(std::ceil(s.bed_size_y)) + 1;
    std::vector<int> occ(static_cast<size_t>(nx + 1) * (ny + 1), 0);
    auto cell = [&](int x, int y) -> int& { return occ[static_cast<size_t>(y) * (nx + 1) + x]; };
    double ox0 = 1e9, oy0 = 1e9, ox1 = -1e9, oy1 = -1e9;
    for (const auto& L : layers)
        for (const auto& tp : L.paths)
            for (size_t i = 0; i < tp.pts.size(); ++i) {
                const auto& a = tp.pts[i];
                const auto& b = tp.pts[i + 1 < tp.pts.size() ? i + 1 : (tp.closed ? 0 : i)];
                const double ax = toMM(a.x), ay = toMM(a.y), dx = toMM(b.x) - ax, dy = toMM(b.y) - ay;
                const int n = 1 + static_cast<int>(std::hypot(dx, dy) / 0.7);
                for (int k = 0; k <= n; ++k) {
                    const double x = ax + dx * k / n, y = ay + dy * k / n;
                    ox0 = std::min(ox0, x); ox1 = std::max(ox1, x); oy0 = std::min(oy0, y); oy1 = std::max(oy1, y);
                    const int cx = static_cast<int>(x) + 1, cy = static_cast<int>(y) + 1;
                    if (cx >= 1 && cy >= 1 && cx <= nx && cy <= ny) cell(cx, cy) = 1;
                }
            }
    // gesperrte Ecke (Abschneider bei P1/X1)
    if (exclude.size() >= 3) {
        double ex0 = 1e9, ey0 = 1e9, ex1 = -1e9, ey1 = -1e9;
        for (const auto& p : exclude) {
            ex0 = std::min(ex0, p.first); ex1 = std::max(ex1, p.first);
            ey0 = std::min(ey0, p.second); ey1 = std::max(ey1, p.second);
        }
        for (int y = 1; y <= ny; ++y)
            for (int x = 1; x <= nx; ++x)
                if (x >= ex0 && x - 1 <= ex1 && y >= ey0 && y - 1 <= ey1) cell(x, y) = 1;
    }
    for (int y = 1; y <= ny; ++y)
        for (int x = 1; x <= nx; ++x) cell(x, y) += cell(x - 1, y) + cell(x, y - 1) - cell(x - 1, y - 1);
    auto isFree = [&](double x0, double y0, double x1, double y1) {
        const int a = std::max(0, static_cast<int>(std::floor(x0))), b = std::max(0, static_cast<int>(std::floor(y0)));
        const int c = std::min(nx, static_cast<int>(std::ceil(x1))), d = std::min(ny, static_cast<int>(std::ceil(y1)));
        return cell(c, d) - cell(a, d) - cell(c, b) + cell(a, b) == 0;
    };
    const double ocx = (ox0 + ox1) / 2, ocy = (oy0 + oy1) / 2, pad = kBrim + kClearance;
    double best = 1e18, tx = 0, ty = 0;
    for (double y = by0; y + depth <= by1 + 1e-6; y += 2)
        for (double x = bx0; x + width <= bx1 + 1e-6; x += 2) {
            const double dx = x + width / 2 - ocx, dy = y + depth / 2 - ocy;
            const double cost = std::hypot(dx, dy) - (dy > 0 ? 8 : 0); // hinter den Objekten bevorzugt
            if (cost < best && isFree(x - pad, y - pad, x + width + pad, y + depth + pad)) { best = cost; tx = x; ty = y; }
        }
    if (best > 1e17)
        throw UserError("Auf der Druckplatte ist kein Platz für den Reinigungsturm. Bitte die Objekte enger zusammenrücken oder weniger Objekte auflegen.");

    current = 0;
    for (int li = 0; li <= last; ++li) {
        Layer& L = layers[li];
        const double lw = L.w;
        const double ix0 = tx + 2 * w, ix1 = tx + width - 2 * w, iy0 = ty + 2 * w, iy1 = ty + depth - 2 * w;
        auto frame = [&](std::vector<ToolPath>& out, int f) {
            out.push_back(rect(tx + 1.5 * w, ty + 1.5 * w, tx + width - 1.5 * w, ty + depth - 1.5 * w, f));
            out.push_back(rect(tx + 0.5 * w, ty + 0.5 * w, tx + width - 0.5 * w, ty + depth - 0.5 * w, f));
            if (li == 0)
                for (double d = lw; d <= kBrim; d += lw)
                    out.push_back(rect(tx + 0.5 * w - d, ty + 0.5 * w - d, tx + width - 0.5 * w + d, ty + depth - 0.5 * w + d, f));
        };
        auto rest = [&](std::vector<ToolPath>& out, double y0, int f) {
            if (iy1 - y0 < 2 * lw) return;
            if (li == 0) out.push_back(snake(ix0, y0 + lw / 2, ix1, iy1, lw, true, f));
            else out.push_back(snake(ix0, y0, ix1, iy1, 3.0, false, f));
        };
        int changes = 0, c = current;
        for (const auto& tp : L.paths)
            if (tp.pts.size() >= 2 && tp.filament != c) { c = tp.filament; ++changes; }

        std::vector<ToolPath> out;
        out.reserve(L.paths.size() + changes + 8);
        if (changes == 0) {
            rest(out, iy0, current);
            frame(out, current);
        }
        int k = 0;
        for (auto& tp : L.paths) {
            if (tp.pts.size() >= 2 && tp.filament != current) {
                current = tp.filament;
                const double y0 = iy0 + k * section;
                out.push_back(snake(ix0, y0, ix1, y0 + section, lw, true, current));
                if (++k == changes) {
                    rest(out, y0 + section, current);
                    frame(out, current);
                }
            }
            out.push_back(std::move(tp));
        }
        L.paths = std::move(out);
    }
}

} // namespace sw
