#!/bin/bash
# Runs every tool on small files made here, four at a time, and checks each result.
# Usage: swift build && Scripts/test_tools.sh        (needs all the engines installed)
# E-books run only if calibre is installed.
# OCR and web pages are left out: OCR can wait minutes for macOS the first time, web pages need internet.
cd "$(dirname "$0")/.." && export APP="$PWD/.build/debug/PDFPress"
export T; T=$(mktemp -d) && trap 'rm -rf "$T"' EXIT
cat > "$T/Week 2.html" <<'H'
<h1>Week 2: Routing</h1><p>Contact jane@example.com</p><p style="page-break-before:always">Second page</p>
H
printf 'Router,Cost\nAlpha,12.5\n' > "$T/costs.csv"
textutil -convert docx "$T/Week 2.html" -output "$T/notes.docx"
cp docs/icon.png "$T/photo.png"

# run <name> <expected exit code> <expected number of files> <tool arguments>
run() {
  local name=$1 want=$2 count=$3; shift 3
  "$APP" --out "$T/out/$name" --tool "$@" > "$T/$name.log" 2>&1; local got=$?
  local made; made=$(find "$T/out/$name" -type f 2>/dev/null | wc -l | tr -d ' ')
  if [ $got = "$want" ] && [ "$made" = "$count" ]; then echo "ok    $name"; else
    echo "FAIL  $name: exit $got (want $want), $made files (want $count)"; tail -3 "$T/$name.log"; fi
}
export -f run
run merge 0 6 merge --set name=All --set text=true --set individual=true "$T/notes.docx" "$T/costs.csv" "$T/photo.png" "$T/Week 2.html"
cp "$T/out/merge/Merged/All.pdf" "$T/all.pdf" || exit 1
cp "$T/all.pdf" "$T/all2.pdf"
"$APP" --out "$T/locked" --tool protect --set password=a --set confirm=a "$T/all.pdf" > /dev/null 2>&1
mv "$T/locked/Protected/all - protected.pdf" "$T/locked.pdf" || { echo "FAIL  protect"; exit 1; }
mkdir "$T/comic" && cp "$T/photo.png" "$T/comic/1.png" && cp "$T/photo.png" "$T/comic/2.png" && /usr/bin/bsdtar -c --format zip -f "$T/comic.cbz" -C "$T" comic
echo broken > "$T/broken.cbz"
BOOK=; if [ -x /Applications/calibre.app/Contents/MacOS/ebook-convert ]; then
  /Applications/calibre.app/Contents/MacOS/ebook-convert "$T/Week 2.html" "$T/book.epub" > /dev/null 2>&1
  BOOK='ebook 0 1 ebook-to-pdf "$T/book.epub"'
fi
{ { echo "$BOOK"; cat <<'L'
merge-pdf 0 1 merge-pdf --set quality=strong --set paper=a4 "$T/all.pdf" "$T/all.pdf"
merge-locked 1 0 merge-pdf "$T/all.pdf" "$T/locked.pdf"
split-pages 0 1 split --set pages=1,3- "$T/all.pdf"
split-bookmarks 0 4 split --set mode=bookmarks "$T/all.pdf"
split-bad-page 1 0 split --set pages=99 "$T/all.pdf"
organize 0 1 organize --set plan=2@90,1 "$T/all.pdf"
organize-two 0 1 organize --set plan=2:1@90,1,2:2 "$T/all.pdf" "$T/all2.pdf"
merge-plan 0 1 merge --set odd=true --set plan=2:*,1:2@180 "$T/all.pdf" "$T/photo.png"
merge-bad-plan 1 0 merge-pdf --set plan=3:1 "$T/all.pdf" "$T/all2.pdf"
compress 0 1 compress --set level=extreme "$T/all.pdf"
compress-limit 0 1 compress --set level=target --set limit=0.02 "$T/all.pdf"
repair 0 1 repair "$T/all.pdf"
pdfa 0 1 pdfa "$T/all.pdf"
images-to-pdf 0 1 images-to-pdf --set paper=a4 "$T/photo.png"
comic 0 1 ebook-to-pdf "$T/comic.cbz"
comic-broken 1 0 ebook-to-pdf "$T/broken.cbz"
word-to-pdf 0 1 word-to-pdf "$T/notes.docx"
pdf-to-word 0 1 pdf-to-word "$T/all.pdf"
pdf-to-ppt 0 1 pdf-to-ppt "$T/all.pdf"
pdf-to-excel 0 1 pdf-to-excel "$T/all.pdf"
pdf-to-images 0 2 pdf-to-images --set pages=1-2 "$T/all.pdf"
pdf-to-text 0 1 pdf-to-text "$T/all.pdf"
pdf-to-markdown 0 1 pdf-to-markdown "$T/all.pdf"
rotate 0 1 rotate "$T/all.pdf"
page-numbers 0 1 page-numbers "$T/all.pdf"
watermark 0 1 watermark "$T/all.pdf"
crop 0 1 crop "$T/all.pdf"
sign 0 1 sign --set text=Jane "$T/all.pdf"
unlock 0 1 unlock --set password=a "$T/locked.pdf"
unlock-wrong 1 0 unlock --set password=b "$T/locked.pdf"
redact 0 1 redact --set terms=jane@example.com "$T/all.pdf"
L
} | grep . | xargs -P 4 -I{} bash -c 'run {}'
} 2>&1 | tee "$T/results"
if pdftotext "$T/out/redact/Redacted/"*.pdf - | grep -qi jane; then echo "FAIL  redacted text is still there" | tee -a "$T/results"; fi
if grep -q FAIL "$T/results"; then exit 1; fi
echo "All tools passed"
