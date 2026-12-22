#!/usr/bin/env python3
"""Assinatura do Estúdio (TestFlight e link assinado), pela API do App Store Connect (sem Mac).

Usa os secrets do GitHub (variáveis de ambiente): ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8.

  python3 scripts/asc.py certificado <pasta> <senha>
      Cria UM certificado "Apple Distribution" (uma vez só) e grava <pasta>/distribuicao.p12
      (protegido pela senha) e <pasta>/distribuicao.p12.base64.txt (o texto para o secret DIST_P12).
  python3 scripts/asc.py perfis <p12> <senha> <bundle>...
      Para cada bundle, recria o perfil "GH Estudio <bundle>" (App Store) com o certificado do p12,
      instala no Mac e imprime "bundle=nome do perfil" (uma linha por bundle).
  python3 scripts/asc.py adhoc <pasta> <p12> <senha> <bundle>...
      Link assinado: recria o perfil "GH Estudio AdHoc <bundle>" com os iPhones registrados na conta e grava
      em <pasta> o <bundle>.mobileprovision e o <bundle>.entitlements (as permissões para o codesign).
  python3 scripts/asc.py conferir <app> <equipe>
      Confere o .app já assinado: perfil ad hoc com iPhone, identificador, grupo e certificado certos.
"""
import base64, json, os, plistlib, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

GRUPO = "group.com.gtm.estudio"

API = "https://api.appstoreconnect.apple.com/v1"


def token():
    import jwt   # PyJWT (com cryptography)
    chave = os.environ["ASC_KEY_P8"].strip().replace("\\n", "\n")
    agora = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": agora, "exp": agora + 1100,
                       "aud": "appstoreconnect-v1"}, chave, algorithm="ES256",
                      headers={"kid": os.environ["ASC_KEY_ID"].strip(), "typ": "JWT"})


def chamar(metodo, caminho, corpo=None):
    url = caminho if caminho.startswith("http") else API + caminho
    dados = json.dumps(corpo).encode() if corpo is not None else None
    req = urllib.request.Request(url, data=dados, method=metodo,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            txt = r.read()
            return json.loads(txt) if txt else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"API da Apple recusou {metodo} {caminho}: HTTP {e.code}\n{e.read().decode(errors='replace')}")


