#!/usr/bin/env python3
"""Prepara o MinIO do GT-SRV para guardar os apps de iPhone instalados pelo link assinado.

Rode no WSL do GT-SRV (ele guarda uma cópia de si mesmo em ~/apps-iphone):
  python3 preparar-apps.py            prepara (uma vez só) e mostra o secret APPS_ENVIO
  python3 preparar-apps.py --ver      mostra de novo o secret e as páginas de instalação
  python3 preparar-apps.py --trocar   troca as chaves e apaga o que está no endereço antigo (se ele vazar)

O que faz: cria o depósito "apps-iphone"; deixa ler um arquivo só quem sabe o endereço inteiro (não dá para listar) e
gravar só quem manda a chave de envio; testa pela internet; guarda o secret em ~/apps-iphone/secret.txt, que só o seu
usuário lê. Não mexe nos outros depósitos e não cria usuário no MinIO.
"""
import datetime, hashlib, hmac, json, os, re, secrets, shutil, subprocess, sys, urllib.error, urllib.request

PUBLICO = os.environ.get("APPS_ENDERECO", "https://storage.frx9.com").rstrip("/")
DEPOSITO = "apps-iphone"
PASTA = os.path.expanduser("~/apps-iphone")
ARQUIVO = os.path.join(PASTA, "secret.txt")
COPIA = os.path.join(PASTA, "preparar-apps.py")
APPS = [("estudio", "Estúdio"), ("nobreak", "Nobreak")]
AGENTE = "apps-iphone/1"


def parar(msg):
    sys.exit("\n!!! " + msg + "\n")


# --- o MinIO que já roda no Docker

def docker(*a):
    r = subprocess.run(["docker", *a], capture_output=True, text=True)
    if r.returncode:
        parar("o Docker não respondeu: " + (r.stderr.strip() or "erro " + str(r.returncode)))
    return r.stdout


def achar_minio():
    """(endereço local, usuário, senha) do container que publica a porta 9000."""
    if os.environ.get("APPS_LOCAL"):                                   # só para testar fora do servidor
        return os.environ["APPS_LOCAL"], os.environ["APPS_USUARIO"], os.environ["APPS_SENHA"]
    if not shutil.which("docker"):
        parar("não achei o Docker aqui. Rode no terminal do WSL do GT-SRV.")
    linhas = [l.split("|") for l in docker("ps", "--format", "{{.Names}}|{{.Image}}").splitlines()]
    candidatos = [n for n, img in linhas if "minio" in (n + img).lower() and not re.search(r"(^|/)mc(:|$)", img)]
    achados = []
    for n in candidatos:
        d = json.loads(docker("inspect", n))[0]
        portas = (d["NetworkSettings"]["Ports"] or {}).get("9000/tcp") or []
        if portas:
            achados.append((n, portas[0]["HostPort"], d))
    if not achados:
        parar("não achei o container do MinIO com a porta 9000 publicada. Me mande a saída de:  docker ps | grep -i minio")
    nome, porta, d = next((x for x in achados if x[1] == "9000"), achados[0])
    amb = dict(v.split("=", 1) for v in d["Config"]["Env"] if "=" in v)

    def ler(*chaves):
        for c in chaves:
            if amb.get(c):
                return amb[c]
            if amb.get(c + "_FILE"):
                f = amb[c + "_FILE"]
                return docker("exec", nome, "cat", f if f.startswith("/") else "/run/secrets/" + f).strip()
        return "minioadmin"
    print(f"MinIO: container {nome}, porta {porta}")
    return "http://127.0.0.1:" + porta, ler("MINIO_ROOT_USER", "MINIO_ACCESS_KEY"), ler("MINIO_ROOT_PASSWORD", "MINIO_SECRET_KEY")


def assinar(metodo, host, caminho, consulta, corpo, usuario, senha, regiao, agora=None):
    """Cabeçalhos de um pedido S3 assinado (AWS Signature V4)."""
    agora = agora or datetime.datetime.now(datetime.timezone.utc)
    data, dia = agora.strftime("%Y%m%dT%H%M%SZ"), agora.strftime("%Y%m%d")
    resumo = hashlib.sha256(corpo).hexdigest()
    cab = {"host": host, "x-amz-content-sha256": resumo, "x-amz-date": data}
    nomes = ";".join(sorted(cab))
    pedido = "\n".join([metodo, caminho, consulta, "".join(f"{k}:{cab[k]}\n" for k in sorted(cab)), nomes, resumo])
    escopo = f"{dia}/{regiao}/s3/aws4_request"
    texto = "\n".join(["AWS4-HMAC-SHA256", data, escopo, hashlib.sha256(pedido.encode()).hexdigest()])
    k = ("AWS4" + senha).encode()
    for parte in (dia, regiao, "s3", "aws4_request"):
        k = hmac.new(k, parte.encode(), hashlib.sha256).digest()
    assinatura = hmac.new(k, texto.encode(), hashlib.sha256).hexdigest()
    return {"x-amz-content-sha256": resumo, "x-amz-date": data,
            "Authorization": f"AWS4-HMAC-SHA256 Credential={usuario}/{escopo}, SignedHeaders={nomes}, Signature={assinatura}"}


