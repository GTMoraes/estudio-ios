#!/bin/bash
# Baixa o ONNX Runtime 1.19.2 (biblioteca para iPhone) e deixa em vendor-ort/onnxruntime.xcframework.
#
# Antes vinha pelo pacote Swift github.com/microsoft/onnxruntime-swift-package-manager, que saiu do ar
# em dez/2026 (o GitHub pede login ao clonar). Aquele pacote só apontava para este mesmo arquivo oficial
# (o "pod archive" do onnxruntime-c), então o binário é o mesmo de antes.
# Versão fixa em 1.19.2: da 1.2x em diante o iPhone 17 estoura a memória (ver App/MotorVoz/ort/LEIA-ME.txt).
set -euo pipefail

VERSAO=1.19.2
URL="https://download.onnxruntime.ai/pod-archive-onnxruntime-c-${VERSAO}.zip"
DEST=vendor-ort
TMP="${RUNNER_TEMP:-/tmp}/ort"

if [ -d "$DEST/onnxruntime.xcframework" ]; then
  echo "ONNX Runtime $VERSAO já está em $DEST (cache)"
  exit 0
fi

rm -rf "$DEST" "$TMP"
mkdir -p "$DEST" "$TMP"
curl -fL --retry 4 --retry-delay 5 -o "$TMP/ort.zip" "$URL" \
  || { echo "::error::não consegui baixar o ONNX Runtime de $URL"; exit 1; }
echo "SHA-256 do arquivo baixado: $(shasum -a 256 "$TMP/ort.zip" | cut -d' ' -f1)"
unzip -q "$TMP/ort.zip" -d "$TMP/x"

XC=$(find "$TMP/x" -maxdepth 3 -type d -name "onnxruntime.xcframework" | head -1)
[ -n "$XC" ] || { echo "::error::o arquivo do ONNX Runtime não trouxe onnxruntime.xcframework"; find "$TMP/x" -maxdepth 3; exit 1; }
mv "$XC" "$DEST/onnxruntime.xcframework"

BIN=$(find "$DEST/onnxruntime.xcframework" -path "*ios-arm64/*" -type f -name onnxruntime | head -1)
if [ -n "$BIN" ]; then echo "Fatia do iPhone: $BIN"; file "$BIN"
else echo "::warning::não achei a fatia ios-arm64 pelo nome; conteúdo:"; find "$DEST" -maxdepth 4; fi
