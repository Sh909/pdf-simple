#pragma once
// Quitar anotaciones de una página sin que queden en el archivo.
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <set>
#include <vector>

namespace {
/// Borra las anotaciones indicadas, por su puesto en la lista, con sus respuestas y sus ventanas de texto.
void removeAnnotations(QPDF &pdf, QPDFObjectHandle page, std::set<size_t> gone) {
    auto before = page.getKey("/Annots");
    auto all = before.isArray() ? before.getArrayAsVector() : std::vector<QPDFObjectHandle>();
    std::set<QPDFObjGen> ids;
    auto mark = [&](size_t i) {
        gone.insert(i);
        if (all[i].isIndirect()) ids.insert(all[i].getObjGen());
        auto popup = all[i].getKey("/Popup");
        if (popup.isIndirect()) ids.insert(popup.getObjGen());
    };
    for (size_t i : std::set<size_t>(gone)) mark(i);
    auto refers = [&](QPDFObjectHandle a, char const *key) { auto o = a.getKey(key); return o.isIndirect() && ids.count(o.getObjGen()) > 0; };
    for (size_t count = 0; count != gone.size();) {
        count = gone.size();
        for (size_t i = 0; i < all.size(); ++i) {
            if (gone.count(i) || !all[i].isDictionary()) continue;
            bool isPopup = all[i].getKey("/Subtype").isNameAndEquals("/Popup");
            if (refers(all[i], "/IRT") || (isPopup && refers(all[i], "/Parent")) || (all[i].isIndirect() && ids.count(all[i].getObjGen()))) mark(i);
        }
    }
    auto list = QPDFObjectHandle::newArray();
    for (size_t i = 0; i < all.size(); ++i) if (!gone.count(i)) list.appendItem(all[i]);
    if (list.getArrayNItems() > 0) page.replaceKey("/Annots", list); else page.removeKey("/Annots");
    // Otra página puede enseñar la misma anotación: en ella no cambia nada.
    for (auto &other : QPDFPageDocumentHelper(pdf).getAllPages()) {
        auto shown = other.getObjectHandle().getKey("/Annots");
        if (other.getObjectHandle().getObjGen() == page.getObjGen() || !shown.isArray()) continue;
        for (auto &a : shown.getArrayAsVector()) {
            if (!a.isDictionary()) continue;
            if (a.isIndirect()) ids.erase(a.getObjGen());
            for (auto key : {"/Popup", "/IRT", "/Parent"}) if (auto linked = a.getKey(key); linked.isIndirect()) ids.erase(linked.getObjGen());
        }
    }
    // La estructura de accesibilidad u otra referencia podrían conservarlas en el archivo.
    for (auto &id : ids) pdf.replaceObject(id, QPDFObjectHandle::newNull());
}
} // namespace
