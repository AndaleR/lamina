// Lamina – 3MF-Import (ZIP + XML), inkl. Bambu-Studio-Projekte mit Unterdateien und mehreren Platten
#include "engine.hpp"

#include <zlib.h>

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string_view>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

// ------------------------------------------------------------------ ZIP

struct ZipEntry {
    std::string name;
    uint16_t method = 0;
    uint32_t compSize = 0, size = 0, localOffset = 0;
};

uint16_t rd16(const uint8_t* p) { return static_cast<uint16_t>(p[0] | (p[1] << 8)); }
uint32_t rd32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

class Zip {
public:
    Zip(const uint8_t* d, size_t n) : d_(d), n_(n) {}

    bool open(std::string& err) {
        if (n_ < 22) { err = "Datei ist kein gültiges 3MF (zu klein)."; return false; }
        // End of Central Directory suchen (max. 64 KB Kommentar)
        size_t eocd = std::string::npos;
        const size_t lo = n_ > 22 + 65535 ? n_ - 22 - 65535 : 0;
        for (size_t i = n_ - 22 + 1; i-- > lo;) {
            if (rd32(d_ + i) == 0x06054b50) { eocd = i; break; }
        }
        if (eocd == std::string::npos) { err = "Datei ist kein ZIP-Archiv – also kein 3MF."; return false; }
        const uint16_t count = rd16(d_ + eocd + 10);
        const uint32_t cdOffset = rd32(d_ + eocd + 16);
        if (cdOffset == 0xFFFFFFFF) { err = "ZIP64-Archive werden nicht unterstützt."; return false; }
        size_t p = cdOffset;
        for (uint16_t i = 0; i < count; ++i) {
            if (p + 46 > n_ || rd32(d_ + p) != 0x02014b50) { err = "Beschädigtes ZIP-Verzeichnis."; return false; }
            ZipEntry e;
            e.method = rd16(d_ + p + 10);
            e.compSize = rd32(d_ + p + 20);
            e.size = rd32(d_ + p + 24);
            const uint16_t nl = rd16(d_ + p + 28), xl = rd16(d_ + p + 30), cl = rd16(d_ + p + 32);
            e.localOffset = rd32(d_ + p + 42);
            if (p + 46 + nl > n_) { err = "Beschädigtes ZIP-Verzeichnis."; return false; }
            e.name.assign(reinterpret_cast<const char*>(d_ + p + 46), nl);
            entries_[normalize(e.name)] = e;
            p += 46 + nl + xl + cl;
        }
        return true;
    }

    static std::string normalize(std::string s) {
        for (auto& c : s) if (c == '\\') c = '/';
        if (!s.empty() && s[0] == '/') s.erase(0, 1);
        std::string lower = s;
        for (auto& c : lower) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        return lower;
    }

    bool has(const std::string& name) const { return entries_.count(normalize(name)) > 0; }

    std::vector<std::string> names() const {
        std::vector<std::string> v;
        for (const auto& kv : entries_) v.push_back(kv.second.name);
        return v;
    }

    bool read(const std::string& name, std::string& out, std::string& err) const {
        auto it = entries_.find(normalize(name));
        if (it == entries_.end()) { err = "Datei im 3MF fehlt: " + name; return false; }
        const ZipEntry& e = it->second;
        const size_t lp = e.localOffset;
        if (lp + 30 > n_ || rd32(d_ + lp) != 0x04034b50) { err = "Beschädigter ZIP-Eintrag."; return false; }
        const size_t start = lp + 30 + rd16(d_ + lp + 26) + rd16(d_ + lp + 28);
        if (start + e.compSize > n_) { err = "Beschädigter ZIP-Eintrag."; return false; }
        if (e.method == 0) {
            out.assign(reinterpret_cast<const char*>(d_ + start), e.compSize);
            return true;
        }
        if (e.method != 8) { err = "Nicht unterstützte ZIP-Kompression."; return false; }
        out.resize(e.size);
        z_stream zs;
        std::memset(&zs, 0, sizeof zs);
        if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) { err = "Entpacken fehlgeschlagen."; return false; }
        zs.next_in = const_cast<Bytef*>(d_ + start);
        zs.avail_in = e.compSize;
        zs.next_out = reinterpret_cast<Bytef*>(&out[0]);
        zs.avail_out = e.size;
        const int r = inflate(&zs, Z_FINISH);
        inflateEnd(&zs);
        if (r != Z_STREAM_END) { err = "Entpacken fehlgeschlagen (" + name + ")."; return false; }
        out.resize(zs.total_out);
        return true;
    }

private:
    const uint8_t* d_;
    size_t n_;
    std::unordered_map<std::string, ZipEntry> entries_;
};

// ------------------------------------------------------------------ Mini-XML

struct Tag {
    std::string_view name;   // ohne Namespace-Präfix
    std::vector<std::pair<std::string_view, std::string_view>> attrs;
    bool closing = false;    // </name>
    bool selfClosing = false;

