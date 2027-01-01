"""Escreve o fim do registro de um teste que falhou nas anotações da execução. O log só abre para quem está logado no GitHub; as
anotações, para qualquer um. Uso: explicar.py <teste> <registro> <código de saída>"""
import re
import sys

linhas = open(sys.argv[2], encoding="utf-8", errors="replace").read().split("\n")
erros = [l for l in linhas if re.search(r"error:|erro:|Fatal|curl:|[Ee]xception|dyld", l) and not l.startswith("::")][:12]
fim = [l for l in linhas if not l.startswith("::")][-15:]
motivo = "passou do tempo" if sys.argv[3] == "142" else f"saiu com {sys.argv[3]}"
texto = "\n".join(erros + ["---"] + fim)[:3500].replace("%", "%25").replace("\r", "").replace("\n", "%0A")
print(f"::error title=Teste {sys.argv[1]}: {motivo}::{texto}")
