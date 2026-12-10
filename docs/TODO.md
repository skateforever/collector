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
- **O loop de 3 arquivos do `-we` roda nuclei/crawler/reflection até 3x —
  e em 2 desses lugares isso não é só desperdício de tempo, é perda real
  de achado.** `webapp_consolidated.txt`, `robots_urls.txt` e
  `sitemap_urls.txt` são processados **separadamente** num
  `for current_urls_file in ...; do ... done`, em 2 lugares de
  `functions/domains_recon.sh`: o bloco "Only web app enum" (linhas
  239-290 — o próprio bloco que corrigiu o bug do `-we` isolado nesta
  mesma sessão, e herdou o loop de 3 arquivos ao copiar a estrutura do
  bloco combinado) e o bloco combinado `-r + -we` (linhas 541-592).

  - **Perda de achado confirmada** (não só desperdício): `webapp_reflection_scan()`
    e `webapp_open_redirect_confirm()` (`functions/webapp_crawler.sh`)
    fazem `: > ${report_dir}/webapp_reflection_candidates.txt` /
    `webapp_open_redirect_confirmed.txt` — truncam o arquivo — **no
    início de toda chamada**. Como o loop chama as duas uma vez por
    arquivo, cada iteração nova apaga o resultado da iteração anterior;
    o artefato final só tem os achados do **último** arquivo da lista
    (`sitemap_urls.txt`). Os achados contra `webapp_consolidated.txt` e
    `robots_urls.txt` existiram no disco durante a própria iteração (o
    `webapp_xss_confirm`/`webapp_sqli_confirm` daquela iteração chegou a
    consumi-los, se `-wxc` estiver ligado) mas desaparecem do arquivo que
    o dashboard/MCP/LLM prompt leem depois. `webapp_xss_confirm()` tem o
    mesmo padrão de truncate em `webapp_xss_confirmed.txt`, mesma perda.
  - **Desperdício puro, sem perda** (achado mais caro de tempo dos
    quatro): `webapp_sqli_confirm()` também trunca
    `webapp_sqli_confirmed.txt` a cada chamada, mas o `while read` dela
    ignora `${current_urls_file}` e lê **sempre** de
    `webapp_consolidated.txt` — testa o mesmo conjunto de URLs com sqlmap
    3 vezes idênticas em sequência, sem motivo.
  - `nuclei_scan()` (`scans/nuclei.sh`) faz `nuclei -update` +
    `-update-templates` em toda chamada — 3x em vez de 1x (append-only,
    sem perda de dado, só tempo). `nuclei_cve_enrich()` trunca
    `nuclei_cve_enrichment.txt` mas lê de `${nuclei_scan_file}`
    (acumulador global), então não perde dado — só reconsulta a NVD pra
    todo CVE já visto nas passadas anteriores, com `sleep 6`/CVE sem API
    key.
  - **Dois casos parecidos que NÃO são bug**, pra não confundir quem for
    implementar: `crawler_params()`'s `webapp_params.txt` e
    `webapp_enum()`'s `webapp_403_bypass_retry()` → `webapp_403_bypass.txt`
    também truncam a cada chamada, mas reconstroem lendo o **diretório
    inteiro acumulado** (`webapp_params_dir`/`webapp_enum_dir`), não só a
    iteração atual — o resultado final fica completo, só reagregam/
    retestam à toa 3x em vez de 1x. Mais barato que os itens acima, não
    prioritário.
  - **`functions/url_recon.sh` (modo `-u`) NÃO tem a variante de perda de
    dado** — seu próprio loop de 3 arquivos (linhas 71-81) só chama
    `webapp_tech`/`crawler_js`/`crawler_params`/`nuclei_scan`/
    `aquatone_screenshot`, nunca `webapp_reflection_scan`/
    `webapp_open_redirect_confirm`/`webapp_xss_confirm`/`webapp_sqli_confirm`/
    `nuclei_cve_enrich`. Ali o problema é só o `nuclei -update` 3x.

  **Fix proposto:** antes do loop, montar um arquivo mesclado e
  deduplicado (`cat webapp_consolidated.txt robots_urls.txt
  sitemap_urls.txt 2>/dev/null | sort -u > merged.txt`) e trocar o `for
  current_urls_file in ...; do if [[ -s ... ]]; then ...; fi; done` por
  um bloco único (sem loop) chamando aquatone/crawler/reflection/
  redirect/xss/sqli/nuclei **uma vez** contra esse arquivo mesclado — nos
  2 blocos de `domains_recon.sh` e no loop de `url_recon.sh`. Conferido:
  nenhuma das funções chamadas deriva caminho/nome a partir do
  `urls_file` recebido (todas só leem o conteúdo via
  `[[ -s "${urls_file}" ]]`/`while read ... < "${urls_file}"`) —
  `nuclei_scan_by_stack()`/`webapp_tech()` escrevem um `.tech` por URL
  individual, não por lista, então mesclar as listas não quebra esse
  mecanismo. Verificação sugerida: alvo sintético com um achado de
  reflection em cada um dos 3 arquivos, confirmar que
  `webapp_reflection_candidates.txt` final tem os 3 (não só o último);
  confirmar `nuclei -update` roda 1x só (grep no log de execução);
  confirmar que `webapp_sqli_confirm`/`nuclei_cve_enrich` não repetem
  consulta já feita.
  **Impacto: alto (tempo) + correção de bug real (perda de achado).
  Risco: médio — toca função usada em 2 blocos de `domains_recon.sh` e
  no loop de `url_recon.sh`, precisa testar os 3.**
- **`-dl` processa a lista de domínios inteiramente em série**
  (`collector`, loop do modo domain-list). Cada alvo roda a pipeline
  completa antes do próximo começar, mesmo já existindo
  `collector_acquire_lock` **por domínio** (não um lock global) — o
  travamento que permitiria paralelismo já existe e nunca é explorado.
  **Impacto: médio. Risco: médio — precisa de teto de alvos concorrentes
  (CPU/rede/rate-limit das mesmas APIs do item anterior), não paralelismo
  irrestrito.**

O que já está bem ordenado, confirmado na mesma auditoria (não revisitar):
`takeover_scan` roda antes de `vhost_check` de propósito (comentário
explícito em `domains_recon.sh` — vhost_check tira hosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois); `infra_cloud_provider_label` roda logo após `infra_data` por ser
zero-scan-novo sobre dado já coletado; `build_llm_prompt` roda antes de
`record_history` de propósito, documentado; a cadeia de dependência entre
flags em `functions/check_execution.sh` está completa, sem aresta
faltando.