def pedir(metodo, url, corpo=None, cab=None):
    """(código, corpo) de um pedido; código 0 = nem chegou."""
    r = urllib.request.Request(url, data=corpo, method=metodo, headers={"User-Agent": AGENTE, **(cab or {})})
    try:
        with urllib.request.urlopen(r, timeout=30) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except (urllib.error.URLError, OSError) as e:
        return 0, str(getattr(e, "reason", e)).encode()


class Local:
    """O MinIO por dentro do servidor, com o usuário administrador dele."""

    def __init__(self):
        self.base, self.usuario, self.senha = achar_minio()
        self.regiao = "us-east-1"

    def __call__(self, metodo, caminho, consulta="", corpo=b""):
        for _ in range(2):
            cab = assinar(metodo, self.base.split("//")[1], caminho, consulta, corpo, self.usuario, self.senha, self.regiao)
            cod, resp = pedir(metodo, self.base + caminho + ("?" + consulta if consulta else ""), corpo or None, cab)
            outra = re.search(rb"<Region>([\w-]+)</Region>", resp)
            if cod in (400, 403) and outra and outra[1].decode() != self.regiao:
                self.regiao = outra[1].decode()                         # MinIO com região própria: assina de novo com ela
                continue
            return cod, resp
        return cod, resp


# --- as permissões do depósito

def permissoes(envio):
    tudo = [f"arn:aws:s3:::{DEPOSITO}/*"]
    return {"Version": "2012-10-17", "Statement": [
        {"Sid": "Ler", "Effect": "Allow", "Principal": {"AWS": ["*"]}, "Action": ["s3:GetObject"], "Resource": tudo},
        {"Sid": "Enviar", "Effect": "Allow", "Principal": {"AWS": ["*"]}, "Action": ["s3:PutObject"], "Resource": tudo,
         "Condition": {"StringEquals": {"aws:Referer": [envio]}}}]}


def preparar(local, envio):
    cod, resp = local("PUT", "/" + DEPOSITO)
    if cod == 0:
        parar("o MinIO não respondeu em " + local.base + ": " + resp.decode(errors="replace"))
    if cod not in (200, 409):
        parar(f"não consegui criar o depósito ({cod}): " + resp.decode(errors="replace")[:400])
    cod, resp = local("PUT", "/" + DEPOSITO, "policy=", json.dumps(permissoes(envio)).encode())
    if cod not in (200, 204):
        parar(f"o MinIO não aceitou as permissões ({cod}): " + resp.decode(errors="replace")[:400])
    print("Depósito: " + DEPOSITO + ", pronto")


def testar(local, leitura, envio):
    """Pela internet, como o GitHub e o iPhone vão usar."""
    caminho = leitura[len(PUBLICO):] + "/teste.txt"
    marca = secrets.token_hex(8).encode()
    sem, _ = pedir("PUT", PUBLICO + caminho, marca, {"Content-Type": "text/plain"})
    com, resp = pedir("PUT", PUBLICO + caminho, marca, {"Content-Type": "text/plain", "Referer": envio})
    if com != 200:
        parar(f"o envio pela internet não passou ({com}). Me mande esta linha: " + resp.decode(errors="replace")[:300].replace("\n", " "))
    lido, resp = pedir("GET", PUBLICO + caminho)
    lista, _ = pedir("GET", PUBLICO + "/" + DEPOSITO + "/?list-type=2")
    if lido != 200 or resp != marca:
        parar(f"gravei, mas a leitura pela internet não voltou igual ({lido}).")
    # um app grande vai em pedaços
    cod, resp = pedir("POST", PUBLICO + caminho + "?uploads=", b"", {"Referer": envio, "Content-Type": "text/plain"})
    sessao = re.search(rb"<UploadId>([^<]+)</UploadId>", resp)
    if sessao:
        fim = f"{PUBLICO}{caminho}?uploadId={sessao[1].decode()}"
        pedir("PUT", fim + "&partNumber=1", marca * 2, {"Referer": envio, "Content-Type": "application/octet-stream"})
        xml = f'<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>"{hashlib.md5(marca * 2).hexdigest()}"</ETag></Part></CompleteMultipartUpload>'
        cod, resp = pedir("POST", fim, xml.encode(), {"Referer": envio, "Content-Type": "application/xml"})
    if not sessao or cod != 200 or pedir("GET", PUBLICO + caminho)[1] != marca * 2:
        parar(f"o envio em pedaços não passou ({cod}). Me mande esta linha: " + resp.decode(errors="replace")[:300].replace("\n", " "))
    local("DELETE", caminho)
    if sem == 200:
        parar("o depósito aceitou um envio sem a chave. Parei aqui: me mande esta saída.")
    if lista == 200:
        parar("o depósito deixou listar os arquivos. Parei aqui: me mande esta saída.")
    print("Teste pela internet: envia só com a chave, lê só com o endereço inteiro, não lista. Tudo certo.")


