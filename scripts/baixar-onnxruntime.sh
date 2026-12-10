#!/bin/bash
# Baixa o ONNX Runtime 1.19.2 (biblioteca para iPhone) e deixa em vendor-ort/onnxruntime.xcframework.
#
# Antes vinha pelo pacote Swift github.com/microsoft/onnxruntime-swift-package-manager, que saiu do ar
# em dez/2026. Ele apontava para o "pod archive" em download.onnxruntime.ai, que também parou (certificado
# errado). Fontes, na ordem, todas oficiais da Microsoft e na mesma versão:
#   1. o pod archive (download.onnxruntime.ai), se voltar;
#   2. o pacote NuGet Microsoft.ML.OnnxRuntime 1.19.2 (nuget.org), que traz o mesmo xcframework do iOS
#      em runtimes/ios/native.
# Versão fixa em 1.19.2: da 1.2x em diante o iPhone 17 estoura a memória (ver App/MotorVoz/ort/LEIA-ME.txt).
set -uo pipefail

VERSAO=1.19.2
POD="https://download.onnxruntime.ai/pod-archive-onnxruntime-c-${VERSAO}.zip"
NUGET="https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/${VERSAO}/microsoft.ml.onnxruntime.${VERSAO}.nupkg"
DEST=vendor-ort
TMP="${RUNNER_TEMP:-/tmp}/ort"

if [ -d "$DEST/onnxruntime.xcframework" ]; then
  echo "ONNX Runtime $VERSAO já está em $DEST (cache)"
  exit 0
fi
rm -rf "$DEST" "$TMP"
mkdir -p "$DEST" "$TMP"

baixar() {   # $1 = endereço, $2 = arquivo
  curl -fsSL --retry 3 --retry-delay 5 -o "$2" "$1" && echo "Baixado de $1 (SHA-256 $(shasum -a 256 "$2" | cut -d' ' -f1))"
}

achar_xc() {  # procura onnxruntime.xcframework (pasta ou .zip) dentro de $1 e deixa em $DEST
  local XC ZIP
  XC=$(find "$1" -type d -name "onnxruntime.xcframework" | head -1)
  if [ -z "$XC" ]; then
    ZIP=$(find "$1" -type f -name "onnxruntime.xcframework*.zip" | head -1)
    if [ -n "$ZIP" ]; then
      unzip -q "$ZIP" -d "$1/xcz"
      XC=$(find "$1/xcz" -type d -name "onnxruntime.xcframework" | head -1)
    fi
  fi
  [ -n "$XC" ] || return 1
  mv "$XC" "$DEST/onnxruntime.xcframework"
}

OK=0
if baixar "$POD" "$TMP/pod.zip"; then
  unzip -q "$TMP/pod.zip" -d "$TMP/pod" && achar_xc "$TMP/pod" && OK=1
else
  echo "::warning::o pod archive (download.onnxruntime.ai) não respondeu; tentando o NuGet"
fi
if [ $OK = 0 ] && baixar "$NUGET" "$TMP/ort.nupkg"; then
  unzip -q "$TMP/ort.nupkg" -d "$TMP/nuget" && achar_xc "$TMP/nuget" && OK=1
  [ $OK = 1 ] || { echo "O pacote NuGet não trouxe o xcframework do iOS. Conteúdo de runtimes:"; ls -R "$TMP/nuget/runtimes" 2>/dev/null | head -40; }
fi
[ $OK = 1 ] || { echo "::error::não consegui o ONNX Runtime $VERSAO em nenhuma das fontes"; exit 1; }

echo "Conteúdo:"; find "$DEST/onnxruntime.xcframework" -maxdepth 3 | head -30
BIN=$(find "$DEST/onnxruntime.xcframework" -path "*ios-arm64/*" -type f \( -name onnxruntime -o -name "*.a" -o -name "*.dylib" \) | head -1)
if [ -n "$BIN" ]; then echo "Fatia do iPhone: $BIN"; file "$BIN"; fi
exit 0