    std::string_view attr(std::string_view key) const {
        for (const auto& a : attrs) {
            std::string_view k = a.first;
            const size_t colon = k.find(':');
            if (k == key || (colon != std::string_view::npos && k.substr(colon + 1) == key)) return a.second;
        }
        return {};
    }
};

std::string_view localName(std::string_view n) {
    const size_t c = n.find(':');
    return c == std::string_view::npos ? n : n.substr(c + 1);
}

// Liefert das nächste Element-Tag ab pos; false am Ende
bool nextTag(std::string_view s, size_t& pos, Tag& t) {
    while (true) {
        const size_t lt = s.find('<', pos);
        if (lt == std::string_view::npos) return false;
        if (s.compare(lt, 4, "<!--") == 0) {
            const size_t e = s.find("-->", lt);
            pos = e == std::string_view::npos ? s.size() : e + 3;
            continue;
        }
        if (lt + 1 < s.size() && (s[lt + 1] == '?' || s[lt + 1] == '!')) {
            const size_t e = s.find('>', lt);
            pos = e == std::string_view::npos ? s.size() : e + 1;
            continue;
        }
        size_t p = lt + 1;
        t.attrs.clear();
        t.closing = false;
        t.selfClosing = false;
        if (p < s.size() && s[p] == '/') { t.closing = true; ++p; }
        const size_t ns = p;
        while (p < s.size() && !std::isspace(static_cast<unsigned char>(s[p])) && s[p] != '>' && s[p] != '/') ++p;
        t.name = localName(s.substr(ns, p - ns));
        while (p < s.size()) {
            while (p < s.size() && std::isspace(static_cast<unsigned char>(s[p]))) ++p;
            if (p >= s.size()) break;
            if (s[p] == '>') { ++p; break; }
            if (s[p] == '/') { t.selfClosing = true; ++p; continue; }
            const size_t ks = p;
            while (p < s.size() && s[p] != '=' && s[p] != '>' && !std::isspace(static_cast<unsigned char>(s[p]))) ++p;
            std::string_view key = s.substr(ks, p - ks);
            while (p < s.size() && s[p] != '"' && s[p] != '\'' && s[p] != '>') ++p;
            if (p >= s.size() || s[p] == '>') continue;
            const char q = s[p++];
            const size_t vs = p;
            while (p < s.size() && s[p] != q) ++p;
            t.attrs.emplace_back(key, s.substr(vs, p - vs));
            if (p < s.size()) ++p;
        }
        pos = p;
        return true;
    }
}

double num(std::string_view v) {
    if (v.empty()) return 0;
    std::string tmp(v);
    return std::strtod(tmp.c_str(), nullptr);
}

long inum(std::string_view v) {
    if (v.empty()) return -1;
    std::string tmp(v);
    return std::strtol(tmp.c_str(), nullptr, 10);
}

std::string unescape(std::string_view v) {
    std::string s(v);
    const std::pair<const char*, const char*> rep[] = {
        {"&lt;", "<"}, {"&gt;", ">"}, {"&quot;", "\""}, {"&apos;", "'"}, {"&amp;", "&"}};
    for (const auto& r : rep) {
        size_t p = 0;
        while ((p = s.find(r.first, p)) != std::string::npos) { s.replace(p, std::strlen(r.first), r.second); p += 1; }
    }
    return s;
}

// 3MF-Matrix (Zeilenvektor-Konvention): p' = p · M, M als 4x3
struct Affine {
    double m[12] = {1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0};
    static Affine parse(std::string_view v) {
        Affine a;
        if (v.empty()) return a;
        std::string tmp(v);
        const char* c = tmp.c_str();
        char* end = nullptr;
        for (int i = 0; i < 12; ++i) {
            a.m[i] = std::strtod(c, &end);
            if (end == c) return Affine();
            c = end;
        }
        return a;
    }
    // erst this, dann o
    Affine then(const Affine& o) const {
        Affine r;
        for (int row = 0; row < 4; ++row)
            for (int col = 0; col < 3; ++col) {
                double v = 0;
                for (int k = 0; k < 3; ++k) v += (row < 3 ? m[row * 3 + k] : m[9 + k]) * o.m[k * 3 + col];
                if (row == 3) v += o.m[9 + col];
                r.m[row * 3 + col] = v;
            }
        return r;
    }
    void apply(double x, double y, double z, float out[3]) const {
        out[0] = static_cast<float>(x * m[0] + y * m[3] + z * m[6] + m[9]);
        out[1] = static_cast<float>(x * m[1] + y * m[4] + z * m[7] + m[10]);
        out[2] = static_cast<float>(x * m[2] + y * m[5] + z * m[8] + m[11]);
    }
};

struct Component {
    std::string path;
    long objectId = -1;
    Affine transform;
};

