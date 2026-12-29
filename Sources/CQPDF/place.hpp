#pragma once
// Estado gráfico con el que se dibuja algo de la página, para poder repetirlo en otro sitio.
#include "matrix.hpp"

namespace {
/// Un nivel de `q`: las instrucciones que cambian el estado gráfico, para poder repetirlas.
struct Level { std::string ops; M ctm; bool clip = false, textClip = false; double textMode = 0; };

struct Place {
    std::vector<Level> levels; bool canWrap = true; size_t depthAtEnd = 0;

    /// `first`: la instrucción que dibuja. Con `isText` no cuentan los recortes: un texto copiado se ve entero.
    Place(Content &c, size_t first, bool isText = false) {
        static const std::set<std::string> state{"w", "J", "j", "M", "d", "ri", "i", "gs", "CS", "cs", "SC", "SCN", "sc", "scn", "G", "g", "RG", "rg",
                                                 "K", "k", "Tc", "Tw", "Tz", "TL", "Tf", "Tr", "Ts"},
            path{"m", "l", "c", "v", "y", "h", "re", "W", "W*"}, paint{"S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"};
        levels.emplace_back(); std::string pending; bool clips = false, inText = false; long depth = 0;
        for (size_t i = 0; i < c.ops.size(); ++i) {
            auto &o = c.ops[i]; auto &n = o.name;
            if (n == "q") ++depth;
            if (n == "Q" && --depth < 0) { canWrap = false; depth = 0; }
            if (i >= first) continue;
            auto &top = levels.back(); auto raw = [&] { return c.data.substr(o.start, o.end - o.start) + "\n"; };
            if (n == "q") { Level next; next.ctm = top.ctm; next.textMode = top.textMode; levels.push_back(next); }
            else if (n == "Q") { if (levels.size() > 1) levels.pop_back(); }
            else if (n == "cm" && o.args.size() == 6) {
                M m{num(o.args[0]), num(o.args[1]), num(o.args[2]), num(o.args[3]), num(o.args[4]), num(o.args[5])};
                top.ctm = mul(m, top.ctm); top.ops += raw();
            } else if (path.count(n)) { pending += raw(); clips |= !isText && n[0] == 'W'; }
            else if (paint.count(n)) {
                if (clips) { top.ops += pending + "n\n"; top.clip = true; }
                pending.clear(); clips = false;
            } else if (n == "BT") inText = true;
            else if (n == "ET") inText = false;
            else if (n == "Tj" || n == "TJ" || n == "'" || n == "\"") {
                if (n == "\"" && o.args.size() == 3) top.ops += o.args[0].unparse() + " Tw " + o.args[1].unparse() + " Tc\n";
                if (top.textMode >= 4) top.textClip = true;
            } else if (n == "TD" && o.args.size() == 2) top.ops += fmt(-num(o.args[1])) + " TL\n";
            else if (state.count(n)) { top.ops += raw(); if (n == "Tr" && o.args.size() == 1) top.textMode = num(o.args[0]); }
        }
        depthAtEnd = size_t(depth);
        if (!isText && (inText || !pending.empty())) throw std::runtime_error("imagen dentro de otro objeto");
    }
    size_t firstClip() const { size_t i = 0; while (i < levels.size() && !levels[i].clip && !levels[i].textClip) ++i; return i; }
};
} // namespace
