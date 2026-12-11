#!/bin/bash
# Rebuilds the EPUB test fixtures in this folder (epub3, epub2, drm, drm-unresolvable, obfuscated-font, remote,
# corrupt, traversal).
# Usage: ./make_fixtures.sh   (needs /usr/bin/zip and python3; the .epub files are committed)
set -euo pipefail
cd "$(dirname "$0")"
OUT="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pack() {  # pack <dir> <out.epub>: mimetype first and stored, then everything else
    rm -f "$2"
    (cd "$1" && /usr/bin/zip -qX0 "$2" mimetype && /usr/bin/zip -qXr9D "$2" . -x mimetype)
}

container() {
    mkdir -p "$1/META-INF"
    printf 'application/epub+zip' > "$1/mimetype"
    cat > "$1/META-INF/container.xml" <<'X'
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
X
}

chapter() {  # chapter <file> <title> <body html>
    cat > "$1" <<X
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>$2</title><link rel="stylesheet" href="../css/book.css"/></head>
<body>$3</body>
</html>
X
}

# --- EPUB 3: nav.xhtml, 3 chapters, an image, Chinese + English ---------------------------------
B="$WORK/epub3"; container "$B"; mkdir -p "$B/OEBPS/text" "$B/OEBPS/css" "$B/OEBPS/images"
python3 - "$B/OEBPS/images/dot.png" <<'P'
import sys, zlib, struct
w, h = 64, 48
raw = b"".join(b"\x00" + bytes([200, 60, 40]) * w for _ in range(h))
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
P
printf 'body { color: #333; }\nh1 { font-size: 1.6em; }\n' > "$B/OEBPS/css/book.css"
LONG=""
for i in $(seq 1 60); do LONG="$LONG<p>Paragraph $i of the long chapter. The quick brown fox jumps over the lazy dog, again and again, so this chapter needs more than one page.</p>"; done
chapter "$B/OEBPS/text/ch1.xhtml" "Chapter One" "<h1 id=\"c1\">Chapter One: The Beginning</h1><p>It was a bright cold day in April&nbsp;and the clocks were striking thirteen.</p><p><img src=\"../images/dot.png\" alt=\"A red box\"/></p>"
chapter "$B/OEBPS/text/ch2.xhtml" "第二章" "<h1 id=\"c2\">第二章 春天</h1><p>春天来了，河水解冻，柳树发芽。</p><h2 id=\"s21\">第一节 河边</h2><p>孩子们在河边奔跑。</p>"
chapter "$B/OEBPS/text/ch3.xhtml" "Chapter Three" "<h1 id=\"c3\">Chapter Three: The Long Road</h1>$LONG<h2 id=\"end\">Epilogue Marker</h2><p>The end of the road.</p>"
cat > "$B/OEBPS/nav.xhtml" <<'X'
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head>
<body>
<nav epub:type="landmarks"><ol><li><a href="text/ch1.xhtml">Start&nbsp;here</a></li></ol></nav>
<nav epub:type="toc" id="toc"><h1>Contents</h1>
<ol>
  <li><a href="text/ch1.xhtml">Chapter One: The Beginning</a></li>
  <li><a href="text/ch2.xhtml#c2">第二章 春天</a>
    <ol><li><a href="text/ch2.xhtml#s21">第一节 河边</a></li></ol>
  </li>
  <li><span>Part Two</span>
    <ol>
      <li><a href="text/ch3.xhtml">Chapter Three: The Long Road</a></li>
      <li><a href="text/ch3.xhtml#end">Epilogue Marker</a></li>
    </ol>
  </li>
</ol></nav>
</body></html>
X
cat > "$B/OEBPS/content.opf" <<'X'
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">urn:uuid:aireader-test-epub3</dc:identifier>
    <dc:title>测试之书 A Test Book</dc:title>
    <dc:language>zh</dc:language>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="css/book.css" media-type="text/css"/>
    <item id="img" href="images/dot.png" media-type="image/png"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="ch1"/><itemref idref="ch2"/><itemref idref="ch3"/></spine>
</package>
X
pack "$B" "$OUT/epub3.epub"

