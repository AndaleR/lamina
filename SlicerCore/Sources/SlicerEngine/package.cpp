// Lamina – G-Code als .gcode.3mf verpacken (Format von Bambu Studio für Druckaufträge)
#include "engine.hpp"

#include <zlib.h>

#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <cstring>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

// ------------------------------------------------------------------ MD5 (RFC 1321)

class MD5 {
public:
    MD5() { reset(); }
    void update(const uint8_t* d, size_t n) {
        size_t idx = static_cast<size_t>((count_ >> 3) & 63);
        count_ += static_cast<uint64_t>(n) << 3;
        size_t i = 0;
        const size_t part = 64 - idx;
        if (n >= part) {
            std::memcpy(buf_ + idx, d, part);
            transform(buf_);
            for (i = part; i + 63 < n; i += 64) transform(d + i);
            idx = 0;
        }
        std::memcpy(buf_ + idx, d + i, n - i);
    }
    std::string hexUpper() {
        uint8_t bits[8];
        for (int k = 0; k < 8; ++k) bits[k] = static_cast<uint8_t>(count_ >> (8 * k));
        static const uint8_t pad[64] = {0x80};
        const size_t idx = static_cast<size_t>((count_ >> 3) & 63);
        const size_t padLen = idx < 56 ? 56 - idx : 120 - idx;
        update(pad, padLen);
        update(bits, 8);
        char out[33];
        for (int k = 0; k < 4; ++k)
            for (int b = 0; b < 4; ++b) std::snprintf(out + k * 8 + b * 2, 3, "%02X", (state_[k] >> (8 * b)) & 0xFF);
        return std::string(out, 32);
    }

private:
    uint32_t state_[4];
    uint64_t count_;
    uint8_t buf_[64];

    void reset() {
        state_[0] = 0x67452301; state_[1] = 0xefcdab89; state_[2] = 0x98badcfe; state_[3] = 0x10325476;
        count_ = 0;
    }
    static uint32_t rol(uint32_t x, int c) { return (x << c) | (x >> (32 - c)); }
    void transform(const uint8_t* blk) {
        static const uint32_t K[64] = {
            0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
            0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
            0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
            0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
            0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
            0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
            0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
            0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391};
        static const int R[64] = {7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
                                  5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20,
                                  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
                                  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21};
        uint32_t M[16];
        for (int i = 0; i < 16; ++i)
            M[i] = static_cast<uint32_t>(blk[i * 4]) | (static_cast<uint32_t>(blk[i * 4 + 1]) << 8) |
                   (static_cast<uint32_t>(blk[i * 4 + 2]) << 16) | (static_cast<uint32_t>(blk[i * 4 + 3]) << 24);
        uint32_t a = state_[0], b = state_[1], c = state_[2], d = state_[3];
        for (int i = 0; i < 64; ++i) {
            uint32_t f;
            int g;
            if (i < 16) { f = (b & c) | (~b & d); g = i; }
            else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) % 16; }
            else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) % 16; }
            else { f = c ^ (b | ~d); g = (7 * i) % 16; }
            const uint32_t tmp = d;
            d = c;
            c = b;
            b = b + rol(a + f + K[i] + M[g], R[i]);
            a = tmp;
        }
        state_[0] += a; state_[1] += b; state_[2] += c; state_[3] += d;
    }
};

// ------------------------------------------------------------------ ZIP-Writer

class ZipWriter {
public:
    std::vector<uint8_t> out;