def certificado(pasta, senha):
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.hazmat.primitives.serialization import pkcs12
    os.makedirs(pasta, exist_ok=True)
    chave = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Estudio GitHub"),
                                    x509.NameAttribute(NameOID.COUNTRY_NAME, "BR")]))
           .sign(chave, hashes.SHA256()))
    r = chamar("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "certificateType": "DISTRIBUTION", "csrContent": csr.public_bytes(serialization.Encoding.PEM).decode()}}})
    a = r["data"]["attributes"]
    cert = x509.load_der_x509_certificate(base64.b64decode(a["certificateContent"]))
    # algoritmos antigos de propósito: o chaveiro do macOS não abre o p12 com AES do padrão novo
    cifra = (serialization.PrivateFormat.PKCS12.encryption_builder().kdf_rounds(50000)
             .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
             .hmac_hash(hashes.SHA1()).build(senha.encode()))
    dados = pkcs12.serialize_key_and_certificates(b"Estudio GitHub", chave, cert, None, cifra)
    p12 = os.path.join(pasta, "distribuicao.p12")
    open(p12, "wb").write(dados)
    open(p12 + ".base64.txt", "w").write(base64.b64encode(dados).decode())
    print(f"Certificado criado: {a.get('name')} (série {a.get('serialNumber')}, vence {a.get('expirationDate')})")


def serie_do_p12(p12, senha):
    from cryptography.hazmat.primitives.serialization import pkcs12
    _, cert, _ = pkcs12.load_key_and_certificates(open(p12, "rb").read(), senha.encode())
    return cert.serial_number


def cert_da_conta(p12, senha):
    serie = serie_do_p12(p12, senha)
    certs = chamar("GET", "/certificates?limit=200")["data"]
    cert = next((c for c in certs if int(c["attributes"]["serialNumber"], 16) == serie), None)
    if not cert:
        sys.exit("O certificado do secret DIST_P12 não existe mais na conta (revogado?). Rode o workflow "
                 "'Preparar assinatura' de novo e troque o secret.")
    return cert["id"]


def criar_perfil(bundle, nome, tipo, cert, aparelhos=None):
    ids = chamar("GET", f"/bundleIds?filter[identifier]={bundle}&limit=200")["data"]
    bid = next((x for x in ids if x["attributes"]["identifier"] == bundle), None)
    if not bid:
        sys.exit(f"O identificador {bundle} não está registrado em developer.apple.com › Identifiers.")
    for p in chamar("GET", f"/profiles?filter[name]={urllib.parse.quote(nome)}&limit=200")["data"]:
        if p["attributes"]["name"] == nome:
            chamar("DELETE", f"/profiles/{p['id']}")
    rel = {"bundleId": {"data": {"type": "bundleIds", "id": bid["id"]}},
           "certificates": {"data": [{"type": "certificates", "id": cert}]}}
    if aparelhos is not None:
        rel["devices"] = {"data": [{"type": "devices", "id": d} for d in aparelhos]}
    r = chamar("POST", "/profiles", {"data": {"type": "profiles",
        "attributes": {"name": nome, "profileType": tipo}, "relationships": rel}})
    return r["data"]["attributes"]


def perfis(p12, senha, bundles):
    cert = cert_da_conta(p12, senha)
    destino = os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles")
    os.makedirs(destino, exist_ok=True)
    for b in bundles:
        nome = f"GH Estudio {b}"
        a = criar_perfil(b, nome, "IOS_APP_STORE", cert)
        open(os.path.join(destino, a["uuid"] + ".mobileprovision"), "wb").write(base64.b64decode(a["profileContent"]))
        print(f"{b}={nome}")


def adhoc(pasta, p12, senha, bundles):
    cert = cert_da_conta(p12, senha)
    todos = chamar("GET", "/devices?filter[platform]=IOS&filter[status]=ENABLED&limit=200")["data"]
    iphones = [d["id"] for d in todos if d["attributes"].get("deviceClass") in ("IPHONE", "IPAD", "IPOD")]
    if not iphones:
        sys.exit("Nenhum iPhone registrado na conta (developer.apple.com › Devices).")
    equipe = os.environ["APPLE_TEAM_ID"].strip()
    os.makedirs(pasta, exist_ok=True)
    for b in bundles:
        a = criar_perfil(b, f"GH Estudio AdHoc {b}", "IOS_APP_ADHOC", cert, iphones)
        open(os.path.join(pasta, b + ".mobileprovision"), "wb").write(base64.b64decode(a["profileContent"]))
        # as mesmas permissões do app do TestFlight: é o que faz o iPhone instalar por cima e manter os dados
        with open(os.path.join(pasta, b + ".entitlements"), "wb") as f:
            plistlib.dump({"application-identifier": f"{equipe}.{b}", "com.apple.developer.team-identifier": equipe,
                           "get-task-allow": False, "com.apple.security.application-groups": [GRUPO]}, f)
        print(f"{b}: perfil ad hoc com {len(iphones)} aparelho(s), vale até {a.get('expirationDate', '?')[:10]}")


def conferir(app, equipe):
    """O codesign não compara o perfil com o app; o iPhone compara, e só diz "não foi possível instalar"."""
    erros = []
    partes = [app] + [os.path.join(app, "PlugIns", x) for x in sorted(os.listdir(os.path.join(app, "PlugIns")))]
    for alvo in partes:
        info = plistlib.load(open(os.path.join(alvo, "Info.plist"), "rb"))
        b = info["CFBundleIdentifier"]
        cms = subprocess.run(["security", "cms", "-D", "-i", os.path.join(alvo, "embedded.mobileprovision")],
                             capture_output=True, check=True).stdout
        perfil = plistlib.loads(cms)
        x = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", alvo], capture_output=True, check=True).stdout
        ent = plistlib.loads(x[x.index(b"<?xml"):x.index(b"</plist>") + 8])
        pe = perfil["Entitlements"]
        esperado = f"{equipe}.{b}"
        if pe.get("application-identifier") != esperado:
            erros.append(f"{b}: o perfil é de {pe.get('application-identifier')}")
        if ent.get("application-identifier") != esperado:
            erros.append(f"{b}: o app foi assinado como {ent.get('application-identifier')}")
        if ent.get("com.apple.developer.team-identifier") != equipe:
            erros.append(f"{b}: equipe {ent.get('com.apple.developer.team-identifier')}")
        if GRUPO not in pe.get("com.apple.security.application-groups", []) \
                or GRUPO not in ent.get("com.apple.security.application-groups", []):
            erros.append(f"{b}: falta o grupo {GRUPO} (Identifiers › {b} › App Groups)")
        if not perfil.get("ProvisionedDevices"):
            erros.append(f"{b}: o perfil não tem nenhum iPhone")
        if pe.get("get-task-allow") or ent.get("get-task-allow"):
            erros.append(f"{b}: perfil de desenvolvimento, não ad hoc")
        # o certificado que assinou tem de estar no perfil
        tmp = os.path.join(os.environ.get("RUNNER_TEMP", "/tmp"), "cert-")
        subprocess.run(["codesign", "-d", "--extract-certificates=" + tmp, alvo], capture_output=True, check=True)
        if open(tmp + "0", "rb").read() not in [bytes(c) for c in perfil.get("DeveloperCertificates", [])]:
            erros.append(f"{b}: o certificado que assinou não está no perfil")
        print(f"{b}: {perfil.get('Name')}, {len(perfil.get('ProvisionedDevices', []))} aparelho(s), vence em {perfil.get('ExpirationDate')}")
        if alvo == app:
            with open("vence.txt", "w") as f:
                f.write(perfil["ExpirationDate"].strftime("%d/%m/%Y"))
    if erros:
        sys.exit("!!! " + "\n!!! ".join(erros))
    print("assinatura conferida")


if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "certificado":
        certificado(sys.argv[2], sys.argv[3])
    elif len(sys.argv) >= 5 and sys.argv[1] == "perfis":
        perfis(sys.argv[2], sys.argv[3], sys.argv[4:])
    elif len(sys.argv) >= 6 and sys.argv[1] == "adhoc":
        adhoc(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:])
    elif len(sys.argv) == 4 and sys.argv[1] == "conferir":
        conferir(sys.argv[2], sys.argv[3])
    else:
        sys.exit(__doc__)
