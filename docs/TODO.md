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

## Performance / ordem de execução — achados de auditoria (2026-12-09)

Auditoria do fluxo de execução de ponta a ponta, feita sob demanda, pra
achar retrabalho/ordenação ruim — nenhum item abaixo foi implementado,
cada um precisa de decisão própria antes. Ordenados por impacto.

- **`subdomains_recon()` roda as ~60 fontes OSINT 100% em série**
  (`functions/domains_sources.sh:27` — um `for` sourcing cada
  `sources/*.sh`, cada um se auto-invocando na última linha). 51 dos 67
  arquivos em `sources/` têm um `sleep 1` próprio — só isso soma ~51s de
  sleep puro, em série com a latência de rede de cada API. Cada fonte
  escreve no seu próprio arquivo isolado e só depois `joining_subdomains()`
  lê tudo junto — zero estado compartilhado entre fontes, paralelizável
  sem risco de corrida. O padrão certo já existe no código
  (`dns_parallel_worker`/`merge_parallel_dns_results`,
  `functions/domains_recon.sh:12-44`, hoje só usado no sweep de DNS) —
  aplicar o mesmo aqui (N workers em background com teto de concorrência,
  merge no final) é reforço do que já existe. Provavelmente a maior fatia
  de tempo do pipeline inteiro de recon.
  **Impacto: alto. Risco: baixo.**
- **O loop de 3 arquivos do `-we` roda nuclei e crawler até 3x — em dois
  lugares.** Tanto `functions/domains_recon.sh` quanto o espelho em
  `functions/url_recon.sh` (modo `-u`) processam `webapp_consolidated.txt`,
  `robots_urls.txt` e `sitemap_urls.txt` **separadamente**, chamando
  `nuclei_scan`/`nuclei_scan_by_stack`/`nuclei_cve_enrich` uma vez por
  arquivo. `nuclei_scan()` (`scans/nuclei.sh`) faz `nuclei -update` +
  `-update-templates` em toda chamada — 3x em vez de 1x. Pior:
  `nuclei_cve_enrich()` trunca `nuclei_cve_enrichment.txt` e reconsulta a
  NVD pra todo CVE já visto, com `sleep 6`/CVE sem API key — na 2ª/3ª
  passada paga de novo consulta+sleep de CVE que a 1ª já resolveu, e
  descarta o resultado anterior. O mesmo padrão já foi corrigido pra
  `extract_internal_packages`/`dependency_confusion_scan` (tirados do
  loop, com comentário explícito), mas a correção não foi estendida pro
  nuclei/crawler dentro do mesmo loop. Fix: mesclar os 3 arquivos
  (`cat ... | sort -u`) antes do loop, rodar crawler/reflection/nuclei
  **uma vez** contra a lista mesclada.
  **Impacto: alto. Risco: médio — toca função usada em dois pipelines
  (`domains_recon.sh` e `url_recon.sh`), precisa testar os dois.**
- **`-dl` processa a lista de domínios inteiramente em série**
  (`collector`, loop do modo domain-list). Cada alvo roda a pipeline
  completa antes do próximo começar, mesmo já existindo
  `collector_acquire_lock` **por domínio** (não um lock global) — o
  travamento que permitiria paralelismo já existe e nunca é explorado.
  **Impacto: médio. Risco: médio — precisa de teto de alvos concorrentes
  (CPU/rede/rate-limit das mesmas APIs do item anterior), não paralelismo
  irrestrito.**
- **`infra_data()` consulta whois IP por IP** (`functions/infra.sh`).
  `whois.cymru.com` suporta modo bulk (várias linhas num único
  `begin/verbose/end` via stdin); hoje é 1 processo `whois` por IP,
  sequencial.
  **Impacto: baixo-médio. Risco: baixo.**

O que já está bem ordenado, confirmado na mesma auditoria (não revisitar):
`takeover_scan` roda antes de `vhost_check` de propósito (comentário
explícito em `domains_recon.sh` — vhost_check tira hosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois); `infra_cloud_provider_label` roda logo após `infra_data` por ser
zero-scan-novo sobre dado já coletado; `build_llm_prompt` roda antes de
`record_history` de propósito, documentado; a cadeia de dependência entre
flags em `functions/check_execution.sh` está completa, sem aresta
faltando.
