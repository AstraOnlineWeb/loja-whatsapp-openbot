#!/usr/bin/env bash
# Loja no WhatsApp com OpenBot + AstraCalls + Asaas - instalador da VPS
# Testado em Ubuntu 24.04. Rode como root:
#   sudo bash instalar-loja.sh pix.seudominio.com.br
# ou, com o arquivo hospedado:
#   curl -fsSL URL_DO_ARQUIVO | sudo bash -s -- pix.seudominio.com.br
# Antes de rodar, aponte o subdominio (registro A) para o IP desta VPS.
set -euo pipefail

DOMINIO="${1:-}"
LAR=/var/lib/openbot
erro() { echo "ERRO: $*" >&2; exit 1; }
passo() { echo; echo "==> $*"; }

[ "$(id -u)" = "0" ] || erro "rode como root (sudo)."
if [ -z "$DOMINIO" ]; then
  read -r -p "Subdominio que aponta para esta VPS (ex.: pix.seudominio.com.br): " DOMINIO </dev/tty
fi
echo "$DOMINIO" | grep -Eq '^[a-z0-9]([a-z0-9-]*\.)+[a-z]{2,}$' || erro "subdominio invalido: $DOMINIO"

passo "1/6 Pacotes do sistema"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl ca-certificates python3 caddy

passo "2/6 OpenBot (instalador oficial)"
if command -v openbot >/dev/null 2>&1; then
  echo "OpenBot ja instalado, mantendo."
else
  curl -fsSL https://raw.githubusercontent.com/nightly-labs/openbot/main/scripts/install-server.sh | bash
fi
id openbot >/dev/null 2>&1 || erro "usuario 'openbot' nao existe; a instalacao do OpenBot falhou."
[ -d "$LAR" ] || erro "pasta $LAR nao existe; a instalacao do OpenBot falhou."

passo "3/6 Scripts da loja (Pix e receptor do webhook)"
install -d -o openbot -g openbot -m 755 "$LAR/bin"
install -d -o openbot -g openbot -m 700 "$LAR/.asaas"
cat > "$LAR/bin/pix" <<'PIXEOF'
#!/usr/bin/env python3
import sys, os, json, re, urllib.request, urllib.error, urllib.parse
from decimal import Decimal, InvalidOperation
from datetime import datetime, timedelta, timezone
BASE = "https://api.asaas.com/v3"
CHAVE = os.path.expanduser("~/.asaas/key")
PAGO = ("RECEIVED", "CONFIRMED", "RECEIVED_IN_CASH")
def sair(d, cod=0):
    print(json.dumps(d, ensure_ascii=False)); sys.exit(cod)
def chamar(metodo, caminho, corpo=None):
    try:
        chave = open(CHAVE).read().strip()
    except Exception:
        sair({"erro": "chave do Asaas nao configurada"}, 1)
    if not chave:
        sair({"erro": "chave do Asaas vazia"}, 1)
    dados = json.dumps(corpo).encode() if corpo is not None else None
    req = urllib.request.Request(BASE + caminho, data=dados, method=metodo,
        headers={"access_token": chave, "Content-Type": "application/json",
                 "Accept": "application/json", "User-Agent": "astra-loja/1.0"})
    try:
        return json.load(urllib.request.urlopen(req, timeout=25))
    except urllib.error.HTTPError as e:
        txt = e.read().decode(errors="replace")[:400]
        try:
            txt = "; ".join(x.get("description", "") for x in json.loads(txt).get("errors", [])) or txt
        except Exception:
            pass
        sair({"erro": "Asaas %s" % e.code, "detalhe": txt}, 1)
    except Exception as e:
        sair({"erro": str(e)}, 1)
def buscar(ref):
    d = chamar("GET", "/payments?externalReference=" + urllib.parse.quote(ref))
    vivos = [p for p in d.get("data", []) if not p.get("deleted")]
    return vivos[0] if vivos else None
def qr(pid):
    q = chamar("GET", "/payments/%s/pixQrCode" % pid)
    return q.get("payload")
USO = "uso: pix cobrar VALOR REFERENCIA CPF NOME | pix status REFERENCIA"
a = sys.argv[1:]
if len(a) < 2 or a[0] not in ("cobrar", "status"):
    sair({"erro": USO}, 1)
ref = a[1] if a[0] == "status" else (a[2] if len(a) > 2 else "")
if not re.fullmatch(r"[A-Za-z0-9_-]{1,60}", ref):
    sair({"erro": "referencia invalida"}, 1)
if a[0] == "status":
    p = buscar(ref)
    if not p:
        sair({"referencia": ref, "status": "NAO_ENCONTRADA", "pago": False})
    sair({"referencia": ref, "status": p.get("status"), "pago": p.get("status") in PAGO,
          "valor_reais": p.get("value")})
