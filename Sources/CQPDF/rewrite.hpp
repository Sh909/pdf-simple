#pragma once
// Cambios que no tocan las instrucciones de la página.
#include "cqpdf.h"
#include <cstdlib>
#include <cstring>
#include <functional>
#include <qpdf/Buffer.hh>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
using OH = QPDFObjectHandle;

namespace {
/// Abre el PDF, le aplica un cambio y devuelve el resultado con la protección original.
int rewrite(const uint8_t *p, size_t n, const char *password, std::function<void(QPDF &)> const &change,
            uint8_t **out, size_t *on, char *err, size_t en, std::function<void(QPDFWriter &)> const &configure = {}) {
    try {
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        pdf.processMemoryFile("in", reinterpret_cast<const char *>(p), n, password);
        change(pdf);
        QPDFWriter w(pdf); w.setOutputMemory(); if (configure) configure(w); w.write();
        auto b = w.getBufferSharedPointer();
        *out = static_cast<uint8_t *>(malloc(b->getSize()));
        if (!*out) throw std::bad_alloc();
        *on = b->getSize(); memcpy(*out, b->getBuffer(), *on);
        return 0;
    } catch (std::exception &e) {
        if (en) { strncpy(err, e.what(), en - 1); err[en - 1] = 0; }
        return 1;
    }
}
} // namespace
