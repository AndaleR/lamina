// Lamina – G-Code-Erzeugung mit Zeitschätzung, Mindest-Schichtzeit und Fortschritt (M73)
#include "engine.hpp"
#include "templ.hpp"

#include <cstdio>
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
    Emitter(const sl_settings& s, bool dry) : s_(s), dry_(dry) {
        const double r = s.filament_diameter * 0.5;
        filamentArea_ = kPi * r * r;
    }

    std::string out;
    double time = 0;       // s
    double eTotal = 0;     // mm Filament

    void line(const std::string& l) { if (!dry_) { out += l; out += '\n'; } }
    void raw(const std::string& text) {
        if (dry_ || text.empty()) return;
        out += text;
        if (text.back() != '\n') out += '\n';
    }

    void setPos(double x, double y, double z) { x_ = x; y_ = y; z_ = z; }

    void retract() {
        if (retracted_ || s_.retract_length <= 0) return;
        double done = 0;
        const double wipe = s_.wipe_distance;
        if (wipe > 0 && trail_.size() >= 2) {
            // Wischen: auf der letzten Linie zurückfahren und dabei zurückziehen (wie Bambu Studio)
            const double wipeSpeed = std::max(20.0, std::min(s_.speed_outer_wall, 105.0));
            const double eWipe = s_.retract_length * 0.95;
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
        const double rest = s_.retract_length - done;
        if (rest > 1e-4) {
            line("G1 E" + fmt("%.3f", -rest) + " F" + fmt("%.0f", s_.retract_speed * 60));
            time += rest / std::max(1.0, s_.retract_speed);
        }
        retracted_ = true;
        trail_.clear();
    }
    void unretract() {
        if (!retracted_) return;
        line("G1 E" + fmt("%.3f", s_.retract_length) + " F" + fmt("%.0f", s_.retract_speed * 60));
        time += s_.retract_length / std::max(1.0, s_.retract_speed);
        retracted_ = false;
    }

    void moveZ(double z) {
        if (std::fabs(z - z_) < 1e-6) return;
        line("G1 Z" + fmt("%.3f", z) + " F" + fmt("%.0f", kZSpeed * 60));
        time += std::fabs(z - z_) / kZSpeed;
        z_ = z;
    }

    void travelTo(double x, double y, double layerZ) {
        const double d = std::hypot(x - x_, y - y_);
        if (d < 0.001) return;
        const bool longTravel = d > s_.retract_min_travel;
        if (longTravel) {
            retract();
            if (s_.z_hop > 0) moveZ(layerZ + s_.z_hop);
        }
        trail_.clear();
        line("G0 X" + fmt("%.3f", x) + " Y" + fmt("%.3f", y) + " F" + fmt("%.0f", s_.speed_travel * 60));
        time += d / std::max(1.0, s_.speed_travel);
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
        return area / filamentArea_ * s_.flow_ratio;
    }

private:
    static constexpr double kZSpeed = 12.0; // mm/s
    const sl_settings& s_;
    bool dry_;
    double filamentArea_ = 1;
    double x_ = 0, y_ = 0, z_ = 0, f_ = -1, accel_ = -1;
    bool retracted_ = false;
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
        default: return s.speed_inner_wall;
    }
}

// Beschleunigung je Linientyp (0 in Teilwerten = Standardwert)
double featureAccel(int type, size_t li, const sl_settings& s) {
    if (li == 0 && s.accel_first_layer > 0) return s.accel_first_layer;
    auto or_ = [&](double v) { return v > 0 ? v : s.accel_default; };
    switch (type) {
        case SL_PATH_OUTER_WALL: return or_(s.accel_outer_wall);
        case SL_PATH_INNER_WALL: return or_(s.accel_inner_wall);
        case SL_PATH_SPARSE_INFILL: return or_(s.accel_sparse_infill);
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

std::string runTemplate(const std::string& tpl, const TemplateVars& vars, const char* what) {
    if (tpl.empty()) return {};
    std::string out, err;
    if (!expandTemplate(tpl, vars, out, err)) throw UserError(std::string(what) + ": " + err);
    return out;
}

void emitLayers(Emitter& em, const std::vector<Layer>& layers, size_t from, size_t to,
                const sl_settings& s, const std::vector<double>* layerTimes, double totalTime,
                TemplateRun* tr) {
    double elapsed = 0;
    int lastFan = -1;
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
            if (s.nozzle_temp != s.first_layer_nozzle_temp) em.line("M104 S" + fmt("%.0f", s.nozzle_temp));
            if (s.bed_temp != s.first_layer_bed_temp) em.line("M140 S" + fmt("%.0f", s.bed_temp));
        }
        const double lt = (layerTimes && li < layerTimes->size()) ? (*layerTimes)[li] : 0;
        const int fan = fanForLayer(s, li, lt);
        if (fan != lastFan) {
            em.line(fan > 0 ? "M106 S" + std::to_string(fan) : std::string("M106 S0"));
            lastFan = fan;
        }

        em.moveZ(L.z);

        // Mindest-Schichtzeit: Extrusionsgeschwindigkeit verringern
        double slow = 1.0;
        if (layerTimes && li < layerTimes->size() && s.min_layer_time > 0) {
            const double t = (*layerTimes)[li];
            if (t > 0 && t < s.min_layer_time) slow = t / s.min_layer_time;
        }

        const double ePerMM = em.ePerMM(L.w, L.h);
        const double volCap = s.max_volumetric_speed > 0 ? s.max_volumetric_speed / (L.w * L.h) : 1e9;
        int lastType = -1;
        for (const auto& tp : L.paths) {
            if (tp.pts.size() < 2) continue;
            double speed = (li == 0) ? std::min(s.speed_first_layer, nominalSpeed(tp.type, s))
                                     : nominalSpeed(tp.type, s);
            speed = std::min(speed, volCap);
            if (slow < 1.0) speed = std::max(std::min(speed, s.min_print_speed), speed * slow);
            if (tp.type != lastType) {
                em.line(std::string("; FEATURE: ") + typeName(tp.type));
                em.line("; LINE_WIDTH: " + formatNumber(L.w));
                lastType = tp.type;
            }
            em.setAccel(travelAccel(li, s));
            em.travelTo(toMM(tp.pts[0].x), toMM(tp.pts[0].y), L.z);
            em.setAccel(featureAccel(tp.type, li, s));
            for (size_t k = 1; k < tp.pts.size(); ++k)
                em.extrudeTo(toMM(tp.pts[k].x), toMM(tp.pts[k].y), ePerMM, speed);
            if (tp.closed)
                em.extrudeTo(toMM(tp.pts[0].x), toMM(tp.pts[0].y), ePerMM, speed);
        }
        elapsed += em.time - tStart;
    }
}

} // namespace

