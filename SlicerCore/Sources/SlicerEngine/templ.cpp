// Schichtwerk – Vorlagen-Auswertung (Bambu-Studio-kompatibel)
#include "templ.hpp"

#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <memory>
#include <regex>
#include <stdexcept>

namespace sw {

std::string formatNumber(double v) {
    // wie Bambu Studio: höchstens 6 signifikante Stellen, ohne überflüssige Nullen
    if (!std::isfinite(v)) return "0";
    if (std::fabs(v) < 5e-7) return "0";
    char b[64];
    std::snprintf(b, sizeof b, "%.6g", v);
    std::string s = b;
    if (s.find('e') != std::string::npos || s.find('E') != std::string::npos) {
        std::snprintf(b, sizeof b, "%.4f", v);
        s = b;
        if (s.find('.') != std::string::npos) {
            while (!s.empty() && s.back() == '0') s.pop_back();
            if (!s.empty() && s.back() == '.') s.pop_back();
        }
    }
    return s;
}

void TemplateVars::set(const std::string& k, double v) { values[k] = {formatNumber(v)}; }

void TemplateVars::parse(const std::string& text) {
    size_t p = 0;
    while (p < text.size()) {
        size_t e = text.find('\n', p);
        if (e == std::string::npos) e = text.size();
        const std::string line = text.substr(p, e - p);
        p = e + 1;
        const size_t tab = line.find('\t');
        if (tab == std::string::npos || tab == 0) continue;
        std::vector<std::string> vals;
        size_t q = tab + 1;
        while (true) {
            const size_t s = line.find('\x1f', q);
            vals.push_back(line.substr(q, s == std::string::npos ? std::string::npos : s - q));
            if (s == std::string::npos) break;
            q = s + 1;
        }
        values[line.substr(0, tab)] = std::move(vals);
    }
}

namespace {

struct TemplateError : std::runtime_error {
    using std::runtime_error::runtime_error;
};

// ------------------------------------------------------------------ Werte

struct Value {
    enum Kind { Num, Str } kind = Num;
    double num = 0;
    std::string str;

    static Value number(double d) { Value v; v.num = d; return v; }
    static Value text(std::string s) { Value v; v.kind = Str; v.str = std::move(s); return v; }

    bool truthy() const {
        if (kind == Num) return num != 0;
        return !str.empty() && str != "0" && str != "false";
    }
    std::string toString() const { return kind == Num ? formatNumber(num) : str; }
};

bool parseNumber(const std::string& s, double& out) {
    if (s.empty()) return false;
    const char* b = s.c_str();
    char* end = nullptr;
    out = std::strtod(b, &end);
    if (end == b) return false;
    while (*end == ' ') ++end;
    return *end == 0;
}

Value fromConfig(const std::string& s) {
    double d;
    if (parseNumber(s, d)) return Value::number(d);
    if (s == "true") return Value::number(1);
    if (s == "false") return Value::number(0);
    return Value::text(s);
}

double asNum(const Value& v, const char* what) {
    if (v.kind == Value::Num) return v.num;
    double d;
    if (parseNumber(v.str, d)) return d;
    throw TemplateError(std::string("Text statt Zahl bei ") + what + ": \"" + v.str + "\"");
}

// ------------------------------------------------------------------ Ausdrücke

class Expr {
public:
    Expr(const std::string& src, const TemplateVars& vars) : s_(src), v_(vars) {}

    Value evaluate() {
        Value r = ternary();
        skipWs();
        if (p_ < s_.size()) throw TemplateError("Unerwartetes Zeichen in \"" + s_ + "\"");
        return r;
    }

private:
    const std::string& s_;
    const TemplateVars& v_;
    size_t p_ = 0;

    void skipWs() { while (p_ < s_.size() && std::isspace(static_cast<unsigned char>(s_[p_]))) ++p_; }
    bool peek(const char* t) {
        skipWs();
        const size_t n = std::strlen(t);
        return s_.compare(p_, n, t) == 0;
    }
    bool accept(const char* t) {
        if (!peek(t)) return false;
        p_ += std::strlen(t);
        return true;
    }
    bool acceptWord(const char* w) {
        skipWs();
        const size_t n = std::strlen(w);
        if (s_.compare(p_, n, w) != 0) return false;
        if (p_ + n < s_.size() && (std::isalnum(static_cast<unsigned char>(s_[p_ + n])) || s_[p_ + n] == '_')) return false;
        p_ += n;
        return true;
    }
    void expect(const char* t) {
        if (!accept(t)) throw TemplateError(std::string("\"") + t + "\" erwartet in \"" + s_ + "\"");
    }

