#!/usr/bin/env bash
# Loja no WhatsApp com OpenBot + AstraCalls + Asaas - instalador da VPS
# Feito para Ubuntu 26.04. Rode como root:
#   sudo bash instalar-loja.sh pix.seudominio.com.br call.seudominio.com.br voce@exemplo.com
# ou, com o arquivo hospedado:
#   curl -fsSL URL_DO_ARQUIVO | sudo bash -s -- pix.seudominio.com.br call.seudominio.com.br voce@exemplo.com
# Parametros:
#   1) subdominio que recebe o aviso de pagamento do Asaas
#   2) subdominio do painel e da API da AstraCalls
#   3) e-mail usado pelo Let's Encrypt nos certificados HTTPS
# Antes de rodar, aponte os dois subdominios (registro A) para o IP desta VPS.
set -euo pipefail

DOMINIO="${1:-}"
DOMINIO_CALL="${2:-}"
EMAIL="${3:-}"
LAR=/var/lib/openbot
LOJA=/opt/loja
# Versao da imagem da AstraCalls. A "develop" e a que assina webhooks no formato do OpenBot.
ASTRACALLS_TAG="${ASTRACALLS_TAG:-develop}"
erro() { echo "ERRO: $*" >&2; exit 1; }
passo() { echo; echo "==> $*"; }
dominio_ok() { echo "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]*\.)+[a-z]{2,}$'; }

[ "$(id -u)" = "0" ] || erro "rode como root (sudo)."
if [ -z "$DOMINIO" ]; then
  read -r -p "Subdominio do aviso de pagamento (ex.: pix.seudominio.com.br): " DOMINIO </dev/tty
fi
if [ -z "$DOMINIO_CALL" ]; then
  read -r -p "Subdominio da AstraCalls (ex.: call.seudominio.com.br): " DOMINIO_CALL </dev/tty
fi
if [ -z "$EMAIL" ]; then
  read -r -p "E-mail para os certificados HTTPS (Let's Encrypt): " EMAIL </dev/tty
fi
dominio_ok "$DOMINIO" || erro "subdominio invalido: $DOMINIO"
dominio_ok "$DOMINIO_CALL" || erro "subdominio invalido: $DOMINIO_CALL"
[ "$DOMINIO" != "$DOMINIO_CALL" ] || erro "os dois subdominios precisam ser diferentes."
echo "$EMAIL" | grep -Eq '^[^@ ]+@[^@ ]+\.[^@ ]+$' || erro "e-mail invalido: $EMAIL"

passo "1/7 Pacotes do sistema"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl ca-certificates python3 iproute2
if ! command -v docker >/dev/null 2>&1; then
  apt-get install -y docker.io
fi
systemctl enable --now docker

passo "2/7 OpenBot (instalador oficial)"
if command -v openbot >/dev/null 2>&1; then
  echo "OpenBot ja instalado, mantendo."
else
  curl -fsSL https://raw.githubusercontent.com/nightly-labs/openbot/main/scripts/install-server.sh | bash
fi
id openbot >/dev/null 2>&1 || erro "usuario 'openbot' nao existe; a instalacao do OpenBot falhou."
[ -d "$LAR" ] || erro "pasta $LAR nao existe; a instalacao do OpenBot falhou."

passo "3/7 Scripts da loja (Pix e receptor do webhook)"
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
Tambem recebe uma copia dos eventos de mensagem da AstraCalls (inclusive as que a loja envia)
e repesca o chat conforme quem falou por ultimo:
 - cliente falou e o bot nao respondeu (descartou por "ocupado"): manda "chat.recheck" com
   motivo "responder", para o OpenBot atender; tenta em ~30s e de novo em ~75s;
 - bot falou e o cliente sumiu: manda "chat.recheck" com motivo "reengajar" ("voce ainda esta
   ai?"), no maximo 2 vezes (em ~3min e ~10min), e para.
Uso: asaas-relay            -> sobe o servidor em 127.0.0.1:8787 (ou RELAY_BIND)
     asaas-relay registrar  -> gera o token e cadastra o webhook de pagamento no Asaas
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

# Estado por telefone: {"ultimo": ts, "quem": "cliente"|"bot", "etapa": int}.
# "quem" = quem mandou a ultima mensagem do chat.
PENDENTES = {}
TRAVA_REP = threading.Lock()
RECUP = (30, 75)          # cliente sem resposta: recupera em 30s e de novo em 75s
REENG = (180, 600)        # cliente sumiu apos o bot: reengaja em ~3min e ~10min (max 2)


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


def chave_hmac(segredo):
    corpo = segredo.split("_", 1)[1] if segredo.startswith("whsec_") else segredo
    return base64.b64decode(corpo)


def entregar(url, segredo, payload):
    """Envia um evento assinado (Standard Webhooks) a um endpoint do OpenBot."""
    if not url or not segredo:
        return "url ou segredo ausente"
    corpo = json.dumps(payload, ensure_ascii=False).encode()
    try:
        chave = chave_hmac(segredo)
    except Exception:
        return "segredo invalido"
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


def repassar_pagamento(dados):
    return entregar(ler("openbot_url"), ler("openbot_secret"), {
        "type": "payment.confirmed",
        "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "data": dados})


def enviar_recheck(telefone, motivo):
    r = entregar(ler("openbot_msg_url"), ler("openbot_msg_secret"), {
        "type": "chat.recheck",
        "timestamp": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "data": {"telefone": telefone, "motivo": motivo}})
    log("recheck %s %s -> %s" % (motivo, telefone, r))


def trabalhador_repescagem():
    while True:
        time.sleep(3)
        agora = time.time()
        disparar = []
        with TRAVA_REP:
            for tel, st in list(PENDENTES.items()):
                # cliente falou por ultimo -> recupera; bot falou por ultimo -> reengaja
                if st["quem"] == "cliente":
                    limites, motivo = RECUP, "responder"
                else:
                    limites, motivo = REENG, "reengajar"
                if st["etapa"] >= len(limites):
                    PENDENTES.pop(tel, None)   # esgotou as tentativas desta fase
                    continue
                if agora - st["ultimo"] >= limites[st["etapa"]]:
                    st["etapa"] += 1
                    disparar.append((tel, motivo))
        for tel, motivo in disparar:
            enviar_recheck(tel, motivo)


def registrar_evento(telefone, do_bot):
    """Marca a ultima mensagem do chat. Cliente (do_bot=False) reinicia a espera e devolve o
    orcamento de reengajamento. Resposta nossa (do_bot=True) cancela a recuperacao; e, se o bot
    acabou de responder o cliente (fase cliente->bot), tambem devolve o orcamento de reengajamento."""
    with TRAVA_REP:
        st = PENDENTES.get(telefone)
        if not do_bot:
            PENDENTES[telefone] = {"ultimo": time.time(), "quem": "cliente", "etapa": 0}
        else:
            # um reengajamento nosso (bot->bot) nao zera a etapa, para nao repetir sem fim
            etapa = 0 if (st is None or st.get("quem") == "cliente") else st.get("etapa", 0)
            PENDENTES[telefone] = {"ultimo": time.time(), "quem": "bot", "etapa": etapa}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def fim(self, cod):
        self.send_response(cod); self.send_header("Content-Length", "0"); self.end_headers()

    def corpo(self):
        n = int(self.headers.get("Content-Length", "0"))
        if n > 200000:
            return None
        return self.rfile.read(n)

    def do_GET(self):
        self.fim(200 if self.path == "/ok" else 404)

    def do_POST(self):
        if self.path == "/asaas":
            return self.asaas()
        tok = ler("whatsapp_token")
        if tok and self.path == "/whatsapp/" + tok:
            return self.whatsapp()
        return self.fim(404)

    def asaas(self):
        esperado = ler("webhook_token")
        recebido = self.headers.get("asaas-access-token", "")
        if not esperado or not hmac.compare_digest(recebido.encode(), esperado.encode()):
            log("token invalido"); return self.fim(401)
        b = self.corpo()
        if b is None:
            return self.fim(413)
        try:
            ev = json.loads(b)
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
        r = repassar_pagamento({"referencia": ref, "valor_reais": p.get("value"), "status": p.get("status"),
                                "pagamento": p.get("id"), "evento": ev.get("event")})
        log("%s %s -> %s" % (ev.get("event"), ref, r))
        if r.startswith("openbot 2"):
            with open(ARQ_VISTOS, "a") as f:
                f.write(ref + "\n")
        else:
            with TRAVA:
                VISTOS.discard(ref)

    def whatsapp(self):
        segredo = ler("whatsapp_secret")
        b = self.corpo()
        if b is None:
            return self.fim(413)
        mid = self.headers.get("webhook-id", "")
        ts = self.headers.get("webhook-timestamp", "")
        sig = self.headers.get("webhook-signature", "")
        ok = False
        if segredo and mid and ts and sig:
            try:
                esperado = "v1," + base64.b64encode(
                    hmac.new(chave_hmac(segredo), ("%s.%s." % (mid, ts)).encode() + b, hashlib.sha256).digest()).decode()
                ok = any(hmac.compare_digest(esperado, s.strip()) for s in sig.split())
            except Exception:
                ok = False
        if not ok:
            log("repescagem assinatura invalida"); return self.fim(401)
        self.fim(202)
        try:
            ev = json.loads(b)
        except Exception:
            return
        d = ev.get("data") or {}
        if d.get("isGroup"):
            return
        tel = "".join(ch for ch in str(d.get("chatPhone") or "") if ch.isdigit())
        if tel:
            registrar_evento(tel, bool(d.get("fromMe")))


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
        print(repassar_pagamento({"referencia": sys.argv[2], "valor_reais": 0, "status": "TESTE", "evento": "TESTE"}))
    else:
        if ler("whatsapp_token") and ler("openbot_msg_url"):
            threading.Thread(target=trabalhador_repescagem, daemon=True).start()
        ThreadingHTTPServer((os.environ.get("RELAY_BIND", "127.0.0.1"), 8787), H).serve_forever()
RELAYEOF
chmod 755 "$LAR/bin/pix" "$LAR/bin/asaas-relay"
chown openbot:openbot "$LAR/bin/pix" "$LAR/bin/asaas-relay"
echo "https://$DOMINIO/asaas" > "$LAR/.asaas/public_url"
chown openbot:openbot "$LAR/.asaas/public_url"

passo "4/7 Docker Swarm e Traefik (HTTPS)"
# Instalacao antiga deste projeto usava Caddy e um servico systemd: desliga para liberar as portas.
if [ -f /etc/systemd/system/asaas-relay.service ]; then
  systemctl disable --now asaas-relay >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/asaas-relay.service
  systemctl daemon-reload
fi
if grep -q 'reverse_proxy 127.0.0.1:8787' /etc/caddy/Caddyfile 2>/dev/null; then
  systemctl disable --now caddy >/dev/null 2>&1 || true
  echo "Caddy da instalacao antiga desligado (o Traefik assume as portas 80 e 443)."
fi

if [ "$(docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null)" != "active" ]; then
  IP_LOCAL="$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')"
  [ -n "$IP_LOCAL" ] || erro "nao consegui descobrir o IP desta VPS para iniciar o Swarm."
  docker swarm init --advertise-addr "$IP_LOCAL" >/dev/null
  echo "Swarm iniciado em $IP_LOCAL."
else
  echo "Swarm ja ativo, mantendo."
fi
docker network inspect network_public >/dev/null 2>&1 \
  || docker network create --driver overlay --attachable network_public >/dev/null

install -d -m 700 "$LOJA"
if docker service ls --format '{{.Name}}' | grep -qi traefik && [ ! -f "$LOJA/traefik.yaml" ]; then
  echo "Ja existe um Traefik neste Swarm, mantendo o seu."
  echo "Ele precisa usar a rede 'network_public' e o resolvedor 'letsencryptresolver'."
else
  if ! docker service inspect traefik_traefik >/dev/null 2>&1 \
     && ss -ltnH '( sport = :80 or sport = :443 )' | grep -q .; then
    erro "as portas 80/443 ja estao em uso por outro programa. Libere-as e rode de novo."
  fi
  docker volume create volume_swarm_certificates >/dev/null
  cat > "$LOJA/traefik.yaml" <<TRAEFIKEOF
version: "3.8"
services:
  traefik:
    image: traefik:v3.6.2
    command:
      - "--providers.swarm=true"
      - "--providers.swarm.endpoint=unix:///var/run/docker.sock"
      - "--providers.swarm.exposedbydefault=false"
      - "--providers.swarm.network=network_public"
      - "--entrypoints.web.address=:80"
      - "--entrypoints.web.http.redirections.entryPoint.to=websecure"
      - "--entrypoints.web.http.redirections.entryPoint.scheme=https"
      - "--entrypoints.web.http.redirections.entrypoint.permanent=true"
      - "--entrypoints.websecure.address=:443"
      - "--entrypoints.web.transport.respondingTimeouts.idleTimeout=3600"
      - "--certificatesresolvers.letsencryptresolver.acme.httpchallenge=true"
      - "--certificatesresolvers.letsencryptresolver.acme.httpchallenge.entrypoint=web"
      - "--certificatesresolvers.letsencryptresolver.acme.storage=/etc/traefik/letsencrypt/acme.json"
      - "--certificatesresolvers.letsencryptresolver.acme.email=$EMAIL"
      - "--log.level=INFO"
    volumes:
      - "vol_certificates:/etc/traefik/letsencrypt"
      - "/var/run/docker.sock:/var/run/docker.sock:ro"
    networks:
      - network_public
    ports:
      - target: 80
        published: 80
        mode: host
      - target: 443
        published: 443
        mode: host
    deploy:
      placement:
        constraints:
          - node.role == manager
volumes:
  vol_certificates:
    external: true
    name: volume_swarm_certificates
networks:
  network_public:
    external: true
    name: network_public
TRAEFIKEOF
  docker stack deploy -c "$LOJA/traefik.yaml" traefik
fi

passo "5/7 AstraCalls e receptor do webhook (stacks do Swarm)"
# Senhas geradas uma unica vez e reaproveitadas em reinstalacoes (o banco guarda a senha antiga).
PG_PASS=""; API_KEY=""
if [ -f "$LOJA/config.env" ]; then
  PG_PASS="$(sed -n 's/^PG_PASS=//p' "$LOJA/config.env")"
  API_KEY="$(sed -n 's/^API_KEY=//p' "$LOJA/config.env")"
fi
[ -n "$PG_PASS" ] || PG_PASS="$(python3 -c 'import secrets; print(secrets.token_hex(20))')"
[ -n "$API_KEY" ] || API_KEY="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
( umask 077; cat > "$LOJA/config.env" <<CONFEOF
DOMINIO=$DOMINIO
DOMINIO_CALL=$DOMINIO_CALL
EMAIL=$EMAIL
PG_PASS=$PG_PASS
API_KEY=$API_KEY
CONFEOF
)

( umask 077; cat > "$LOJA/astracalls.yaml" <<CALLSEOF
version: "3.8"
services:
  wacalls:
    image: astraonline/astracalls:$ASTRACALLS_TAG
    command: ["-addr", ":8080", "-static", "/app/client/dist", "-debug"]
    environment:
      - WACALLS_PUBLIC_IP=auto
      - WACALLS_UDP_PORT=50000
      # Ligacoes simultaneas por sessao (0 = ilimitado).
      - WACALLS_MAX_CALLS=8
      # Chave do painel e da API (X-API-Key). Veja com: sudo loja-astracalls-chave
      - WACALLS_API_KEY=$API_KEY
      - WACALLS_DEFAULT_TRANSPORT=websocket
      - WACALLS_GROUP_CALLS=1
      - WACALLS_PG_URL=postgres://wacalls:$PG_PASS@127.0.0.1:5439/postgres?sslmode=disable
      - WACALLS_PG_NAMESPACE=wacalls
    networks:
      - hostnet
    deploy:
      mode: replicated
      replicas: 1
      placement:
        constraints:
          - node.role == manager

  postgres-wacalls:
    image: postgres:16-alpine
    command: ["postgres", "-c", "listen_addresses=127.0.0.1", "-c", "port=5439"]
    environment:
      - POSTGRES_USER=wacalls
      - POSTGRES_PASSWORD=$PG_PASS
      - POSTGRES_DB=postgres
      - PGPORT=5439
    volumes:
      - wacalls_pg_data:/var/lib/postgresql/data
    networks:
      - hostnet
    deploy:
      mode: replicated
      replicas: 1
      placement:
        constraints:
          - node.role == manager

  proxy:
    image: alpine/socat
    command: "TCP4-LISTEN:8080,fork,reuseaddr TCP4:host.docker.internal:8080"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    networks:
      - network_public
    deploy:
      mode: replicated
      replicas: 1
      placement:
        constraints:
          - node.role == manager
      labels:
        - "traefik.enable=true"
        - "traefik.http.routers.wacalls.rule=Host(\`$DOMINIO_CALL\`)"
        - "traefik.http.routers.wacalls.entrypoints=websecure"
        - "traefik.http.routers.wacalls.tls.certresolver=letsencryptresolver"
        - "traefik.http.services.wacalls.loadbalancer.server.port=8080"

networks:
  hostnet:
    external: true
    name: host
  network_public:
    external: true
    name: network_public

volumes:
  wacalls_pg_data:
    name: wacalls_pg_data
CALLSEOF
)
docker stack deploy -c "$LOJA/astracalls.yaml" astracalls

# Receptor do webhook do Asaas: roda em conteiner, como o usuario openbot, lendo os
# mesmos arquivos de /var/lib/openbot/.asaas. O Traefik entrega https://$DOMINIO a ele.
RELAY_EXISTIA=0
docker service inspect loja_relay >/dev/null 2>&1 && RELAY_EXISTIA=1
cat > "$LOJA/relay.yaml" <<RELAYYAMLEOF
version: "3.8"
services:
  relay:
    image: python:3.13-alpine
    command: ["python3", "$LAR/bin/asaas-relay"]
    user: "$(id -u openbot):$(id -g openbot)"
    environment:
      - HOME=$LAR
      - RELAY_BIND=0.0.0.0
    volumes:
      - $LAR/.asaas:$LAR/.asaas
      - $LAR/bin:$LAR/bin:ro
    networks:
      - network_public
    deploy:
      mode: replicated
      replicas: 1
      placement:
        constraints:
          - node.role == manager
      labels:
        - "traefik.enable=true"
        - "traefik.http.routers.loja-asaas.rule=Host(\`$DOMINIO\`)"
        - "traefik.http.routers.loja-asaas.entrypoints=websecure"
        - "traefik.http.routers.loja-asaas.tls.certresolver=letsencryptresolver"
        - "traefik.http.services.loja-asaas.loadbalancer.server.port=8787"
networks:
  network_public:
    external: true
    name: network_public
RELAYYAMLEOF
docker stack deploy -c "$LOJA/relay.yaml" loja
# Em reinstalacao, reinicia o receptor para carregar o script e o endereco novos.
[ "$RELAY_EXISTIA" = "1" ] && docker service update --force --quiet loja_relay >/dev/null

passo "6/7 Comandos de apoio"
cat > /usr/local/bin/loja-chave-asaas <<'CMDEOF'
#!/usr/bin/env bash
# Guarda a chave de API do Asaas (digitacao oculta).
set -euo pipefail
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
read -r -s -p "Cole a chave de API do Asaas e aperte Enter (nao aparece na tela): " K </dev/tty; echo
[ -n "$K" ] || { echo "❌ Nada foi colado. Nenhuma chave salva."; exit 1; }
case "$K" in whsec_*)
  echo "❌ Isso e o segredo do webhook do OpenBot (whsec_...), nao a chave do Asaas."
  echo "   A chave de API do Asaas comeca com \$aact_ e fica no painel do Asaas, em Integracoes."
  echo "   Nada foi salvo. Rode de novo: sudo loja-chave-asaas"; exit 1;;
esac
umask 077; printf '%s' "$K" > /var/lib/openbot/.asaas/key
chown openbot:openbot /var/lib/openbot/.asaas/key; chmod 600 /var/lib/openbot/.asaas/key
echo "Conferindo a chave no Asaas..."
R="$(sudo -u openbot -H /var/lib/openbot/bin/pix status teste-instalacao 2>&1 || true)"
if echo "$R" | grep -q '"status"'; then
  echo "✅ Chave verificada: o Asaas aceitou a chave e a conexao esta funcionando."
  echo "   Pode seguir para o proximo passo."
else
  MOTIVO="$(echo "$R" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("detalhe") or d.get("erro") or "")' 2>/dev/null || true)"
  echo "❌ Chave recusada pelo Asaas: ${MOTIVO:-$R}"
  echo "   Confira se copiou a chave inteira (ela comeca com \$aact_) e rode de novo: sudo loja-chave-asaas"
  exit 1
fi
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
echo "Enviando um aviso de teste ao OpenBot..."
R="$(sudo -u openbot -H /var/lib/openbot/bin/asaas-relay teste teste-instalacao 2>&1 || true)"
case "$R" in
  "openbot 2"*)
    echo "✅ Webhook verificado: o OpenBot recebeu e aceitou o aviso de teste."
    echo "   Pode seguir para o proximo passo: sudo loja-webhook-asaas SEU_EMAIL";;
  *)
    echo "❌ O OpenBot nao aceitou o aviso de teste: $R"
    echo "   Confira se o endpoint e o segredo sao da rotina \"Pagamento confirmado\" e rode de novo."
    exit 1;;
esac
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
cat > /usr/local/bin/loja-astracalls-chave <<'CMDEOF'
#!/usr/bin/env bash
# Mostra a chave do painel e da API da AstraCalls desta VPS.
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
echo "Painel: https://$(sed -n 's/^DOMINIO_CALL=//p' /opt/loja/config.env)"
echo "Chave:  $(sed -n 's/^API_KEY=//p' /opt/loja/config.env)"
CMDEOF
cat > /usr/local/bin/loja-conectar <<'CONECTAREOF'
#!/usr/bin/env python3
"""Liga os webhooks da loja de uma vez:
  AstraCalls -> OpenBot (mensagens do WhatsApp) e Asaas -> esta VPS -> OpenBot (pagamento).
Os enderecos das rotinas sao lidos do OpenBot desta VPS; voce so cola os dois segredos."""
import base64, getpass, json, os, pwd, secrets, sqlite3, subprocess, sys, urllib.error, urllib.request

A = "/var/lib/openbot/.asaas"
CONF = "/opt/loja/config.env"
DB = "/var/lib/openbot/.config/OpenBot/openbot.db"
API = "http://127.0.0.1:8080"
ROTINA_WA = "Mensagens do WhatsApp"
ROTINA_PG = "Pagamento confirmado"
NOME_HOOK = "OpenBot Loja"
NOME_REPESCA = "OpenBot Repescagem"


def fim(msg):
    print("❌ " + msg)
    sys.exit(1)


def enderecos():
    """Enderecos dos webhooks do OpenBot (fluxos de trabalho e rotinas), por nome (so leitura)."""
    out = {}
    try:
        c = sqlite3.connect("file:%s?mode=ro" % DB, uri=True, timeout=5)
        try:
            for nome, url in c.execute(
                "select w.title, t.url from workflow_trigger_webhooks t "
                "join workflows w on w.workflow_id = t.workflow_id"):
                if url:
                    out[nome] = url
        except Exception:
            pass
        for nome, url in c.execute(
            "select r.name, w.url from projection_routine_webhooks w "
            "join projection_agent_routines r on r.routine_id = w.routine_id"):
            if url:
                out.setdefault(nome, url)
    except Exception:
        pass
    return out


def pedir_endereco(nome, achados):
    if achados.get(nome, "").startswith("https://"):
        print('✅ Fluxo "%s" encontrado no OpenBot.' % nome)
        return achados[nome]
    print('⚠️  Nao achei o endpoint do fluxo "%s" automaticamente (normal em fluxo de trabalho).' % nome)
    u = input("   Cole o Endpoint do Gatilho webhook dele (https://signal.openbot.run/...): ").strip()
    if not u.startswith("https://"):
        fim("endpoint invalido.")
    return u


def pedir_segredo(nome):
    s = getpass.getpass('Cole o Segredo de assinatura de "%s" (nao aparece na tela): ' % nome).strip()
    if not s.startswith("whsec_"):
        fim('segredo invalido: ele comeca com whsec_ e fica em Fluxos de trabalho > abra o fluxo "%s" > Gatilho webhook > Segredo de assinatura.' % nome)
    return s


def gravar(nome, valor):
    caminho = os.path.join(A, nome)
    u = pwd.getpwnam("openbot")
    fd = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, valor.encode())
    os.close(fd)
    os.chown(caminho, u.pw_uid, u.pw_gid)
    os.chmod(caminho, 0o600)


