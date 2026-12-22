// Lamina – G-Code-Erzeugung mit Zeitschätzung, Mindest-Schichtzeit und Fortschritt (M73)
#include "engine.hpp"
#include "templ.hpp"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace sw {

namespace {

const char* typeName(int t) {
    switch (t) {
        case SL_PATH_OUTER_WALL: return "Outer wall";
        case SL_PATH_INNER_WALL: return "Inner wall";
        case SL_PATH_SOLID_INFILL: return "Internal solid infill";
        case SL_PATH_SPARSE_INFILL: return "Sparse infill";
        case SL_PATH_SUPPORT: return "Support";
        case SL_PATH_SUPPORT_INTERFACE: return "Support interface";
        case SL_PATH_SKIRT_BRIM: return "Skirt";
        case SL_PATH_PRIME_TOWER: return "Prime tower";
        case SL_PATH_OVERHANG: return "Overhang wall";
        case SL_PATH_BRIDGE: return "Bridge";
        case SL_PATH_GAP_FILL: return "Gap infill";
        case SL_PATH_TOP: return "Top surface";
        case SL_PATH_IRONING: return "Ironing";
        default: return "Custom";
    }
}

std::string fmt(const char* f, double v) {
    char buf[64];
    std::snprintf(buf, sizeof buf, f, v);
    return buf;
}

class Emitter {
public:
    Emitter(const sl_settings& s, bool dry) : s_(&s), dry_(dry) {
        const double r = s.filament_diameter * 0.5;
        filamentArea_ = kPi * r * r;
    }

    std::string out;
    double time = 0;       // s
    double eTotal = 0;     // mm Filament
    std::vector<double> eByFilament;
    size_t filament = 0;   // gerade geladen

    void line(const std::string& l) { if (!dry_) { out += l; out += '\n'; } }
    void raw(const std::string& text) {
        if (dry_ || text.empty()) return;
        out += text;
        if (text.back() != '\n') out += '\n';
    }

    // f_ ist der zuletzt ausgegebene Vorschub der Druckbahnen. F gilt im Drucker für G0 und G1 gemeinsam,
    // deshalb wird er nach jeder anderen Bewegung ungültig (f_ = -1).
    void setPos(double x, double y, double z) { x_ = x; y_ = y; z_ = z; }
    void use(const sl_settings& s) { s_ = &s; }

    // Nach einem Filamentwechsel: Position unbekannt, Düse steht hoch über dem Druck
    void afterChange(double z, double retractedLen) {
        z_ = z;
        retracted_ = retractedLen;
        freshPos_ = true;
        f_ = -1; accel_ = -1;
        trail_.clear();
    }

    // Vor einem Filamentwechsel: auf die größere Länge zurückziehen
    void retractForChange(double length) {
        retract();
        const double rest = length - retracted_;
        if (rest > 1e-4) {
            line("G1 E" + fmt("%.3f", -rest) + " F" + fmt("%.0f", s_->retract_speed * 60));
            f_ = -1;
            time += rest / std::max(1.0, s_->retract_speed);
            retracted_ = length;
        }
    }

    void retract() {
        if (retracted_ > 0 || s_->retract_length <= 0) return;
        double done = 0;
        const double wipe = s_->wipe_distance;
        if (wipe > 0 && trail_.size() >= 2) {
            // Wischen: auf der letzten Linie zurückfahren und dabei zurückziehen (wie Bambu Studio)
            const double wipeSpeed = std::max(20.0, std::min(s_->speed_outer_wall, 105.0));
            const double eWipe = s_->retract_length * 0.95;
            double remaining = wipe, cx = x_, cy = y_;
            line("; WIPE_START");
            line("G1 F" + fmt("%.0f", wipeSpeed * 60));
            for (size_t i = trail_.size() - 1; i-- > 0 && remaining > 1e-6;) {
                const double px = trail_[i].first, py = trail_[i].second;
                const double d = std::hypot(px - cx, py - cy);
                if (d < 1e-6) continue;
                const double take = std::min(d, remaining);
                const double nx = cx + (px - cx) * take / d, ny = cy + (py - cy) * take / d;
                const double e = eWipe * take / wipe;
                line("G1 X" + fmt("%.3f", nx) + " Y" + fmt("%.3f", ny) + " E" + fmt("%.5f", -e));
                time += take / wipeSpeed;
                done += e;
                cx = nx; cy = ny;
                remaining -= take;
            }
            line("; WIPE_END");
            x_ = cx; y_ = cy;
            f_ = -1;
        }
        const double rest = s_->retract_length - done;
        if (rest > 1e-4) {
            line("G1 E" + fmt("%.3f", -rest) + " F" + fmt("%.0f", s_->retract_speed * 60));
            f_ = -1;
            time += rest / std::max(1.0, s_->retract_speed);
        }
        retracted_ = s_->retract_length;
        trail_.clear();
    }
    void unretract() {
        if (retracted_ <= 0) return;
        line("G1 E" + fmt("%.3f", retracted_) + " F" + fmt("%.0f", s_->retract_speed * 60));
        f_ = -1;
        time += retracted_ / std::max(1.0, s_->retract_speed);
        retracted_ = 0;
    }

    void moveZ(double z) {
        if (std::fabs(z - z_) < 1e-6) return;
        line("G1 Z" + fmt("%.3f", z) + " F" + fmt("%.0f", kZSpeed * 60));
        f_ = -1;
        time += std::fabs(z - z_) / kZSpeed;
        z_ = z;
    }

    void travelTo(double x, double y, double layerZ) {
        if (freshPos_) {
            // erst in sicherer Höhe über das Ziel fahren, dann absenken (wie Bambu Studio)
            freshPos_ = false;
            line("G0 X" + fmt("%.3f", x) + " Y" + fmt("%.3f", y) + " F" + fmt("%.0f", s_->speed_travel * 60));
            f_ = -1;
            x_ = x; y_ = y;
            moveZ(layerZ);
            return;
        }
        const double d = std::hypot(x - x_, y - y_);
        if (d < 0.001) return;
        const bool longTravel = d > s_->retract_min_travel;
        if (longTravel) {
            retract();
            if (s_->z_hop > 0) moveZ(layerZ + s_->z_hop);
        }
        trail_.clear();
        line("G0 X" + fmt("%.3f", x) + " Y" + fmt("%.3f", y) + " F" + fmt("%.0f", s_->speed_travel * 60));
        f_ = -1;
        time += d / std::max(1.0, s_->speed_travel);
        x_ = x; y_ = y;
        moveZ(layerZ);
    }

