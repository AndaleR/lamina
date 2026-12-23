// Lamina – Spülmengen beim Filamentwechsel.
// Messwerte und Farbabstand (CIEDE2000) aus Bambu Studio (resources/flush, FlushVolPredictor.cpp),
// AGPL-3.0, Copyright Bambu Lab und Mitwirkende. Für Lamina angepasst am 22.12.2026.
#include "engine.hpp"

#include <algorithm>
#include <cmath>
#include <tuple>

namespace {

using std::atan2; using std::cos; using std::exp; using std::fabs; using std::pow; using std::sin; using std::sqrt;
constexpr double kPi = 3.14159265358979323846;

struct RGBColor { int r, g, b; };
struct LABColor { double l, a, b; LABColor(double l_, double a_, double b_) : l(l_), a(a_), b(b_) {} };
struct Row { uint32_t from, to; int flush; };

const uint32_t kColorsSingle[] = {0x000000, 0xC12E1F, 0x00AE42, 0x545454, 0xD1D3D5, 0x5B6579, 0xF4EE2A, 0x9D432C, 0x5E43B7, 0x0A2989, 0xFF6A13, 0x8E9089};
const Row kRowsSingle[] = {
    {0x000000, 0xF4EE2A, 450}, {0x000000, 0x5E43B7, 330}, {0xC12E1F, 0xF4EE2A, 420}, {0xC12E1F, 0xFF6A13, 210},
    {0x00AE42, 0xD1D3D5, 330}, {0x00AE42, 0xF4EE2A, 240}, {0x00AE42, 0xFF6A13, 270}, {0x545454, 0x00AE42, 180},
    {0x545454, 0xD1D3D5, 240}, {0x545454, 0xF4EE2A, 270}, {0x545454, 0x5E43B7, 120}, {0x545454, 0xFF6A13, 300},
    {0x545454, 0x8E9089, 120}, {0xD1D3D5, 0xF4EE2A, 120}, {0xD1D3D5, 0xFF6A13, 150}, {0x5B6579, 0xC12E1F, 120},
    {0x5B6579, 0x00AE42, 90}, {0x5B6579, 0xD1D3D5, 120}, {0x5B6579, 0xF4EE2A, 180}, {0x5B6579, 0x9D432C, 120},
    {0x5B6579, 0x0A2989, 90}, {0x5B6579, 0xFF6A13, 180}, {0x5B6579, 0x8E9089, 90}, {0xF4EE2A, 0x000000, 120},
    {0xF4EE2A, 0xC12E1F, 90}, {0xF4EE2A, 0x00AE42, 150}, {0xF4EE2A, 0x9D432C, 150}, {0xF4EE2A, 0xFF6A13, 90},
    {0x9D432C, 0x00AE42, 240}, {0x9D432C, 0xD1D3D5, 300}, {0x9D432C, 0xF4EE2A, 270}, {0x9D432C, 0xFF6A13, 180},
    {0x9D432C, 0x8E9089, 210}, {0x5E43B7, 0x00AE42, 180}, {0x5E43B7, 0xD1D3D5, 270}, {0x5E43B7, 0xF4EE2A, 270},
    {0x5E43B7, 0x9D432C, 150}, {0x5E43B7, 0xFF6A13, 270}, {0x5E43B7, 0x8E9089, 210}, {0x0A2989, 0xC12E1F, 330},
    {0x0A2989, 0x00AE42, 210}, {0x0A2989, 0x545454, 150}, {0x0A2989, 0xD1D3D5, 450}, {0x0A2989, 0x5B6579, 240},
    {0x0A2989, 0x9D432C, 270}, {0x0A2989, 0x5E43B7, 180}, {0x0A2989, 0xFF6A13, 390}, {0x0A2989, 0x8E9089, 270},
    {0xFF6A13, 0xC12E1F, 90}, {0xFF6A13, 0xD1D3D5, 210}, {0xFF6A13, 0xF4EE2A, 210}, {0xFF6A13, 0x9D432C, 120},
    {0xFF6A13, 0x8E9089, 180}, {0x8E9089, 0xC12E1F, 150}, {0x8E9089, 0x00AE42, 120}, {0x8E9089, 0xD1D3D5, 150},
    {0x8E9089, 0xF4EE2A, 270}, {0x8E9089, 0xFF6A13, 150},
};

const uint32_t kColorsDual[] = {0x000000, 0xFFFFFF, 0x545454, 0x8E9089, 0xC12E1F, 0xF4EE2A, 0x0086D6, 0xF7E6DE, 0x00AE42, 0x5E43B7, 0x482960, 0x0056B8, 0xFEC600, 0xEC008C, 0xF5547C, 0x6F5034, 0xFF9016, 0x00B1B7, 0xBECF00};
const Row kRowsDual[] = {
    {0x000000, 0xFFFFFF, 900}, {0x000000, 0x545454, 450}, {0x000000, 0x8E9089, 540}, {0x000000, 0xC12E1F, 600},
    {0x000000, 0xF4EE2A, 900}, {0x000000, 0x0086D6, 570}, {0x000000, 0xF7E6DE, 900}, {0x000000, 0x00AE42, 810},
    {0x000000, 0x5E43B7, 480}, {0x000000, 0x482960, 270}, {0x000000, 0x0056B8, 540}, {0x000000, 0xFEC600, 900},
    {0x000000, 0xEC008C, 900}, {0x000000, 0xF5547C, 900}, {0x000000, 0xFF9016, 900}, {0x000000, 0x00B1B7, 630},
    {0x000000, 0xBECF00, 900}, {0xFFFFFF, 0x000000, 90}, {0xFFFFFF, 0x545454, 240}, {0xFFFFFF, 0x8E9089, 120},
    {0xFFFFFF, 0xC12E1F, 90}, {0xFFFFFF, 0xF4EE2A, 90}, {0xFFFFFF, 0x0086D6, 90}, {0xFFFFFF, 0xF7E6DE, 90},
    {0xFFFFFF, 0x00AE42, 120}, {0xFFFFFF, 0x5E43B7, 90}, {0xFFFFFF, 0x0056B8, 90}, {0xFFFFFF, 0xFEC600, 150},
    {0xFFFFFF, 0xEC008C, 150}, {0xFFFFFF, 0xF5547C, 120}, {0xFFFFFF, 0x6F5034, 120}, {0xFFFFFF, 0xFF9016, 120},
    {0xFFFFFF, 0x00B1B7, 120}, {0xFFFFFF, 0xBECF00, 90}, {0x545454, 0x000000, 90}, {0x545454, 0xFFFFFF, 360},
    {0x545454, 0x8E9089, 120}, {0x545454, 0xC12E1F, 270}, {0x545454, 0xF4EE2A, 330}, {0x545454, 0x0086D6, 270},
    {0x545454, 0xF7E6DE, 390}, {0x545454, 0x00AE42, 270}, {0x545454, 0x5E43B7, 120}, {0x545454, 0x482960, 150},
    {0x545454, 0x0056B8, 180}, {0x545454, 0xFEC600, 300}, {0x545454, 0xEC008C, 240}, {0x545454, 0xF5547C, 300},
    {0x545454, 0x6F5034, 120}, {0x545454, 0xFF9016, 240}, {0x545454, 0x00B1B7, 270}, {0x545454, 0xBECF00, 300},
    {0x8E9089, 0x000000, 270}, {0x8E9089, 0xFFFFFF, 330}, {0x8E9089, 0x545454, 300}, {0x8E9089, 0xC12E1F, 240},
    {0x8E9089, 0xF4EE2A, 240}, {0x8E9089, 0x0086D6, 240}, {0x8E9089, 0xF7E6DE, 390}, {0x8E9089, 0x00AE42, 210},
    {0x8E9089, 0x5E43B7, 270}, {0x8E9089, 0x482960, 300}, {0x8E9089, 0x0056B8, 180}, {0x8E9089, 0xFEC600, 240},
    {0x8E9089, 0xEC008C, 240}, {0x8E9089, 0xF5547C, 240}, {0x8E9089, 0x6F5034, 210}, {0x8E9089, 0xFF9016, 240},
    {0x8E9089, 0x00B1B7, 210}, {0x8E9089, 0xBECF00, 270}, {0xC12E1F, 0x000000, 150}, {0xC12E1F, 0xFFFFFF, 900},
    {0xC12E1F, 0x545454, 300}, {0xC12E1F, 0x8E9089, 570}, {0xC12E1F, 0xF4EE2A, 450}, {0xC12E1F, 0x0086D6, 390},
    {0xC12E1F, 0xF7E6DE, 630}, {0xC12E1F, 0x00AE42, 420}, {0xC12E1F, 0x5E43B7, 330}, {0xC12E1F, 0x482960, 210},
    {0xC12E1F, 0x0056B8, 300}, {0xC12E1F, 0xFEC600, 660}, {0xC12E1F, 0xEC008C, 240}, {0xC12E1F, 0xF5547C, 180},
    {0xC12E1F, 0x6F5034, 210}, {0xC12E1F, 0xFF9016, 270}, {0xC12E1F, 0x00B1B7, 540}, {0xC12E1F, 0xBECF00, 360},
    {0xF4EE2A, 0x000000, 150}, {0xF4EE2A, 0xFFFFFF, 900}, {0xF4EE2A, 0x545454, 390}, {0xF4EE2A, 0x8E9089, 450},
    {0xF4EE2A, 0xC12E1F, 180}, {0xF4EE2A, 0x0086D6, 270}, {0xF4EE2A, 0xF7E6DE, 570}, {0xF4EE2A, 0x00AE42, 120},
    {0xF4EE2A, 0x5E43B7, 330}, {0xF4EE2A, 0x482960, 330}, {0xF4EE2A, 0x0056B8, 240}, {0xF4EE2A, 0xFEC600, 90},
    {0xF4EE2A, 0xEC008C, 330}, {0xF4EE2A, 0xF5547C, 420}, {0xF4EE2A, 0x6F5034, 240}, {0xF4EE2A, 0xFF9016, 150},
    {0xF4EE2A, 0x00B1B7, 360}, {0xF4EE2A, 0xBECF00, 240}, {0x0086D6, 0x000000, 150}, {0x0086D6, 0xFFFFFF, 420},
    {0x0086D6, 0x545454, 120}, {0x0086D6, 0x8E9089, 480}, {0x0086D6, 0xC12E1F, 240}, {0x0086D6, 0xF4EE2A, 360},
    {0x0086D6, 0xF7E6DE, 390}, {0x0086D6, 0x00AE42, 120}, {0x0086D6, 0x5E43B7, 150}, {0x0086D6, 0x482960, 150},
    {0x0086D6, 0x0056B8, 120}, {0x0086D6, 0xEC008C, 330}, {0x0086D6, 0xF5547C, 330}, {0x0086D6, 0x6F5034, 150},
    {0x0086D6, 0xFF9016, 300}, {0x0086D6, 0x00B1B7, 150}, {0x0086D6, 0xBECF00, 270}, {0xF7E6DE, 0x000000, 90},
    {0xF7E6DE, 0xFFFFFF, 90}, {0xF7E6DE, 0x545454, 120}, {0xF7E6DE, 0x8E9089, 120}, {0xF7E6DE, 0xC12E1F, 90},
    {0xF7E6DE, 0xF4EE2A, 60}, {0xF7E6DE, 0x0086D6, 90}, {0xF7E6DE, 0x00AE42, 90}, {0xF7E6DE, 0x5E43B7, 90},
    {0xF7E6DE, 0x482960, 120}, {0xF7E6DE, 0x0056B8, 120}, {0xF7E6DE, 0xFEC600, 120}, {0xF7E6DE, 0xEC008C, 150},
    {0xF7E6DE, 0xF5547C, 120}, {0xF7E6DE, 0x6F5034, 150}, {0xF7E6DE, 0xFF9016, 120}, {0xF7E6DE, 0x00B1B7, 90},
    {0xF7E6DE, 0xBECF00, 120}, {0x00AE42, 0x000000, 150}, {0x00AE42, 0xFFFFFF, 900}, {0x00AE42, 0x545454, 240},
    {0x00AE42, 0x8E9089, 330}, {0x00AE42, 0xC12E1F, 210}, {0x00AE42, 0xF4EE2A, 270}, {0x00AE42, 0xF7E6DE, 360},
    {0x00AE42, 0x5E43B7, 180}, {0x00AE42, 0x482960, 180}, {0x00AE42, 0x0056B8, 240}, {0x00AE42, 0xFEC600, 300},
    {0x00AE42, 0xEC008C, 300}, {0x00AE42, 0xF5547C, 390}, {0x00AE42, 0x6F5034, 180}, {0x00AE42, 0xFF9016, 300},
    {0x00AE42, 0x00B1B7, 360}, {0x00AE42, 0xBECF00, 270}, {0x5E43B7, 0x000000, 90}, {0x5E43B7, 0xFFFFFF, 630},
    {0x5E43B7, 0x545454, 150}, {0x5E43B7, 0x8E9089, 210}, {0x5E43B7, 0xC12E1F, 210}, {0x5E43B7, 0xF4EE2A, 330},
    {0x5E43B7, 0x0086D6, 180}, {0x5E43B7, 0xF7E6DE, 510}, {0x5E43B7, 0x00AE42, 240}, {0x5E43B7, 0x482960, 150},
    {0x5E43B7, 0x0056B8, 120}, {0x5E43B7, 0xFEC600, 540}, {0x5E43B7, 0xEC008C, 270}, {0x5E43B7, 0xF5547C, 420},
    {0x5E43B7, 0x6F5034, 150}, {0x5E43B7, 0xFF9016, 330}, {0x5E43B7, 0x00B1B7, 270}, {0x5E43B7, 0xBECF00, 330},
    {0x482960, 0x000000, 90}, {0x482960, 0xFFFFFF, 900}, {0x482960, 0x545454, 240}, {0x482960, 0x8E9089, 510},
    {0x482960, 0xC12E1F, 360}, {0x482960, 0xF4EE2A, 420}, {0x482960, 0x0086D6, 330}, {0x482960, 0xF7E6DE, 510},
    {0x482960, 0x00AE42, 390}, {0x482960, 0x5E43B7, 270}, {0x482960, 0x0056B8, 300}, {0x482960, 0xFEC600, 660},
    {0x482960, 0xEC008C, 360}, {0x482960, 0xF5547C, 510}, {0x482960, 0x6F5034, 180}, {0x482960, 0xFF9016, 540},
    {0x482960, 0x00B1B7, 450}, {0x482960, 0xBECF00, 600}, {0x0056B8, 0x000000, 90}, {0x0056B8, 0xFFFFFF, 780},
    {0x0056B8, 0x545454, 270}, {0x0056B8, 0x8E9089, 270}, {0x0056B8, 0xC12E1F, 330}, {0x0056B8, 0xF4EE2A, 630},
    {0x0056B8, 0x0086D6, 180}, {0x0056B8, 0xF7E6DE, 840}, {0x0056B8, 0x00AE42, 270}, {0x0056B8, 0x5E43B7, 270},
    {0x0056B8, 0x482960, 150}, {0x0056B8, 0xFEC600, 630}, {0x0056B8, 0xEC008C, 450}, {0x0056B8, 0x6F5034, 240},
    {0x0056B8, 0xFF9016, 510}, {0x0056B8, 0x00B1B7, 240}, {0x0056B8, 0xBECF00, 510}, {0xFEC600, 0x000000, 90},
    {0xFEC600, 0xFFFFFF, 900}, {0xFEC600, 0x545454, 390}, {0xFEC600, 0x8E9089, 600}, {0xFEC600, 0xC12E1F, 180},
    {0xFEC600, 0xF4EE2A, 150}, {0xFEC600, 0x0086D6, 330}, {0xFEC600, 0xF7E6DE, 600}, {0xFEC600, 0x00AE42, 180},
    {0xFEC600, 0x5E43B7, 270}, {0xFEC600, 0x482960, 330}, {0xFEC600, 0x0056B8, 300}, {0xFEC600, 0xEC008C, 390},
    {0xFEC600, 0xF5547C, 570}, {0xFEC600, 0x6F5034, 240}, {0xFEC600, 0xFF9016, 150}, {0xFEC600, 0x00B1B7, 510},
    {0xFEC600, 0xBECF00, 300}, {0xEC008C, 0x000000, 90}, {0xEC008C, 0xFFFFFF, 900}, {0xEC008C, 0x545454, 240},
    {0xEC008C, 0x8E9089, 270}, {0xEC008C, 0xC12E1F, 120}, {0xEC008C, 0xF4EE2A, 360}, {0xEC008C, 0x0086D6, 270},
    {0xEC008C, 0xF7E6DE, 660}, {0xEC008C, 0x00AE42, 330}, {0xEC008C, 0x5E43B7, 270}, {0xEC008C, 0x482960, 270},
    {0xEC008C, 0x0056B8, 210}, {0xEC008C, 0xFEC600, 510}, {0xEC008C, 0xF5547C, 120}, {0xEC008C, 0x6F5034, 180},
    {0xEC008C, 0x00B1B7, 360}, {0xEC008C, 0xBECF00, 570}, {0xF5547C, 0x000000, 90}, {0xF5547C, 0xFFFFFF, 900},
    {0xF5547C, 0x545454, 180}, {0xF5547C, 0x8E9089, 180}, {0xF5547C, 0xC12E1F, 150}, {0xF5547C, 0xF4EE2A, 270},
    {0xF5547C, 0x0086D6, 270}, {0xF5547C, 0xF7E6DE, 540}, {0xF5547C, 0x00AE42, 300}, {0xF5547C, 0x5E43B7, 210},
    {0xF5547C, 0x482960, 240}, {0xF5547C, 0x0056B8, 210}, {0xF5547C, 0xFEC600, 330}, {0xF5547C, 0xEC008C, 120},
    {0xF5547C, 0x6F5034, 180}, {0xF5547C, 0xFF9016, 150}, {0xF5547C, 0x00B1B7, 300}, {0xF5547C, 0xBECF00, 330},
    {0x6F5034, 0x000000, 180}, {0x6F5034, 0xFFFFFF, 660}, {0x6F5034, 0x545454, 180}, {0x6F5034, 0x8E9089, 240},
    {0x6F5034, 0xC12E1F, 240}, {0x6F5034, 0xF4EE2A, 390}, {0x6F5034, 0x0086D6, 330}, {0x6F5034, 0xF7E6DE, 420},
    {0x6F5034, 0x00AE42, 300}, {0x6F5034, 0x5E43B7, 300}, {0x6F5034, 0x482960, 180}, {0x6F5034, 0x0056B8, 300},
    {0x6F5034, 0xFEC600, 270}, {0x6F5034, 0xEC008C, 210}, {0x6F5034, 0xF5547C, 240}, {0x6F5034, 0xFF9016, 240},
    {0x6F5034, 0x00B1B7, 270}, {0x6F5034, 0xBECF00, 360}, {0xFF9016, 0xFFFFFF, 900}, {0xFF9016, 0x545454, 240},
    {0xFF9016, 0x8E9089, 270}, {0xFF9016, 0xC12E1F, 150}, {0xFF9016, 0xF4EE2A, 330}, {0xFF9016, 0x0086D6, 240},
    {0xFF9016, 0xF7E6DE, 390}, {0xFF9016, 0x00AE42, 240}, {0xFF9016, 0x5E43B7, 270}, {0xFF9016, 0x482960, 180},
    {0xFF9016, 0x0056B8, 240}, {0xFF9016, 0xFEC600, 210}, {0xFF9016, 0xEC008C, 210}, {0xFF9016, 0xF5547C, 210},
    {0xFF9016, 0x6F5034, 180}, {0xFF9016, 0x00B1B7, 300}, {0xFF9016, 0xBECF00, 270}, {0x00B1B7, 0x000000, 210},
    {0x00B1B7, 0xFFFFFF, 480}, {0x00B1B7, 0x545454, 300}, {0x00B1B7, 0x8E9089, 180}, {0x00B1B7, 0xC12E1F, 300},
    {0x00B1B7, 0xF4EE2A, 300}, {0x00B1B7, 0x0086D6, 150}, {0x00B1B7, 0xF7E6DE, 390}, {0x00B1B7, 0x00AE42, 120},
    {0x00B1B7, 0x5E43B7, 270}, {0x00B1B7, 0x482960, 270}, {0x00B1B7, 0x0056B8, 150}, {0x00B1B7, 0xFEC600, 330},
    {0x00B1B7, 0xEC008C, 270}, {0x00B1B7, 0xF5547C, 270}, {0x00B1B7, 0x6F5034, 210}, {0x00B1B7, 0xFF9016, 270},
    {0x00B1B7, 0xBECF00, 240}, {0xBECF00, 0x000000, 270}, {0xBECF00, 0xFFFFFF, 450}, {0xBECF00, 0x545454, 270},
    {0xBECF00, 0x8E9089, 270}, {0xBECF00, 0xC12E1F, 150}, {0xBECF00, 0xF4EE2A, 90}, {0xBECF00, 0x0086D6, 300},
    {0xBECF00, 0xF7E6DE, 300}, {0xBECF00, 0x00AE42, 180}, {0xBECF00, 0x5E43B7, 270}, {0xBECF00, 0x482960, 210},
    {0xBECF00, 0x0056B8, 240}, {0xBECF00, 0xFEC600, 210}, {0xBECF00, 0xEC008C, 240}, {0xBECF00, 0xF5547C, 150},
    {0xBECF00, 0x6F5034, 150}, {0xBECF00, 0xFF9016, 150}, {0xBECF00, 0x00B1B7, 270},
};

static double deg_to_rad(double deg) {
    return deg * kPi / 180.0;
}

LABColor RGB2LAB(const RGBColor& color) {
    using XYZColor = std::tuple<double, double, double>;
    auto gamma = [](double x) {
        if (x > 0.04045)
            return pow((x + 0.055) / 1.055, 2.4);
        else
            return x / 12.92;
        };
    auto RGB2XYZ = [gamma](const RGBColor& color)->XYZColor {
        double R = gamma(static_cast<double>(color.r) / 255.0) * 100;
        double G = gamma(static_cast<double>(color.g) / 255.0) * 100;
        double B = gamma(static_cast<double>(color.b) / 255.0) * 100;

        double x = 0.412453 * R + 0.357580 * G + 0.180423 * B;
        double y = 0.212671 * R + 0.715160 * G + 0.072169 * B;
        double z = 0.019334 * R + 0.119193 * G + 0.950227 * B;
        return { x,y,z };
        };

    static const double XN = 95.0489;
    static const double YN = 100;
    static const double ZN = 108.8840;

    auto f = [](double t) {
        static const double threshold = 0.008856f;
        if (t > threshold)
            return pow(t, 1.0 / 3.0);
        else
            return 7.787 * t + 0.137931;
        };

    auto xyz_color = RGB2XYZ(color);
    double x = std::get<0>(xyz_color);
    double y = std::get<1>(xyz_color);
    double z = std::get<2>(xyz_color);
    double xn = f(x / XN);
    double yn = f(y / YN);
    double zn = f(z / ZN);

    double L = 116.0 * yn - 16.0;
    double A = 500.0 * (xn - yn);
    double B = 200.0 * (yn - zn);
    return LABColor(L, A, B);
}

float calc_color_distance(const LABColor& lab1, const LABColor& lab2)
{
    static const double pow_25_to_7 = pow(25, 7);

    const double C1 = sqrt(lab1.a * lab1.a + lab1.b * lab1.b);
    const double C2 = sqrt(lab2.a * lab2.a + lab2.b * lab2.b);
    const double CMean = (C1 + C2) / 2.0;
    const double pow_CMean_to_7 = pow(CMean, 7);
    const double G = 0.5 * (1 - sqrt(pow_CMean_to_7 / (pow_CMean_to_7 + pow_25_to_7)));

    const double p_l1 = lab1.l;
    const double p_l2 = lab2.l;
    const double p_a1 = (1. + G) * lab1.a;
    const double p_a2 = (1. + G) * lab2.a;
    const double p_b1 = lab1.b;
    const double p_b2 = lab2.b;
    const double p_c1 = sqrt(p_a1 * p_a1 + p_b1 * p_b1);
    const double p_c2 = sqrt(p_a2 * p_a2 + p_b2 * p_b2);
    double p_h1;
    if (p_a1 == 0 && p_b1 == 0)
        p_h1 = 0;
    else {
        p_h1 = atan2(p_b1, p_a1);
        if (p_h1 < 0)
            p_h1 += kPi * 2;
    }
    double p_h2;
    if (p_a2 == 0 && p_b2 == 0)
        p_h2 = 0;
    else {
        p_h2 = atan2(p_b2, p_a2);
        if (p_h2 < 0)
            p_h2 += kPi * 2;
    }

    const double delta_L = p_l2 - p_l1;
    const double delta_C = p_c2 - p_c1;

    double delta_H;
    const double p_c_multi = p_c1 * p_c2;
    if (p_c_multi == 0)
        delta_H = 0;
    else {
        delta_H = p_h2 - p_h1;
        if (delta_H < -kPi)
            delta_H += 2 * kPi;
        else if (delta_H > kPi)
            delta_H -= 2 * kPi;
        delta_H = 2 * sqrt(p_c_multi) * sin(delta_H / 2.);
    }


    double p_L_mean = (p_l1 + p_l2) / 2.0;
    double p_C_mean = (p_c1 + p_c2) / 2.0;

    double p_H_mean, p_H_sum = p_h1 + p_h2;
    if (p_c1 * p_c2 == 0) {
        p_H_mean = p_H_sum;
    }
    else {
        if (fabs(p_h1 - p_h2) <= kPi)
            p_H_mean = p_H_sum / 2;
        else {
            if (p_H_sum < 2 * kPi)
                p_H_mean = (p_H_sum + 2 * kPi) / 2.0;
            else
                p_H_mean = (p_H_sum - 2 * kPi) / 2.0;
        }
    }

    const double T = 1 - 0.17 * cos(p_H_mean - deg_to_rad(30)) + 0.24 * cos(2 * p_H_mean) + 0.32 * cos(3 * p_H_mean + deg_to_rad(6)) - 0.2 * cos(4 * p_H_mean - deg_to_rad(63));
    const double dtheta = deg_to_rad(30) * exp(-pow((p_H_mean - deg_to_rad(275)) / deg_to_rad(25), 2));

    const double pow_p_cmean_to_7 = pow(p_C_mean, 7);
    const double R_C = 2 * sqrt(pow_p_cmean_to_7 / (pow_p_cmean_to_7 + pow_25_to_7));

    const double pow_p_lmean_to_2 = pow(p_L_mean - 50, 2);
    const double S_L = 1 + (0.015 * pow_p_lmean_to_2) / sqrt(20 + pow_p_lmean_to_2);
    const double S_C = 1 + 0.045 * p_C_mean;
    const double S_H = 1 + 0.015 * p_C_mean * T;
    const double R_T = -sin(2 * dtheta) * R_C;

    const double K_L = 1.0, K_C = 1.0, K_H = 1.0;

    double de = sqrt(
        pow(delta_L / (K_L * S_L), 2) + pow(delta_C / (K_C * S_C), 2) + pow(delta_H / (K_H * S_H), 2) + (R_T * (delta_C / (K_C * S_C)) * (delta_H / (K_H * S_H)))
    );
    return de;
}

float calc_color_distance(const RGBColor& color1, const RGBColor& color2) {
    LABColor lab1 = RGB2LAB(color1);
    LABColor lab2 = RGB2LAB(color2);
    return calc_color_distance(lab1, lab2);
}

RGBColor rgb(uint32_t c) { return {static_cast<int>((c >> 16) & 255), static_cast<int>((c >> 8) & 255), static_cast<int>(c & 255)}; }

template <size_t C, size_t R>
int lookup(const uint32_t (&colors)[C], const Row (&rows)[R], uint32_t from, uint32_t to) {
    const auto similar = [&](uint32_t c) -> int64_t {
        for (uint32_t k : colors) if (calc_color_distance(rgb(k), rgb(c)) <= 5.0) return k;
        return -1;
    };
    const int64_t a = similar(from), b = similar(to);
    if (a < 0 || b < 0) return -1;
    for (const Row& r : rows) if (r.from == a && r.to == b) return r.flush;
    return -1;
}

} // namespace

int sw::measuredFlush(uint32_t from, uint32_t to, bool dual) {
    return dual ? lookup(kColorsDual, kRowsDual, from, to) : lookup(kColorsSingle, kRowsSingle, from, to);
}
