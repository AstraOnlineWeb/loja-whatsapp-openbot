# Loja no WhatsApp com OpenBot + AstraCalls + Asaas

Atendimento, carrinho, cobrança Pix e confirmação de pagamento pelo WhatsApp, feitos por
agentes de IA rodando na sua própria VPS.

> **Estado:** os scripts foram extraídos de uma loja em funcionamento em Ubuntu 26.04, mas a
> instalação do zero por este repositório ainda não foi validada. Teste numa VPS limpa antes
> de usar com clientes.

## O que você precisa

- VPS com **Ubuntu 26.04** (4 GB de RAM atende um ou dois agentes) e acesso root.
- Um **subdomínio** apontado para o IP da VPS por registro A (ex.: `pix.seudominio.com.br`),
  com as portas 80 e 443 liberadas.
- Conta no [OpenBot](https://openbot.run) e uma assinatura do Claude para conectar nele.
- Conta na AstraCalls com um número de WhatsApp conectado e a chave do MCP.
- Conta no Asaas com chave de API.

## 1. Instalar na VPS (um comando)

```bash
curl -fsSL https://raw.githubusercontent.com/AstraOnlineWeb/loja-whatsapp-openbot/main/instalar-loja.sh | sudo bash -s -- pix.seudominio.com.br
```

Instala o OpenBot, o Caddy (HTTPS automático no subdomínio), o script do Pix e o receptor
do webhook do Asaas. O comando roda um script como root: leia o arquivo antes.

## 2. Ligar a VPS à sua conta e guardar a chave do Asaas

```bash
sudo openbot login
sudo loja-chave-asaas
```

A chave é digitada sem aparecer na tela e fica só na VPS.

## 3. Montar agentes e rotinas no OpenBot

1. Abra `openbot.run/app`, escolha a VPS e conecte o Claude.
2. Abra o `montar-loja.md`, preencha o nome da loja e a URL do MCP da AstraCalls.
3. Envie o arquivo ao primeiro agente. Ele cria o app do WhatsApp, os agentes
   **Atendente** e **Gestor** e as três rotinas, e devolve os endpoints dos webhooks.
4. No chat do Atendente, se houver uma pergunta inicial pendente, clique em **Pular**.

## 4. Conectar os webhooks

- **AstraCalls → OpenBot:** cadastre um webhook com o endpoint e o segredo da rotina
  "Mensagens do WhatsApp", eventos `message`, `ignoreGroups: true`, `ignoreFromMe: true`
  e `signatureFormat: standard-webhooks`.
- **Asaas → VPS → OpenBot:**

```bash
sudo loja-webhook-openbot      # cola o endpoint e o segredo de "Pagamento confirmado"
sudo loja-webhook-asaas voce@exemplo.com
```

## 5. Conferir

```bash
sudo loja-status
```

Tudo deve aparecer como `active`, `ok` e `200`. Depois mande "oi" para o número da loja.

## Comandos de apoio

| Comando | Para que serve |
|---|---|
| `loja-status` | Mostra o estado de cada peça, sem exibir segredos |
| `loja-chave-asaas` | Guarda ou troca a chave de API do Asaas |
| `loja-webhook-openbot` | Guarda o endpoint e o segredo do fluxo de pagamento |
| `loja-webhook-asaas EMAIL` | Cadastra o webhook de pagamento no Asaas |

## Avisos

- **Licença do OpenBot:** gratuito para uso pessoal; uso comercial exige licença própria.
- **Dinheiro de verdade:** com chave de produção do Asaas, as cobranças são reais.
- **Segredos:** nunca suba chaves para o repositório. Elas ficam em
  `/var/lib/openbot/.asaas/` na VPS, com permissão restrita.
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