    void add(const std::string& name, const uint8_t* data, size_t len, bool compress) {
        Entry e;
        e.name = name;
        e.crc = static_cast<uint32_t>(crc32(0L, data, static_cast<uInt>(len)));
        e.size = static_cast<uint32_t>(len);
        e.offset = static_cast<uint32_t>(out.size());
        std::vector<uint8_t> comp;
        e.method = 0;
        if (compress && len > 256) {
            z_stream zs;
            std::memset(&zs, 0, sizeof zs);
            if (deflateInit2(&zs, 6, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) == Z_OK) {
                comp.resize(deflateBound(&zs, static_cast<uLong>(len)));
                zs.next_in = const_cast<Bytef*>(data);
                zs.avail_in = static_cast<uInt>(len);
                zs.next_out = comp.data();
                zs.avail_out = static_cast<uInt>(comp.size());
                if (deflate(&zs, Z_FINISH) == Z_STREAM_END) {
                    comp.resize(zs.total_out);
                    e.method = 8;
                }
                deflateEnd(&zs);
            }
        }
        const uint8_t* payload = e.method == 8 ? comp.data() : data;
        e.csize = static_cast<uint32_t>(e.method == 8 ? comp.size() : len);
        // Local File Header
        u32(0x04034b50); u16(20); u16(0); u16(e.method); u16(0); u16(0x21); // Zeit/Datum fest
        u32(e.crc); u32(e.csize); u32(e.size);
        u16(static_cast<uint16_t>(name.size())); u16(0);
        out.insert(out.end(), name.begin(), name.end());
        out.insert(out.end(), payload, payload + e.csize);
        entries_.push_back(e);
    }
    void add(const std::string& name, const std::string& text, bool compress = false) {
        add(name, reinterpret_cast<const uint8_t*>(text.data()), text.size(), compress);
    }
    void finish() {
        const uint32_t cdStart = static_cast<uint32_t>(out.size());
        for (const auto& e : entries_) {
            u32(0x02014b50); u16(20); u16(20); u16(0); u16(e.method); u16(0); u16(0x21);
            u32(e.crc); u32(e.csize); u32(e.size);
            u16(static_cast<uint16_t>(e.name.size())); u16(0); u16(0); u16(0); u16(0); u32(0);
            u32(e.offset);
            out.insert(out.end(), e.name.begin(), e.name.end());
        }
        const uint32_t cdSize = static_cast<uint32_t>(out.size()) - cdStart;
        u32(0x06054b50); u16(0); u16(0);
        u16(static_cast<uint16_t>(entries_.size())); u16(static_cast<uint16_t>(entries_.size()));
        u32(cdSize); u32(cdStart); u16(0);
    }

private:
    struct Entry {
        std::string name;
        uint32_t crc = 0, size = 0, csize = 0, offset = 0;
        uint16_t method = 0;
    };
    std::vector<Entry> entries_;
    void u16(uint16_t v) { out.push_back(v & 0xFF); out.push_back(v >> 8); }
    void u32(uint32_t v) { u16(v & 0xFFFF); u16(v >> 16); }
};

std::string xmlEscape(const char* s) {
    std::string r;
    for (; s && *s; ++s) {
        switch (*s) {
            case '&': r += "&amp;"; break;
            case '<': r += "&lt;"; break;
            case '>': r += "&gt;"; break;
            case '"': r += "&quot;"; break;
            default: r += *s;
        }
    }
    return r;
}

} // namespace

