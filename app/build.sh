#!/bin/bash
# Builds Proofreader.app and a zip of it for sharing, in app/build/.
#
#   ./build.sh
#
# Needs Apple's command line tools (Swift) and pandoc on this Mac. The app
# carries its own copy of pandoc, MathJax and Mermaid, so the people using it
# need nothing else installed.
#
# The app is signed ad hoc, not with an Apple Developer ID, so the first time
# someone opens it macOS will block it until they allow it in System Settings
# > Privacy & Security ("Open Anyway"). See README.md.
set -euo pipefail
cd "$(dirname "$0")"

MATHJAX_URL="https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-svg-full.js"
MERMAID_URL="https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js"
PANDOC="${PANDOC:-$(command -v pandoc || true)}"
[ -x "$PANDOC" ] || { echo "pandoc not found; set PANDOC=/path/to/pandoc" >&2; exit 1; }

mkdir -p vendor
[ -s vendor/tex-svg-full.js ] || curl -fsSL -o vendor/tex-svg-full.js "$MATHJAX_URL"
[ -s vendor/mermaid.min.js ] || curl -fsSL -o vendor/mermaid.min.js "$MERMAID_URL"
[ -s AppIcon.icns ] || python3 -I make_icon.py

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Proofreader"

APP=build/Proofreader.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin" "$APP/Contents/Resources/ui/vendor"
cp "$BIN" "$APP/Contents/MacOS/Proofreader"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/"
cp ui/*.html "$APP/Contents/Resources/ui/"
cp vendor/*.js "$APP/Contents/Resources/ui/vendor/"
cp "$PANDOC" "$APP/Contents/Resources/bin/pandoc"
cat > "$APP/Contents/Resources/bin/PANDOC-LICENSE.txt" <<EOF
This app includes pandoc $("$PANDOC" --version | head -1 | cut -d' ' -f2), (c) John MacFarlane and others,
distributed under the GNU General Public License, version 2 or later.
Source code: https://github.com/jgm/pandoc
EOF

codesign --force --sign - "$APP/Contents/Resources/bin/pandoc"
codesign --force --sign - "$APP"
codesign --verify --deep "$APP"

rm -f build/Proofreader.zip
ditto -c -k --sequesterRsrc --keepParent "$APP" build/Proofreader.zip
echo "Built $APP ($(du -sh "$APP" | cut -f1)) and build/Proofreader.zip ($(du -sh build/Proofreader.zip | cut -f1))"