# --- EPUB 2: toc.ncx, percent-encoded href, ../ inside the package --------------------------------
B="$WORK/epub2"; container "$B"; mkdir -p "$B/OEBPS/text" "$B/OEBPS/css"
printf 'p { text-indent: 2em; }\n' > "$B/OEBPS/css/book.css"
chapter "$B/OEBPS/text/part one.xhtml" "Part One" "<h1>Part One</h1><p>Call me Ishmael. Some years ago, never mind how long precisely.</p>"
chapter "$B/OEBPS/text/two.xhtml" "Part Two" "<h1 id=\"p2\">Part Two</h1><p>第二部分：鲸鱼。</p>"
cat > "$B/OEBPS/toc.ncx" <<'X'
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="aireader-test-epub2"/></head>
  <docTitle><text>EPUB Two</text></docTitle>
  <navMap>
    <navPoint id="n1" playOrder="1"><navLabel><text>Part One</text></navLabel><content src="text/part%20one.xhtml"/>
      <navPoint id="n1a" playOrder="2"><navLabel><text>Ishmael</text></navLabel><content src="text/part%20one.xhtml#x"/></navPoint>
    </navPoint>
    <navPoint id="n2" playOrder="3"><navLabel><text>Part Two</text></navLabel><content src="text/../text/two.xhtml#p2"/></navPoint>
  </navMap>
</ncx>
X
cat > "$B/OEBPS/content.opf" <<'X'
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>EPUB Two</dc:title><dc:identifier id="id">x</dc:identifier></metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="css" href="css/book.css" media-type="text/css"/>
    <item id="a" href="text/part%20one.xhtml" media-type="application/xhtml+xml"/>
    <item id="b" href="text/two.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx"><itemref idref="a"/><itemref idref="b"/></spine>
</package>
X
pack "$B" "$OUT/epub2.epub"

# --- DRM: the EPUB 2 book with encryption.xml listing a chapter (Adobe ADEPT style) -------------
B="$WORK/epub2"
cat > "$B/META-INF/encryption.xml" <<'X'
<?xml version="1.0"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/text/two.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
X
pack "$B" "$OUT/drm.epub"

# --- Font obfuscation only: NOT DRM (opens normally) --------------------------------------------
cat > "$B/META-INF/encryption.xml" <<'X'
<?xml version="1.0"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/fonts/a.otf"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
X
pack "$B" "$OUT/obfuscated-font.epub"

# --- DRM whose encrypted target can't be placed (path escapes the archive): still protected -------
cat > "$B/META-INF/encryption.xml" <<'X'
<?xml version="1.0"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData><enc:CipherReference URI="../OEBPS/text/two.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
X
pack "$B" "$OUT/drm-unresolvable.epub"

# --- Remote resources: every http(s) load in a chapter must be blocked (renderer is offline) --------
# REMOTE_BASE overrides the host, e.g. REMOTE_BASE=http://127.0.0.1:8765 to watch a local server's log.
R="${REMOTE_BASE:-https://example.com}"
B="$WORK/remote"; container "$B"; mkdir -p "$B/OEBPS/text"
cat > "$B/OEBPS/text/ch1.xhtml" <<X
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Remote</title>
<link rel="stylesheet" href="${R/https:/http:}/remote.css"/>
<link rel="preconnect" href="$R"/>
<link rel="dns-prefetch" href="$R"/>
<LINK REL='prefetch' HREF="$R/next.html"/>
<link href="$R/font.woff2" rel="preload" as="font"/>
<link rel="next prerender" href="$R/later.html"></link>
<style>@import url("$R/import.css"); @font-face { font-family: X; src: url("$R/font.woff"); }
body { background-image: url("$R/bg.png"); font-family: X, serif; }</style>
</head>
<body><h1>Offline Only</h1><p>Nothing on this page may reach the network.</p>
<p><img src="$R/x.png" alt="remote image"/></p>
<iframe src="$R/frame.html"></iframe>
<object data="$R/obj.svg"></object>
<p><a href="$R/link.html">a link (never followed)</a></p>
</body></html>
X
cat > "$B/OEBPS/content.opf" <<'X'
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Remote</dc:title><dc:identifier id="id">r</dc:identifier></metadata>
  <manifest><item id="a" href="text/ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="a"/></spine>
</package>
X
pack "$B" "${REMOTE_OUT:-$OUT/remote.epub}"
[ -n "${REMOTE_BASE:-}" ] && exit 0

# --- Corrupt: the EPUB 3 file cut in half --------------------------------------------------------
head -c "$(( $(wc -c < "$OUT/epub3.epub") / 2 ))" "$OUT/epub3.epub" > "$OUT/corrupt.epub"

# --- Path traversal: an entry named ../evil.txt (ignored) next to a normal book ------------------
python3 - "$OUT/epub3.epub" "$OUT/traversal.epub" <<'P'
import sys, zipfile, shutil
shutil.copy(sys.argv[1], sys.argv[2])
with zipfile.ZipFile(sys.argv[2], "a") as z:
    z.writestr("../evil.txt", "x")
    z.writestr("/abs.txt", "x")
P
ls -l "$OUT"/*.epub