extern "C" int sl_package_gcode3mf(const char* gcode, size_t len, const sl_package_info* info,
                                   uint8_t** out, size_t* outLen, char md5Hex[33]) {
    if (!gcode || !out || !outLen) return -1;
    try {
        MD5 md5;
        md5.update(reinterpret_cast<const uint8_t*>(gcode), len);
        const std::string hex = md5.hexUpper();
        if (md5Hex) { std::memcpy(md5Hex, hex.c_str(), 33); }

        ZipWriter z;
        z.add("[Content_Types].xml",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\n"
              " <Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\n"
              " <Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/>\n"
              " <Default Extension=\"png\" ContentType=\"image/png\"/>\n"
              " <Default Extension=\"gcode\" ContentType=\"text/x.gcode\"/>\n"
              "</Types>\n");
        z.add("_rels/.rels",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\n"
              " <Relationship Target=\"/3D/3dmodel.model\" Id=\"rel-1\" "
              "Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/>\n"
              "</Relationships>\n");
        z.add("3D/3dmodel.model",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<model unit=\"millimeter\" xml:lang=\"en-US\" "
              "xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" "
              "xmlns:BambuStudio=\"http://schemas.bambulab.com/package/2021\">\n"
              " <metadata name=\"Application\">Lamina</metadata>\n"
              " <metadata name=\"BambuStudio:3mfVersion\">1</metadata>\n"
              " <resources/>\n <build/>\n</model>\n");
        z.add("Metadata/plate_1.gcode", reinterpret_cast<const uint8_t*>(gcode), len, true);
        z.add("Metadata/plate_1.gcode.md5", hex);

        const sl_package_info def = {};
        const sl_package_info& in = info ? *info : def;
        std::string appVersion;
        for (const char* c = in.app_version ? in.app_version : ""; *c; ++c)
            if ((*c >= '0' && *c <= '9') || *c == '.') appVersion += *c;
        if (appVersion.empty()) appVersion = "0";
        const double nd = in.nozzle_diameter > 0 ? in.nozzle_diameter : 0.4;
        const std::string bedType = xmlEscape(in.bed_type && in.bed_type[0] ? in.bed_type : "textured_plate");
        const std::string rawName = in.object_name && in.object_name[0] ? in.object_name : "Lamina";
        const std::string objName = xmlEscape(rawName.c_str());
        std::string jsonName;
        for (char c : rawName) {
            if (c == '"' || c == '\\') { jsonName += '\\'; jsonName += c; }
            else if (static_cast<unsigned char>(c) < 0x20) jsonName += ' ';
            else jsonName += c;
        }
        char buf[4096];

        // Filamente: eines aus den Einzelangaben oder die ganze Liste
        std::vector<sl_package_filament> fils;
        if (in.filaments && in.filament_count > 1)
            fils.assign(in.filaments, in.filaments + in.filament_count);
        else
            fils.push_back({in.filament_type ? in.filament_type : "PLA", in.filament_color ? in.filament_color : "#FFFFFF",
                            in.filament_tray_id ? in.filament_tray_id : "", in.filament_m, in.filament_g, in.nozzle});
        const size_t nf = fils.size();
        auto repeat = [&](const char* v, const char* sep) {
            std::string t;
            for (size_t i = 0; i < nf; ++i) { if (i) t += sep; t += v; }
            return t;
        };
        // Düse je Filament (1-basiert); limit = Düsen, die es nicht drucken sollen (Bitmaske)
        std::string maps, limits;
        for (size_t i = 0; i < nf; ++i) {
            const std::string sep = i ? " " : "";
            maps += sep + std::to_string(fils[i].nozzle + 1);
            limits += sep + (in.dual_nozzle ? (fils[i].nozzle == 0 ? "2" : "1") : "1");
        }
        std::string colorList, idList, sequence, nozzleSequence;
        for (size_t i = 0; i < nf; ++i) {
            if (i) { colorList += ","; idList += ","; }
            colorList += "\"" + xmlEscape(fils[i].color) + "\"";
            idList += std::to_string(i);
        }
        if (nf > 1 && in.filament_sequence && in.filament_sequence_count > 0) {
            for (size_t i = 0; i < in.filament_sequence_count; ++i) {
                if (i) { sequence += ","; nozzleSequence += ","; }
                sequence += std::to_string(in.filament_sequence[i] + 1);
                const int f = in.filament_sequence[i];
                nozzleSequence += std::to_string(f >= 0 && f < static_cast<int>(nf) ? fils[f].nozzle : 0);
            }
        } else {
            sequence = "1";
            nozzleSequence = std::to_string(fils[0].nozzle);
        }
        // Welche Filamente in welchen Schichten (gleiche Kombinationen zusammengefasst)
        std::map<std::vector<int>, std::vector<std::pair<int, int>>> layerLists;
        for (int l = 0; l < in.layer_count; ++l) {
            std::vector<int> key;
            if (nf > 1 && in.layer_masks) {
                for (size_t f = 0; f < nf; ++f) if (in.layer_masks[l] & (1u << f)) key.push_back(static_cast<int>(f));
                if (key.empty()) continue;
            } else {
                key.push_back(0);
            }
            auto& ranges = layerLists[key];
            if (!ranges.empty() && ranges.back().second == l - 1) ranges.back().second = l;
            else ranges.push_back({l, l});
        }
        if (layerLists.empty()) layerLists[{0}].push_back({0, 0});

        // Metadata/model_settings.config + Verweis auf den G-Code
        z.add("Metadata/model_settings.config",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<config>\n"
              "  <plate>\n"
              "    <metadata key=\"plater_id\" value=\"1\"/>\n"
              "    <metadata key=\"plater_name\" value=\"\"/>\n"
              "    <metadata key=\"locked\" value=\"false\"/>\n"
              "    <metadata key=\"filament_map_mode\" value=\"Auto For Flush\"/>\n"
              "    <metadata key=\"filament_maps\" value=\"" + maps + "\"/>\n"
              "    <metadata key=\"filament_volume_maps\" value=\"" + repeat("0", " ") + "\"/>\n"
              "    <metadata key=\"gcode_file\" value=\"Metadata/plate_1.gcode\"/>\n"
              "    <metadata key=\"pattern_bbox_file\" value=\"Metadata/plate_1.json\"/>\n"
              "  </plate>\n"
              "</config>\n");
        z.add("Metadata/_rels/model_settings.config.rels",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\n"
              " <Relationship Target=\"/Metadata/plate_1.gcode\" Id=\"rel-1\" "
              "Type=\"http://schemas.bambulab.com/package/2021/gcode\"/>\n"
              "</Relationships>\n");

        // Metadata/plate_1.json (Begrenzungsrahmen)
        std::snprintf(buf, sizeof buf,
                      "{\"bbox_all\":[%.4f,%.4f,%.4f,%.4f],\"bbox_objects\":[{\"area\":%.2f,"
                      "\"bbox\":[%.4f,%.4f,%.4f,%.4f],\"id\":1,\"layer_height\":0.2,\"name\":\"%s\"}],"
                      "\"bed_type\":\"%s\",\"filament_colors\":[%s],\"filament_ids\":[%s],"
                      "\"first_extruder\":0,\"first_layer_time\":%.3f,\"is_seq_print\":false,"
                      "\"nozzle_diameter\":%.1f,\"version\":2}",
                      in.bbox_min_x, in.bbox_min_y, in.bbox_max_x, in.bbox_max_y,
                      (in.bbox_max_x - in.bbox_min_x) * (in.bbox_max_y - in.bbox_min_y),
                      in.bbox_min_x, in.bbox_min_y, in.bbox_max_x, in.bbox_max_y,
                      jsonName.c_str(), bedType.c_str(), colorList.c_str(), idList.c_str(),
                      in.first_layer_time_s, nd);
        z.add("Metadata/plate_1.json", buf);
        z.add("Metadata/filament_sequence.json",
              "{\"plate_1\":{\"nozzle_sequence\":[" + nozzleSequence + "],\"optimal_assignment\":[" + repeat("0", ",") +
              "],\"sequence\":[" + sequence + "]}}");

        if (in.project_settings_json && in.project_settings_json[0])
            z.add("Metadata/project_settings.config", std::string(in.project_settings_json), true);

        // Metadata/slice_info.config (wird vom Drucker vor dem Start geprüft)
        std::string plate = "  <plate>\n    <metadata key=\"index\" value=\"1\"/>\n";
        if (in.dual_nozzle) {
            plate += "    <metadata key=\"extruder_type\" value=\"0 1\"/>\n"
                     "    <metadata key=\"nozzle_volume_type\" value=\"0 0\"/>\n";
        }
        if (in.printer_model_id && in.printer_model_id[0])
            plate += std::string("    <metadata key=\"printer_model_id\" value=\"") + xmlEscape(in.printer_model_id) + "\"/>\n";
        std::snprintf(buf, sizeof buf,
                      "    <metadata key=\"nozzle_diameters\" value=\"%s\"/>\n"
                      "    <metadata key=\"timelapse_type\" value=\"0\"/>\n"
                      "    <metadata key=\"prediction\" value=\"%d\"/>\n"
                      "    <metadata key=\"weight\" value=\"%.2f\"/>\n"
                      "    <metadata key=\"pause_count\" value=\"0\"/>\n"
                      "    <metadata key=\"first_layer_time\" value=\"%.6f\"/>\n"
                      "    <metadata key=\"outside\" value=\"false\"/>\n"
                      "    <metadata key=\"support_used\" value=\"%s\"/>\n"
                      "    <metadata key=\"label_object_enabled\" value=\"false\"/>\n"
                      "    <metadata key=\"support_material_on_wipe_tower\" value=\"false\"/>\n"
                      "    <metadata key=\"enable_filament_dynamic_map\" value=\"false\"/>\n"
                      "    <metadata key=\"has_filament_switcher\" value=\"false\"/>\n"
                      "    <metadata key=\"multi_nozzle_diameter_mode\" value=\"0\"/>\n"
                      "    <metadata key=\"filament_maps\" value=\"%s\"/>\n"
                      "    <metadata key=\"limit_filament_maps\" value=\"%s\"/>\n"
                      "    <object identify_id=\"1\" name=\"%s\" skipped=\"false\" />\n",
                      in.dual_nozzle ? (std::to_string(nd).substr(0, 3) + "," + std::to_string(nd).substr(0, 3)).c_str()
                                     : std::to_string(nd).substr(0, 3).c_str(),
                      static_cast<int>(in.print_time_s), in.filament_g, in.first_layer_time_s,
                      in.support_used ? "true" : "false",
                      maps.c_str(), limits.c_str(), objName.c_str());
        plate += buf;
        for (size_t f = 0; f < nf; ++f) {
            std::snprintf(buf, sizeof buf,
                          "    <filament id=\"%d\" tray_info_idx=\"%s\" type=\"%s\" color=\"%s\" used_m=\"%.2f\" "
                          "used_g=\"%.2f\" group_id=\"%d\" nozzle_diameter=\"%.2f\" volume_type=\"Standard\" "
                          "used_for_object=\"true\" used_for_support=\"%s\" directly_used=\"true\" "
                          "total_load_time=\"0.00\" total_unload_time=\"0.00\"/>\n",
                          static_cast<int>(f + 1), xmlEscape(fils[f].tray_id).c_str(), xmlEscape(fils[f].type).c_str(),
                          xmlEscape(fils[f].color).c_str(), fils[f].used_m, fils[f].used_g, fils[f].nozzle, nd,
                          in.support_used && f == 0 ? "true" : "false");
            plate += buf;
        }
        for (int n = 0; n < 2; ++n) {
            if (std::none_of(fils.begin(), fils.end(), [&](const sl_package_filament& f) { return f.nozzle == n; })) continue;
            std::snprintf(buf, sizeof buf,
                          "    <nozzle id=\"%d\" extruder_id=\"%d\" nozzle_diameter=\"%.1f\" volume_type=\"Standard\"/>\n", n, n + 1, nd);
            plate += buf;
        }
        plate += "    <layer_filament_lists>\n";
        for (const auto& [key, ranges] : layerLists) {
            std::string list, rng;
            for (int f : key) { if (!list.empty()) list += " "; list += std::to_string(f); }
            for (const auto& q : ranges) {
                if (!rng.empty()) rng += ",";
                rng += std::to_string(q.first) + " " + std::to_string(q.second);
            }
            plate += "      <layer_filament_list filament_list=\"" + list + "\" layer_ranges=\"" + rng + "\" />\n";
        }
        plate += "    </layer_filament_lists>\n  </plate>\n";
        z.add("Metadata/slice_info.config",
              "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
              "<config>\n"
              "  <header>\n"
              "    <header_item key=\"X-BBL-Client-Type\" value=\"slicer\"/>\n"
              // Formatstand, zu dem die Datei kompatibel ist; OrcaSlicer kennzeichnet sich genauso
              "    <header_item key=\"X-BBL-Client-Version\" value=\"02.09.01.70\"/>\n"
              "    <header_item key=\"Lamina-Version\" value=\"" + appVersion + "\"/>\n"
              "  </header>\n" + plate + "</config>\n", true);
        z.finish();

        *out = static_cast<uint8_t*>(std::malloc(z.out.size()));
        if (!*out) return -1;
        std::memcpy(*out, z.out.data(), z.out.size());
        *outLen = z.out.size();
        return 0;
    } catch (...) {
        return -1;
    }
}