struct Object3mf {
    std::vector<double> v;
    std::vector<uint32_t> tri;
    std::vector<std::pair<uint32_t, std::string>> paint; // Dreieck → Bemalung (Bambu Studio, OrcaSlicer, PrusaSlicer)
    std::vector<std::pair<uint32_t, uint32_t>> triColor; // Dreieck → Farbe aus dem Materialteil des 3MF-Standards
    uint32_t color = 0;                                   // desgleichen fürs ganze Objekt, 0 = keine
    std::vector<Component> comps;
    bool hasMesh = false;
    std::string name;
};

struct BuildItem {
    long objectId = -1;
    Affine transform;
};

struct ModelFile {
    std::map<long, Object3mf> objects;
    std::vector<BuildItem> build;
    std::map<long, std::vector<uint32_t>> colorGroups; // 0xFFRRGGBB
    double unit = 1.0;
};

double unitScale(std::string_view u) {
    if (u == "micron") return 0.001;
    if (u == "centimeter") return 10.0;
    if (u == "inch") return 25.4;
    if (u == "foot") return 304.8;
    if (u == "meter") return 1000.0;
    return 1.0;
}

// „#RRGGBB“ oder „#RRGGBBAA“ → 0xFFRRGGBB, 0 = keine Farbe
uint32_t parseColor(std::string_view v) {
    if (v.size() < 7 || v[0] != '#') return 0;
    const std::string h(v.substr(1, 6));
    char* end = nullptr;
    const unsigned long c = std::strtoul(h.c_str(), &end, 16);
    return end && *end == 0 ? 0xFF000000u | static_cast<uint32_t>(c) : 0;
}

ModelFile parseModel(const std::string& xml) {
    ModelFile mf;
    std::vector<uint32_t>* group = nullptr;
    long objGroup = -1;
    auto colorOf = [&](long g, long i) -> uint32_t {
        auto it = mf.colorGroups.find(g);
        return it != mf.colorGroups.end() && i >= 0 && i < static_cast<long>(it->second.size()) ? it->second[static_cast<size_t>(i)] : 0;
    };
    std::string_view s(xml);
    size_t pos = 0;
    Tag t;
    Object3mf* cur = nullptr;
    bool inBuild = false;
    while (nextTag(s, pos, t)) {
        const auto& n = t.name;
        if (t.closing) {
            if (n == "object") cur = nullptr;
            else if (n == "colorgroup" || n == "basematerials") group = nullptr;
            else if (n == "build") inBuild = false;
            continue;
        }
        if (n == "vertex" && cur) {
            cur->v.push_back(num(t.attr("x")));
            cur->v.push_back(num(t.attr("y")));
            cur->v.push_back(num(t.attr("z")));
        } else if (n == "triangle" && cur) {
            const long a = inum(t.attr("v1")), b = inum(t.attr("v2")), c = inum(t.attr("v3"));
            if (a >= 0 && b >= 0 && c >= 0) {
                cur->tri.push_back(static_cast<uint32_t>(a));
                cur->tri.push_back(static_cast<uint32_t>(b));
                cur->tri.push_back(static_cast<uint32_t>(c));
                const uint32_t id = static_cast<uint32_t>(cur->tri.size() / 3 - 1);
                std::string_view p = t.attr("paint_color");
                if (p.empty()) p = t.attr("mmu_segmentation");
                if (!p.empty()) cur->paint.emplace_back(id, std::string(p));
                const std::string_view pid = t.attr("pid"), p1 = t.attr("p1");
                if (!p1.empty())
                    if (const uint32_t c1 = colorOf(pid.empty() ? objGroup : inum(pid), inum(p1))) cur->triColor.emplace_back(id, c1);
            }
        } else if (n == "colorgroup" || n == "basematerials") {
            group = t.selfClosing ? nullptr : &mf.colorGroups[inum(t.attr("id"))];
        } else if (group && n == "color") {
            group->push_back(parseColor(t.attr("color")));
        } else if (group && n == "base") {
            group->push_back(parseColor(t.attr("displaycolor")));
        } else if (n == "object") {
            cur = &mf.objects[inum(t.attr("id"))];
            cur->name = unescape(t.attr("name"));
            objGroup = inum(t.attr("pid"));
            cur->color = colorOf(objGroup, inum(t.attr("pindex")));
            if (t.selfClosing) cur = nullptr;
        } else if (n == "mesh" && cur) {
            cur->hasMesh = true;
        } else if (n == "component" && cur) {
            Component c;
            c.path = std::string(t.attr("path"));
            c.objectId = inum(t.attr("objectid"));
            c.transform = Affine::parse(t.attr("transform"));
            cur->comps.push_back(c);
        } else if (n == "build") {
            inBuild = !t.selfClosing;
        } else if (n == "item" && inBuild) {
            BuildItem bi;
            bi.objectId = inum(t.attr("objectid"));
            bi.transform = Affine::parse(t.attr("transform"));
            mf.build.push_back(bi);
        } else if (n == "model") {
            mf.unit = unitScale(t.attr("unit"));
        }
    }
    return mf;
}

} // namespace

