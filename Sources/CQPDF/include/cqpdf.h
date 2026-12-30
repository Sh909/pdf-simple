#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// Fuente TrueType para texto nuevo, en codificación WinAnsi. widths: códigos 32...255.
typedef struct { const uint8_t *data; size_t size; const int *widths; } cq_font;

/// Cuenta las instrucciones que dibujan texto e imágenes en una página. 0 = correcto.
int cq_count(const uint8_t *pdf, size_t size, int page, int *texts, int *images, char *err, size_t errSize);
/// Borra (text == NULL) o sustituye la instrucción de texto número `index`.
int cq_edit_text(const uint8_t *pdf, size_t size, int page, int index, const char *text, const cq_font *font,
                 uint8_t **out, size_t *outSize, char *err, size_t errSize);
int cq_delete_image(const uint8_t *pdf, size_t size, int page, int index,
                    uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Igual que cq_count para varias páginas seguidas y PDF con contraseña.
int cq_count_range(const uint8_t *pdf, size_t size, const char *password, int first, int count, int *texts, int *images,
                   char *err, size_t errSize);
/// Borra a la vez varios textos e imágenes de una página, por su número. Falla si la página no tiene
/// los elementos esperados: entonces no se sabe qué instrucción corresponde a cada uno.
int cq_delete(const uint8_t *pdf, size_t size, const char *password, int page, const int *texts, size_t textCount,
              const int *images, size_t imageCount, int expectedTexts, int expectedImages,
              uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Saca a la página el contenido del objeto agrupado número `index`, sin cambiar su aspecto. Los que lleve dentro con texto o imágenes
/// también se abren. Devuelve 2 si no se puede sin que se vea distinto, y 3 si solo contiene dibujos.
int cq_ungroup(const uint8_t *pdf, size_t size, const char *password, int page, int index, int expectedTexts, int expectedImages, int expectedGroups,
               uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Fragmento de una línea. Posiciones a lo largo de ella, en unidades de la página.
typedef struct { int index; double origin, end; /* unidades de página por unidad de texto */ double scale; int role; } cq_fragment;
enum { cq_shift = 0, cq_write = 1, cq_remove = 2 }; // qué hacer con el fragmento
/// Fuente TrueType nueva, ya recortada. Anchuras y medidas en milésimas.
typedef struct {
    const uint8_t *data; size_t size; const char *name;
    const uint32_t *unicodes; const uint16_t *glyphs; const int *widths; size_t count;
    int flags, italicAngle, ascent, descent, capHeight, stemV, bbox[4];
    int whole; // 1: escribe todo el texto con ella; 0: solo las palabras que la necesitan
} cq_new_font;
/// Cambia los primeros `replaced` fragmentos por `text` y desplaza los demás, según el `role` de cada uno.
/// Detrás de la línea pueden ir copias superpuestas: algunos PDF dibujan el mismo texto varias veces.
/// Sin `font` usa la fuente original; devuelve 2 si a esa fuente le faltan letras.
int cq_replace_text(const uint8_t *pdf, size_t size, const char *password, int page, const cq_fragment *line, size_t count, size_t replaced,
                    const uint32_t *text, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                    uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Desplazamiento de un texto, en sus propias unidades: a lo largo de la línea y en perpendicular.
typedef struct { int index; double dx, dy; } cq_move;
/// Mueve textos, los escala (`scale`; 1 = igual) y les cambia el color (`color` = NULL: igual). Los demás no se mueven.
int cq_restyle_text(const uint8_t *pdf, size_t size, const char *password, int page, const cq_move *moves, size_t count, double scale, const double *color,
                    int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Aplica a cada texto la misma transformación (seis números, en coordenadas de la página) y, si se indica, un color.
/// Sirve para cualquier dirección de escritura. Los demás no se mueven.
int cq_transform_text(const uint8_t *pdf, size_t size, const char *password, int page, const int *indexes, size_t count, const double *matrix, const double *color,
                      int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Columna de texto vertical, en coordenadas de la página. (x, y): centro del borde superior de lo que se escribe; (downX, downY): hacia
/// dónde se lee, de longitud 1; `em`: tamaño de letra; `pitch`: de una letra a la siguiente; `length`: lo que ocupaba lo que se sustituye.
typedef struct { double x, y, downX, downY, em, pitch, length; } cq_column;
typedef struct { int index, role; } cq_cell; // cq_shift, cq_write (una vez) o cq_remove
/// Cómo va cada letra: derecha, tumbada con las de al lado, varias juntas en el hueco de una, o derecha aunque sea latina; `cq_gap` es un espacio.
enum { cq_upright = 0, cq_sideways = 1, cq_combined = 2, cq_gap = 3, cq_stacked = 4 };
/// Cambia parte de una columna. `column` son los textos verticales de la página: dicen qué dibujo usa cada letra en vertical.
/// Sin `font` usa la fuente original; devuelve 2 si le faltan letras.
int cq_write_column(const uint8_t *pdf, size_t size, const char *password, int page, cq_column place, const cq_cell *cells, size_t count,
                    const int *column, size_t columnCount, const uint32_t *text, const uint8_t *kinds, size_t length, const cq_new_font *font,
                    int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Añade una columna encima de todo.
int cq_add_column(const uint8_t *pdf, size_t size, const char *password, int page, cq_column place, const double *color,
                  const uint32_t *text, const uint8_t *kinds, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                  uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Mueve o cambia de tamaño una imagen, junto con los marcos que la recortan. `matrix`: seis números, en coordenadas de la página.
int cq_move_image(const uint8_t *pdf, size_t size, const char *password, int page, int index, const double *matrix,
                  int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Imagen nueva: JPEG completo o píxeles de 8 bits sin comprimir. `icc` y `alpha` son opcionales.
typedef struct {
    const uint8_t *data; size_t size; int width, height, components, jpeg;
    const uint8_t *icc; size_t iccSize; const uint8_t *alpha; size_t alphaSize;
} cq_new_image;
/// Cambia una imagen solo donde se usa aquí. `matrix` lleva el cuadrado unidad a su sitio en la página.
int cq_replace_image(const uint8_t *pdf, size_t size, const char *password, int page, int index, const double *matrix, const cq_new_image *image,
                     int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Añade una imagen encima de todo. `matrix`, como en cq_replace_image.
int cq_add_image(const uint8_t *pdf, size_t size, const char *password, int page, const double *matrix, const cq_new_image *image,
                 int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Dibuja otra vez unos textos encima de todo, con su fuente y su aspecto. `matrices`: seis números por texto, de sus unidades a la página, sin el tamaño de letra.
int cq_copy_text(const uint8_t *pdf, size_t size, const char *password, int page, const int *indexes, const double *matrices, size_t count,
                 int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Dibuja otra vez una imagen con sus marcos. `matrix`: de su sitio al nuevo, en coordenadas de la página.
int cq_copy_image(const uint8_t *pdf, size_t size, const char *password, int page, int index, const double *matrix,
                  int expectedTexts, int expectedImages, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// PDF nuevo con una imagen por página. Se añaden de una en una, para no tener todas descomprimidas en memoria.
typedef struct cq_book cq_book;
cq_book *cq_book_new(void);
/// `matrix`, como en cq_replace_image; `width` y `height`, el tamaño de la página en puntos.
int cq_book_add(cq_book *book, const cq_new_image *image, const double *matrix, double width, double height, char *err, size_t errSize);
/// Solo se puede llamar una vez: libera las fotos.
int cq_book_write(cq_book *book, uint8_t **out, size_t *outSize, char *err, size_t errSize);
void cq_book_free(cq_book *book);
/// Añade una línea de texto encima de todo. `matrix` sitúa el principio de su base; `color`: rojo, verde y azul, de 0 a 1.
int cq_add_text(const uint8_t *pdf, size_t size, const char *password, int page, const double *matrix, double fontSize, const double *color,
                const uint32_t *text, size_t length, const cq_new_font *font, int expectedTexts, int expectedImages,
                uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Copia el PDF con solo las páginas indicadas, en ese orden. Conserva la protección original.
/// Lo que solo pertenecía a las páginas borradas no queda en el resultado.
int cq_keep_pages(const uint8_t *pdf, size_t size, const char *password, const int *pages, size_t count,
                  uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Gira páginas los grados indicados (múltiplo de 90; positivo, a la derecha) respecto a como están.
int cq_rotate_pages(const uint8_t *pdf, size_t size, const char *password, const int *pages, size_t count, int degrees,
                    uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Añade al final todas las páginas de otro PDF, con sus marcadores, enlaces, campos y capas. Conserva la protección del primero.
/// No copia la estructura de accesibilidad ni los adjuntos del otro.
int cq_append_pages(const uint8_t *pdf, size_t size, const char *password, const uint8_t *other, size_t otherSize, const char *otherPassword,
                    uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Marcas sobre el texto. `quads`: ocho números por tramo (arriba izquierda y derecha, abajo izquierda y derecha, según se lee el texto).
enum { cq_highlight = 0, cq_underline = 1, cq_strikeout = 2 };
int cq_add_mark(const uint8_t *pdf, size_t size, const char *password, int page, int kind, const double *quads, size_t count, const double *color,
                uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Añade una nota. `matrix` lleva el cuadrado unidad al sitio del icono en la página; `text`, en UTF-8.
int cq_add_note(const uint8_t *pdf, size_t size, const char *password, int page, const double *matrix, const char *text,
                uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Dibujo puesto encima de la página. Todo en coordenadas de la página.
enum { cq_line_shape = 0, cq_arrow = 1, cq_square = 2, cq_circle = 3, cq_ink = 4, cq_stamp = 5 };
typedef struct {
    int kind;
    /// Instrucciones que lo dibujan, y el recuadro que ocupan (izquierda, abajo, derecha, arriba).
    const char *drawing; double box[4];
    /// Línea y flecha: principio y final. Trazos: los puntos de todos, seguidos; `lengths` dice cuántos números tiene cada uno.
    const double *points; const size_t *lengths; size_t strokes;
    double color[3], width;
    /// Texto de un sello, en UTF-8; NULL si no lleva.
    const char *text;
} cq_drawing;
int cq_add_drawing(const uint8_t *pdf, size_t size, const char *password, int page, const cq_drawing *drawing,
                   uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Mueve una anotación o cambia su tamaño. `scale` y `offset` (x, y) van de su sitio al nuevo: no la gira.
int cq_move_annotation(const uint8_t *pdf, size_t size, const char *password, int page, int index, int expected, const double *scale, const double *offset,
                       uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Añade una copia de una anotación, desplazada. No copia sus respuestas.
int cq_copy_annotation(const uint8_t *pdf, size_t size, const char *password, int page, int index, int expected, const double *offset,
                       uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Cambia el texto de una anotación, por su posición en la página. `expected`: cuántas tiene la página.
int cq_set_annotation_text(const uint8_t *pdf, size_t size, const char *password, int page, int index, int expected, const char *text,
                           uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Borra una anotación con sus respuestas y su ventana de texto. No queda nada de ellas en el resultado.
int cq_delete_annotation(const uint8_t *pdf, size_t size, const char *password, int page, int index, int expected,
                         uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Campos de los formularios de todo el documento, en JSON.
int cq_list_fields(const uint8_t *pdf, size_t size, const char *password, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Línea ya colocada dentro de un campo, con el origen en su esquina inferior izquierda. `fill`: fondo de opción elegida (x, y, ancho, alto).
typedef struct { int page, annotation; double size, x, y; const uint32_t *text; size_t length; double fill[4]; } cq_line;
/// Cambia el valor de un campo y de todos los recuadros que lo muestran. `annotation`: uno de ellos, por su posición en la página.
/// En casillas y opciones, `values` es el estado que se activa (ninguno: desactivar); `lines` y `font` son para los demás campos.
int cq_fill_field(const uint8_t *pdf, size_t size, const char *password, int page, int annotation, const char *name, const char *const *values, size_t count,
                  const cq_line *lines, size_t lineCount, const cq_new_font *font, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Última pasada a la copia. `reduceSize`: quita datos internos y comprime más; con `dpi` > 0, también baja la resolución de las imágenes.
enum { cq_keep_protection = 0, cq_protect = 1, cq_unprotect = 2 };
int cq_finish(const uint8_t *pdf, size_t size, const char *password, int reduceSize, double dpi, int quality, int protection, const char *newPassword, const char *ownerPassword,
              uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Para imprimir: dibuja en la página las anotaciones y los campos que se imprimen, y quita los demás y la protección. Nunca se guarda.
int cq_flatten(const uint8_t *pdf, size_t size, const char *password, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Palabra invisible encima de una imagen. `matrix`: del texto a la página, sin el tamaño; `stretch`: anchura en %.
typedef struct { int page; double matrix[6], size, stretch; const uint16_t *codes; size_t length; } cq_word;
/// Añade texto reconocido a varias páginas; las palabras van ordenadas por página. En `font`, `glyphs` son los códigos y todos se dibujan con `glyph`.
int cq_add_hidden_text(const uint8_t *pdf, size_t size, const char *password, const cq_word *words, size_t count, const cq_new_font *font, uint16_t glyph,
                       uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Zona que se censura, en coordenadas de la página: cuatro esquinas seguidas de una figura convexa.
/// `box` se borra y se cubre; una letra se borra si toca `core`, que puede ser menor para no llevarse las líneas vecinas.
typedef struct { double box[8], core[8]; } cq_zone;
/// Dibuja un PDF de una página, a un punto por píxel, en `pixels` (`channels`: 1 gris, 3 color). 0 = correcto. Se llama desde el mismo hilo.
typedef int (*cq_decoder)(const uint8_t *pdf, size_t size, int width, int height, int channels, uint8_t *pixels);
/// Quita letras, píxeles, trazados, anotaciones y campos que tocan las zonas, y pone recuadros negros en su lugar.
/// `whole`: 1 si ha tenido que quitar algún texto entero. Devuelve 2 si algo no se puede quitar por separado.
int cq_redact(const uint8_t *pdf, size_t size, const char *password, int page, const cq_zone *zones, size_t count, cq_decoder decoder,
              int expectedTexts, int expectedImages, int *whole, uint8_t **out, size_t *outSize, char *err, size_t errSize);
/// Anchuras de Helvetica, Helvetica-Bold, Times-Roman, -Bold, -Italic y -BoldItalic, códigos 32...255 de WinAnsi (-1: no se sabe), para los PDF que
/// usan esas fuentes sin decirlas. La memoria debe durar siempre; se llama una vez, antes que a nada más.
void cq_set_standard_widths(const int *widths);
void cq_free(uint8_t *p);
#ifdef __cplusplus
}
#endif
