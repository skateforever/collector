# TODO — pontos de atenção para revisitar

O backlog estruturado que viveu neste arquivo (Etapa 0 até Etapa 4, mais os
itens pontuais — 39 itens numerados no total) foi implementado por completo.
O histórico de cada item — arquivo tocado, decisão de design, teste feito —
não vive mais aqui; está no histórico de commits/PRs de `testing`/`main`.

Este arquivo passa a registrar só o que ficou deliberadamente aberto: uma
decisão que exige confirmação humana antes de qualquer esforço de
implementação, e exclusões de escopo que podem valer a pena revisitar se a
necessidade real aparecer — nenhuma delas é um item pronto pra implementar
direto, cada uma precisa de uma decisão ou de um gatilho concreto primeiro.

## Decisão de arquitetura pendente

**Servidor REST / `POST /trigger` no dashboard.** Expor um único endpoint
que dispara `collector` via subprocess a partir de `support/web-report/app.py`
seria a forma mais simples de dar ao dashboard uma "API própria" — mas isso
introduz execução remota de comando numa aplicação hoje estritamente
read-only (`mode=ro` no SQLite, `app.py` nunca escreve nem executa nada). É
mudança de postura de segurança que merece decisão explícita antes de
qualquer esforço de implementação fazer sentido.

## Exclusões de escopo que podem valer revisitar

- **SSRF via callback do DAM (AEM).** O misconfiguration mapper de SaaS
  (`webapp_exposure_scan()`, `support/runtime/patterns/saas-fingerprints.txt`)
  já tem fingerprints AEM (`/content/dam`, `/crx/de`,
  `/libs/granite/core/content/login.html`), mas o SSRF via callback do DAM
  é uma superfície de ataque real que não cabe no formato
  `path|regex|serviço|severidade` desse scanner — precisaria de uma função
  própria, não mais uma linha de fingerprint.
- **FTS5 para busca global.** `/search` (`support/web-report/app.py`) é
  grep on-demand sobre o `latest_run` de cada domínio (cap de 200
  resultados, guarda de tamanho mínimo de query). O schema
  (`support/runtime/schema/collector-results.sql`) já habilita FTS5/JSON1
  via `PRAGMA` mas nunca usa — só migrar pra uma tabela virtual FTS5
  indexada se o volume de runs/domínios crescer o suficiente pra a versão
  grep doer em latência real, não antecipadamente.
- **Confusão de algoritmo JWT — passo de re-assinatura.** `jwt_analyze()`
  (`scans/js_scans.sh`) já sonda e reporta o JWKS exposto do alvo (achado
  em si, chave pública reaproveitável como secret HS256), mas não forja e
  verifica a assinatura RS256→HS256 de fato — isso exige conversão
  JWK→PEM, avaliado como fora do que vale a pena implementar em bash puro.
  Só revisitar se aparecer necessidade concreta de confirmar a exploração,
  não só detectar a exposição da chave.
- **`scan_js_secrets()` restrita a arquivos `.js`.** Afeta principalmente o
  GitHub recon (`github_repos_scan_and_wordlist()`, `sources/github.sh`):
  um secret em `.py`/`.env`/arquivo de config dentro de um repositório
  clonado não é pego, porque o scanner reaproveitado faz
  `grep --include='*.js'`. Aceito como limitação da entrega original —
  ampliar a cobertura de tipo de arquivo é trabalho separado, sem
  vincular à lógica de detecção em si (que não precisa mudar).

## O que já está bem ordenado, confirmado em auditoria (2026-12-09, não revisitar)

`takeover_scan` roda antes de `vhost_check` de propósito (comentário
explícito em `domains_recon.sh` — vhost_check tira hosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois); `infra_cloud_provider_label` roda logo após `infra_data` por ser
zero-scan-novo sobre dado já coletado; `build_llm_prompt` roda antes de
`record_history` de propósito, documentado; a cadeia de dependência entre
flags em `functions/check_execution.sh` está completa, sem aresta
faltando.