def tem(nome):
    try:
        return os.path.getsize(os.path.join(A, nome)) > 0
    except OSError:
        return False


def relay(*args):
    r = subprocess.run(["sudo", "-u", "openbot", "-H", "/var/lib/openbot/bin/asaas-relay", *args],
                       capture_output=True, text=True)
    return (r.stdout or r.stderr).strip()


def astracalls(chave, metodo, caminho, corpo=None, fatal=True):
    req = urllib.request.Request(API + caminho, method=metodo,
        data=json.dumps(corpo).encode() if corpo is not None else None,
        headers={"X-API-Key": chave, "Content-Type": "application/json"})
    try:
        t = urllib.request.urlopen(req, timeout=40).read()
        return json.loads(t) if t.strip() else {}
    except urllib.error.HTTPError as e:
        det = e.read().decode(errors="replace")[:200]
        if not fatal:
            return {"_erro": "%s %s" % (e.code, det)}
        fim("a AstraCalls respondeu %s em %s: %s" % (e.code, caminho, det))
    except Exception as e:
        if not fatal:
            return {"_erro": str(e)}
        fim("nao consegui falar com a AstraCalls (%s). Confira com: sudo loja-status" % e)


def main():
    if os.geteuid() != 0:
        fim("rode com sudo: sudo loja-conectar")
    try:
        conf = dict(l.strip().split("=", 1) for l in open(CONF) if "=" in l)
    except OSError:
        fim("nao achei %s. Rode o instalador primeiro." % CONF)

    print("== 1/4 Fluxos de trabalho do OpenBot")
    achados = enderecos()
    url_wa = pedir_endereco(ROTINA_WA, achados)
    url_pg = pedir_endereco(ROTINA_PG, achados)
    print("   Os segredos ficam em openbot.run/app > Fluxos de trabalho > abra o fluxo > Gatilho webhook >")
    print('   "Segredo de assinatura" (se nao aparecer, clique no icone de girar para gerar outro).')
    seg_wa = pedir_segredo(ROTINA_WA)
    seg_pg = pedir_segredo(ROTINA_PG)
    if seg_wa == seg_pg:
        fim("os dois segredos sao iguais. Cada rotina tem o seu; copie um de cada.")

    print("\n== 2/4 Pagamento: esta VPS -> OpenBot")
    gravar("openbot_url", url_pg + "\n")
    gravar("openbot_secret", seg_pg)
    r = relay("teste", "teste-instalacao")
    if not r.startswith("openbot 2"):
        fim('o OpenBot recusou o aviso de teste (%s). Confira o segredo de "%s" e rode de novo.' % (r, ROTINA_PG))
    print("✅ O OpenBot aceitou o aviso de teste de pagamento.")

    print("\n== 3/4 WhatsApp: AstraCalls -> OpenBot")
    chave = conf.get("API_KEY", "")
    sessoes = [s for s in astracalls(chave, "GET", "/api/sessions").get("sessions", []) if s.get("paired")]
    if not sessoes:
        fim("nenhum numero de WhatsApp conectado na AstraCalls. Abra o painel (sudo loja-astracalls-chave), "
            "conecte o numero e rode de novo.")
    s = sessoes[0]
    if len(sessoes) > 1:
        print('⚠️  Ha %d numeros conectados; usando o primeiro ("%s").' % (len(sessoes), s.get("name")))
    base = "/api/sessions/%s/webhooks" % s["id"]
    for w in astracalls(chave, "GET", base).get("webhooks", []):
        if w.get("name") == NOME_HOOK or w.get("url") == url_wa:
            astracalls(chave, "DELETE", "%s/%s" % (base, w["id"]))
    w = astracalls(chave, "POST", base, {"name": NOME_HOOK, "url": url_wa, "secret": seg_wa,
        "events": ["message"], "ignoreGroups": True, "ignoreFromMe": True,
        "signatureFormat": "standard-webhooks"})
    if w.get("signatureFormat") != "standard-webhooks":
        astracalls(chave, "DELETE", "%s/%s" % (base, w["id"]))
        fim("esta versao da AstraCalls nao assina no formato que o OpenBot aceita (standard-webhooks). "
            "Atualize a imagem da AstraCalls e rode de novo.")
    t = astracalls(chave, "POST", "%s/%s/test" % (base, w["id"]))
    if not str(t.get("status", "")).startswith("2"):
        astracalls(chave, "DELETE", "%s/%s" % (base, w["id"]))
        fim('o OpenBot recusou o teste da AstraCalls (%s). Confira o segredo de "%s" e rode de novo.'
            % (t.get("status") or t, ROTINA_WA))
    print('✅ Webhook "%s" cadastrado na AstraCalls e aceito pelo OpenBot.' % NOME_HOOK)

    print("\n== 4/4 Asaas -> esta VPS")
    if not tem("key"):
        print("⚠️  Chave do Asaas ainda nao foi salva. Rode: sudo loja-chave-asaas  e depois  sudo loja-conectar")
    elif tem("asaas_webhook_id"):
        print("✅ Webhook de pagamento ja estava cadastrado no Asaas, mantido.")
    else:
        try:
            d = json.loads(relay("registrar", conf.get("EMAIL", "")))
        except Exception:
            d = {}
        if d.get("ok"):
            gravar("asaas_webhook_id", str(d.get("id") or "ok"))
            print("✅ Webhook de pagamento cadastrado no Asaas (%s)." % d.get("url"))
        else:
            fim("o Asaas nao aceitou o cadastro do webhook: %s" % (d.get("detalhe") or d or "sem resposta"))

    # Repescagem: LIGADA por padrao. Recupera mensagem que o OpenBot descartar por "ocupado"
    # e, se o cliente sumir depois da nossa ultima mensagem, reengaja ("voce ainda esta ai?")
    # ate 2 vezes. O 2o webhook manda ao relay tambem as mensagens que a loja envia
    # (ignoreFromMe=False), para o relay saber quem falou por ultimo. Para desligar de vez:
    # rode "sudo REPESCAGEM=0 loja-conectar".
    if os.environ.get("REPESCAGEM") == "0":
        print("\n(Repescagem desligada a pedido. Para religar: sudo loja-conectar)")
        for x in astracalls(chave, "GET", base).get("webhooks", []):
            if x.get("name") == NOME_REPESCA:
                astracalls(chave, "DELETE", "%s/%s" % (base, x["id"]), fatal=False)
        apagou = False
        for f in ("openbot_msg_url", "openbot_msg_secret", "whatsapp_token", "whatsapp_secret"):
            p = os.path.join(A, f)
            if os.path.exists(p):
                os.remove(p); apagou = True
        if apagou:
            subprocess.run(["docker", "service", "update", "--force", "--quiet", "loja_relay"],
                           capture_output=True, text=True)
    else:
        print("\n== Repescagem (recupera mensagem descartada e reengaja cliente que sumiu)")
        gravar("openbot_msg_url", url_wa + "\n")
        gravar("openbot_msg_secret", seg_wa)
        dom = conf.get("DOMINIO", "")
        if not dom:
            print("⚠️  Sem DOMINIO no config; repescagem nao configurada.")
        else:
            try:
                tok = open(os.path.join(A, "whatsapp_token")).read().strip()
            except OSError:
                tok = ""
            tok = tok or secrets.token_urlsafe(24)
            try:
                seg = open(os.path.join(A, "whatsapp_secret")).read().strip()
            except OSError:
                seg = ""
            seg = seg or ("whsec_" + base64.b64encode(secrets.token_bytes(24)).decode())
            gravar("whatsapp_token", tok)
            gravar("whatsapp_secret", seg)
            url_rep = "https://%s/whatsapp/%s" % (dom, tok)
            for x in astracalls(chave, "GET", base).get("webhooks", []):
                if x.get("name") == NOME_REPESCA or x.get("url") == url_rep:
                    astracalls(chave, "DELETE", "%s/%s" % (base, x["id"]), fatal=False)
            r = astracalls(chave, "POST", base, {"name": NOME_REPESCA, "url": url_rep, "secret": seg,
                "events": ["message"], "ignoreGroups": True, "ignoreFromMe": False,
                "signatureFormat": "standard-webhooks"}, fatal=False)
            subprocess.run(["docker", "service", "update", "--force", "--quiet", "loja_relay"],
                           capture_output=True, text=True)
            if r.get("_erro"):
                print("⚠️  Nao consegui cadastrar o 2o webhook na AstraCalls (%s)." % r["_erro"])
                print("   A repescagem so funciona com ele. Se for limite de webhooks, apague um antigo e rode de novo.")
            else:
                print('✅ Repescagem ligada: 2o webhook "%s" na AstraCalls.' % NOME_REPESCA)

    print("\nTudo ligado. No chat do Atendente, se houver pergunta inicial pendente, clique em Pular.")
    print("Depois mande \"oi\" para o numero da loja, de outro celular. Para conferir: sudo loja-status")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\ncancelado.")
        sys.exit(1)