if len(a) < 5:
    sair({"erro": USO}, 1)
try:
    v = Decimal(a[1].replace(",", "."))
except InvalidOperation:
    sair({"erro": "valor invalido"}, 1)
if v <= 0 or v > 5000:
    sair({"erro": "valor fora do limite (ate 5000 reais)"}, 1)
doc = re.sub(r"\D", "", a[3])
if len(doc) not in (11, 14):
    sair({"erro": "CPF ou CNPJ invalido (11 ou 14 digitos)"}, 1)
nome = " ".join(a[4:]).strip()[:100]
if len(nome) < 3:
    sair({"erro": "nome do cliente obrigatorio"}, 1)
p = buscar(ref)
if p:
    if abs(Decimal(str(p.get("value"))) - v) > Decimal("0.001"):
        sair({"erro": "ja existe cobranca com esta referencia e outro valor",
              "valor_existente": p.get("value")}, 1)
    sair({"referencia": ref, "valor_reais": str(v), "status": p.get("status"),
          "copia_e_cola": qr(p["id"]), "link": p.get("invoiceUrl"), "ja_existia": True})
c = chamar("GET", "/customers?cpfCnpj=" + doc).get("data", [])
cid = c[0]["id"] if c else chamar("POST", "/customers",
    {"name": nome, "cpfCnpj": doc, "notificationDisabled": True})["id"]
venc = (datetime.now(timezone.utc) - timedelta(hours=3) + timedelta(days=1)).strftime("%Y-%m-%d")
p = chamar("POST", "/payments", {"customer": cid, "billingType": "PIX",
    "value": float(v), "dueDate": venc, "externalReference": ref,
    "description": "Pedido " + ref})
sair({"referencia": ref, "valor_reais": str(v), "status": p.get("status"),
      "copia_e_cola": qr(p["id"]), "link": p.get("invoiceUrl")})
PIXEOF
cat > "$LAR/bin/asaas-relay" <<'RELAYEOF'
#!/usr/bin/env python3
"""Recebe webhooks do Asaas, confere o token e repassa ao OpenBot assinado (Standard Webhooks).
Uso: asaas-relay            -> sobe o servidor em 127.0.0.1:8787
     asaas-relay registrar  -> gera o token e cadastra o webhook no Asaas
     asaas-relay teste REF  -> envia um aviso de teste ao OpenBot (sem passar pelo Asaas)"""
import sys, os, json, threading, hmac, hashlib, base64, secrets, time, uuid, urllib.request, urllib.error
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = os.path.expanduser("~/.asaas")
API = "https://api.asaas.com/v3"
EVENTOS = ("PAYMENT_RECEIVED", "PAYMENT_CONFIRMED")
LOG = os.path.join(DIR, "relay.log")
ARQ_VISTOS = os.path.join(DIR, "vistos")
TRAVA = threading.Lock()
try:
    VISTOS = set(open(ARQ_VISTOS).read().split())
except Exception:
    VISTOS = set()

def ler(nome):
    try:
        return open(os.path.join(DIR, nome)).read().strip()
    except Exception:
        return ""

PUBLICO = ler("public_url")

def log(msg):
    try:
        with open(LOG, "a") as f:
            f.write("%s %s\n" % (datetime.now(timezone.utc).isoformat(timespec="seconds"), msg))
    except Exception:
        pass