struct sl_3mf {
    struct Item {
        std::string name;
        int plate = 0;
        sw::Mesh mesh;
        struct Color { std::string hex, material; int id = 0; };
        std::vector<Color> colors; // je Farbe des Netzes
    };
    std::vector<Item> items;
    std::string project; // Metadata/lamina_project.json
};

namespace {

constexpr int COLOR_BASE = 1 << 20; // Farben aus dem Materialteil: Nummern ab hier, bis sie zusammengefasst sind

// Ein Objekt beim Einlesen: Farben sind noch die Nummern aus der Datei
struct Gathered {
    std::vector<float> tris;
    std::vector<uint16_t> volumeOf;
    std::vector<int> volumeColor;
    std::vector<std::pair<uint32_t, std::string>> paint;
    std::vector<std::pair<uint32_t, uint32_t>> triColor;
    struct Mod { std::vector<float> tris; int color; };
    std::vector<Mod> mods;
};

// PrusaSlicer: Teile sind Bereiche von Dreiecken eines Objekts
struct Range { long first = 0, last = -1; int extruder = 0; bool model = true; };

struct Loader {
    const Zip& zip;
    std::string rootPath;
    std::map<std::string, ModelFile> files;
    std::map<long, std::string> partSubtype; // Bambu: Teil-ID → normal_part / modifier_part …
    std::map<long, int> objectExtruder, partExtruder; // ab 1
    std::map<long, std::vector<Range>> ranges;
    std::string err;

    ModelFile* file(const std::string& path) {
        const std::string key = Zip::normalize(path);
        auto it = files.find(key);
        if (it != files.end()) return &it->second;
        std::string xml;
        if (!zip.read(path, xml, err)) return nullptr;
        return &(files[key] = parseModel(xml));
    }

    // Teile eines Objekts (rekursiv über Komponenten) einsammeln; color = Farbe des übergeordneten Objekts
    bool collect(const std::string& path, long id, const Affine& tr, int color, bool modifier, Gathered& out, int depth) {
        if (depth > 16) { err = "3MF-Komponenten sind zu tief verschachtelt."; return false; }
        ModelFile* mf = file(path);
        if (!mf) return false;
        auto it = mf->objects.find(id);
        if (it == mf->objects.end()) return true; // fehlendes Objekt überspringen
        const Object3mf& o = it->second;
        const size_t nv = o.v.size() / 3, nt = o.tri.size() / 3;
        if (nt) {
            if (o.color) color = COLOR_BASE + static_cast<int>(paletteIndex(o.color));
            const auto r = ranges.find(id);
            const bool split = r != ranges.end() && !r->second.empty();
            std::vector<uint32_t> at(nt, UINT32_MAX); // Dreieck der Datei → Dreieck im Ergebnis
            std::vector<uint16_t> volume(split ? r->second.size() : 1, 0);
            std::vector<bool> known(volume.size(), false);
            Gathered::Mod mod{{}, color};
            for (size_t k = 0; k < nt; ++k) {
                const uint32_t* q = &o.tri[k * 3];
                if (q[0] >= nv || q[1] >= nv || q[2] >= nv) continue;
                size_t part = 0;
                int c = color;
                if (split) {
                    while (part < r->second.size() && (static_cast<long>(k) < r->second[part].first || static_cast<long>(k) > r->second[part].last)) ++part;
                    if (part == r->second.size() || !r->second[part].model) continue;
                    if (r->second[part].extruder > 0) c = r->second[part].extruder - 1;
                }
                std::vector<float>& to = modifier ? mod.tris : out.tris;
                if (!modifier) {
                    if (!known[part]) {
                        known[part] = true;
                        if (out.volumeColor.size() >= 65000) { err = "Das 3MF besteht aus zu vielen Teilen."; return false; }
                        volume[part] = static_cast<uint16_t>(out.volumeColor.size());
                        out.volumeColor.push_back(c);
                    }
                    at[k] = static_cast<uint32_t>(out.volumeOf.size());
                    out.volumeOf.push_back(volume[part]);
                }
                for (int j = 0; j < 3; ++j) {
                    const double* p = &o.v[q[j] * 3];
                    float f[3];
                    tr.apply(p[0], p[1], p[2], f);
                    to.insert(to.end(), f, f + 3);
                }
            }
            if (modifier) { if (!mod.tris.empty()) out.mods.push_back(std::move(mod)); }
            else {
                for (const auto& p : o.paint) if (at[p.first] != UINT32_MAX) out.paint.emplace_back(at[p.first], p.second);
                for (const auto& p : o.triColor) if (at[p.first] != UINT32_MAX) out.triColor.emplace_back(at[p.first], COLOR_BASE + paletteIndex(p.second));
            }
        }
        for (const auto& c : o.comps) {
            auto st = partSubtype.find(c.objectId);
            bool mod = modifier;
            auto pe = partExtruder.find(c.objectId);
            if (st != partSubtype.end() && st->second != "normal_part") {
                // Bereiche, die nur umfärben, werden gebraucht; Stützenblocker und Ähnliches nicht
                if (st->second != "modifier_part" || pe == partExtruder.end() || pe->second < 1) continue;
                mod = true;
            }
            const std::string cp = c.path.empty() ? path : c.path;
            const int next = pe != partExtruder.end() && pe->second > 0 ? pe->second - 1 : color;
            if (!collect(cp, c.objectId, c.transform.then(tr), next, mod, out, depth + 1)) return false;
        }
        return true;
    }

