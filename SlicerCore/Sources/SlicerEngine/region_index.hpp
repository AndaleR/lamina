#pragma once

#include "engine.hpp"

#include <algorithm>

namespace sw {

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

} // namespace sw
