#!/bin/sh
# Rebuilds docs/images/*.gif, the README's animations, with the app's own drawing code.
# Needs ffmpeg (brew install ffmpeg).
set -e
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
swiftc -O -o "$TMP/gen" tools/make-readme-gifs/main.swift Sources/Mascot.swift Sources/Plant.swift Sources/Details.swift -framework Cocoa
"$TMP/gen" "$TMP" 2
for name in hero working status idle night; do
  ffmpeg -loglevel error -y -framerate 20 -i "$TMP/$name/f%04d.png" \
    -filter_complex "[0]split[a][b];[a]palettegen=max_colors=128:stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -loop 0 "docs/images/$name.gif"
  echo "docs/images/$name.gif $(du -h "docs/images/$name.gif" | cut -f1)"
done