    std::vector<uint32_t> palette; // Farben aus dem Materialteil
    uint32_t paletteIndex(uint32_t c) {
        for (size_t i = 0; i < palette.size(); ++i) if (palette[i] == c) return static_cast<uint32_t>(i);
        palette.push_back(c);
        return static_cast<uint32_t>(palette.size() - 1);
    }
};

// Zustände (Farbe + 1) einer Bemalung sammeln
void paintStates(const std::string& code, std::vector<bool>& seen) {
    static const float t[9] = {0, 0, 0, 1, 0, 0, 0, 1, 0};
    sw::decodePaint(code, t, [&](const float*, int st) { if (st >= 0 && st < static_cast<int>(seen.size())) seen[static_cast<size_t>(st)] = true; });
}

// Fasst die Farben zusammen, die im Objekt wirklich sichtbar sind, und schreibt sie ins Netz
void finishItem(sl_3mf::Item& item, Gathered&& g, const std::vector<uint32_t>& palette) {
    sw::Mesh& m = item.mesh;
    m.tris = std::move(g.tris);
    if (g.volumeColor.size() > 1) m.volumeOf = std::move(g.volumeOf);
    std::vector<bool> seen(40, false);
    // Beschädigte Angaben weglassen: das Dreieck behält dann die Farbe seines Teils
    const float probe[9] = {0, 0, 0, 1, 0, 0, 0, 1, 0};
    g.paint.erase(std::remove_if(g.paint.begin(), g.paint.end(),
                                 [&](const auto& p) { return !sw::decodePaint(p.second, probe, [](const float*, int) {}); }), g.paint.end());
    for (const auto& p : g.paint) paintStates(p.second, seen);
    std::vector<int> ids; // Nummern in der Datei, aufsteigend
    auto need = [&](int c) { if (std::find(ids.begin(), ids.end(), c) == ids.end()) ids.push_back(c); };
    for (int c : g.volumeColor) need(c);
    for (const auto& x : g.mods) need(x.color);
    for (size_t st = 1; st < seen.size(); ++st) if (seen[st]) need(static_cast<int>(st) - 1);
    for (const auto& p : g.triColor) need(static_cast<int>(p.second));
    std::sort(ids.begin(), ids.end());
    auto slot = [&](int c) {
        const size_t i = static_cast<size_t>(std::find(ids.begin(), ids.end(), c) - ids.begin());
        return static_cast<uint8_t>(std::min<size_t>(i, SL_MAX_FILAMENTS - 1)); // mehr kann kein Drucker
    };
    for (int c : g.volumeColor) m.volumeSlot.push_back(slot(c));
    m.slots = static_cast<int>(std::clamp<size_t>(ids.size(), 1, SL_MAX_FILAMENTS));
    if (m.slots > 1) {
        std::vector<int> map(seen.size(), 0);
        for (size_t st = 1; st < seen.size(); ++st) if (seen[st]) map[st] = slot(static_cast<int>(st) - 1) + 1;
        for (auto& p : g.paint) m.paint.emplace_back(p.first, sw::remapPaint(p.second, map));
        for (const auto& p : g.triColor) m.paint.emplace_back(p.first, sw::paintCode(slot(static_cast<int>(p.second)) + 1));
        std::stable_sort(m.paint.begin(), m.paint.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
        m.paint.erase(std::unique(m.paint.begin(), m.paint.end(), [](const auto& a, const auto& b) { return a.first == b.first; }), m.paint.end());
        for (auto& x : g.mods) m.modifiers.push_back({std::move(x.tris), slot(x.color)});
    }
    for (int i = 0; i < m.slots && i < static_cast<int>(ids.size()); ++i) {
        sl_3mf::Item::Color c;
        c.id = ids[static_cast<size_t>(i)];
        const int p = c.id - COLOR_BASE;
        if (p >= 0 && p < static_cast<int>(palette.size())) {
            char hex[8];
            std::snprintf(hex, sizeof hex, "#%06X", palette[static_cast<size_t>(p)] & 0xFFFFFF);
            c.hex = hex;
        }
        item.colors.push_back(c);
    }
    sw::finishMesh(m);
    sw::buildDisplay(m);
}

// Liste von Texten aus einer JSON-Datei, z. B. "filament_colour": ["#FF0000", …]
std::vector<std::string> jsonList(const std::string& json, const std::string& key) {
    std::vector<std::string> out;
    size_t p = json.find("\"" + key + "\"");
    if (p == std::string::npos) return out;
    p = json.find_first_not_of(" \t\r\n:", p + key.size() + 2);
    if (p == std::string::npos || json[p] != '[') return out;
    for (++p; p < json.size() && json[p] != ']'; ++p)
        if (json[p] == '"') {
            const size_t e = json.find('"', p + 1);
            if (e == std::string::npos) break;
            out.push_back(json.substr(p + 1, e - p - 1));
            p = e;
        }
    return out;
}

// Farben und Material der Filamente, wie sie das Projekt nennt
void readPalette(const Zip& zip, std::vector<std::string>& colors, std::vector<std::string>& materials) {
    std::string text, err;
    if (zip.has("Metadata/project_settings.config") && zip.read("Metadata/project_settings.config", text, err)) {
        colors = jsonList(text, "filament_colour");
        materials = jsonList(text, "filament_type");
    } else if (zip.has("Metadata/Slic3r_PE.config") && zip.read("Metadata/Slic3r_PE.config", text, err)) {
        auto list = [&](const std::string& key) {
            std::vector<std::string> v;
            size_t p = text.find("; " + key + " = ");
            if (p == std::string::npos) return v;
            p += key.size() + 5;
            const std::string line = text.substr(p, text.find_first_of("\r\n", p) - p);
            size_t a = 0;
            while (a <= line.size()) {
                const size_t b = std::min(line.find(';', a), line.size());
                std::string x = line.substr(a, b - a);
                x.erase(std::remove(x.begin(), x.end(), '"'), x.end());
                v.push_back(x);
                a = b + 1;
            }
            return v;
        };
        colors = list("extruder_colour");
        const std::vector<std::string> fil = list("filament_colour");
        if (colors.size() < fil.size()) colors.resize(fil.size());
        for (size_t i = 0; i < fil.size(); ++i) if (colors[i].size() < 7) colors[i] = fil[i];
        materials = list("filament_type");
    }
    for (auto& c : colors) c = parseColor(c) ? c.substr(0, 7) : std::string();
}

// PrusaSlicer: Objektnamen, Teile und ihre Extruder
void readPrusaConfig(const Zip& zip, std::map<long, std::string>& names, Loader& ld) {
    std::string xml, err;
    if (!zip.has("Metadata/Slic3r_PE_model.config") || !zip.read("Metadata/Slic3r_PE_model.config", xml, err)) return;
    std::string_view s(xml);
    size_t pos = 0;
    Tag t;
    long obj = -1;
    bool inVolume = false;
    while (nextTag(s, pos, t)) {
        if (t.closing) {
            if (t.name == "object") obj = -1;
            else if (t.name == "volume") inVolume = false;
            continue;
        }
        if (t.name == "object") obj = inum(t.attr("id"));
        else if (t.name == "volume" && obj >= 0) {
            Range r;
            r.first = inum(t.attr("firstid"));
            r.last = inum(t.attr("lastid"));
            ld.ranges[obj].push_back(r);
            inVolume = !t.selfClosing;
        } else if (t.name == "metadata" && obj >= 0) {
            const std::string_view key = t.attr("key"), val = t.attr("value");
            if (inVolume) {
                Range& r = ld.ranges[obj].back();
                if (key == "extruder") r.extruder = static_cast<int>(inum(val));
                else if (key == "volume_type") r.model = val == "ModelPart";
                else if (key == "modifier" && val == "1") r.model = false;
            } else if (key == "extruder") ld.objectExtruder[obj] = static_cast<int>(inum(val));
            else if (key == "name") names[obj] = unescape(val);
        }
    }
}

// Bambu-Metadaten: Objektnamen, Teiltypen und Platten-Zuordnung
void readBambuConfig(const Zip& zip, std::map<long, std::string>& names, std::map<long, int>& plates,
                     Loader& ld) {
    auto& subtypes = ld.partSubtype;
    std::string xml, err;
    if (!zip.has("Metadata/model_settings.config") || !zip.read("Metadata/model_settings.config", xml, err)) return;
    std::string_view s(xml);
    size_t pos = 0;
    Tag t;
    long obj = -1, part = -1;
    bool inPlate = false, inInstance = false;
    int plateId = 0;
    while (nextTag(s, pos, t)) {
        if (t.closing) {
            if (t.name == "object") obj = -1;
            else if (t.name == "part") part = -1;
            else if (t.name == "plate") inPlate = false;
            else if (t.name == "model_instance") inInstance = false;
            continue;
        }
        if (t.name == "object") { obj = inum(t.attr("id")); if (t.selfClosing) obj = -1; }
        else if (t.name == "part") {
            part = inum(t.attr("id"));
            std::string_view st = t.attr("subtype");
            if (part >= 0 && !st.empty()) subtypes[part] = std::string(st);
            if (t.selfClosing) part = -1;
        }
        else if (t.name == "plate") { inPlate = true; plateId = 0; }
        else if (t.name == "model_instance") inInstance = true;
        else if (t.name == "metadata") {
            const std::string_view key = t.attr("key");
            const std::string_view val = t.attr("value");
            if (inPlate && !inInstance && key == "plater_id") plateId = static_cast<int>(inum(val));
            else if (inPlate && inInstance && key == "object_id") plates[inum(val)] = plateId;
            else if (!inPlate && obj >= 0 && part < 0 && key == "name") names[obj] = unescape(val);
            else if (!inPlate && obj >= 0 && key == "extruder") (part < 0 ? ld.objectExtruder[obj] : ld.partExtruder[part]) = static_cast<int>(inum(val));
        }
    }
}

std::string findRootModel(const Zip& zip) {
    std::string rels, err;
    if (zip.has("_rels/.rels") && zip.read("_rels/.rels", rels, err)) {
        std::string_view s(rels);
        size_t pos = 0;
        Tag t;
        while (nextTag(s, pos, t)) {
            if (t.name == "Relationship" && t.attr("Type").find("3dmodel") != std::string_view::npos) {
                std::string target(t.attr("Target"));
                if (zip.has(target)) return target;
            }
        }
    }
    if (zip.has("3D/3dmodel.model")) return "3D/3dmodel.model";
    for (const auto& n : zip.names())
        if (n.size() > 6 && n.compare(n.size() - 6, 6, ".model") == 0) return n;
    return {};
}

} // namespace

extern "C" sl_3mf* sl_3mf_load(const uint8_t* data, size_t len, char* error, size_t cap) {
    auto setErr = [&](const std::string& m) {
        if (error && cap > 0) { std::strncpy(error, m.c_str(), cap - 1); error[cap - 1] = 0; }
    };
    try {
        Zip zip(data, len);
        std::string err;
        if (!zip.open(err)) { setErr(err); return nullptr; }
        const std::string root = findRootModel(zip);
        if (root.empty()) { setErr("Im 3MF wurde kein 3D-Modell gefunden."); return nullptr; }

        std::map<long, std::string> names;
        std::map<long, int> plates;
        Loader ld{zip, root, {}, {}, {}, {}, {}, {}, {}};
        readBambuConfig(zip, names, plates, ld);
        readPrusaConfig(zip, names, ld);
        std::vector<std::string> colors, materials;
        readPalette(zip, colors, materials);

        ModelFile* mf = ld.file(root);
        if (!mf) { setErr(ld.err); return nullptr; }
        std::vector<BuildItem> build = mf->build;
        if (build.empty()) // ohne <build>: alle Objekte ohne Eltern nehmen
            for (const auto& kv : mf->objects) build.push_back({kv.first, Affine()});

        auto result = std::make_unique<sl_3mf>();
        const char* const projectPath = "Metadata/lamina_project.json";
        if (zip.has(projectPath) && zip.read(projectPath, result->project, err) && !result->project.empty()) {
            // Eigenes Projekt: Netze unverändert übernehmen, die Anordnung steht in der Projektdatei
            build.clear();
            std::vector<long> inner; // Teile mehrfarbiger Objekte
            for (const auto& kv : mf->objects) for (const auto& c : kv.second.comps) inner.push_back(c.objectId);
            for (const auto& kv : mf->objects)
                if (std::find(inner.begin(), inner.end(), kv.first) == inner.end()) build.push_back({kv.first, Affine()});
        } else {
            result->project.clear();
        }

        // Einheit (z. B. Zoll) zuletzt auf das Gesamtergebnis anwenden
        Affine unitT;
        unitT.m[0] = unitT.m[4] = unitT.m[8] = mf->unit;

        int counter = 0;
        for (const auto& bi : build) {
            sl_3mf::Item item;
            Gathered g;
            const auto ext = ld.objectExtruder.find(bi.objectId);
            const int first = ext != ld.objectExtruder.end() && ext->second > 0 ? ext->second - 1 : 0;
            if (!ld.collect(root, bi.objectId, bi.transform.then(unitT), first, false, g, 0)) { setErr(ld.err); return nullptr; }
            if (g.tris.empty()) continue;
            finishItem(item, std::move(g), ld.palette);
            for (auto& c : item.colors)
                if (c.id < COLOR_BASE) {
                    if (c.id < static_cast<int>(colors.size())) c.hex = colors[static_cast<size_t>(c.id)];
                    if (c.id < static_cast<int>(materials.size())) c.material = materials[static_cast<size_t>(c.id)];
                }
            ++counter;
            auto n = names.find(bi.objectId);
            item.name = n != names.end() && !n->second.empty() ? n->second : std::string();
            if (item.name.empty()) {
                auto o = mf->objects.find(bi.objectId);
                if (o != mf->objects.end()) item.name = o->second.name;
            }
            if (item.name.empty()) item.name = "Objekt " + std::to_string(counter);
            auto p = plates.find(bi.objectId);
            item.plate = p != plates.end() ? p->second : 0;
            result->items.push_back(std::move(item));
        }
        if (result->items.empty()) { setErr("Das 3MF enthält keine druckbaren Objekte."); return nullptr; }
        return result.release();
    } catch (const std::exception& e) {
        setErr(std::string("3MF konnte nicht gelesen werden: ") + e.what());
    } catch (...) {
        setErr("3MF konnte nicht gelesen werden.");
    }
    return nullptr;
}

extern "C" void sl_3mf_destroy(sl_3mf* f) { delete f; }
extern "C" int sl_3mf_object_count(const sl_3mf* f) { return f ? static_cast<int>(f->items.size()) : 0; }
extern "C" const char* sl_3mf_object_name(const sl_3mf* f, int i) {
    return (f && i >= 0 && i < static_cast<int>(f->items.size())) ? f->items[i].name.c_str() : "";
}
extern "C" int sl_3mf_object_plate(const sl_3mf* f, int i) {
    return (f && i >= 0 && i < static_cast<int>(f->items.size())) ? f->items[i].plate : 0;
}
extern "C" const char* sl_3mf_project(const sl_3mf* f) { return f && !f->project.empty() ? f->project.c_str() : nullptr; }
extern "C" size_t sl_3mf_object_triangle_count(const sl_3mf* f, int i) {
    return (f && i >= 0 && i < static_cast<int>(f->items.size())) ? f->items[i].mesh.tris.size() / 9 : 0;
}

extern "C" sl_mesh* sl_3mf_create_mesh(const sl_3mf* f, int i) {
    if (!f || i < 0 || i >= static_cast<int>(f->items.size())) return nullptr;
    auto mesh = new sl_mesh();
    mesh->m = f->items[i].mesh;
    return mesh;
}

static const sl_3mf::Item::Color* itemColor(const sl_3mf* f, int i, int c) {
    if (!f || i < 0 || i >= static_cast<int>(f->items.size()) || c < 0 || c >= static_cast<int>(f->items[i].colors.size())) return nullptr;
    return &f->items[i].colors[c];
}
extern "C" const char* sl_3mf_color_hex(const sl_3mf* f, int i, int c) { const auto* x = itemColor(f, i, c); return x ? x->hex.c_str() : ""; }
extern "C" const char* sl_3mf_color_material(const sl_3mf* f, int i, int c) { const auto* x = itemColor(f, i, c); return x ? x->material.c_str() : ""; }
extern "C" int sl_3mf_color_id(const sl_3mf* f, int i, int c) { const auto* x = itemColor(f, i, c); return x ? x->id : 0; }

// Einträge eines ZIP-Archivs (z. B. Profil-Pakete aus Bambu Studio/OrcaSlicer) auslesen.
// Ausgabe: name<0x1F>inhalt<0x1E>name<0x1F>inhalt… für alle Einträge mit passender Endung.
extern "C" int sl_zip_extract(const uint8_t* data, size_t len, const char* suffix,
                              char** out, size_t* out_len, char* error, size_t cap) {
    if (out) *out = nullptr;
    if (out_len) *out_len = 0;
    auto fail = [&](const std::string& m) {
        if (error && cap) std::snprintf(error, cap, "%s", m.c_str());
        return -1;
    };
    if (!data || !out) return fail("Keine Daten.");
    try {
        Zip zip(data, len);
        std::string err;
        if (!zip.open(err)) return fail("Die Datei ist kein ZIP-Paket.");
        std::string suf = suffix ? suffix : "";
        for (auto& c : suf) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        std::string result;
        for (const auto& name : zip.names()) {
            std::string lower = name;
            for (auto& c : lower) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            if (!suf.empty() && (lower.size() < suf.size() || lower.compare(lower.size() - suf.size(), suf.size(), suf) != 0))
                continue;
            std::string content;
            if (!zip.read(name, content, err)) return fail(err);
            if (!result.empty()) result += '\x1e';
            result += name;
            result += '\x1f';
            result += content;
        }
        *out = static_cast<char*>(std::malloc(result.size() + 1));
        if (!*out) return fail("Zu wenig Speicher.");
        std::memcpy(*out, result.c_str(), result.size() + 1);
        if (out_len) *out_len = result.size();
        return 0;
    } catch (...) {
        return fail("Das Paket konnte nicht gelesen werden.");
    }
}
