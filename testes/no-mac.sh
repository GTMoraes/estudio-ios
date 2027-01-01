#!/bin/bash
# O que só dá para conferir num Mac: gravar edições (testes/edicao) e separar vozes (testes/vozes), com o código do app. Roda no
# fim do "Gerar IPA", no Mac que já está lá: numa execução à parte, o GitHub às vezes não tem outro. O IPA desta execução já
# saiu; se outro envio estiver esperando, os testes ficam para a execução dele. O resultado fica em "Annotations".
set -uo pipefail
cd "$(dirname "$0")/.."
TEMP="${RUNNER_TEMP:-$(mktemp -d)}/testes"
mkdir -p "$TEMP"

outro_envio() {
  local n
  n=$(gh api "repos/${GITHUB_REPOSITORY:-}/actions/workflows/build-ipa.yml/runs?status=pending&per_page=1" --jq .total_count 2>/dev/null) || return 1
  [ "${n:-0}" -gt 0 ] 2>/dev/null
}

FALHOU=0
for t in edicao vozes; do
  if outro_envio; then echo "::notice title=Testes no Mac::Há outro envio na fila: ficam para a execução dele."; exit 0; fi
  echo "== $t"
  bash testes/$t/rodar.sh "$TEMP/$t" 2>&1 | tee "$TEMP/$t.txt"
  CODIGO=${PIPESTATUS[0]}
  if [ "$CODIGO" != 0 ]; then FALHOU=1; python3 testes/explicar.py "$t" "$TEMP/$t.txt" "$CODIGO"; fi
done
# a marca de que tudo passou com estes arquivos: o workflow guarda e não repete os testes enquanto eles não mudarem
if [ $FALHOU = 0 ]; then mkdir -p testes-feitos; date > testes-feitos/quando.txt; fi
exit $FALHOU
