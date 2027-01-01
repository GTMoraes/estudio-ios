#!/bin/bash
# Compila o código do app que grava edições, sem mudar nada, como programa de linha de comando para Mac (Mac Catalyst, por causa
# do UIKit) e roda. Uso: rodar.sh <pasta de trabalho>
set -euo pipefail
cd "$(dirname "$0")/../.."
SAIDA="${1:?diga a pasta de trabalho}"
mkdir -p "$SAIDA"
SDK=$(xcrun --sdk macosx --show-sdk-path)
IOS="$SDK/System/iOSSupport"
xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-ios26.0-macabi" -sdk "$SDK" \
  -Fsystem "$IOS/System/Library/Frameworks" -Fsystem "$IOS/System/Library/SubFrameworks" \
  -I "$IOS/usr/lib/swift" -L "$IOS/usr/lib/swift" -L "$IOS/usr/lib" \
  App/Motor/{Edicao,FundoDesfocado,ConversorVideo,Animacao,ExtratorAudio}.swift testes/edicao/{apoio,teste}.swift -o "$SAIDA/teste"
# se travar, o alarme encerra em 5 min
perl -e 'alarm shift; exec @ARGV' 300 "$SAIDA/teste" "$SAIDA"
