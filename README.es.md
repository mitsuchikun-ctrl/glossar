<p align="center"><img src="docs/icon.png" width="128" alt="Icono de Glossar"></p>

<h1 align="center">Glossar</h1>
<p align="center">Un lector tranquilo para Mac, con un compañero de lectura con IA.</p>
<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <b>Español</b> · <a href="README.fr.md">Français</a></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ Descargar la última versión</b></a><br><sub>Apple silicon · macOS 27 o posterior</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="Glossar con una frase citada en la barra lateral de IA"></p>

Glossar es un lector tranquilo e inmersivo: sin desorden y sin distracciones, solo tú y la página.

Abre los documentos como lo hace Vista Previa: ligero, rápido y discreto. Cuando quieras ayuda, selecciona cualquier pasaje y aparecerá citado en la barra lateral, listo para que preguntes, traduzcas o pidas una explicación. La IA responde teniendo presente todo el documento, como un profesor o un experto que lee a tu lado.

**Glossar te ayuda a pensar, no piensa por ti.** Es una herramienta para entender lo que lees, con la IA como ayuda a tu lado. Tú te mantienes concentrado en la página y haces el trabajo de pensar; la IA explica, traduce y responde cuando se lo pides, en lugar de darte conclusiones hechas.

## Funciones

- **Seleccionar → citar → preguntar.** Selecciona un texto y aparece en la barra lateral. Haz una pregunta o pulsa **Translate** (Traducir) o **Explain** (Explicar). Las preguntas siguientes conservan el contexto.
- **Recuadrar y preguntar.** Dibuja un recuadro alrededor de un gráfico, una tabla o una imagen y pregunta por ello.
- **Lectura bilingüe.** Lee el original con una traducción bajo cada párrafo y cambia el idioma de la traducción con un clic.
- **Roles del compañero de lectura.** Compañero, Profesor, Experto o un rol propio, y un resumen de todo el documento con un clic.
- **Notas.** Guarda las respuestas útiles en un archivo de notas en Markdown para cada documento, con enlaces de vuelta a la página.
- **Compartir.** Exporta las notas con el botón **Share** (Compartir): guarda como Markdown, guarda en una bóveda de Obsidian o copia para Feishu, Word u otras apps.
- **Más que PDF.** Abre PDF, Word (.docx), EPUB y páginas web (Compartir → Glossar desde Safari).
- **Configuración guiada.** Una guía amable flota sobre **Settings** (Ajustes) y señala cada clic para configurar tu IA, y un breve recorrido enseña a seleccionar, citar y preguntar. Puedes reiniciar cualquiera de los dos cuando quieras.
- **Respuestas en tu idioma.** Las respuestas siguen el idioma de tu Mac, o elige 中文 o English en **Settings**.
- **Miniaturas de página, pestañas, búsqueda** e interfaz en inglés y chino simplificado.

## Modelos de IA

Elige uno en **Settings → Model** (Ajustes → Modelo), o pulsa **Restart AI Setup Guide** (Reiniciar la guía de configuración de IA) y sigue la guía:

- **API:** Claude o cualquier servicio compatible con OpenAI, con tu propia clave de API.
- **AI Bot:** usa una app de IA que ya tengas en tu Mac (por ejemplo, Claude Code, Codex o Gemini). Glossar muestra las que encuentra; para cualquier otra app, escribe su nombre y pulsa **Set Up** (Configurar).
- **Modelo local:** LM Studio u Ollama en tu propio Mac o en tu red local. Nada sale de tu red. Glossar te dice si tu Mac es lo bastante potente.

## Privacidad

- Las claves de API se guardan en el llavero de macOS.
- Glossar solo se conecta al servicio de modelos que elijas, y a GitHub únicamente cuando pulsas **Check for Updates** (Buscar actualizaciones). No hay cuentas, analíticas ni seguimiento.
- Las notas son archivos Markdown sencillos en `~/Documents/Glossar Notes`.

## Instalación

**Requisitos:** un Mac con Apple silicon (M1 o posterior) y macOS 27 o posterior.

1. Descarga el último `Glossar-<version>.dmg` desde la página de [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest).
2. Ábrelo y arrastra **Glossar** a **Aplicaciones**.
3. La primera vez que lo abras, macOS avisará de que no puede verificar al desarrollador, porque esta versión no está notarizada por Apple. Abre **Ajustes del Sistema → Privacidad y seguridad**, desplázate hacia abajo y pulsa **Abrir igualmente**. Solo tendrás que hacerlo una vez.

Si prefieres usar Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## Compilar desde el código fuente

Necesitas Xcode 27, instalado en /Applications, en un Mac con Apple silicon y macOS 27.

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

La app se firma ad hoc para tu propio Mac. Define `AIR_SIGN_IDENTITY` con tu Developer ID para firmarla con tu propio certificado.

El proyecto es un paquete de Swift con dos targets: `ReaderCore` (documentos, proveedores de IA, notas; sin interfaz) y `AIReader` (la app en SwiftUI). La extensión Compartir → Glossar está en `Extensions/GlossarShare`.

## Licencia

Copyright © 2026 los autores de Glossar.

Glossar es software libre: puedes redistribuirlo y modificarlo según los términos de la Licencia Pública General de GNU publicada por la Free Software Foundation, ya sea la versión 3 de la licencia o (a tu elección) cualquier versión posterior. Se distribuye con la esperanza de que sea útil, pero SIN NINGUNA GARANTÍA. Consulta [LICENSE](LICENSE) para el texto completo.

## Estado

Última versión: 0.4.1. Los comentarios y los informes de errores son bienvenidos en [Issues](../../issues).