CONECTAREOF
cat > /usr/local/bin/loja-status <<'CMDEOF'
#!/usr/bin/env bash
# Mostra o estado da instalacao (nao exibe segredos).
[ "$(id -u)" = "0" ] || { echo "rode com sudo"; exit 1; }
A=/var/lib/openbot/.asaas
URL="$(cat $A/public_url 2>/dev/null || true)"
CALL="$(sed -n 's/^DOMINIO_CALL=//p' /opt/loja/config.env 2>/dev/null)"
ok() { [ -s "$A/$1" ] && echo "ok" || echo "FALTA"; }
svc() { R="$(docker service ls --filter "name=$1" --format '{{.Replicas}}' 2>/dev/null | head -n 1)"; echo "${R:-nao encontrado}"; }
http() { curl -s -m 10 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null; }
echo "OpenBot:            $(systemctl is-active openbot 2>/dev/null || echo '?')"
echo "Traefik (HTTPS):    $(svc traefik_traefik) (esperado 1/1)"
echo "AstraCalls:         $(svc astracalls_wacalls) (esperado 1/1)"
echo "Banco AstraCalls:   $(svc astracalls_postgres-wacalls) (esperado 1/1)"
echo "Proxy AstraCalls:   $(svc astracalls_proxy) (esperado 1/1)"
echo "Receptor (relay):   $(svc loja_relay) (esperado 1/1)"
echo "Painel AstraCalls:  https://${CALL:-FALTA} -> $(http "https://$CALL/") (qualquer codigo diferente de 000, 404 e 502)"
echo "Endereco publico:   ${URL:-FALTA}"
echo "HTTPS responde:     $(http "${URL%/asaas}/ok") (esperado 200)"
echo "Chave do Asaas:     $(ok key)"
echo "Endpoint OpenBot:   $(ok openbot_url)"
echo "Segredo OpenBot:    $(ok openbot_secret)"
echo "Token do webhook:   $(ok webhook_token) (criado pelo loja-webhook-asaas)"
echo "Ultimos avisos:"; tail -n 5 $A/relay.log 2>/dev/null || echo "  (nenhum ainda)"
CMDEOF
chmod 755 /usr/local/bin/loja-chave-asaas /usr/local/bin/loja-webhook-openbot /usr/local/bin/loja-webhook-asaas /usr/local/bin/loja-status /usr/local/bin/loja-conectar
chmod 700 /usr/local/bin/loja-astracalls-chave

