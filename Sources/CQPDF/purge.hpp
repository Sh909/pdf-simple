#pragma once
// Objetos sustituidos: fuera del archivo si ya nadie los dibuja.
#include "content.hpp"

namespace {
/// Borra los objetos sustituidos que solo sigue citando la estructura de accesibilidad o una página que no los dibuja.
void purge(QPDF &pdf, OH page, std::set<QPDFObjGen> const &gone) {
    if (gone.empty()) return;
    for (auto &other : QPDFPageDocumentHelper(pdf).getAllPages()) {
        auto r = other.getAttribute("/Resources", false), x = r.isDictionary() ? r.getKey("/XObject") : OH::newNull();
        if (!x.isDictionary() || other.getObjectHandle().getObjGen() == page.getObjGen()) continue;
        for (auto &k : x.getKeys()) if (gone.count(x.getKey(k).getObjGen())) { Content::dropUnusedObjects(pdf, other.getObjectHandle()); break; }
    }
    std::set<QPDFObjGen> seen; std::vector<OH> pending{pdf.getTrailer()};
    while (!pending.empty()) {
        auto o = pending.back(); pending.pop_back();
        if (o.isIndirect() && !seen.insert(o.getObjGen()).second) continue;
        if (o.isStream()) o = o.getDict();
        if (o.isArray()) { for (auto &x : o.getArrayAsVector()) if (x.isIndirect() || x.isArray() || x.isDictionary()) pending.push_back(x); }
        else if (o.isDictionary()) for (auto &k : o.getKeys()) if (k != "/StructTreeRoot") {
            auto x = o.getKey(k); if (x.isIndirect() || x.isArray() || x.isDictionary()) pending.push_back(x);
        }
    }
    for (auto &id : gone) if (id.isIndirect() && !seen.count(id)) pdf.replaceObject(id, OH::newNull());
}
} // namespace
