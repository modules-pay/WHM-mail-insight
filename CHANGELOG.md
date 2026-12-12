# Changelog

Todas as mudanças relevantes do Mail Insight ficam registradas aqui.
O formato segue o [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e as versões seguem o [SemVer](https://semver.org/lang/pt-BR/).

## [1.0.4] - 2026-12-12

### Adicionado
- Detecção de destinatários com domínio provavelmente digitado errado (ex.: `gmail.con`, `hotamil.com`), com a sugestão do endereço certo na tela da conta, no painel, no cPanel do cliente e em alerta por e-mail (no máximo um por endereço a cada 24 h).
- Novo status **Descartado (limite do cPanel)** para e-mails que o próprio cPanel descartou porque o domínio atingiu o limite de envios ou de falhas por hora, com filtro próprio e alerta ao admin.
- Aviso na tela da conta (WHM e cPanel) quando houve descartes nas últimas 24 horas.

### Corrigido
- Assuntos com acento aparecem corretamente ("Rádio A voz da Salvação" em vez de "R341dio A voz da Salva347343o"). Assuntos codificados (`=?UTF-8?B?...?=`) também são decodificados.
- Mensagens de erro de várias linhas do servidor remoto aparecem numa linha só, sem o `\n` literal.
- Dados já coletados são ajustados na atualização (status de descarte e mensagens de erro).

## [1.0.3] - 2026-12-11

### Alterado
- O repositório mudou para `github.com/modules-pay/WHM-mail-insight`. O link de instalação e o comando `mailinsight update` usam o novo endereço (o antigo continua redirecionando).

## [1.0.2] - 2026-12-11

### Corrigido
- O topo do WHM (Username, Hostname...) ficava com fonte menor na tela do plugin. O template agora usa o tema `bootstrap`, como o CSF e os demais plugins.

## [1.0.1] - 2026-12-11

### Corrigido
- A tela do WHM agora abre dentro do layout do próprio WHM, com o menu lateral e o topo, como os demais plugins (ex.: CSF). Usa o template `master_templates/master.tmpl` do cPanel.
- Ajustes de CSS para conviver com o Bootstrap do WHM.

## [1.0.0] - 2026-12-11

### Adicionado
- Coleta contínua do `exim_mainlog` por serviço próprio (`mailinsightd`, systemd), com importação do histórico dos logs rotacionados.
- Envio por conta em 24 horas, 7 dias, 30 dias, 12 meses, total e período personalizado.
- Classificação por provedor de destino pelo MX (Google, Microsoft, Yahoo, Apple, UOL, Terra e outros), com regras editáveis.
- Plugin do WHM para root e revendas: painel, contas, provedores, fila do Exim, alertas, reputação e configurações.
- Ações: suspender/reter envio, limite por hora, limpar fila da conta, bloquear script PHP e trocar senha de caixa.
- Alertas por e-mail ao admin: limite por hora/dia, pico, taxa de falha, vários IPs na mesma caixa, script novo, suspensão automática e lista negra.
- Reputação: listas negras dos IPs de saída e SPF/DKIM/DMARC dos domínios.
- Plugin do cPanel (só consulta) para o cliente, protegido por UAPI + AdminBin e liberado por plano no Feature Manager.
- Interface em português, inglês e espanhol.
