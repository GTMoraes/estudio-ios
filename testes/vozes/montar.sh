#!/bin/bash
# Compila o teste com os arquivos do app, no Mac. Do LegendaProjeto.swift entra só o modelo (sem telas).
set -euo pipefail
cd "$(dirname "$0")/../.."
SAIDA="${1:?diga a pasta de saída}"
mkdir -p "$SAIDA/fonte"
cp App/Motor/{Nemotron,ImpressaoVoz,Conferencia,Falantes,Legenda}.swift testes/vozes/main.swift "$SAIDA/fonte/"
sed -e '/^\/\/ MARK: - originais guardados/,$d' -e '/^import SwiftUI$/d' -e '/^import UIKit$/d' -e '/^import Photos$/d' -e '/^import CoreText$/d' \
  App/Motor/LegendaProjeto.swift > "$SAIDA/fonte/LegendaProjeto.swift"
swiftc -O -swift-version 5 "$SAIDA"/fonte/*.swift -o "$SAIDA/teste"
swiftc -Onone -swift-version 5 "$SAIDA"/fonte/*.swift -o "$SAIDA/teste-lento"
