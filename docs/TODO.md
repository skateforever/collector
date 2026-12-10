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
  (`collector`, loop do modo domain-list, `collector:599-675`). Cada alvo
  roda a pipeline completa antes do próximo começar, mesmo já existindo
  `collector_acquire_lock` **por domínio** (não um lock global) — o
  travamento que permitiria paralelismo já existe e nunca é explorado.

  **Decisão de desenho tomada (ainda não implementada): paralelizar via
  containers Docker separados por domínio, não via subshell em background
  dentro de um container só.** Avaliei as duas; a versão por-container é
  melhor porque reaproveita mais do que já existe e evita um problema que
  a versão por-subshell teria que resolver sozinha (saída de múltiplos
  alvos embaralhada no mesmo terminal) — o Docker já separa isso por
  natureza (`docker logs <container>` por container).

  - **Por que funciona com o que já existe, sem mudar:**
    `collector_acquire_lock()` (`functions/check_execution.sh:48-63`)
    tranca via `flock` num arquivo em `${output_dir}/${key}/.collector.lock`
    — é o outputs dir montado do host, não algo interno ao container, então
    o lock por-domínio já protege containers paralelos de verdade sem
    precisar mudar nada ali. `collector-docker` já tem precedente de
    gerenciar nome/ciclo de vida de container (`--report-up`/`--mcp-up`
    usam `--name collector-reconnaissance` e recusam se já tiver um
    rodando, `collector-docker:741`) — nomear um container por domínio
    (`collector-dl-<domínio-sanitizado>`) e gerenciar N deles é a mesma
    ideia, só que N vezes.
  - **Risco novo que essa abordagem introduz e a versão por-subshell não
    tinha: concorrência real no SQLite.** `support/runtime/schema/
    collector-results.sql:10-11` já liga `PRAGMA journal_mode = WAL` +
    `synchronous = NORMAL`, mas **nenhuma chamada `sqlite3` em
    `functions/db_usage.sh` seta `PRAGMA busy_timeout`**. Hoje isso nunca
    importou porque só existe um processo escrevendo por vez (tudo
    serial, um container só). Com containers de verdade em paralelo, se
    dois `db_usage()` escreverem quase ao mesmo tempo, o segundo recebe
    `SQLITE_BUSY` ("database is locked") **imediatamente**, sem esperar —
    e `functions/db_usage.sh:58` (o `INSERT` em `findings`), por exemplo,
    não tem `if ! ...; then` nenhum, só redireciona stderr pro log: um
    achado pode se perder silenciosamente. **Obrigatório** incluir no
    mesmo pacote: `sqlite3 -cmd "PRAGMA busy_timeout=5000" "${db}" "..."`
    (ou `PRAGMA busy_timeout=5000;` embutido na própria query) em toda
    escrita de `db_usage.sh`.
  - **Desenho concreto:**
    1. `conf.d/operation.conf`: `collector_domainlist_max_parallel=1` —
       default serial (preserva comportamento atual), aumentar é decisão
       explícita do operador por causa do rate-limit de API do item
       anterior (shodan, virustotal, ...), que não muda só por virar
       container em vez de subshell.
    2. `collector-docker`: antes do `exec docker run --rm ...` final
       (linha 888), detectar `-dl|--domain-list <arquivo>` em `"$@"` e,
       se presente, ler o arquivo no host e, por domínio válido, montar
       `docker run -d --name "collector-dl-${domain//./-}"
       ${docker_common_args[@]} ${COLLECTOR_IMAGE} collector -d
       "${domain}" ${outros_args_sem_o_-dl}`.
       **Sem `--rm` nesses containers especificamente** (diferente do
       caminho padrão de um alvo só) — `-d` desanexa na hora, o processo
       `docker run` no host sai imediatamente, então **não dá** pra
       rastrear "ainda tá rodando" via `kill -0` num PID (esse é o idioma
       de `scans/nuclei.sh:54-71`, mas ele só funciona quando o próprio
       processo em background É a coisa de longa duração — aqui não é,
       o `docker run -d` já terminou). O estado certo pra checar é o
       **container**, não um PID: `docker ps -q -f "name=^${cname}$" -f
       status=running` pra saber quem ainda tá rodando, e quando um sai
       dessa lista, `docker inspect -f '{{.State.ExitCode}}'
       "${cname}"` pra capturar o código de saída antes de fazer o
       `docker rm "${cname}"` manual (por isso sem `--rm`: precisa da
       janela entre o container morrer e ser removido pra ler o exit
       code).
    3. **UX do terminal enquanto roda — sem despejar log cru de N
       containers na tela.** Em vez de deixar qualquer saída de
       container ir pro terminal compartilhado, o loop de orquestração
       mostra uma tela que se redesenha periodicamente (tipo
       `watch -n 2`, mas implementado como `while ...; do clear; ...;
       sleep 2; done` dentro do próprio `collector-docker` — não dá pra
       depender do binário `watch` existir, porque isso roda no **host**
       do operador, não dentro do container Linux, e macOS não traz
       `watch` por padrão). Cada frame mostra:
       - o banner do `collector` (`banner()`, já reaproveitável no host
         sem precisar da imagem — mesmo mecanismo do fix do `--help`
         sem imagem já implementado nesta sessão);
       - "Em execução (X/`collector_domainlist_max_parallel`):" — lista
         os domínios rodando agora;
       - "Na fila (Y):" — os que ainda não começaram por falta de vaga
         (se a lista for grande, mostrar só os primeiros N e "... e mais
         M");
       - "Concluídos: X sucesso, Y falha, Z pulado (de TOTAL)";
       - uma linha fixa de dica com as duas formas de acompanhar um
         alvo específico, porque cada uma mostra uma coisa diferente:
         *"`docker logs -f collector-dl-<domínio-com-hífen>`"* pra ver a
         narração de progresso (confirmado: `ENTRYPOINT ["/opt/collector/collector"]`
         no `Dockerfile:190` faz do próprio `collector` o PID 1 do
         container, e `domains_recon()` — `functions/domains_recon.sh:602`
         — só manda **stdout** pro `docker logs` via `tee`; **stderr**
         vai só pro log file, por desenho, mesmo motivo de sempre); e
         *"`tail -f ${OUTPUTS_DIR}/<domínio>/recon_*/log/recon_*.log`"*
         pra ver o log verboso completo (comando por comando, erros de
         ferramenta) — esse já existe hoje, só acessível direto no host
         porque é o outputs dir montado. Não precisa criar arquivo de
         log novo nenhum pra isso, os dois já existem; só não remover o
         container antes da hora (reforça o ponto do item 2 acima, sem
         `--rm` imediato) pro primeiro continuar funcionando.
    4. O resumo final (successful/failed/skipped, hoje em
       `collector:651-659`) migra pra dentro de `collector-docker`, e é
       o que fica na tela quando a fila e a lista de "em execução"
       zeram. O `-dl` interno de `collector` continua existindo só como
       fallback de quem exec'a manualmente dentro de um container —
       deixa de ser o caminho principal.
  - **Custo que essa abordagem tem e a por-subshell não tinha:**
    `collector-docker` hoje é deliberadamente "burro" (só monta mounts/
    portas e repassa `"$@"` — toda validação de flag vive em
    `functions/menu.sh`, dentro do container). Isso obriga
    `collector-docker` a entender `-dl` especificamente no host, uma
    categoria de lógica nova ali — mudança de responsabilidade entre os
    dois scripts que vale documentar explicitamente quando implementar,
    não é só "mais uma flag".

  **Impacto: médio. Risco: médio-alto — toca `collector-docker` (script
  mais sensível a regressão silenciosa do projeto) e exige o fix de
  `busy_timeout` em `db_usage.sh` como pré-requisito, não como opcional.**

O que já está bem ordenado, confirmado na mesma auditoria (não revisitar):
`takeover_scan` roda antes de `vhost_check` de propósito (comentário
explícito em `domains_recon.sh` — vhost_check tira hosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois); `infra_cloud_provider_label` roda logo após `infra_data` por ser
zero-scan-novo sobre dado já coletado; `build_llm_prompt` roda antes de
`record_history` de propósito, documentado; a cadeia de dependência entre
flags em `functions/check_execution.sh` está completa, sem aresta
faltando.
