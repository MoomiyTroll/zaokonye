#!/bin/bash
# Draws the README pictures with the app's own engine over a neutral demo desktop.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/Zaokonye.app/Contents/MacOS/Zaokonye
OUT=build/pictures
"$APP" --diagnostics --demo "$OUT"
for SCENE in winter newyear spring summer autumn; do
    sips -s format jpeg -s formatOptions 82 -Z 1600 "$OUT/$SCENE.png" --out "docs/assets/$SCENE.jpg" >/dev/null
done
"$APP" --diagnostics --demo "$OUT/reel" --reel
ffmpeg -v error -y -framerate 15 -i "$OUT/reel/%04d.png" \
    -vf "scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
    docs/assets/zaokonye.gif
ls -lh docs/assets