std::string generateGcode(const std::vector<Layer>& layers, const sl_settings& s,
                          const std::string& startT, const std::string& endT, const GcodeContext& ctx,
                          GcodeStats& stats) {
    // Durchlauf 1: Zeit je Schicht bei Nenngeschwindigkeit
    std::vector<double> layerTimes(layers.size(), 0.0);
    for (size_t li = 0; li < layers.size(); ++li) {
        Emitter dry(s, true);
        emitLayers(dry, layers, li, li + 1, s, nullptr, 0, nullptr);
        layerTimes[li] = dry.time;
    }

    // Durchlauf 2: mit Verlangsamung, Gesamtzeit
    double total = 0;
    {
        Emitter dry(s, true);
        emitLayers(dry, layers, 0, layers.size(), s, &layerTimes, 0, nullptr);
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

    // Variablen: vom Drucker-/Filamentprofil (aus der App) plus Werte dieses Slice-Vorgangs
    TemplateVars vars;
    vars.parse(ctx.vars);
    vars.setVec("first_layer_print_min", {formatNumber(fx0), formatNumber(fy0)});
    vars.setVec("first_layer_print_max", {formatNumber(fx1), formatNumber(fy1)});
    vars.setVec("first_layer_print_size", {formatNumber(fx1 - fx0), formatNumber(fy1 - fy0)});
    vars.setVec("first_layer_center_no_wipe_tower", {formatNumber((fx0 + fx1) / 2), formatNumber((fy0 + fy1) / 2)});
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
    em.line("; filament start gcode");
    em.raw(filStart);
    em.line("G90");
    em.line("G21");
    em.line("M83 ; use relative distances for extrusion");
    if (ctx.spaghettiDetector) em.line("M981 S1 P20000 ;open spaghetti detector");
    em.resetFeed();
    // Position nach dem Start-G-Code unbekannt: erste Bewegung immer ausführen
    em.setPos(-1000, -1000, -1);
    TemplateRun tr{&ctx, &vars};
    emitLayers(em, layers, 0, layers.size(), s, &layerTimes, total, &tr);
    em.retract();
    em.line("M106 S0");
    em.line("M106 P2 S0");
    if (ctx.spaghettiDetector) em.line("M981 S0 P20000 ; close spaghetti detector");
    em.line("; FEATURE: Custom");
    em.line("; MACHINE_END_GCODE_START");
    em.line("; filament end gcode ");
    vars.set("layer_num", static_cast<int>(layers.size()));
    em.raw(runTemplate(ctx.filamentEnd, vars, "Filament-End-G-Code"));
    const std::string endG = runTemplate(endT, vars, "End-G-Code");
    em.raw(endG);
    if (endG.find("M73 P100") == std::string::npos) em.line("M73 P100 R0");

    stats.time_s = em.time;
    stats.filament_mm = em.eTotal;

    // Sicherheitsnetz: nichts Unaufgelöstes an den Drucker schicken
    for (const std::string* part : {&startG, &endG}) {
        if (part->find("{if") != std::string::npos || part->find("{endif") != std::string::npos)
            throw UserError("Im G-Code sind unaufgelöste Bedingungen übrig geblieben.");
    }

    const int hh = static_cast<int>(em.time) / 3600;
    const int mm = (static_cast<int>(em.time) % 3600) / 60;
    const int ss = static_cast<int>(em.time) % 60;
    const double vol = em.eTotal * kPi * (s.filament_diameter / 2) * (s.filament_diameter / 2) / 1000.0;
    char head[768];
    std::snprintf(head, sizeof head,
                  "; HEADER_BLOCK_START\n"
                  "; generated by Lamina (iPad)\n"
                  "; model printing time: %dh %dm %ds; total estimated time: %dh %dm %ds\n"
                  "; total layer number: %zu\n"
                  "; total filament length [mm] : %.2f\n"
                  "; total filament volume [cm^3] : %.2f\n"
                  "; total filament weight [g] : %.2f\n"
                  "; filament_density: %.2f\n"
                  "; filament_diameter: %.2f\n"
                  "; max_z_height: %.2f\n"
                  "; filament: 1\n"
                  "; HEADER_BLOCK_END\n\n",
                  hh, mm, ss, hh, mm, ss, layers.size(), em.eTotal, vol,
                  vol * s.filament_density, s.filament_density, s.filament_diameter, maxZ);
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