    void extrudeTo(double x, double y, double ePerMM, double speed) {
        const double d = std::hypot(x - x_, y - y_);
        if (d < 0.001) return;
        unretract();
        const double e = d * ePerMM;
        std::string l = "G1 X" + fmt("%.3f", x) + " Y" + fmt("%.3f", y) + " E" + fmt("%.5f", e);
        if (std::fabs(speed - f_) > 0.01) { l += " F" + fmt("%.0f", speed * 60); f_ = speed; }
        line(l);
        time += d / std::max(0.1, speed);
        eTotal += e;
        if (eByFilament.size() <= filament) eByFilament.resize(filament + 1, 0.0);
        eByFilament[filament] += e;
        if (trail_.empty()) trail_.push_back({x_, y_});
        x_ = x; y_ = y;
        trail_.push_back({x, y});
        if (trail_.size() > 48) trail_.erase(trail_.begin(), trail_.begin() + 16);
    }
    void resetFeed() { f_ = -1; }

    // Beschleunigung setzen (nur bei Änderung, wie Bambu Studio)
    void setAccel(double a) {
        if (a <= 0 || std::fabs(a - accel_) < 0.5) return;
        line("M204 S" + fmt("%.0f", a));
        accel_ = a;
    }

    double ePerMM(double w, double h) const {
        // Rechteck mit halbrunden Enden (Slic3r-Modell)
        const double area = std::max(0.0, w - h) * h + kPi * h * h * 0.25;
        return area / filamentArea_ * s_->flow_ratio;
    }
    // Bügeln: wie Bambu Studio Düsendurchmesser × Anteil der Schichthöhe
    double ePerMMIroning(double h) const {
        return s_->nozzle_diameter * h * s_->ironing_flow / filamentArea_ * s_->flow_ratio;
    }
    // Runder Strang mit Düsendurchmesser
    double ePerMMRound() const {
        const double d = s_->nozzle_diameter;
        return kPi * d * d * 0.25 / filamentArea_ * s_->flow_ratio;
    }

private:
    static constexpr double kZSpeed = 12.0; // mm/s
    const sl_settings* s_;
    bool dry_;
    double filamentArea_ = 1;
    double x_ = 0, y_ = 0, z_ = 0, f_ = -1, accel_ = -1;
    double retracted_ = 0;    // mm
    bool freshPos_ = false;
    std::vector<std::pair<double, double>> trail_; // zuletzt extrudierte Punkte
};

double nominalSpeed(int type, const sl_settings& s) {
    switch (type) {
        case SL_PATH_OUTER_WALL: return s.speed_outer_wall;
        case SL_PATH_INNER_WALL: return s.speed_inner_wall;
        case SL_PATH_SOLID_INFILL: return s.speed_solid_infill;
        case SL_PATH_SPARSE_INFILL: return s.speed_sparse_infill;
        case SL_PATH_SUPPORT: return s.speed_support;
        case SL_PATH_SUPPORT_INTERFACE: return s.speed_support * 0.8;
        case SL_PATH_SKIRT_BRIM: return s.speed_first_layer;
        case SL_PATH_PRIME_TOWER: return std::min(90.0, s.speed_inner_wall);
        case SL_PATH_GAP_FILL: return s.speed_gap > 0 ? s.speed_gap : s.speed_solid_infill;
        case SL_PATH_TOP: return s.speed_top > 0 ? s.speed_top : s.speed_solid_infill;
        case SL_PATH_IRONING: return s.ironing_speed > 0 ? s.ironing_speed : 30;
        case SL_PATH_BRIDGE: return s.bridge_speed > 0 ? s.bridge_speed : s.speed_solid_infill;
        default: return s.speed_inner_wall;
    }
}

// Geschwindigkeit einer überstehenden Wandstrecke: zwischen den Stufen gemittelt wie in Bambu Studio
double overhangSpeed(uint8_t grade, double normal, const sl_settings& s) {
    if (!grade || !s.overhang_slowdown) return normal;
    auto step = [&](int k) { return k <= 0 || s.overhang_speed[k - 1] <= 0 ? normal : s.overhang_speed[k - 1]; };
    if (grade == GRADE_BRIDGE) return s.bridge_speed > 0 ? std::min(normal, s.bridge_speed) : normal;
    if (grade == GRADE_AIR) return std::min(normal, step(5));
    const double d = gradeRatio(grade) * 4;
    const int lo = static_cast<int>(d);
    if (lo >= 4) return std::min(normal, step(4));
    return std::min(normal, step(lo) + (step(lo + 1) - step(lo)) * (d - lo));
}

// Beschleunigung je Linientyp (0 in Teilwerten = Standardwert)
double featureAccel(int type, size_t li, const sl_settings& s) {
    if (li == 0 && s.accel_first_layer > 0) return s.accel_first_layer;
    auto or_ = [&](double v) { return v > 0 ? v : s.accel_default; };
    switch (type) {
        case SL_PATH_OUTER_WALL: return or_(s.accel_outer_wall);
        case SL_PATH_INNER_WALL: return or_(s.accel_inner_wall);
        case SL_PATH_SPARSE_INFILL: return or_(s.accel_sparse_infill);
        case SL_PATH_TOP: case SL_PATH_IRONING: return or_(s.accel_top);
        default: return s.accel_default;
    }
}

double travelAccel(size_t li, const sl_settings& s) {
    if (li == 0 && s.accel_first_layer > 0) return s.accel_first_layer;
    return s.accel_travel > 0 ? s.accel_travel : s.accel_default;
}

// Lüfterwert (0…255) einer Schicht nach Bambu-Art: min bei langen, max bei kurzen Schichten
int fanForLayer(const sl_settings& s, size_t li, double layerTime) {
    if (static_cast<int>(li) < std::max(0, s.fan_start_layer)) return 0;
    const double mx = std::clamp(s.fan_speed, 0.0, 1.0);
    const double mn = std::clamp(s.fan_min_speed, 0.0, mx);
    double f = mx;
    const double slow = std::max(0.0, s.min_layer_time);
    const double cool = s.fan_cooling_layer_time;
    if (cool > 0 && layerTime > 0) {
        if (layerTime >= cool) f = mn;
        else if (layerTime > slow && cool > slow) f = mx - (mx - mn) * (layerTime - slow) / (cool - slow);
    }
    return static_cast<int>(std::lround(f * 255));
}

struct TemplateRun {
    const GcodeContext* ctx = nullptr;
    TemplateVars* vars = nullptr;
};

// Zustand über die Schichten hinweg, wenn mit mehreren Filamenten gedruckt wird
struct MultiState {
    const FilamentSet* set = nullptr;
    std::vector<sl_settings> settings;   // je Filament
    int current = 0;
    int changes = 0;
    bool countTime = true;
    std::vector<double> flushMM;
    std::vector<int> sequence{0};