passo "7/7 Conferencia (baixa as imagens e emite os certificados; pode levar alguns minutos)"
COD=""; COD_CALL=""
for _ in $(seq 1 36); do
  COD="$(curl -s -m 10 -o /dev/null -w '%{http_code}' "https://$DOMINIO/ok" || true)"
  COD_CALL="$(curl -s -m 10 -o /dev/null -w '%{http_code}' "https://$DOMINIO_CALL/" || true)"
  case "$COD_CALL" in 000|404|502|503|504) CALL_OK=0;; *) CALL_OK=1;; esac
  [ "$COD" = "200" ] && [ "$CALL_OK" = "1" ] && break
  sleep 5
done
if [ "$COD" = "200" ]; then
  echo "Webhook ok: https://$DOMINIO/ok responde 200."
else
  echo "ATENCAO: https://$DOMINIO/ok respondeu '$COD' (esperado 200)."
fi
if [ "${CALL_OK:-0}" = "1" ]; then
  echo "AstraCalls ok: https://$DOMINIO_CALL responde ($COD_CALL)."
else
  echo "ATENCAO: https://$DOMINIO_CALL respondeu '$COD_CALL'."
fi
if [ "$COD" != "200" ] || [ "${CALL_OK:-0}" != "1" ]; then
  echo "Confira se os registros A dos dois subdominios apontam para esta VPS e se as portas"
  echo "80 e 443 (TCP) estao liberadas no firewall. Depois rode: sudo loja-status"
  echo "Para ver o que cada servico diz: docker service ls ; docker service logs NOME"
fi

cat <<FIMEOF

Instalacao concluida. Proximos passos:
  1) sudo openbot login            (e-mail + codigo; liga esta VPS a sua conta)
  2) sudo loja-chave-asaas         (guarda a chave de API do Asaas)
  3) sudo loja-astracalls-chave    (mostra o endereco e a chave do painel da AstraCalls)
     Abra o painel, conecte o numero do WhatsApp e gere a chave do MCP.
  4) No OpenBot (openbot.run/app): conecte o Claude, envie o arquivo montar-loja.md
     ao primeiro agente e espere ele terminar.
  5) sudo loja-conectar            (liga todos os webhooks; voce so cola os 2 segredos)
  6) sudo loja-status              (confere tudo)
Libere tambem a porta 50000/UDP no firewall: as ligacoes da AstraCalls usam ela.
FIMEOF
