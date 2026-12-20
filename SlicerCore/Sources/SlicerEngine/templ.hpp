// Schichtwerk – Auswertung von G-Code-Vorlagen im Stil von Bambu Studio / PrusaSlicer
// Unterstützt: [variable], {ausdruck}, {if …}{elsif …}{else}{endif},
// Arithmetik, Vergleiche, &&/||/!, ?:, =~ /regex/, min/max/ceil/floor/round/int/abs.
#pragma once

#include <map>
#include <string>
#include <vector>

namespace sw {

struct TemplateVars {
    // Jede Variable ist ein Vektor aus Texten; Skalare haben genau einen Eintrag.
    std::map<std::string, std::vector<std::string>> values;

    void set(const std::string& k, const std::string& v) { values[k] = {v}; }
    void set(const std::string& k, double v);
    void set(const std::string& k, int v) { values[k] = {std::to_string(v)}; }
    void setVec(const std::string& k, const std::vector<std::string>& v) { values[k] = v; }
    bool has(const std::string& k) const { return values.count(k) != 0; }

    // Format: eine Zeile pro Variable: name<TAB>wert1<0x1F>wert2…
    void parse(const std::string& text);
};

// Gibt false zurück und füllt error, wenn die Vorlage nicht ausgewertet werden kann.
bool expandTemplate(const std::string& tpl, const TemplateVars& vars, std::string& out, std::string& error);

// Zahl wie Bambu Studio formatieren (ohne überflüssige Nullen)
std::string formatNumber(double v);

} // namespace sw
