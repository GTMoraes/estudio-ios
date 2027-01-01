#!/bin/bash
# Baixa o modelo novo (a mesma versão que o app baixa), compila o teste com os arquivos do app e roda nas conversas daqui.
# Uso: rodar.sh <pasta de trabalho>
set -euo pipefail
cd "$(dirname "$0")/../.."
SAIDA="${1:?diga a pasta de trabalho}"
mkdir -p "$SAIDA"
APP=App/Motor/IdentificadorFalantes.swift
V=$(sed -n 's/.*versao = "\([0-9a-f]\{40\}\)".*/\1/p' $APP)
[ -n "$V" ] || { echo "erro: não achei a versão do modelo no app"; exit 1; }
M=split/Nemotron3Diarizer_c128_split_w8a8.mlmodelc
for f in $M/coremldata.bin $M/analytics/coremldata.bin $M/model.mil $M/weights/weight.bin learnable_sil_emb.bin pre_encode_proj_t.bin; do
  mkdir -p "$SAIDA/modelos/$(dirname "$f")"
  curl -fsSL --retry 4 -o "$SAIDA/modelos/$f" "https://huggingface.co/FluidInference/nemotron-3-diarization-coreml/resolve/$V/$f"
done
# os tamanhos que o app confere antes de usar
python3 - "$APP" "$SAIDA/modelos" <<'PY'
import os, re, sys
app = open(sys.argv[1], encoding="utf-8").read()
app = app[app.index("arquivos: [(nome"):]
for nome, n in re.findall(r'"/?([\w./]+)", ([\d_]+)\)', app[:app.index("]\n")]):
    achados = [os.path.join(p, f) for p, _, fs in os.walk(sys.argv[2]) for f in fs if os.path.join(p, f).endswith("/" + nome)]
    tamanhos = [os.path.getsize(a) for a in achados if "analytics" not in a]
    if tamanhos != [int(n)]:
        print(f"::error title=Vozes: tamanho::{nome}: o app espera {n}, veio {tamanhos}")
PY
mkdir -p "$SAIDA/timbre"
xcrun coremlcompiler compile Modelos/ImpressaoDaVoz.mlpackage "$SAIDA/timbre"
bash testes/vozes/montar.sh "$SAIDA/montado"
for f in testes/vozes/*.flac; do
  n=$(basename "$f" .flac)
  afconvert -f WAVE -d LEI16@16000 -c 1 "$f" "$SAIDA/montado/$n.wav"
  cp "testes/vozes/$n.json" "$SAIDA/montado/"
done
# se travar, o alarme encerra em 5 min
rodar() { perl -e 'alarm shift; exec @ARGV' 300 "$SAIDA/montado/$1" "$SAIDA/modelos" "$SAIDA/timbre/ImpressaoDaVoz.mlmodelc" "$SAIDA"/montado/*.wav; }
FIM=0
rodar teste || FIM=$?
# caiu em vez de avisar (142 é o alarme): a versão sem otimização diz onde
if [ $FIM -gt 1 ] && [ $FIM != 142 ]; then rodar teste-lento || true; fi
exit $FIM
