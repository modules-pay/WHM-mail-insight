<div align="center">

# 📬 Mail Insight

**Quantos e-mails cada conta do seu servidor cPanel envia, para quais provedores, e o que fazer quando algo foge do normal.**

Plugin gratuito e de código aberto para **WHM** e **cPanel**.

[![build](https://github.com/modules-pay/WHM-mail-insight/actions/workflows/release.yml/badge.svg)](https://github.com/modules-pay/WHM-mail-insight/actions/workflows/release.yml)
[![release](https://img.shields.io/github/v/release/modules-pay/WHM-mail-insight)](https://github.com/modules-pay/WHM-mail-insight/releases/latest)
[![licença](https://img.shields.io/badge/licen%C3%A7a-MIT-blue)](LICENSE)

Português · [English](#english) · [Español](#español)

![Painel do Mail Insight no WHM](docs/img/dashboard.png)

</div>

---

## Recursos

- **Envio por conta:** 24 horas, 7 dias, 30 dias, 12 meses, total e período personalizado.
- **Provedores de destino:** Gmail/Google Workspace, Microsoft 365/Outlook, Yahoo, Apple, UOL, Terra e outros. A identificação é feita pelo **servidor MX**, então um domínio de empresa hospedado no Google também conta como Google.
- **Detalhe da conta:**
  - envio por caixa de e-mail, com os IPs que autenticaram
  - envio por origem (SMTP, script PHP, encaminhamento)
  - envio por pasta de script
  - domínios de destino
  - últimas mensagens com o motivo das falhas
- **Ações rápidas:**
  - suspender ou reter o envio
  - definir o limite por hora
  - limpar a fila da conta
  - bloquear um script PHP
  - trocar a senha de uma caixa comprometida
- **Alertas por e-mail** ao administrador:
  - limite por hora/dia
  - pico fora do normal
  - taxa de falha alta
  - mesma caixa autenticando de vários IPs (senha vazada)
  - script novo enviando
  - IP em lista negra
- **Bloqueio de destinatários que sempre falham:** endereços inexistentes ou com domínio digitado errado (`gmail.con`, `hotamil.com`) são bloqueados automaticamente. O Exim recusa os envios seguintes na hora, então eles não ficam na fila nem estouram o limite de falhas por hora do cPanel. O admin e o cliente podem desbloquear.
- **Limpeza automática da fila** (opcional): devolve ao remetente mensagens paradas há mais de X horas ou destinadas só a endereços bloqueados, e apaga avisos de erro congelados.
- **Suspensão automática** opcional para contas que disparam spam.
- **Reputação:** listas negras dos IPs de saída e SPF, DKIM e DMARC de todos os domínios.
- **Revendas** veem só as próprias contas.
- **Tela no cPanel** para o cliente acompanhar o próprio envio e desbloquear destinatários que já corrigiu. Pode ser liberada por plano.
- Interface em **português, inglês e espanhol**.
- Sem licença, sem cadastro e sem serviço externo. Tudo fica no servidor.

| Conta | Provedores | cPanel (cliente) |
|---|---|---|
| ![Conta](docs/img/account.png) | ![Provedores](docs/img/providers.png) | ![cPanel](docs/img/cpanel.png) |

## Requisitos

- cPanel & WHM 110 ou mais novo, em AlmaLinux, Rocky Linux, CloudLinux ou Ubuntu
- Tema **Jupiter** no cPanel
- Acesso **root** por SSH

Não precisa instalar mais nada: o plugin usa o Perl que já vem com o cPanel (`/usr/local/cpanel/3rdparty/bin/perl`).

## Instalação

Conecte por SSH como `root` e rode:

```bash
cd /usr/src
rm -rf mail-insight mail-insight.tgz
wget https://github.com/modules-pay/WHM-mail-insight/releases/latest/download/mail-insight.tgz
tar -xzf mail-insight.tgz
cd mail-insight
sh install.sh
```

Depois, acesse **WHM → Plugins → Mail Insight**.

Na primeira instalação, o histórico dos logs antigos do Exim é importado automaticamente. Use `sh install.sh --skip-backfill` para pular essa etapa.

## Atualização

```bash
mailinsight update
```

Ou repita os comandos da instalação. O banco de dados e as configurações são mantidos.

## Desinstalação

```bash
sh /usr/local/mailinsight/uninstall.sh           # mantém o banco de dados
sh /usr/local/mailinsight/uninstall.sh --purge   # apaga tudo
```

## Comando `mailinsight`

| Comando | O que faz |
|---|---|
| `mailinsight status` | Situação do serviço e da última coleta |
| `mailinsight start` / `stop` / `restart` | Controla o serviço |
| `mailinsight collect` | Coleta agora |
| `mailinsight backfill` | Importa logs rotacionados ainda não importados |
| `mailinsight daily` | Roda as tarefas diárias agora |
| `mailinsight query CONTA 30d` | Mostra os dados que a tela do cPanel recebe |
| `mailinsight blocked` | Lista os destinatários bloqueados |
| `mailinsight block ENDERECO [CONTA]` / `unblock ENDERECO` | Bloqueia ou desbloqueia um destinatário |
| `mailinsight exim status` / `enable` / `disable` | Situação, ativação ou remoção do bloqueio no Exim |
| `mailinsight queue-clean` | Aplica agora as regras de limpeza da fila |
| `mailinsight logs` | Últimas linhas do log |
| `mailinsight update` | Instala a versão mais nova do GitHub |
| `mailinsight uninstall` | Remove o plugin |

## Como funciona

```
/var/log/exim_mainlog ──► mailinsightd (serviço, a cada 60 s) ──► SQLite (/var/cpanel/mailinsight)
                                                                     │
                     WHM (index.cgi, root/revendas) ◄────────────────┤
                     cPanel (index.live.pl) ◄── UAPI ◄── AdminBin ◄──┘
```

- **Contagem:** cada destinatário conta como 1 e-mail, a mesma regra do limite por hora do cPanel. *Enviados = entregues + falhas*. Os adiados são contados à parte e uma única vez por destinatário.
- **Atribuição da conta:**
  - SMTP autenticado: pelo domínio da caixa
  - script PHP/sendmail: pelo usuário do sistema ou pela pasta (`cwd=`)
  - encaminhamentos: pelo domínio original
  - mensagens recebidas, bounces e e-mails do sistema ficam de fora
- **Retenção:**
  - detalhe das mensagens: 90 dias
  - totais por hora: 30 dias
  - totais por dia: 2 anos
  - totais por mês e o total geral: para sempre
- **Bloqueio de destinatários:** conta só falhas definitivas (endereço ou domínio inexistente). Falhas por SPF, spam, reputação ou caixa cheia não bloqueiam ninguém. Padrão: 3 falhas em 7 dias, ou 1 falha com domínio digitado errado; o bloqueio automático vence em 30 dias. Domínios hospedados no próprio servidor nunca são bloqueados. A lista fica em `/etc/mailinsight/blocked_recipients` e é lida por um router (`mailinsight_blocked`) que o instalador coloca no início da seção `@ROUTERSTART@` do `/etc/exim.conf.local`, o arquivo oficial de personalização do Exim no cPanel. Se o `buildeximconf` recusar a configuração, nada é alterado. Para instalar sem essa parte: `sh install.sh --no-exim`.
- **Segurança da tela do cPanel:** o nome da conta vem do próprio cPanel (AdminBin), nunca do navegador. Por isso um cliente não consegue ver os dados de outro.

### Arquivos instalados

| Caminho | Conteúdo |
|---|---|
| `/usr/local/mailinsight/` | Aplicação (Perl), traduções, CSS/JS e o comando `mailinsight` |
| `/var/cpanel/mailinsight/data.db` | Banco SQLite (0600) |
| `/etc/systemd/system/mailinsight.service` | Serviço |
| `/var/log/mailinsight.log` | Log (rodado pelo logrotate) |
| `/usr/local/cpanel/whostmgr/docroot/cgi/mailinsight/` | Tela do WHM |
| `/usr/local/cpanel/base/frontend/jupiter/mailinsight/` | Tela do cPanel |
| `/usr/local/cpanel/Cpanel/API/MailInsight.pm` | UAPI |
| `/usr/local/cpanel/bin/admin/MailInsight/` | AdminBin |
| `/etc/mailinsight/blocked_recipients` | Destinatários bloqueados (lido pelo Exim) |
| `/etc/exim.conf.local` | Bloco `# BEGIN mailinsight` … `# END mailinsight` (removido na desinstalação) |

## Dicas

- **Pasta do script vazia:** o Exim precisa registrar `+arguments`. Ative em *WHM → Exim Configuration Manager → Advanced Editor → log_selector*.
- **Spamhaus como "não verificado":** o Spamhaus recusa consultas feitas por DNS públicos (8.8.8.8, 1.1.1.1). Use um resolvedor local no servidor.
- **Liberar a tela só para alguns planos:** *WHM → Feature Manager → Mail Insight*.

## Estrutura do repositório

```
bin/mailinsight          comando de administração (Bash)
sbin/mailinsightd        serviço de coleta (Perl)
lib/MailInsight/         núcleo em Perl (coletor, consultas, ações, alertas, telas)
share/assets/            app.css e app.js (gráficos e interatividade)
share/lang/              traduções (pt_BR, en, es)
whm/                     plugin do WHM (index.cgi, AppConfig, ícone)
cpanel/                  plugin do cPanel (LiveAPI, UAPI, AdminBin)
systemd/                 unidade do serviço
scripts/                 coleta, histórico, tarefas diárias, diagnóstico
tools/make-release.sh    gera o pacote mail-insight.tgz
install.sh / uninstall.sh
```

## Contribuindo

Issues e pull requests são bem-vindos. Antes de enviar:

```bash
bash -n install.sh uninstall.sh bin/mailinsight
for f in $(find lib -name '*.pm'); do perl -Ilib -c "$f"; done
```

## Licença

[MIT](LICENSE). Use, modifique e distribua à vontade.

---

## English

**Mail Insight** is a free, open-source plugin for **cPanel & WHM**. It shows how many emails each account sends (24 h, 7 days, 30 days, 12 months and all time) and to which providers (detected by MX). It can suspend or hold outgoing mail, set hourly limits, clean the Exim queue, block PHP scripts and reset compromised mailbox passwords. Recipients that keep failing (nonexistent or mistyped addresses such as `gmail.con`) are blocked automatically, so Exim refuses them before they hit the queue or cPanel's hourly failure limit, and the queue can be cleaned automatically. It emails the admin about spikes, high failure rates and leaked passwords, and checks blacklists and SPF/DKIM/DMARC. Resellers see only their own accounts, and end users get their own view in cPanel. The interface is available in English, Portuguese and Spanish.

```bash
cd /usr/src && rm -rf mail-insight mail-insight.tgz
wget https://github.com/modules-pay/WHM-mail-insight/releases/latest/download/mail-insight.tgz
tar -xzf mail-insight.tgz && cd mail-insight && sh install.sh
```

## Español

**Mail Insight** es un plugin gratuito y de código abierto para **cPanel & WHM**. Muestra cuántos correos envía cada cuenta (24 h, 7 días, 30 días, 12 meses y total) y a qué proveedores (detectados por MX). Permite suspender o retener el envío, definir límites por hora, limpiar la cola de Exim, bloquear scripts PHP y cambiar contraseñas de buzones comprometidos. Los destinatarios que fallan siempre (direcciones inexistentes o mal escritas como `gmail.con`) se bloquean automáticamente: Exim los rechaza antes de entrar en la cola o de agotar el límite de fallos por hora de cPanel. La cola también se puede limpiar automáticamente. Envía alertas por correo al administrador ante picos, fallos y contraseñas filtradas, y verifica listas negras y SPF/DKIM/DMARC. Los revendedores ven solo sus cuentas, y el cliente tiene su propia vista en cPanel. La interfaz está disponible en español, portugués e inglés.

```bash
cd /usr/src && rm -rf mail-insight mail-insight.tgz
wget https://github.com/modules-pay/WHM-mail-insight/releases/latest/download/mail-insight.tgz
tar -xzf mail-insight.tgz && cd mail-insight && sh install.sh
```