    // Zwei Düsen: Zeitpunkte der Wechsel (Probelauf) und daraus das Vorheizen
    struct Change { double start, end; int from, to; double tempFrom, tempTo; };
    struct Heat { double at; int filament; double temp; };
    std::vector<Change>* record = nullptr;
    std::vector<int> loaded;             // Filament je Düse, -1 = noch keines
    std::vector<double> coolTo;          // je Wechsel: Temperatur der verlassenen Düse, <0 = nichts tun
    std::vector<Heat> heats;
    size_t nextHeat = 0;

    int nozzleOf(int f) const { return set->list[f].p.nozzle; }
    double tempOf(int f, size_t li) const {
        return li == 0 ? set->list[f].p.first_layer_nozzle_temp : set->list[f].p.nozzle_temp;
    }
};

std::string heaterLine(const sl_filament& f, double temp, const char* note) {
    std::string l = "M104";
    if (f.nozzle_id >= 0) l += " T" + std::to_string(f.nozzle_id);
    l += " S" + fmt("%.0f", temp) + " N0";
    if (note) l += std::string(" ;") + note;
    return l;
}

// Vorheizen der wartenden Düse, sobald die Zeit gekommen ist
void heatWaiting(Emitter& em, MultiState& m, double ahead) {
    while (m.nextHeat < m.heats.size() && em.time + ahead >= m.heats[m.nextHeat].at) {
        const auto& h = m.heats[m.nextHeat++];
        em.line("M632 S" + std::to_string(h.filament) + " W");
        em.line(heaterLine(m.set->list[h.filament].p, h.temp, "Multi extruder pre heating"));
        em.line("M633");
    }
}

// Abkühlen und Vorheizen wie PreCoolingInjector in Bambu Studio: so weit abkühlen,
// dass die Düse bis zum nächsten Einsatz wieder warm ist
void planHeating(MultiState& m, const std::vector<MultiState::Change>& ch, double coolRate, double heatRate,
                 double firstTemp, std::vector<std::pair<int, double>>& initial) {
    constexpr double room = 25;
    m.coolTo.assign(ch.size(), -1);
    auto schedule = [&](double from, double temp, int changeIdx) -> double {
        const auto& next = ch[changeIdx];
        const double target = std::max(room, next.tempTo - m.set->list[next.to].p.preheat_delta);
        const double gap = next.start - from;
        if (gap < 8) return -1; // lohnt nicht
        const double mid = std::max(room, (temp * heatRate + target * coolRate - gap * coolRate * heatRate) / (coolRate + heatRate));
        if (mid >= std::min(temp, target) - 2) return -1;
        const double at = next.start - (target - mid) / heatRate;
        m.heats.push_back({at, next.to, target});
        return std::max(room, std::floor(temp - (at - from) * coolRate));
    };
    for (size_t i = 0; i < ch.size(); ++i) {
        const int noz = m.nozzleOf(ch[i].from);
        if (noz == m.nozzleOf(ch[i].to)) continue;
        size_t j = i + 1;
        while (j < ch.size() && m.nozzleOf(ch[j].to) != noz) ++j;
        m.coolTo[i] = j < ch.size() ? schedule(ch[i].start, ch[i].tempFrom, static_cast<int>(j)) : room;
    }
    // Düse, die zu Beginn noch wartet (nach dem Start-G-Code warm)
    for (size_t i = 0; i < ch.size(); ++i) {
        if (m.nozzleOf(ch[i].to) == m.nozzleOf(0)) continue;
        initial.push_back({ch[i].to, schedule(0, firstTemp, static_cast<int>(i))});
        break;
    }
    std::sort(m.heats.begin(), m.heats.end(), [](const auto& a, const auto& b) { return a.at < b.at; });
}

std::string runTemplate(const std::string& tpl, const TemplateVars& vars, const char* what) {
    if (tpl.empty()) return {};
    std::string out, err;
    if (!expandTemplate(tpl, vars, out, err)) throw UserError(std::string(what) + ": " + err);
    return out;
}

std::string elementAt(const TemplateVars& v, const char* key, int i, const char* def) {
    const auto it = v.values.find(key);
    if (it == v.values.end() || it->second.empty()) return def;
    return it->second[static_cast<size_t>(i) < it->second.size() ? i : 0];
}

// Letzte Z-Höhe (absolut) in einem ausgewerteten G-Code-Abschnitt, sonst def
double lastZ(const std::string& g, double def) {
    double z = def;
    size_t p = 0;
    bool relative = false;
    while (p < g.size()) {
        size_t e = g.find('\n', p);
        if (e == std::string::npos) e = g.size();
        std::string l = g.substr(p, e - p);
        p = e + 1;
        l = l.substr(0, l.find(';'));
        const size_t b = l.find_first_not_of(" \t");
        if (b == std::string::npos) continue;
        l = l.substr(b);
        if (l.compare(0, 3, "G91") == 0) relative = true;
        else if (l.compare(0, 3, "G90") == 0) relative = false;
        const bool move = l.compare(0, 3, "G0 ") == 0 || l.compare(0, 3, "G1 ") == 0
                       || l.compare(0, 3, "G2 ") == 0 || l.compare(0, 3, "G3 ") == 0;
        const size_t zp = l.find('Z');
        if (!move || relative || zp == std::string::npos) continue;
        char* end = nullptr;
        const double v = std::strtod(l.c_str() + zp + 1, &end);
        if (end != l.c_str() + zp + 1) z = v;
    }
    return z;
}

// Enthält der Abschnitt den Werkzeugbefehl T<n>?
bool selectsTool(const std::string& g, int n) {
    size_t p = 0;
    while (p < g.size()) {
        size_t e = g.find('\n', p);
        if (e == std::string::npos) e = g.size();
        size_t b = p;
        while (b < e && (g[b] == ' ' || g[b] == '\t')) ++b;
        if (b + 1 < e && g[b] == 'T' && std::isdigit(static_cast<unsigned char>(g[b + 1]))
            && std::atoi(g.c_str() + b + 1) == n) return true;
        p = e + 1;
    }
    return false;
}

// Filamentwechsel nach dem Ablauf von GCode::set_extruder in Bambu Studio (ohne Reinigungsturm)
void changeFilament(Emitter& em, MultiState& m, int to, size_t li, const Layer& L, TemplateRun* tr) {
    const int from = m.current;
    const int n = static_cast<int>(m.set->list.size());
    const bool otherNozzle = m.nozzleOf(from) != m.nozzleOf(to);
    const double tStart = em.time;
    const sl_filament& a = m.set->list[from].p;
    const sl_filament& b = m.set->list[to].p;
    const sl_settings& sNew = m.settings[to];
    const double area = kPi * sNew.filament_diameter * sNew.filament_diameter / 4;

    em.retractForChange(a.retract_length_toolchange);
    em.moveZ(L.z + std::max(0.4, sNew.z_hop));

    double grab = 0;
    if (tr && tr->vars) grab = std::atof(elementAt(*tr->vars, "grab_length", 0, "0").c_str()) * area;
    // Gespült wird nur, was vorher in derselben Düse war
    const int before = m.loaded[m.nozzleOf(to)];
    const double volume = before < 0 || before == to ? 0.0
        : std::max(0.0, m.set->flush[static_cast<size_t>(before) * n + to] - grab);
    m.loaded[m.nozzleOf(to)] = to;
    const double length = volume / area;
    m.flushMM[to] += length;
    m.sequence.push_back(to);
    ++m.changes;
    if (m.countTime) em.time += (otherNozzle && (before < 0 || before == to) ? b.switch_time_s : b.change_time_s) + volume / std::max(1.0, b.max_volumetric_speed);

    if (m.record) m.record->push_back({tStart, em.time, from, to, m.tempOf(from, li), m.tempOf(to, li)});
    const size_t idx = static_cast<size_t>(m.changes - 1);
    if (otherNozzle && idx < m.coolTo.size() && m.coolTo[idx] > 0) {
        em.line("M400");
        em.line(heaterLine(a, m.coolTo[idx], "Multi extruder pre cooling"));
    }
    double z = L.z + 3.0;
    if (tr && tr->vars) {
        TemplateVars& v = *tr->vars;
        auto tempOf = [&](const sl_filament& f) { return li == 0 ? f.first_layer_nozzle_temp : f.nozzle_temp; };
        auto feed = [&](const sl_filament& f) {
            const int r = static_cast<int>(60.0 * f.max_volumetric_speed / area);
            return r == 0 ? 100 : r;
        };
        const std::string base = elementAt(v, "initial_nozzle_id", 0, "0");
        const std::string extFrom = otherNozzle || m.set->twoNozzles() ? std::to_string(a.nozzle) : base;
        const std::string extTo = otherNozzle || m.set->twoNozzles() ? std::to_string(b.nozzle) : base;
        auto setCurrent = [&](int f) {
            for (const char* k : {"current_extruder", "current_filament_id"}) v.set(k, f);
            v.set("retraction_distance_when_cut", elementAt(v, "retraction_distances_when_cut", f, "0"));
            v.set("long_retraction_when_cut", elementAt(v, "long_retractions_when_cut", f, "0"));
            v.set("retraction_distance_when_ec", elementAt(v, "retraction_distances_when_ec", f, "0"));
            v.set("long_retraction_when_ec", elementAt(v, "long_retractions_when_ec", f, "0"));
        };
        setCurrent(from);
        v.set("layer_num", static_cast<int>(li));
        em.raw(runTemplate(m.set->list[from].end, v, "Filament-End-G-Code"));

        for (const char* k : {"previous_extruder"}) v.set(k, from);
        for (const char* k : {"next_extruder", "next_filament_id"}) v.set(k, to);
        v.set("current_extruder_id", extFrom); v.set("next_extruder_id", extTo);
        v.set("current_nozzle_id", extFrom); v.set("next_nozzle_id", extTo);
        v.set("current_hotend", -1); v.set("next_hotend", -1);
        v.set("layer_z", L.z);
        v.set("max_layer_z", L.z);
        v.set("toolchange_count", m.changes);
        v.set("relative_e_axis", 1);
        v.set("fan_speed", 0);
        v.set("old_retract_length", m.settings[from].retract_length);
        v.set("new_retract_length", sNew.retract_length);
        v.set("old_retract_length_toolchange", a.retract_length_toolchange);
        v.set("new_retract_length_toolchange", b.retract_length_toolchange);
        v.set("new_extruder_retracted_length", a.retract_length_toolchange);
        v.set("old_filament_temp", tempOf(a));
        v.set("new_filament_temp", tempOf(b));
        v.set("old_filament_e_feedrate", feed(a));
        v.set("new_filament_e_feedrate", feed(b));
        v.set("x_after_toolchange", 0); v.set("y_after_toolchange", 0); v.set("z_after_toolchange", L.z);
        v.set("first_flush_volume", length / 2); v.set("second_flush_volume", length / 2);
        v.set("wipe_avoid_perimeter", 0); v.set("wipe_avoid_pos_x", 110);
        v.set("wipe_tower_center_pos_x", 0); v.set("wipe_tower_center_pos_y", 0);
        v.set("wipe_tower_center_pos_valid", 0);
        v.set("is_prime_tower_interface", 0);
        v.set("filament_tower_interface_purge_volume", 0);
        v.set("filament_tower_interface_print_temp", -1);
        if (!v.has("nozzle_volume_types"))
            v.setVec("nozzle_volume_types", std::vector<std::string>(
                std::max<size_t>(1, v.has("nozzle_diameter") ? v.values["nozzle_diameter"].size() : 1), "Standard"));
        // Bambu Studio vergleicht die Art des Z-Hubs als Zahl
        if (v.has("z_hop_types"))
            for (auto& t : v.values["z_hop_types"]) {
                if (t == "Auto Lift") t = "0";
                else if (t == "Normal Lift") t = "1";
                else if (t == "Slope Lift") t = "2";
                else if (t == "Spiral Lift") t = "3";
            }
        v.setVec("filament_cooling_before_tower", std::vector<std::string>(n, "0"));
        v.set("flush_length", length);
        // Spülen in höchstens vier gleichen Portionen zu etwa 135 mm³
        int parts = std::min(4, static_cast<int>(std::lround(volume / 135.0)));
        if (parts == 0 && volume > 0) parts = 1;
        for (int i = 0; i < 4; ++i)
            v.set("flush_length_" + std::to_string(i + 1), i < parts ? length / parts : 0.0);

        const std::string g = runTemplate(m.set->change, v, "Filamentwechsel-G-Code");
        if (!selectsTool(g, to)) throw UserError("Die Wechsel-Vorlage dieses Druckers enthält keinen Werkzeugbefehl.");
        em.raw(g);
        z = lastZ(g, L.z);
        setCurrent(to);
        em.line("G90");
        em.line("M83");
        em.line(b.nozzle_id >= 0 ? heaterLine(b, tempOf(b), nullptr) : "M104 S" + fmt("%.0f", tempOf(b)));
        v.set("current_extruder_id", extTo); v.set("current_nozzle_id", extTo);
        em.raw(runTemplate(m.set->list[to].start, v, "Filament-Start-G-Code"));
    }
    em.use(sNew);
    em.filament = static_cast<size_t>(to);
    em.afterChange(z, b.retract_length_toolchange);
    if (z < L.z + 0.4) em.moveZ(L.z + 3.0); // nie auf Druckhöhe über die Platte fahren
    m.current = to;
}

void emitLayers(Emitter& em, const std::vector<Layer>& layers, size_t from, size_t to,
                const sl_settings& base, const std::vector<double>* layerTimes, double totalTime,
                TemplateRun* tr, MultiState* multi) {
    double elapsed = 0;
    int lastFan = -1;
    // Werte des gerade geladenen Filaments
    const auto cur = [&]() -> const sl_settings& { return multi ? multi->settings[multi->current] : base; };
    for (size_t li = from; li < to && li < layers.size(); ++li) {
        const Layer& L = layers[li];
        const double tStart = em.time;
        em.line("; CHANGE_LAYER");
        em.line("; Z_HEIGHT: " + formatNumber(L.z));
        em.line("; LAYER_HEIGHT: " + formatNumber(L.h));
        em.line(";LAYER_CHANGE");
        em.line(";Z:" + fmt("%.3f", L.z));
        em.line(";HEIGHT:" + fmt("%.3f", L.h));
        em.retract();
        bool layerTemplate = false;
        if (tr && tr->ctx) {
            tr->vars->set("layer_num", static_cast<int>(li));
            tr->vars->set("layer_z", L.z);
            tr->vars->set("max_layer_z", L.z); // bisher höchste gedruckte Schicht
            if (!tr->ctx->layerChange.empty()) {
                em.raw(runTemplate(tr->ctx->layerChange, *tr->vars, "Schichtwechsel-G-Code"));
                layerTemplate = true;
            }
            if (!tr->ctx->timeLapse.empty()) {
                // Zeitraffer ist optional: Fehler hier verhindern den Druck nicht
                std::string out, err;
                if (expandTemplate(tr->ctx->timeLapse, *tr->vars, out, err)) em.raw(out);
            }
        }
        if (!layerTemplate) {
            em.line("M73 L" + std::to_string(li + 1));
            em.line("M991 S0 P" + std::to_string(li) + " ;notify layer change");
        }
        if (layerTimes) {
            const int pct = totalTime > 0 ? static_cast<int>(elapsed / totalTime * 100.0) : 0;
            const int rem = static_cast<int>(std::ceil((totalTime - elapsed) / 60.0));
            em.line("M73 P" + std::to_string(std::clamp(pct, 0, 100)) + " R" + std::to_string(std::max(0, rem)));
        }
        if (li == 1) {
            const sl_settings& s = cur();
            if (s.nozzle_temp != s.first_layer_nozzle_temp) em.line("M104 S" + fmt("%.0f", s.nozzle_temp));
            if (base.bed_temp != base.first_layer_bed_temp) em.line("M140 S" + fmt("%.0f", base.bed_temp));
        }
        const double lt = (layerTimes && li < layerTimes->size()) ? (*layerTimes)[li] : 0;
        const auto applyFan = [&](bool exposed = false) {
            int fan = fanForLayer(cur(), li, lt);
            if (exposed && cur().overhang_fan_speed >= 0 && static_cast<int>(li) >= cur().fan_start_layer)
                fan = std::max(fan, static_cast<int>(std::lround(std::min(1.0, cur().overhang_fan_speed) * 255)));
            if (fan == lastFan) return;
            em.line(fan > 0 ? "M106 S" + std::to_string(fan) : std::string("M106 S0"));
            lastFan = fan;
        };
        applyFan();

        em.moveZ(L.z);

        // Mindest-Schichtzeit: Extrusionsgeschwindigkeit verringern
        double slow = 1.0;
        const auto applySlow = [&] {
            const sl_settings& s = cur();
            slow = 1.0;
            if (!layerTimes || li >= layerTimes->size() || s.min_layer_time <= 0) return;
            const double t = (*layerTimes)[li];
            if (t > 0 && t < s.min_layer_time) slow = t / s.min_layer_time;
        };
        applySlow();

        int lastType = -1;
        for (const auto& tp : L.paths) {
            if (tp.pts.size() < 2) continue;
            if (multi && tp.filament != multi->current) {
                changeFilament(em, *multi, tp.filament, li, L, tr);
                lastFan = -1; lastType = -1;
                applyFan();
                applySlow();
            }
            const sl_settings& s = cur();
            const double widest = tp.width.empty() ? L.w : *std::max_element(tp.width.begin(), tp.width.end());
            const double ePerMM = (tp.type == SL_PATH_IRONING ? em.ePerMMIroning(L.h) : tp.thick ? em.ePerMMRound() : em.ePerMM(L.w, L.h))
                                * (tp.type == SL_PATH_BRIDGE && s.bridge_flow > 0 ? s.bridge_flow : 1.0);
            const double area = tp.thick ? kPi * s.nozzle_diameter * s.nozzle_diameter * 0.25 : widest * L.h;
            const auto eAt = [&](size_t k) { return tp.width.empty() ? ePerMM : em.ePerMM(tp.width[k], L.h); };
            const double volCap = s.max_volumetric_speed > 0 ? s.max_volumetric_speed / area : 1e9;
            double speed = (li == 0) ? std::min(s.speed_first_layer, nominalSpeed(tp.type, s))
                                     : nominalSpeed(tp.type, s);
            speed = std::min(speed, volCap);
            if (multi && multi->nextHeat < multi->heats.size()) {
                double len = 0;
                for (size_t k = 1; k < tp.pts.size(); ++k)
                    len += std::hypot(toMM(tp.pts[k].x - tp.pts[k - 1].x), toMM(tp.pts[k].y - tp.pts[k - 1].y));
                heatWaiting(em, *multi, len / std::max(1.0, speed));
            }
            const double full = speed;
            const auto slowed = [&](double v) {
                return slow < 1.0 ? std::max(std::min(v, s.min_print_speed), v * slow) : v;
            };
            speed = slowed(full);
            if (tp.type != lastType) {
                em.line(std::string("; FEATURE: ") + typeName(tp.type));
                em.line("; LINE_WIDTH: " + formatNumber(tp.thick ? s.nozzle_diameter : tp.width.empty() ? L.w : tp.width.front()));
                lastType = tp.type;
            }
            // Lüfter: Brücken und Wände ab dem eingestellten Überstand stärker kühlen
            const double fanFrom = s.overhang_fan_threshold;
            const auto exposed = [&](size_t k) {
                if (tp.type == SL_PATH_BRIDGE) return true;
                if (fanFrom <= 0 && tp.type == SL_PATH_OUTER_WALL) return true;
                return !tp.grade.empty() && gradeRatio(tp.grade[k]) > std::max(0.25, fanFrom);
            };
            if (tp.grade.empty()) applyFan(exposed(0));
            em.setAccel(travelAccel(li, s));
            em.travelTo(toMM(tp.pts[0].x), toMM(tp.pts[0].y), L.z);
            em.setAccel(featureAccel(tp.type, li, s));
            if (!tp.grade.empty()) {
                const size_t n = tp.pts.size();
                for (size_t k = 0; k < (tp.closed ? n : n - 1); ++k) {
                    const uint8_t g = tp.grade[k];
                    const int kind = g >= GRADE_AIR ? SL_PATH_OVERHANG : tp.type;
                    if (kind != lastType) {
                        em.line(std::string("; FEATURE: ") + typeName(kind));
                        em.line("; LINE_WIDTH: " + formatNumber(L.w));
                        lastType = kind;
                    }
                    applyFan(exposed(k));
                    const Point64& p = tp.pts[(k + 1) % n];
                    em.extrudeTo(toMM(p.x), toMM(p.y), eAt(k), slowed(overhangSpeed(g, full, s)));
                }
                continue;
            }
            for (size_t k = 1; k < tp.pts.size(); ++k)
                em.extrudeTo(toMM(tp.pts[k].x), toMM(tp.pts[k].y), eAt(k - 1), speed);
            if (tp.closed)
                em.extrudeTo(toMM(tp.pts[0].x), toMM(tp.pts[0].y), eAt(tp.pts.size() - 1), speed);
        }
        elapsed += em.time - tStart;
    }
}

// Freier Fahrweg nach vorne für den Wechsel bei P1/X1 (get_path_of_change_filament in Bambu Studio)
void setTravelPoints(TemplateVars& vars, const std::vector<Layer>& layers) {
    double pts[3][2] = {{54, 0}, {54, 0}, {54, 245}};
    auto readPoints = [&](const char* key) {
        std::vector<std::pair<double, double>> r;
        const auto it = vars.values.find(key);
        if (it == vars.values.end()) return r;
        for (const auto& t : it->second) {
            double x, y;
            if (std::sscanf(t.c_str(), "%lfx%lf", &x, &y) == 2) r.push_back({x, y});
        }
        return r;
    };
    const auto se = readPoints("start_end_points"), ex = readPoints("bed_exclude_area");
    if (se.size() == 2 && ex.size() == 4) {
        const double cutX = ex[2].first + 2, cutY = ex[2].second + 2;
        (void)cutX;
        const double startX = se[0].first, endX = se[1].first, endY = se[1].second;
        bool fromLeft = true;
        // belegte X-Bereiche aller Inseln
        std::vector<std::pair<double, double>> occ;
        for (const auto& L : layers)
            for (const auto& tp : L.paths) {
                if (tp.type != SL_PATH_OUTER_WALL && tp.type != SL_PATH_SUPPORT) continue;
                double x0 = 1e9, x1 = -1e9, y0 = 1e9;
                for (const auto& p : tp.pts) {
                    x0 = std::min(x0, toMM(p.x)); x1 = std::max(x1, toMM(p.x)); y0 = std::min(y0, toMM(p.y));
                }
                if (x0 < startX && y0 < cutY) fromLeft = false;
                occ.push_back({x0 - 2, x1 + 2});
            }
        std::sort(occ.begin(), occ.end());
        std::vector<std::pair<double, double>> merged;
        for (const auto& o : occ) {
            if (!merged.empty() && o.first <= merged.back().second) merged.back().second = std::max(merged.back().second, o.second);
            else merged.push_back(o);
        }
        std::vector<std::pair<double, double>> freeX;
        double at = 0;
        for (const auto& o : merged) { if (o.first > at) freeX.push_back({at, o.first}); at = o.second; }
        freeX.push_back({at, 255});
        double path = 255;
        for (const auto& f : freeX) {
            if (f.first > endX) {
                if (std::fabs(endX - path) >= f.first - endX) path = f.first;
                break;
            }
            if (f.second >= endX) { path = endX; break; }
            if (!fromLeft && f.second < startX) continue;
            path = f.second;
        }
        if (path < startX) {
            pts[0][0] = startX; pts[0][1] = cutY; pts[1][0] = path; pts[1][1] = cutY;
        } else {
            pts[0][0] = pts[1][0] = path; pts[0][1] = pts[1][1] = 0;
        }
        pts[2][0] = path; pts[2][1] = endY;
    }
    for (int i = 0; i < 3; ++i) {
        vars.set("travel_point_" + std::to_string(i + 1) + "_x", pts[i][0]);
        vars.set("travel_point_" + std::to_string(i + 1) + "_y", pts[i][1]);
    }
}

} // namespace