    Value ternary() {
        Value c = orExpr();
        if (accept("?")) {
            // beide Zweige parsen, nur einen verwenden
            Value a = ternary();
            expect(":");
            Value b = ternary();
            return c.truthy() ? a : b;
        }
        return c;
    }
    Value orExpr() {
        Value l = andExpr();
        while (true) {
            if (accept("||") || acceptWord("or")) {
                Value r = andExpr();
                l = Value::number(l.truthy() || r.truthy());
            } else break;
        }
        return l;
    }
    Value andExpr() {
        Value l = eqExpr();
        while (true) {
            if (accept("&&") || acceptWord("and")) {
                Value r = eqExpr();
                l = Value::number(l.truthy() && r.truthy());
            } else break;
        }
        return l;
    }
    static bool equal(const Value& a, const Value& b) {
        if (a.kind == Value::Num && b.kind == Value::Num) return std::fabs(a.num - b.num) < 1e-9;
        if (a.kind == Value::Str && b.kind == Value::Str) return a.str == b.str;
        double x, y;
        const std::string sa = a.toString(), sb = b.toString();
        if (parseNumber(sa, x) && parseNumber(sb, y)) return std::fabs(x - y) < 1e-9;
        return sa == sb;
    }
    std::string regexLiteral() {
        skipWs();
        if (p_ >= s_.size() || s_[p_] != '/') throw TemplateError("Regulärer Ausdruck erwartet in \"" + s_ + "\"");
        const size_t e = s_.find('/', p_ + 1);
        if (e == std::string::npos) throw TemplateError("Regulärer Ausdruck nicht abgeschlossen");
        std::string r = s_.substr(p_ + 1, e - p_ - 1);
        p_ = e + 1;
        return r;
    }
    Value eqExpr() {
        Value l = relExpr();
        while (true) {
            if (accept("==")) { Value r = relExpr(); l = Value::number(equal(l, r)); }
            else if (accept("!=")) { Value r = relExpr(); l = Value::number(!equal(l, r)); }
            else if (accept("=~")) {
                const std::string re = regexLiteral();
                l = Value::number(std::regex_search(l.toString(), std::regex(re)));
            } else if (accept("!~")) {
                const std::string re = regexLiteral();
                l = Value::number(!std::regex_search(l.toString(), std::regex(re)));
            } else if (peek("=") && !peek("==")) {
                ++p_; Value r = relExpr(); l = Value::number(equal(l, r));
            } else break;
        }
        return l;
    }
    Value relExpr() {
        Value l = addExpr();
        while (true) {
            if (accept("<=")) { Value r = addExpr(); l = Value::number(asNum(l, "<=") <= asNum(r, "<=")); }
            else if (accept(">=")) { Value r = addExpr(); l = Value::number(asNum(l, ">=") >= asNum(r, ">=")); }
            else if (accept("<")) { Value r = addExpr(); l = Value::number(asNum(l, "<") < asNum(r, "<")); }
            else if (accept(">")) { Value r = addExpr(); l = Value::number(asNum(l, ">") > asNum(r, ">")); }
            else break;
        }
        return l;
    }
    Value addExpr() {
        Value l = mulExpr();
        while (true) {
            if (accept("+")) {
                Value r = mulExpr();
                if (l.kind == Value::Str && r.kind == Value::Str) l = Value::text(l.str + r.str);
                else l = Value::number(asNum(l, "+") + asNum(r, "+"));
            } else if (accept("-")) {
                Value r = mulExpr(); l = Value::number(asNum(l, "-") - asNum(r, "-"));
            } else break;
        }
        return l;
    }
    Value mulExpr() {
        Value l = unary();
        while (true) {
            if (accept("*")) { Value r = unary(); l = Value::number(asNum(l, "*") * asNum(r, "*")); }
            else if (accept("/")) {
                Value r = unary();
                const double d = asNum(r, "/");
                if (d == 0) throw TemplateError("Division durch null in \"" + s_ + "\"");
                l = Value::number(asNum(l, "/") / d);
            } else if (accept("%")) {
                Value r = unary();
                const double d = asNum(r, "%");
                if (d == 0) throw TemplateError("Division durch null in \"" + s_ + "\"");
                l = Value::number(std::fmod(asNum(l, "%"), d));
            } else break;
        }
        return l;
    }
    Value unary() {
        if (accept("!") ) return Value::number(!unary().truthy());
        if (acceptWord("not")) return Value::number(!unary().truthy());
        if (accept("-")) return Value::number(-asNum(unary(), "-"));
        if (accept("+")) return Value::number(asNum(unary(), "+"));
        return primary();
    }
    Value primary() {
        skipWs();
        if (p_ >= s_.size()) throw TemplateError("Ausdruck endet unerwartet: \"" + s_ + "\"");
        const char c = s_[p_];
        if (c == '(') { ++p_; Value v = ternary(); expect(")"); return v; }
        if (c == '"') {
            const size_t e = s_.find('"', p_ + 1);
            if (e == std::string::npos) throw TemplateError("Text nicht abgeschlossen in \"" + s_ + "\"");
            Value v = Value::text(s_.substr(p_ + 1, e - p_ - 1));
            p_ = e + 1;
            return v;
        }
        if (std::isdigit(static_cast<unsigned char>(c)) || c == '.') {
            char* end = nullptr;
            const double d = std::strtod(s_.c_str() + p_, &end);
            p_ = static_cast<size_t>(end - s_.c_str());
            return Value::number(d);
        }
        if (std::isalpha(static_cast<unsigned char>(c)) || c == '_') {
            const size_t b = p_;
            while (p_ < s_.size() && (std::isalnum(static_cast<unsigned char>(s_[p_])) || s_[p_] == '_')) ++p_;
            const std::string id = s_.substr(b, p_ - b);
            if (id == "true") return Value::number(1);
            if (id == "false") return Value::number(0);
            if (accept("(")) return call(id);
            return variable(id);
        }
        throw TemplateError(std::string("Unerwartetes Zeichen '") + c + "' in \"" + s_ + "\"");
    }
    Value call(const std::string& fn) {
        std::vector<Value> args;
        if (!accept(")")) {
            do { args.push_back(ternary()); } while (accept(","));
            expect(")");
        }
        auto need = [&](size_t n) {
            if (args.size() != n) throw TemplateError("Falsche Anzahl Argumente für " + fn);
        };
        if (fn == "min" || fn == "max") {
            need(2);
            const double a = asNum(args[0], fn.c_str()), b = asNum(args[1], fn.c_str());
            return Value::number(fn == "min" ? std::min(a, b) : std::max(a, b));
        }
        if (fn == "ceil") { need(1); return Value::number(std::ceil(asNum(args[0], "ceil"))); }
        if (fn == "floor") { need(1); return Value::number(std::floor(asNum(args[0], "floor"))); }
        if (fn == "round") { need(1); return Value::number(std::round(asNum(args[0], "round"))); }
        if (fn == "int") { need(1); return Value::number(std::trunc(asNum(args[0], "int"))); }
        if (fn == "abs") { need(1); return Value::number(std::fabs(asNum(args[0], "abs"))); }
        if (fn == "is_nil") { need(1); return Value::number(args[0].kind == Value::Str && args[0].str == "nil"); }
        throw TemplateError("Unbekannte Funktion " + fn + "()");
    }
    Value variable(const std::string& id) {
        auto it = v_.values.find(id);
        if (it == v_.values.end()) throw TemplateError("Unbekannte Variable: " + id);
        const auto& vec = it->second;
        size_t idx = 0;
        if (accept("[")) {
            const double d = asNum(ternary(), "Index");
            expect("]");
            if (d < 0) throw TemplateError("Negativer Index bei " + id);
            idx = static_cast<size_t>(d);
            // Bambu Studio: Vektoren mit einem Eintrag gelten für alle Indizes
            if (idx >= vec.size()) {
                if (vec.size() == 1) idx = 0;
                else throw TemplateError("Index " + std::to_string(idx) + " außerhalb von " + id);
            }
        }
        if (vec.empty()) return Value::text("");
        return fromConfig(vec[idx]);
    }
};

// ------------------------------------------------------------------ Vorlagenstruktur

struct Node {
    enum Kind { Text, Out, If } kind = Text;
    std::string text;                                       // Text oder Ausdruck
    std::vector<std::pair<std::string, std::vector<Node>>> branches; // Bedingung → Inhalt
    std::vector<Node> otherwise;
    bool hasElse = false;
};

struct Token {
    enum Kind { Text, Block } kind;
    std::string s;
};

bool isIdent(const std::string& s) {
    if (s.empty() || !(std::isalpha(static_cast<unsigned char>(s[0])) || s[0] == '_')) return false;
    for (char c : s) if (!(std::isalnum(static_cast<unsigned char>(c)) || c == '_')) return false;
    return true;
}

std::vector<Token> tokenize(const std::string& t, const TemplateVars& vars) {
    std::vector<Token> out;
    std::string text;
    size_t p = 0;
    while (p < t.size()) {
        const char c = t[p];
        if (c == '{') {
            const size_t e = t.find('}', p + 1);
            if (e == std::string::npos) throw TemplateError("Nicht geschlossenes { in der Vorlage");
            if (!text.empty()) { out.push_back({Token::Text, text}); text.clear(); }
            out.push_back({Token::Block, t.substr(p + 1, e - p - 1)});
            p = e + 1;
            continue;
        }
        if (c == '[') {
            // Legacy-Platzhalter [name] oder [name[index]] – nur bekannte Variablen
            size_t e = t.find(']', p + 1);
            if (e != std::string::npos) {
                std::string inner = t.substr(p + 1, e - p - 1);
                std::string name = inner;
                std::string idx;
                const size_t ob = inner.find('[');
                if (ob != std::string::npos) {
                    name = inner.substr(0, ob);
                    if (e + 1 < t.size() && t[e + 1] == ']') {
                        idx = inner.substr(ob + 1);
                        e = e + 1;
                    } else name.clear();
                }
                if (isIdent(name) && vars.has(name)) {
                    if (!text.empty()) { out.push_back({Token::Text, text}); text.clear(); }
                    out.push_back({Token::Block, idx.empty() ? name : name + "[" + idx + "]"});
                    p = e + 1;
                    continue;
                }
            }
        }
        text += c;
        ++p;
    }
    if (!text.empty()) out.push_back({Token::Text, text});
    return out;
}

std::string trim(const std::string& s) {
    size_t a = 0, b = s.size();
    while (a < b && std::isspace(static_cast<unsigned char>(s[a]))) ++a;
    while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1]))) --b;
    return s.substr(a, b - a);
}

