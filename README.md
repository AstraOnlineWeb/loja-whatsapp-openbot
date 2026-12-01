# Loja no WhatsApp com OpenBot + AstraCalls + Asaas

Atendimento, carrinho, cobrança Pix e confirmação de pagamento pelo WhatsApp, feitos por
agentes de IA rodando na sua própria VPS.

> **Estado:** a instalação do zero pelo comando abaixo foi validada em 01/12/2026 numa VPS
> limpa com Ubuntu 26.04 (Docker Swarm, Traefik com HTTPS, AstraCalls e o receptor do
> webhook, com entrega assinada conferida). O `montar-loja.md` e o fluxo completo com
> OpenBot, WhatsApp e Asaas reais ainda não foram validados a partir deste repositório:
> teste antes de usar com clientes.

## O que você precisa

- VPS com **Ubuntu 26.04** (4 GB de RAM atende um ou dois agentes) e acesso root.
- **Dois subdomínios** apontados para o IP da VPS por registro A:
  - um para o aviso de pagamento (ex.: `pix.seudominio.com.br`);
  - um para a AstraCalls (ex.: `call.seudominio.com.br`).
- Portas liberadas no firewall: **80 e 443 (TCP)** e **50000 (UDP)**.
- Conta no [OpenBot](https://openbot.run) e uma assinatura do Claude para conectar nele.
- Um número de WhatsApp para conectar na AstraCalls.
- Conta no Asaas com chave de API.

## O que é instalado

| Peça | Como roda |
|---|---|
| OpenBot | Instalador oficial, serviço do sistema |
| Traefik | Stack do Docker Swarm; cuida do HTTPS dos dois subdomínios |
| AstraCalls + Postgres | Stack do Docker Swarm, no subdomínio da AstraCalls |
| Receptor do webhook do Asaas | Stack do Docker Swarm, no subdomínio do pagamento |
| Script `pix` e comandos `loja-*` | Direto na VPS |

## 1. Instalar na VPS (um comando)

```bash
curl -fsSL https://raw.githubusercontent.com/AstraOnlineWeb/loja-whatsapp-openbot/main/instalar-loja.sh | sudo bash -s -- pix.seudominio.com.br call.seudominio.com.br voce@exemplo.com
```

Os três parâmetros são: subdomínio do pagamento, subdomínio da AstraCalls e o e-mail usado
nos certificados HTTPS (Let's Encrypt). O comando roda um script como root: leia o arquivo
antes.

Se a VPS já tiver um Traefik no Swarm, o instalador mantém o seu; ele precisa usar a rede
`network_public` e o resolvedor de certificado `letsencryptresolver`.

## 2. Ligar a VPS à sua conta e guardar a chave do Asaas

```bash
sudo openbot login
sudo loja-chave-asaas
```

A chave é digitada sem aparecer na tela e fica só na VPS.

## 3. Conectar o WhatsApp na AstraCalls

```bash
sudo loja-astracalls-chave
```

O comando mostra o endereço do painel e a chave de acesso (ela foi gerada na instalação;
não mostre em vídeo nem em print). Abra o painel, conecte o número do WhatsApp e gere a
chave do MCP.

## 4. Montar agentes e rotinas no OpenBot

1. Abra `openbot.run/app`, escolha a VPS e conecte o Claude.
2. Abra o `montar-loja.md`, preencha o nome da loja e a URL do MCP da sua AstraCalls.
3. Envie o arquivo ao primeiro agente. Ele cria o app do WhatsApp, os agentes
   **Atendente** e **Gestor** e as três rotinas, e devolve os endpoints dos webhooks.
4. No chat do Atendente, se houver uma pergunta inicial pendente, clique em **Pular**.

## 5. Conectar os webhooks

- **AstraCalls → OpenBot:** cadastre um webhook com o endpoint e o segredo da rotina
  "Mensagens do WhatsApp", eventos `message`, `ignoreGroups: true`, `ignoreFromMe: true`
  e `signatureFormat: standard-webhooks`.
- **Asaas → VPS → OpenBot:**

```bash
sudo loja-webhook-openbot      # cola o endpoint e o segredo de "Pagamento confirmado"
sudo loja-webhook-asaas voce@exemplo.com
```

## 6. Conferir

```bash
sudo loja-status
```

O OpenBot deve aparecer como `active`, os serviços do Swarm como `1/1`, os arquivos como
`ok` e o HTTPS como `200`. Depois mande "oi" para o número da loja.

## Comandos de apoio

| Comando | Para que serve |
|---|---|
| `loja-status` | Mostra o estado de cada peça, sem exibir segredos |
| `loja-chave-asaas` | Guarda ou troca a chave de API do Asaas |
| `loja-astracalls-chave` | Mostra o endereço e a chave do painel da AstraCalls |
| `loja-webhook-openbot` | Guarda o endpoint e o segredo do fluxo de pagamento |
| `loja-webhook-asaas EMAIL` | Cadastra o webhook de pagamento no Asaas |
| `docker service ls` | Lista os serviços do Swarm (Traefik, AstraCalls, receptor) |
| `docker service logs NOME` | Mostra o log de um serviço |

## Avisos

- **Licença do OpenBot:** gratuito para uso pessoal; uso comercial exige licença própria.
- **Dinheiro de verdade:** com chave de produção do Asaas, as cobranças são reais.
- **Segredos:** nunca suba chaves para o repositório. Elas ficam na VPS, com permissão
  restrita, em `/var/lib/openbot/.asaas/` (Asaas) e `/opt/loja/` (AstraCalls e banco).
- **Porta 8080:** a AstraCalls escuta na porta 8080 da VPS, sem HTTPS. Deixe essa porta
  fechada no firewall do provedor; o acesso externo é pelo subdomínio.
- **Agentes têm acesso à máquina:** use uma VPS dedicada a isso.

## 🛠️ Suporte Profissional

Precisa de ajuda para melhorar, customizar ou implementar o projeto?

📱 **WhatsApp:** +55 61 9 9687-8959

💼 Temos uma equipe especializada para:

- ✅ Customizações e melhorias
- ✅ Implementação e deploy completo
- ✅ Configuração de arquitetura SaaS
- ✅ Integração com outras APIs
- ✅ Desenvolvimento de features específicas
- ✅ Suporte técnico dedicado
- ✅ Consultoria em automação WhatsApp
- ✅ Treinamento e documentação
