# Prompt para crear PDF Simple

Abre Claude Code en esta carpeta y pega el bloque siguiente. `CLAUDE.md` se carga solo.

```text
Crea PDF Simple, una app nativa de macOS para editar PDF. Antes de escribir
código, lee CLAUDE.md (reglas y arquitectura) y GUIA.md (fases y criterios).

QUÉ HACE LA APP
1. Abrir: el usuario carga un PDF con un botón, con Cmd+O o arrastrándolo a la
   ventana. Al abrirse, entra directamente en modo edición.
2. Páginas: una barra lateral muestra las miniaturas. El usuario puede borrar la
   página seleccionada, salvo que sea la única.
3. Texto: al pasar el ratón se resalta cada línea. Un clic la selecciona, doble
   clic la edita y Supr la borra.
4. Imágenes: un clic selecciona la imagen. Se puede mover, cambiar de tamaño,
   reemplazar por otra o borrar con Supr.
5. Deshacer y rehacer cualquier cambio con Cmd+Z y Mayús+Cmd+Z.
6. Guardar: Cmd+S pide una carpeta y guarda allí una copia llamada
   "<nombre> - editado.pdf". Si ya existe, añade un número. Al terminar, ofrece
   mostrarla en el Finder.
7. Si hay cambios sin guardar, avisa antes de cerrar o de abrir otro PDF.

LÍMITES
- El PDF original nunca se modifica.
- Texto e imágenes se cambian dentro del PDF, con qpdf; PDFium solo muestra
  la página y localiza los elementos. No tapes contenido con
  rectángulos, no uses anotaciones y no conviertas páginas en imágenes.
- No añadas funciones fuera de esta lista: ni OCR, ni firmas, ni formularios, ni
  unir documentos.
- Usa Swift Package Manager. No hay Xcode instalado.

CÓMO TRABAJAR
- Las fases 0 a 10 de GUIA.md ya están superadas. Lee sus resultados y lo que falta
  por probar antes de proponer cambios. Si algo no funciona como dice la guía,
  para y explícame las opciones antes de seguir.
- No pases de fase hasta cumplir sus criterios. Ejecuta los tests y enséñame el
  resultado real, también si fallan.
- Al terminar cada fase, resume en pocas líneas qué funciona, qué falta y cómo
  puedo probarlo.

TERMINADO SIGNIFICA
- scripts/make-app.sh genera "build/PDF Simple.app" y se abre con doble clic.
- Pasan todos los tests.
- Se cumple la lista de comprobación final de GUIA.md.
```

## Para continuar en otra sesión

```text
Lee CLAUDE.md y GUIA.md, mira el estado del código y los tests, y dime en qué
fase estamos. Después continúa con la siguiente fase sin terminar.
```
