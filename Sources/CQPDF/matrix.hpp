#pragma once
#include "content.hpp"
#include <cmath>

namespace {
/// Matriz del PDF. `mul(x, y)` aplica primero x y después y.
struct M { double a = 1, b = 0, c = 0, d = 1, e = 0, f = 0; };
M mul(M x, M y) {
    return {x.a * y.a + x.b * y.c, x.a * y.b + x.b * y.d, x.c * y.a + x.d * y.c, x.c * y.b + x.d * y.d,
            x.e * y.a + x.f * y.c + y.e, x.e * y.b + x.f * y.d + y.f};
}
M inverse(M m) {
    double k = m.a * m.d - m.b * m.c;
    if (!std::isfinite(k) || std::fabs(k) < 1e-12) throw std::runtime_error("transformación no válida");
    return {m.d / k, -m.b / k, -m.c / k, m.a / k, (m.c * m.f - m.d * m.e) / k, (m.b * m.e - m.a * m.f) / k};
}
std::string cm(M m) {
    std::string s; for (double v : {m.a, m.b, m.c, m.d, m.e, m.f}) s += OH::newReal(v, 7).unparse() + " ";
    return s + "cm ";
}
} // namespace