# --- o secret

def perguntar_bark():
    print("\nA chave do Bark serve para avisar no iPhone quando um app novo fica pronto (Enter para ficar sem o aviso).")
    try:
        with open("/dev/tty") as t:
            sys.stdout.write("Cole a chave do Bark (ou o endereço https://api.day.app/...): ")
            sys.stdout.flush()
            v = t.readline().strip()
    except OSError:
        v = os.environ.get("APPS_BARK", "")
    m = re.match(r"^(https?://[^/\s]+/[\w-]+)", v)
    if m:
        return m[1]
    if v and not re.fullmatch(r"[\w-]+", v):
        parar("isso não parece a chave do Bark. Ela é o pedaço depois de https://api.day.app/")
    return "https://api.day.app/" + v if v else ""


def mostrar(secret):
    leitura = secret.split("|")[1]
    copiado = False
    if shutil.which("clip.exe"):
        copiado = subprocess.run(["clip.exe"], input=secret.encode()).returncode == 0
    print("\n" + "=" * 78)
    print("Secret APPS_ENVIO" + (" (já está copiado, é só colar)" if copiado else " (copie a linha inteira)") + ":\n")
    print(secret)
    print("\n" + "=" * 78)
    print("Quem tem esta linha pode baixar e trocar os seus apps: cole só no GitHub (nem no chat).")
    print("Cole nos dois repositórios, em Settings > Secrets and variables > Actions > New repository secret:")
    print("  https://github.com/GTMoraes/estudio-ios/settings/secrets/actions/new")
    print("  https://github.com/GTMoraes/nobreak-ios/settings/secrets/actions/new")
    print("\nPáginas de instalação (só funcionam depois do primeiro build; o Bark manda cada uma quando ficar pronta):")
    for pasta, nome in APPS:
        print(f"  {nome}: {leitura}/{pasta}/instalar.html")
    print(f"\nGuardado em {ARQUIVO}. Para ver de novo:  python3 {COPIA} --ver\n")


def main():
    opcao = sys.argv[1] if len(sys.argv) > 1 else ""
    if opcao not in ("", "--ver", "--trocar"):
        sys.exit(__doc__)
    antigo = open(ARQUIVO).read().strip() if os.path.exists(ARQUIVO) else ""
    if antigo and opcao != "--trocar":
        if opcao == "":
            _, leitura, envio, _ = antigo.split("|")
            local = Local()
            preparar(local, envio)
            testar(local, leitura, envio)
        mostrar(antigo)
        return
    if opcao == "--ver":
        parar("ainda não preparei nada aqui. Rode sem o --ver.")
    leitura = f"{PUBLICO}/{DEPOSITO}/{secrets.token_hex(24)}"
    envio = "https://envio.invalid/" + secrets.token_hex(24)
    local = Local()
    preparar(local, envio)
    testar(local, leitura, envio)
    if antigo:                                                         # --trocar: o que estava no endereço antigo sai
        for pasta, _ in APPS:
            for n in (pasta + ".ipa", "manifest.plist", "instalar.html", "versao.json"):
                local("DELETE", f"{antigo.split('|')[1][len(PUBLICO):]}/{pasta}/{n}")
        print("Endereço antigo apagado. Os apps instalados só voltam a se atualizar depois de instalar de novo pela página.")
    secret = "|".join(["v1", leitura, envio, perguntar_bark()])
    os.makedirs(PASTA, mode=0o700, exist_ok=True)
    with os.fdopen(os.open(ARQUIVO, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(secret + "\n")
    if os.path.abspath(__file__) != COPIA:
        shutil.copyfile(__file__, COPIA)
    # a página de instalação de 22/12 apontava para o Release público, que deixa de ter o IPA assinado
    velha = os.path.expanduser("~/sites-frx9/sites/estudio/instalar.html")
    if os.path.exists(velha) and "releases/latest/download/manifest.plist" in open(velha, encoding="utf-8").read():
        os.remove(velha)
        print("Tirei a página antiga estudio.frx9.com/instalar.html")
    mostrar(secret)


if __name__ == "__main__":
    main()