extern "C" void sl_free(void* p) { std::free(p); }

// ------------------------------------------------------------------ 3MF schreiben (Projekte)

namespace {

struct VertexKey {
    float x, y, z;
    bool operator==(const VertexKey& o) const { return x == o.x && y == o.y && z == o.z; }
};
struct VertexHash {
    size_t operator()(const VertexKey& k) const {
        uint32_t b[3];
        std::memcpy(b, &k, sizeof b);
        uint64_t h = b[0] * 0x9E3779B97F4A7C15ull;
        h = (h ^ (h >> 29) ^ b[1]) * 0xBF58476D1CE4E5B9ull;
        h = (h ^ (h >> 32) ^ b[2]) * 0x94D049BB133111EBull;
        return static_cast<size_t>(h ^ (h >> 31));
    }
};

// paint: Bemalung je Dreieck, nullptr = keine
void writeMesh(std::string& xml, const std::vector<float>& tris, const std::vector<const std::string*>* paint = nullptr) {
    std::unordered_map<VertexKey, uint32_t, VertexHash> ids;
    std::vector<uint32_t> index;
    index.reserve(tris.size() / 3);
    ids.reserve(tris.size() / 12);
    char buf[128];
    xml += "   <mesh>\n    <vertices>\n";
    for (size_t i = 0; i + 2 < tris.size(); i += 3) {
        const VertexKey k{tris[i] + 0.0f, tris[i + 1] + 0.0f, tris[i + 2] + 0.0f}; // -0 wird 0
        const auto r = ids.emplace(k, static_cast<uint32_t>(ids.size()));
        index.push_back(r.first->second);
        if (!r.second) continue;
        std::snprintf(buf, sizeof buf, "     <vertex x=\"%.9g\" y=\"%.9g\" z=\"%.9g\"/>\n", k.x, k.y, k.z);
        xml += buf;
    }
    xml += "    </vertices>\n    <triangles>\n";
    for (size_t i = 0; i + 2 < index.size(); i += 3) {
        // Flächen ohne Ausdehnung sind im 3MF nicht erlaubt
        if (index[i] == index[i + 1] || index[i + 1] == index[i + 2] || index[i] == index[i + 2]) continue;
        std::snprintf(buf, sizeof buf, "     <triangle v1=\"%u\" v2=\"%u\" v3=\"%u\"", index[i], index[i + 1], index[i + 2]);
        xml += buf;
        if (const std::string* p = paint ? (*paint)[i / 3] : nullptr) xml += " paint_color=\"" + *p + "\"";
        xml += "/>\n";
    }
    xml += "    </triangles>\n   </mesh>\n";
}

} // namespace