bool startsWord(const std::string& s, const char* w, std::string* rest) {
    const size_t n = std::strlen(w);
    if (s.compare(0, n, w) != 0) return false;
    if (s.size() > n && (std::isalnum(static_cast<unsigned char>(s[n])) || s[n] == '_')) return false;
    if (rest) *rest = s.substr(n);
    return true;
}

// Liest Knoten bis zu einem der Endmarken (elsif/else/endif); gibt die Marke zurück
std::string parseSeq(const std::vector<Token>& toks, size_t& i, std::vector<Node>& seq, bool inIf) {
    while (i < toks.size()) {
        const Token& tk = toks[i];
        if (tk.kind == Token::Text) { Node n; n.text = tk.s; seq.push_back(std::move(n)); ++i; continue; }
        const std::string b = trim(tk.s);
        std::string rest;
        if (startsWord(b, "if", &rest)) {
            ++i;
            Node n; n.kind = Node::If;
            std::string cond = rest;
            while (true) {
                std::vector<Node> body;
                const std::string endTok = parseSeq(toks, i, body, true);
                n.branches.emplace_back(cond, std::move(body));
                std::string r2;
                if (startsWord(endTok, "elsif", &r2)) { cond = r2; continue; }
                if (endTok == "else") {
                    const std::string e2 = parseSeq(toks, i, n.otherwise, true);
                    n.hasElse = true;
                    if (e2 != "endif") throw TemplateError("{endif} nach {else} erwartet");
                    break;
                }
                if (endTok == "endif") break;
                throw TemplateError("{endif} fehlt");
            }
            seq.push_back(std::move(n));
            continue;
        }
        if (startsWord(b, "elsif", nullptr) || b == "else" || b == "endif") {
            if (!inIf) throw TemplateError("{" + b + "} ohne {if}");
            ++i;
            return b;
        }
        Node n; n.kind = Node::Out; n.text = b; seq.push_back(std::move(n)); ++i;
    }
    if (inIf) throw TemplateError("{endif} fehlt am Ende der Vorlage");
    return "";
}

void render(const std::vector<Node>& seq, const TemplateVars& vars, std::string& out) {
    for (const Node& n : seq) {
        switch (n.kind) {
            case Node::Text: out += n.text; break;
            case Node::Out: {
                // mehrere Anweisungen mit ; – die letzte wird ausgegeben
                Expr e(n.text, vars);
                out += e.evaluate().toString();
                break;
            }
            case Node::If: {
                bool done = false;
                for (const auto& br : n.branches) {
                    Expr e(br.first, vars);
                    if (e.evaluate().truthy()) { render(br.second, vars, out); done = true; break; }
                }
                if (!done && n.hasElse) render(n.otherwise, vars, out);
                break;
            }
        }
    }
}

} // namespace

bool expandTemplate(const std::string& tpl, const TemplateVars& vars, std::string& out, std::string& error) {
    try {
        const auto toks = tokenize(tpl, vars);
        std::vector<Node> seq;
        size_t i = 0;
        parseSeq(toks, i, seq, false);
        std::string r;
        r.reserve(tpl.size());
        render(seq, vars, r);
        out = std::move(r);
        return true;
    } catch (const std::exception& e) {
        error = e.what();
        return false;
    }
}

} // namespace sw
