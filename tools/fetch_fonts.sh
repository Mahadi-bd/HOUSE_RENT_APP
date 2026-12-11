#!/usr/bin/env bash
# Downloads the Noto Sans Bengali font (SIL Open Font License) into assets/fonts/ so receipts and the
# police form can be printed in Bengali. Needs internet and curl. Safe to run again.
set -uo pipefail
mkdir -p assets/fonts
COMMIT=aeee346784dec4455085b3faa054e93abc523378
for weight in Regular Bold; do
  target="assets/fonts/NotoSansBengali-${weight}.ttf"
  if [ -s "$target" ]; then echo "have $target"; continue; fi
  for url in \
    "https://github.com/googlefonts/noto-fonts/raw/${COMMIT}/hinted/NotoSansBengali-${weight}.ttf" \
    "https://github.com/googlefonts/noto-fonts/raw/main/hinted/ttf/NotoSansBengali/NotoSansBengali-${weight}.ttf"; do
    if curl -fL --retry 2 -o "$target" "$url" && [ -s "$target" ]; then
      echo "downloaded $target ($(wc -c < "$target") bytes)"
      break
    fi
    rm -f "$target"
  done
  [ -s "$target" ] || echo "WARNING: could not download $target (receipts stay in English until it is added)"
done
exit 0