extern "C" int sl_3mf_write(const sl_mesh* const* meshes, const char* const* names, int meshCount,
                            const int32_t* itemMeshes, const double* itemTransforms, int itemCount,
                            const char* projectJson, uint8_t** out, size_t* outLen) {
    if (!meshes || meshCount <= 0 || !itemMeshes || !itemTransforms || itemCount <= 0 || !out || !outLen) return -1;
    try {
        std::string xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            "<model unit=\"millimeter\" xml:lang=\"de-DE\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\">\n"
            " <metadata name=\"Application\">Lamina</metadata>\n <resources>\n";
        std::string config = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n"; // Farben je Teil
        bool colored = false;
        int nextId = meshCount + 1;
        for (int i = 0; i < meshCount; ++i) {
            if (!meshes[i]) return -1;
            const sw::Mesh& m = meshes[i]->m;
            if (m.slots > 1) {
                // Mehrfarbig: jedes Teil ein eigenes Objekt, darüber eines, das sie zusammenhält
                colored = true;
                const size_t nv = m.volumes(), nt = m.tris.size() / 9;
                std::vector<std::vector<float>> tris(nv);
                std::vector<std::vector<const std::string*>> paint(nv);
                size_t next = 0;
                for (size_t t = 0; t < nt; ++t) {
                    const size_t v = m.volumeOf.empty() ? 0 : m.volumeOf[t];
                    tris[v].insert(tris[v].end(), m.tris.begin() + static_cast<long>(t * 9), m.tris.begin() + static_cast<long>(t * 9 + 9));
                    const bool here = next < m.paint.size() && m.paint[next].first == t;
                    paint[v].push_back(here ? &m.paint[next].second : nullptr);
                    if (here) ++next;
                }
                config += "  <object id=\"" + std::to_string(i + 1) + "\">\n    <metadata key=\"name\" value=\"" + xmlEscape(names ? names[i] : "") + "\"/>\n";
                std::string comps;
                auto part = [&](const std::vector<float>& t, const std::vector<const std::string*>* p, int slot, const char* kind) {
                    const std::string id = std::to_string(nextId++);
                    xml += "  <object id=\"" + id + "\" type=\"model\">\n";
                    writeMesh(xml, t, p);
                    xml += "  </object>\n";
                    comps += "    <component objectid=\"" + id + "\"/>\n";
                    config += "    <part id=\"" + id + "\" subtype=\"" + kind + "\">\n      <metadata key=\"extruder\" value=\"" + std::to_string(slot + 1) + "\"/>\n    </part>\n";
                };
                for (size_t v = 0; v < nv; ++v) part(tris[v], &paint[v], m.volumeSlot.empty() ? 0 : m.volumeSlot[v], "normal_part");
                for (const auto& x : m.modifiers) part(x.tris, nullptr, x.slot, "modifier_part");
                config += "  </object>\n";
                xml += "  <object id=\"" + std::to_string(i + 1) + "\" type=\"model\" name=\"" + xmlEscape(names ? names[i] : "") + "\">\n   <components>\n" + comps + "   </components>\n  </object>\n";
                continue;
            }
            xml += "  <object id=\"" + std::to_string(i + 1) + "\" type=\"model\" name=\"" + xmlEscape(names ? names[i] : "") + "\">\n";
            writeMesh(xml, meshes[i]->m.tris);
            xml += "  </object>\n";
        }
        xml += " </resources>\n <build>\n";
        for (int i = 0; i < itemCount; ++i) {
            if (itemMeshes[i] < 0 || itemMeshes[i] >= meshCount) return -1;
            const double* t = itemTransforms + 16 * i;
            xml += "  <item objectid=\"" + std::to_string(itemMeshes[i] + 1) + "\" transform=\"";
            for (int c = 0; c < 4; ++c)
                for (int r = 0; r < 3; ++r) {
                    char buf[40];
                    std::snprintf(buf, sizeof buf, c || r ? " %.9g" : "%.9g", t[c * 4 + r]);
                    xml += buf;
                }
            xml += "\"/>\n";
        }
        xml += " </build>\n</model>\n";

        ZipWriter zip;
        zip.add("[Content_Types].xml",
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\n"
                " <Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\n"
                " <Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/>\n"
                " <Default Extension=\"json\" ContentType=\"application/json\"/>\n"
                " <Default Extension=\"config\" ContentType=\"text/xml\"/>\n</Types>\n");
        zip.add("_rels/.rels",
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\n"
                " <Relationship Target=\"/3D/3dmodel.model\" Id=\"rel-1\" "
                "Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/>\n</Relationships>\n");
        zip.add("3D/3dmodel.model", xml, true);
        if (colored) zip.add("Metadata/model_settings.config", config + "</config>\n", true);
        if (projectJson && *projectJson) zip.add("Metadata/lamina_project.json", projectJson, true);
        zip.finish();
        *out = static_cast<uint8_t*>(std::malloc(zip.out.size()));
        if (!*out) return -1;
        std::memcpy(*out, zip.out.data(), zip.out.size());
        *outLen = zip.out.size();
        return 0;
    } catch (...) {
        return -1;
    }
}