std::vector<std::pair<double, double>> contextPoints(const std::string& text, const char* key) {
    TemplateVars vars;
    vars.parse(text);
    std::vector<std::pair<double, double>> r;
    const auto it = vars.values.find(key);
    if (it == vars.values.end()) return r;
    for (const auto& t : it->second) {
        double x, y;
        if (std::sscanf(t.c_str(), "%lfx%lf", &x, &y) == 2) r.push_back({x, y});
    }
    return r;
}

std::string generateGcode(const std::vector<Layer>& layers, const sl_settings& s,
                          const std::string& startT, const std::string& endT, const GcodeContext& ctx,
                          const FilamentSet& filaments, GcodeStats& stats) {
    MultiState proto;
    const bool multi = filaments.multi();
    const size_t nf = multi ? filaments.list.size() : 1;
    if (multi) {
        if (filaments.change.empty()) throw UserError("Für diesen Drucker fehlt die Vorlage für den Filamentwechsel.");
        proto.set = &filaments;
        for (const auto& f : filaments.list) {
            sl_settings x = s;
            x.nozzle_temp = f.p.nozzle_temp; x.first_layer_nozzle_temp = f.p.first_layer_nozzle_temp;
            x.filament_density = f.p.density; x.max_volumetric_speed = f.p.max_volumetric_speed;
            x.flow_ratio = f.p.flow_ratio;
            x.fan_start_layer = f.p.fan_start_layer; x.fan_speed = f.p.fan_speed;
            x.fan_min_speed = f.p.fan_min_speed; x.fan_cooling_layer_time = f.p.fan_cooling_layer_time;
            x.min_layer_time = f.p.min_layer_time; x.min_print_speed = f.p.min_print_speed;
            if (f.hasSettings) x = f.s;
            proto.settings.push_back(x);
        }
        proto.flushMM.assign(nf, 0.0);
        int nozzles = 1;
        for (const auto& f : filaments.list) nozzles = std::max(nozzles, f.p.nozzle + 1);
        proto.loaded.assign(nozzles, -1);
        proto.loaded[filaments.list[0].p.nozzle] = 0;
    }
    // Durchlauf 1: Zeit je Schicht bei Nenngeschwindigkeit
    std::vector<double> layerTimes(layers.size(), 0.0);
    for (size_t li = 0; li < layers.size(); ++li) {
        Emitter dry(s, true);
        MultiState m = proto;
        m.countTime = false; // Wechselzeiten zählen nicht als Abkühlzeit
        emitLayers(dry, layers, li, li + 1, s, nullptr, 0, nullptr, multi ? &m : nullptr);
        layerTimes[li] = dry.time;
    }

    // Durchlauf 2: mit Verlangsamung, Gesamtzeit
    double total = 0;
    std::vector<MultiState::Change> recorded;
    {
        Emitter dry(s, true);
        MultiState m = proto;
        m.record = &recorded;
        if (multi) dry.use(m.settings[0]);
        emitLayers(dry, layers, 0, layers.size(), s, &layerTimes, 0, nullptr, multi ? &m : nullptr);
        total = dry.time;
    }

    const double maxZ = layers.empty() ? 0 : layers.back().z;

    // Bereich der ersten Schicht (Bettnivellierung nur dort)
    double fx0 = 1e9, fy0 = 1e9, fx1 = -1e9, fy1 = -1e9;
    if (!layers.empty())
        for (const auto& tp : layers[0].paths)
            for (const auto& p : tp.pts) {
                fx0 = std::min(fx0, toMM(p.x)); fy0 = std::min(fy0, toMM(p.y));
                fx1 = std::max(fx1, toMM(p.x)); fy1 = std::max(fy1, toMM(p.y));
            }
    if (fx0 > fx1) { fx0 = fy0 = 0; fx1 = fy1 = 1; }
    // Mitte der Objekte ohne Reinigungsturm
    double cx0 = 1e9, cy0 = 1e9, cx1 = -1e9, cy1 = -1e9;
    if (!layers.empty())
        for (const auto& tp : layers[0].paths)
            if (tp.type != SL_PATH_PRIME_TOWER)
                for (const auto& p : tp.pts) {
                    cx0 = std::min(cx0, toMM(p.x)); cy0 = std::min(cy0, toMM(p.y));
                    cx1 = std::max(cx1, toMM(p.x)); cy1 = std::max(cy1, toMM(p.y));
                }
    if (cx0 > cx1) { cx0 = fx0; cx1 = fx1; cy0 = fy0; cy1 = fy1; }

    // Variablen: vom Drucker-/Filamentprofil (aus der App) plus Werte dieses Slice-Vorgangs
    TemplateVars vars;
    vars.parse(ctx.vars);
    vars.setVec("first_layer_print_min", {formatNumber(fx0), formatNumber(fy0)});
    vars.setVec("first_layer_print_max", {formatNumber(fx1), formatNumber(fy1)});
    vars.setVec("first_layer_print_size", {formatNumber(fx1 - fx0), formatNumber(fy1 - fy0)});
    vars.setVec("first_layer_center_no_wipe_tower", {formatNumber((cx0 + cx1) / 2), formatNumber((cy0 + cy1) / 2)});
    vars.set("max_layer_z", maxZ);
    vars.set("max_print_z", maxZ);
    vars.set("total_layer_count", static_cast<int>(layers.size()));
    vars.set("layer_num", 0);
    vars.set("layer_z", layers.empty() ? 0.0 : layers[0].z);
    if (!vars.has("layer_height")) vars.set("layer_height", s.layer_height);
    // Platzhalter früherer Versionen
    vars.set("nozzle_temp", s.nozzle_temp);
    vars.set("first_layer_nozzle_temp", s.first_layer_nozzle_temp);
    vars.set("bed_temp", s.bed_temp);
    vars.set("first_layer_bed_temp", s.first_layer_bed_temp);
    vars.set("bed_size_x", s.bed_size_x);
    vars.set("bed_size_y", s.bed_size_y);
    vars.set("safe_z", std::min(s.max_height, maxZ + 10.0));
    vars.set("total_layers", static_cast<int>(layers.size()));
    vars.set("print_minutes", static_cast<int>(std::ceil(total / 60.0)));
    if (!vars.has("bed_temperature_initial_layer_single")) vars.set("bed_temperature_initial_layer_single", s.first_layer_bed_temp);
    if (!vars.has("nozzle_temperature_initial_layer")) vars.set("nozzle_temperature_initial_layer", s.first_layer_nozzle_temp);
    if (!vars.has("nozzle_temperature")) vars.set("nozzle_temperature", s.nozzle_temp);
    if (!vars.has("bed_temperature")) vars.set("bed_temperature", s.bed_temp);
    if (!vars.has("bed_temperature_initial_layer")) vars.set("bed_temperature_initial_layer", s.first_layer_bed_temp);
    if (!vars.has("filament_type")) vars.set("filament_type", std::string(s.filament_type[0] ? s.filament_type : "PLA"));

    if (multi) {
        setTravelPoints(vars, layers);
        vars.set("enable_prime_tower", filaments.tower ? 1 : 0);
    }

    const std::string startG = runTemplate(startT, vars, "Start-G-Code");
    const std::string filStart = runTemplate(ctx.filamentStart, vars, "Filament-Start-G-Code");

    Emitter em(s, false);
    em.out.reserve(layers.size() * 64 * 1024);
    em.line("M73 P0 R" + std::to_string(static_cast<int>(std::ceil(total / 60.0))));
    em.raw(ctx.machineLimits);
    em.line("M106 S0");
    em.line("M106 P2 S0");
    em.line("; FEATURE: Custom");
    em.raw(startG);
    em.line("; MACHINE_START_GCODE_END");
    em.raw(filStart);
    em.line("G90");
    em.line("G21");
    em.line("M83 ; use relative distances for extrusion");
    if (ctx.spaghettiDetector) em.line("M981 S1 P20000 ;open spaghetti detector");
    em.resetFeed();
    // Position nach dem Start-G-Code unbekannt: erste Bewegung immer ausführen
    em.setPos(-1000, -1000, -1);
    TemplateRun tr{&ctx, &vars};
    MultiState state = proto;
    if (multi) {
        em.use(state.settings[0]);
        if (filaments.twoNozzles()) {
            const double cool = std::max(0.5, std::atof(elementAt(vars, "hotend_cooling_rate", 0, "2").c_str()));
            const double heat = std::max(0.5, std::atof(elementAt(vars, "hotend_heating_rate", 0, "1.5").c_str()));
            std::vector<std::pair<int, double>> initial;
            planHeating(state, recorded, cool, heat, state.tempOf(0, 0), initial);
            for (const auto& i : initial)
                if (i.second > 0) {
                    em.line("M400");
                    em.line(heaterLine(filaments.list[i.first].p, i.second, "Multi extruder pre cooling"));
                }
        }
    }
    emitLayers(em, layers, 0, layers.size(), s, &layerTimes, total, &tr, multi ? &state : nullptr);
    vars.set("max_layer_z", maxZ);
    em.retract();
    em.line("M106 S0");
    em.line("M106 P2 S0");
    if (ctx.spaghettiDetector) em.line("M981 S0 P20000 ; close spaghetti detector");
    em.line("; FEATURE: Custom");
    em.line("; MACHINE_END_GCODE_START");
    em.line("; filament end gcode ");
    vars.set("layer_num", static_cast<int>(layers.size()));
    em.raw(runTemplate(multi ? filaments.list[state.current].end : ctx.filamentEnd, vars, "Filament-End-G-Code"));
    const std::string endG = runTemplate(endT, vars, "End-G-Code");
    em.raw(endG);
    if (endG.find("M73 P100") == std::string::npos) em.line("M73 P100 R0");

    stats.time_s = em.time;
    stats.filament_mm = em.eTotal;
    stats.usedMM.assign(nf, 0.0);
    stats.flushMM.assign(nf, 0.0);
    stats.sequence = multi ? state.sequence : std::vector<int>{0};
    if (multi) {
        for (size_t f = 0; f < nf; ++f) {
            stats.flushMM[f] = state.flushMM[f];
            stats.usedMM[f] = state.flushMM[f] + (f < em.eByFilament.size() ? em.eByFilament[f] : 0);
        }
        stats.filament_mm = 0;
        for (double u : stats.usedMM) stats.filament_mm += u;
    } else {
        stats.usedMM[0] = em.eTotal;
    }

    // Sicherheitsnetz: nichts Unaufgelöstes an den Drucker schicken
    for (const std::string* part : {&startG, &endG}) {
        if (part->find("{if") != std::string::npos || part->find("{endif") != std::string::npos)
            throw UserError("Im G-Code sind unaufgelöste Bedingungen übrig geblieben.");
    }

    const int hh = static_cast<int>(em.time) / 3600;
    const int mm = (static_cast<int>(em.time) % 3600) / 60;
    const int ss = static_cast<int>(em.time) % 60;
    const double perMM = kPi * (s.filament_diameter / 2) * (s.filament_diameter / 2) / 1000.0;
    std::string lens, vols, weights, dens, dias, ids;
    for (size_t f = 0; f < nf; ++f) {
        const double d = multi ? filaments.list[f].p.density : s.filament_density;
        const double mmUsed = stats.usedMM[f];
        const std::string sep = f ? "," : "";
        lens += sep + fmt("%.2f", mmUsed); vols += sep + fmt("%.2f", mmUsed * perMM);
        weights += sep + fmt("%.2f", mmUsed * perMM * d);
        dens += sep + fmt("%.2f", d); dias += sep + fmt("%.2f", s.filament_diameter);
        ids += sep + std::to_string(f + 1);
    }
    char head[2048];
    std::snprintf(head, sizeof head,
                  "; HEADER_BLOCK_START\n"
                  "; generated by Lamina (iPad)\n"
                  "; model printing time: %dh %dm %ds; total estimated time: %dh %dm %ds\n"
                  "; total layer number: %zu\n"
                  "; total filament length [mm] : %s\n"
                  "; total filament volume [cm^3] : %s\n"
                  "; total filament weight [g] : %s\n"
                  "; filament_density: %s\n"
                  "; filament_diameter: %s\n"
                  "; max_z_height: %.2f\n"
                  "; filament: %s\n"
                  "; HEADER_BLOCK_END\n\n",
                  hh, mm, ss, hh, mm, ss, layers.size(), lens.c_str(), vols.c_str(),
                  weights.c_str(), dens.c_str(), dias.c_str(), maxZ, ids.c_str());
    std::string cfg = "; CONFIG_BLOCK_START\n";
    for (const char* k : {"printer_model", "printer_settings_id", "print_settings_id", "filament_settings_id",
                          "nozzle_diameter", "filament_type", "layer_height", "curr_bed_type"}) {
        auto it = vars.values.find(k);
        if (it == vars.values.end()) continue;
        std::string v;
        for (size_t i = 0; i < it->second.size(); ++i) v += (i ? "," : "") + it->second[i];
        cfg += std::string("; ") + k + " = " + v + "\n";
    }
    cfg += "; CONFIG_BLOCK_END\n\n; EXECUTABLE_BLOCK_START\n";
    return std::string(head) + cfg + em.out + "; EXECUTABLE_BLOCK_END\n";
}

} // namespace sw