def repassar(dados):
    url, segredo = ler("openbot_url"), ler("openbot_secret")
    if not url or not segredo:
        return "openbot_url ou openbot_secret ausente"
    corpo = json.dumps({"type": "payment.confirmed",
                        "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                        "data": dados}, ensure_ascii=False).encode()
    chave = base64.b64decode(segredo.split("_", 1)[1] if segredo.startswith("whsec_") else segredo)
    mid, ts = "msg_" + uuid.uuid4().hex, str(int(time.time()))
    assin = base64.b64encode(hmac.new(chave, ("%s.%s." % (mid, ts)).encode() + corpo, hashlib.sha256).digest()).decode()
    req = urllib.request.Request(url, data=corpo, method="POST", headers={
        "Content-Type": "application/json", "User-Agent": "astra-relay/1.0",
        "webhook-id": mid, "webhook-timestamp": ts, "webhook-signature": "v1," + assin})
    try:
        return "openbot %s" % urllib.request.urlopen(req, timeout=20).status
    except urllib.error.HTTPError as e:
        return "openbot ERRO %s %s" % (e.code, e.read().decode(errors="replace")[:200])
    except Exception as e:
        return "openbot ERRO %s" % e

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def fim(self, cod):
        self.send_response(cod); self.send_header("Content-Length", "0"); self.end_headers()
    def do_GET(self):
        self.fim(200 if self.path == "/ok" else 404)
    def do_POST(self):
        if self.path != "/asaas":
            return self.fim(404)
        esperado = ler("webhook_token")
        recebido = self.headers.get("asaas-access-token", "")
        if not esperado or not hmac.compare_digest(recebido.encode(), esperado.encode()):
            log("token invalido"); return self.fim(401)
        try:
            n = int(self.headers.get("Content-Length", "0"))
            if n > 200000:
                return self.fim(413)
            ev = json.loads(self.rfile.read(n))
        except Exception:
            return self.fim(400)
        self.fim(200)
        p = ev.get("payment") or {}
        if ev.get("event") not in EVENTOS or not p.get("externalReference"):
            return
        ref = str(p["externalReference"])
        with TRAVA:
            if ref in VISTOS:
                return log("repetido %s" % ref)
            VISTOS.add(ref)
        r = repassar({"referencia": ref, "valor_reais": p.get("value"), "status": p.get("status"),
                      "pagamento": p.get("id"), "evento": ev.get("event")})
        log("%s %s -> %s" % (ev.get("event"), ref, r))
        if r.startswith("openbot 2"):
            with open(ARQ_VISTOS, "a") as f:
                f.write(ref + "\n")
        else:
            with TRAVA:
                VISTOS.discard(ref)

def registrar():
    chave = ler("key")
    if not chave:
        sys.exit("chave do Asaas ausente")
    caminho = os.path.join(DIR, "webhook_token")
    tok = ler("webhook_token")
    if not tok:
        tok = secrets.token_urlsafe(40)
        fd = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.write(fd, tok.encode()); os.close(fd)
    corpo = {"name": "OpenBot Loja", "url": PUBLICO, "email": sys.argv[2], "enabled": True,
             "interrupted": False, "apiVersion": 3, "authToken": tok,
             "sendType": "SEQUENTIALLY", "events": list(EVENTOS)}
    req = urllib.request.Request(API + "/webhooks", data=json.dumps(corpo).encode(), method="POST",
        headers={"access_token": chave, "Content-Type": "application/json", "User-Agent": "astra-loja/1.0"})
    try:
        d = json.load(urllib.request.urlopen(req, timeout=25))
        print(json.dumps({"ok": True, "id": d.get("id"), "url": d.get("url"), "events": d.get("events")}))
    except urllib.error.HTTPError as e:
        print(json.dumps({"ok": False, "erro": e.code, "detalhe": e.read().decode(errors="replace")[:300]}))

if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "registrar":
        registrar()
    elif len(sys.argv) >= 3 and sys.argv[1] == "teste":
        print(repassar({"referencia": sys.argv[2], "valor_reais": 0, "status": "TESTE", "evento": "TESTE"}))
    else:
        ThreadingHTTPServer(("127.0.0.1", 8787), H).serve_forever()
RELAYEOF
chmod 755 "$LAR/bin/pix" "$LAR/bin/asaas-relay"
chown openbot:openbot "$LAR/bin/pix" "$LAR/bin/asaas-relay"
echo "https://$DOMINIO/asaas" > "$LAR/.asaas/public_url"
chown openbot:openbot "$LAR/.asaas/public_url"

passo "4/6 HTTPS do subdominio (Caddy) e servico do receptor"
if [ -f /etc/caddy/Caddyfile ] && ! grep -q "$DOMINIO" /etc/caddy/Caddyfile; then
  cp /etc/caddy/Caddyfile "/etc/caddy/Caddyfile.antes-da-loja.$(date +%s)"
fi
cat > /etc/caddy/Caddyfile <<CADDYEOF
$DOMINIO {
    reverse_proxy 127.0.0.1:8787
}
CADDYEOF
cat > /etc/systemd/system/asaas-relay.service <<'UNITEOF'
[Unit]
Description=Receptor do webhook do Asaas (loja OpenBot)
After=network-online.target
[Service]
User=openbot
ExecStart=/usr/bin/python3 /var/lib/openbot/bin/asaas-relay
Restart=always
[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable asaas-relay >/dev/null 2>&1
systemctl restart asaas-relay
systemctl restart caddy

passo "5/6 Comandos de apoio"
cat > /usr/local/bin/loja-chave-asaas <<'CMDEOF'
#!/usr/bin/env bash
# Guarda a chave de API do Asaas (digitacao oculta).
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
read -r -s -p "Cole a chave de API do Asaas e aperte Enter (nao aparece na tela): " K </dev/tty; echo
[ -n "$K" ] || { echo "vazio, nada salvo"; exit 1; }
umask 077; printf '%s' "$K" > /var/lib/openbot/.asaas/key
chown openbot:openbot /var/lib/openbot/.asaas/key; chmod 600 /var/lib/openbot/.asaas/key
echo "Chave salva. Teste:"; sudo -u openbot -H /var/lib/openbot/bin/pix status teste-instalacao
CMDEOF
cat > /usr/local/bin/loja-webhook-openbot <<'CMDEOF'
#!/usr/bin/env bash
# Guarda o endpoint e o segredo do fluxo "pagamento confirmado" do OpenBot.
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
read -r -p "Cole o Endpoint do webhook do OpenBot (https://signal.openbot.run/...): " U </dev/tty
read -r -s -p "Cole o Segredo de assinatura (whsec_...), nao aparece na tela: " S </dev/tty; echo
case "$U" in https://*) ;; *) echo "endpoint invalido"; exit 1;; esac
case "$S" in whsec_*) ;; *) echo "segredo invalido (precisa comecar com whsec_)"; exit 1;; esac
umask 077
printf '%s\n' "$U" > /var/lib/openbot/.asaas/openbot_url
printf '%s' "$S" > /var/lib/openbot/.asaas/openbot_secret
chown openbot:openbot /var/lib/openbot/.asaas/openbot_url /var/lib/openbot/.asaas/openbot_secret
chmod 600 /var/lib/openbot/.asaas/openbot_url /var/lib/openbot/.asaas/openbot_secret
echo -n "Teste de entrega ao OpenBot (esperado: openbot 202): "
sudo -u openbot -H /var/lib/openbot/bin/asaas-relay teste teste-instalacao
CMDEOF
cat > /usr/local/bin/loja-webhook-asaas <<'CMDEOF'
#!/usr/bin/env bash
# Cadastra no Asaas o webhook de pagamento apontando para este servidor.
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
EMAIL="${1:-}"
[ -n "$EMAIL" ] || read -r -p "E-mail para avisos de falha do webhook: " EMAIL </dev/tty
sudo -u openbot -H /var/lib/openbot/bin/asaas-relay registrar "$EMAIL"
CMDEOF
cat > /usr/local/bin/loja-status <<'CMDEOF'
#!/usr/bin/env bash
# Mostra o estado da instalacao (nao exibe segredos).
A=/var/lib/openbot/.asaas
URL="$(cat $A/public_url 2>/dev/null || true)"
ok() { [ -s "$A/$1" ] && echo "ok" || echo "FALTA"; }
echo "OpenBot:            $(systemctl is-active openbot 2>/dev/null || echo '?')"
echo "Receptor (relay):   $(systemctl is-active asaas-relay)"
echo "Caddy (HTTPS):      $(systemctl is-active caddy)"
echo "Endereco publico:   ${URL:-FALTA}"
echo "HTTPS responde:     $(curl -s -m 10 -o /dev/null -w '%{http_code}' "${URL%/asaas}/ok" 2>/dev/null) (esperado 200)"
echo "Chave do Asaas:     $(ok key)"
echo "Endpoint OpenBot:   $(ok openbot_url)"
echo "Segredo OpenBot:    $(ok openbot_secret)"
echo "Token do webhook:   $(ok webhook_token) (criado pelo loja-webhook-asaas)"
echo "Ultimos avisos:"; tail -n 5 $A/relay.log 2>/dev/null || echo "  (nenhum ainda)"
CMDEOF
chmod 755 /usr/local/bin/loja-chave-asaas /usr/local/bin/loja-webhook-openbot /usr/local/bin/loja-webhook-asaas /usr/local/bin/loja-status

passo "6/6 Conferencia"
sleep 8
COD="$(curl -s -m 15 -o /dev/null -w '%{http_code}' "https://$DOMINIO/ok" || true)"
if [ "$COD" = "200" ]; then
  echo "HTTPS ok: https://$DOMINIO responde 200."
else
  echo "ATENCAO: https://$DOMINIO/ok respondeu '$COD' (esperado 200)."
  echo "Confira se o registro A do subdominio aponta para esta VPS e se as portas 80 e 443 estao liberadas no firewall."
  echo "Depois rode: systemctl restart caddy && loja-status"
fi

cat <<FIMEOF

Instalacao concluida. Proximos passos:
  1) sudo openbot login            (e-mail + codigo; liga esta VPS a sua conta)
  2) sudo loja-chave-asaas         (guarda a chave de API do Asaas)
  3) No OpenBot (openbot.run/app): conecte o Claude, envie o arquivo montar-loja.md
     ao primeiro agente e siga o que ele pedir.
  4) sudo loja-webhook-openbot     (endpoint + segredo do fluxo de pagamento)
  5) sudo loja-webhook-asaas SEU_EMAIL
  6) sudo loja-status              (confere tudo)
FIMEOF
