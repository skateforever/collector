# TODO — improvements (recon web, infra, dashboard)

Baseado em `autoar-vs-collector.md`. Escopo: só o que fortalece as três áreas já
existentes no collector — descoberta web, infraestrutura e o dashboard (web-report).
Fora de escopo de propósito: agente de IA autônomo, upload para nuvem (R2),
Postgres/multi-user/JWT, auditor de APK/IPA/ADB, integração com plataformas de bug
bounty, servidor MCP próprio, OpenTelemetry — tudo isso é plataforma nova, não reforço
do que já existe.

Ordenado do mais simples ao mais complexo. Cada item é uma etapa isolada, pensada pra
implementar e validar uma por vez (não é pra fazer tudo de uma vez).

---

## Etapa 0 — findings já existentes, mal aproveitados

### 0.1. Ligar o `scans/takeover.sh` que já existe mas nunca é chamado
`scans/takeover.sh` implementa `takeover_scan()` (detecção de subdomain takeover por
CNAME/provider conhecido + confirmação ativa, com níveis STRONG/MEDIUM/WEAK) — mas o
arquivo não está na lista de scanners carregados em `collector` (`for scan in
acunetix.sh nmap.sh nuclei.sh shodan.sh js_scans.sh`) e `takeover_scan` não é chamado
em nenhum lugar de `functions/domains_recon.sh`. É uma feature inteira, já escrita,
que está morta.
- Adicionar `takeover.sh` à lista de scanners sourced em `collector`.
- Chamar `takeover_scan` em `domains_recon.sh` depois que
  `domains_without_resolution.txt` existe (é o input dela), nos branches de recon
  completo e de recon-only.
- Decidir se entra como append simples em `domains_takeover.txt` (como já é) ou se
  ganha coluna própria em `recon_runs` (ver Etapa 2.1).
- **Esforço: baixo.** É ligar fiação existente, não escrever scanner novo.

### 0.2. Severidade do CNAME takeover não aparece nos findings da dashboard
Hoje `/targets/<domain>/<run_id>/findings` só faz parse de `nuclei_scan.result` +
`nuclei_web_fuzzing.result`. Depois de 0.1 estar ligado, `domains_takeover.txt` (STRONG
= praticamente certo, equivalente a "high"/"critical") não aparece em lugar nenhum da
dashboard a não ser num artifact kind cru. Adicionar como uma terceira fonte na rota
`findings()` do `app.py`, mapeando STRONG→high, MEDIUM→medium, WEAK→info.
- **Esforço: baixo.** Mesma rota já existe, é só mais um parser + merge na lista.

---

## Etapa 0.5 — ruleset de regex: secrets/params muito mais raso que o AutoAR

Hoje `support/runtime/patterns/secrets.txt` (27 linhas) + `params.txt` (46 linhas) —
73 linhas totais — são tudo que `scan_js_secrets`/`scan_js_params` (`scans/js_scans.sh`)
têm pra trabalhar. O AutoAR embute **16.722 linhas**: todo o ruleset do TruffleHog v3
(`trufflehog-v3.yaml`), mais `rules-stable.yaml` (6440 linhas), `risky-regexes.yaml`,
`pii-regexs.yaml` (dados PII, não só secret técnico) e `nuclei-generic.yaml`. O formato
de arquivo (`<label>|<ERE regex>`, lido por `scan_js_secrets`/`scan_js_params` via
`collector_secrets_patterns`/`collector_params_patterns` em `conf.d/operation.conf`) já
suporta receber muito mais linhas sem nenhuma mudança de código — é só volume e
curadoria de padrão, não uma reescrita de scanner.

### 0.5.1. Importar o ruleset público do TruffleHog (maior ganho, menor esforço)
TruffleHog v3 publica suas detector rules como dados abertos (não é código Go
embutido, é regex puro por detector). Escrever um script de conversão
(`support/runtime/scripts/import_trufflehog_rules.py` ou similar) que baixa/lê o
ruleset público e emite no formato `<label>|<ERE regex>` já esperado por
`secrets.txt`, filtrando pra ERE-compatível (sem lookahead/lookbehind, que `grep -E`
não suporta — PCRE-only patterns precisam ser descartados ou simplificados).
- Resultado entra como um arquivo **separado** (`secrets-trufflehog.txt`), não mesclado
  no `secrets.txt` manual — mantém o conjunto curado pequeno de alta-confiança
  separado do import de volume, e dá pra regenerar sem perder as adições manuais.
  `scan_js_secrets` passa a ler os dois arquivos via `collector_secrets_patterns`
  virando um array em vez de um path único (mudança pequena e localizada).
- **Esforço: baixo-médio.** O trabalho real é o filtro ERE-compatível e validar que
  nenhum padrão novo é patologicamente lento (catastrophic backtracking em `grep -E`
  é possível mesmo em ERE).

### 0.5.2. Padrões de PII (não só secret técnico)
AutoAR separa isso em `pii-regexs.yaml` — CPF/CNPJ (relevante pro público BR do
collector), CEP, telefone BR, cartão de crédito (padrão Luhn-shaped), e-mail já é
coberto indiretamente por `emails_recon`, mas não como "achado dentro de JS/arquivo
exposto". Criar `support/runtime/patterns/pii.txt` no mesmo formato, com foco inicial
em documentos BR (já que o collector parece ter base de uso nacional, a julgar pelos
domínios de teste no repo) + padrões internacionais básicos (SSN, cartão de crédito).
- Consumido pelo mesmo `scan_js_secrets` (ou uma função irmã `scan_js_pii`, se quiser
  severidade/rótulo diferente de "secret" na saída) sobre o mesmo corpus de JS já
  baixado — zero scanner novo, só mais um arquivo de patterns.
- **Esforço: baixo.** É curadoria de regex, puramente aditivo.

### 0.5.3. Risky regexes / nuclei-generic — padrões de risco além de secret/PII
`risky-regexes.yaml` e `nuclei-generic.yaml` no AutoAR cobrem sinais de risco mais
genéricos (stack traces expostos, debug mode ligado, mensagens de erro verbosas de
framework, paths internos revelados, etc.) — categoria que hoje não tem equivalente no
collector fora do que `webapp_exposure_scan` (ver Etapa 1.1) cobriria por path fixo.
- Criar `support/runtime/patterns/risky.txt`: padrões de **conteúdo de resposta**, não
  de path — ex. `Whoops\e[A-Za-z]*Error` (Laravel debug), `Traceback \(most recent call
  last\)` (stack trace Python), `Warning: mysql_` (erro PHP/MySQL verboso), `<title>Index
  of /</title>` (listagem de diretório exposta), `DEBUG = True` / `APP_DEBUG=true` em
  corpo de resposta.
- Esse scanner é diferente de `scan_js_secrets` (que só olha JS baixado) — precisa
  rodar contra o **corpo de resposta HTTP de cada URL viva**, não só arquivos `.js`.
  Nova função `webapp_risky_content_scan()`, reaproveitando o mesmo loop de requests
  que `webapp_alive`/`webapp_tech` já fazem (adicionar o grep ali é mais barato que
  abrir uma rodada de requests nova).
- **Esforço: médio.** Curadoria de regex é barata; o custo real é decidir onde no
  pipeline existente plugar o grep sem duplicar requests HTTP que já foram feitas.

### 0.5.4. Dashboard: achados de regex aparecem como sua própria categoria
Depois de 0.5.1-0.5.3, `webapp_js_secrets`/`webapp_js_params` (já existem como
`ARTIFACT_KINDS` no `app.py`) crescem de volume real pela primeira vez — vale separar
visualmente "secret de alta confiança" (curado manual) de "achado do import TruffleHog"
(volume, mais ruído) na própria tabela, e dar PII/risky-content suas próprias entradas
em `ARTIFACT_KINDS`/rotas, no mesmo padrão dos kinds que já existem.
- **Esforço: baixo.** Puramente trabalho de app.py + template, mesmo padrão dos kinds
  já cadastrados — nenhuma rota nova de verdade, só mais entradas no dict existente.

---

## Etapa 1 — reconhecimento web: lacunas pontuais e autocontidas

### 1.1. Exposição de artefatos sensíveis (Swagger/OpenAPI/GraphQL, `.git`, Docker)
AutoAR tem `internal/scanner/exposure/exposure.go` cobrindo isso. O collector já tem
`git_rebuild` (detecta `.git/config` exposto e faz dump) e já reconstrói OpenAPI a
partir de JS (`js_api_extractor.py`) — mas não tem uma varredura **direta** por paths
conhecidos de exposição: `/swagger.json`, `/swagger-ui/`, `/openapi.json`,
`/graphql` (introspection ligada), `/.env`, `/docker-compose.yml`, `/Dockerfile`,
`/.aws/credentials`, etc.
- Nova função `webapp_exposure_scan()` em `functions/webapp_discovery.sh` (ou arquivo
  novo `functions/webapp_exposure.sh`): lista fixa de paths sensíveis, uma requisição
  HTTP por path por host alive, grava `webapp_exposure.txt` (path | status | tamanho |
  evidência).
- GraphQL introspection: se `/graphql` responde 200 a uma query de introspecção básica,
  marcar como achado de alta severidade (introspection exposta facilita todo o resto).
- **Esforço: baixo-médio.** É um loop de curl contra uma wordlist fixa de paths, mesmo
  padrão que `robots_urls`/`vhost_probe` já usam.

### 1.2. Backup file discovery com múltiplas estratégias de nome
AutoAR gera variações de nome de backup (regular, sem pontos, sem vogais, reverso,
shuffle, mixed) a partir do nome do host/app. O collector hoje depende só de wordlists
estáticas passadas via `-ww`/`-s`. Adicionar um gerador de candidatos a partir do nome
do domínio/app (ex.: `app.tar.gz`, `app_old.zip`, `app-backup.sql`, `ppa.zip`) e
alimentar isso no `webapp_enum`/`dirsearch` como uma wordlist gerada dinamicamente.
- Script Python pequeno (mesma pasta de `support/runtime/scripts/`) que recebe o nome
  do domínio e emite as variações pro stdout; `webapp_enum.sh` concatena isso com a
  wordlist do usuário antes de rodar gobuster/dirsearch/ffuf.
- **Esforço: médio.** Lógica de geração de string é simples; o ponto de atenção é não
  disparar uma wordlist gigante contra todo host (limitar a geração a um conjunto
  pequeno e plausível, não produto cartesiano de tudo).

### 1.3. Reflection scanning dedicado (parâmetros refletidos, candidatos a XSS)
Hoje `scan_js_params`/`crawler_params` capturam parâmetros de URL/DOM, mas não testam
se um valor é refletido na resposta (sinal clássico de candidato a XSS antes de rodar
qualquer payload). Criar `webapp_reflection_scan()`: para cada URL com parâmetro
conhecido (saída de `webapp_consolidated.txt` + `crawler_params`), injeta um marcador
único inofensivo (ex. `c0llectorRFL123`) no parâmetro e verifica se ele volta cru no
HTML/JS da resposta.
- Grava `webapp_reflection_candidates.txt` (url | param | refletido-sem-encoding?).
- Não tenta explorar nem confirmar XSS de fato — só sinaliza candidato pra triagem
  manual (igual ao approach hoje pra JS secrets).
- **Esforço: médio.** Precisa de cuidado para não gerar falso-positivo (reflete mas é
  HTML-encoded corretamente = não é achado) e para limitar taxa de requests.

### 1.4. Fuzzing com bypass de 403 como modo dedicado
`webapp_enum` já roda gobuster/dirsearch/ffuf em paralelo, mas não tem um modo
específico pra quando o path existe e retorna 403 (bypass via headers tipo
`X-Forwarded-For: 127.0.0.1`, `X-Original-URL`, caminho com `..;/`, case-mangling).
Adicionar um pós-processamento: toda linha 403 encontrada por gobuster/dirsearch/ffuf
alimenta uma segunda rodada curta só com esse conjunto de bypass headers/paths.
- Grava `webapp_403_bypass.txt` (url original | técnica | status resultante).
- **Esforço: médio.** Lista de técnicas de bypass é conhecida e pequena (10-15 headers/
  variações de path); o trabalho real é no loop de re-teste e dedup.

---

## Etapa 2 — infraestrutura: dados que já existem e podem virar sinal melhor

### 2.1. Esquema do banco: granularidade por achado, não só contagem agregada
Hoje `recon_runs` só guarda contadores (`findings_critical`, `findings_high`, ...).
Não existe uma tabela `findings` com uma linha por achado (template, severidade, url,
run_id). Isso bloqueia qualquer filtro histórico tipo "esse CVE específico apareceu em
quais runs/domínios" ou "quando esse finding crítico apareceu por primeira vez".
- Nova tabela `findings(id, domain, run_id, source, template, severity, url, raw,
  first_seen_run_id, FK domain+run_id → recon_runs)`.
- `db_usage()` passa a inserir uma linha por finding (nuclei + takeover, uma vez que
  0.1/0.2 estejam prontos), além de manter os contadores agregados em `recon_runs`
  (não quebra o que já existe).
- Isso é pré-requisito de várias melhorias de dashboard na Etapa 3.
- **Esforço: médio.** Mudança de schema é simples (`CREATE TABLE IF NOT EXISTS`), o
  cuidado é popular isso de forma idempotente, igual ao padrão já usado pra
  `recon_runs` (INSERT OR REPLACE com comparação de conteúdo).

### 2.2. AS/Netblock enrichment mais explícito no relatório
`infra.sh` já coleta AS/BGP e netblocks (`infra_as.txt`, `infra_blocks.txt`), mas isso
não aparece resumido em lugar nenhum visível — só como artifact cru. Adicionar ao
`llm_prompt.sh`/`llm_json.sh` um resumo "este alvo está hospedado em: [lista de
AS/orgs], netblocks: [lista]" — informação que já existe em disco, só precisa ser
agregada no prompt/JSON que já é gerado.
- **Esforço: baixo.** É leitura + formatação de arquivos que já existem, sem scan novo.

### 2.3. Zero-day/CVE scanning por stack detectada
AutoAR decide quais checks de CVE rodar com base na stack detectada (`wp2shell` só
roda se detectou WordPress). O collector já tem `webapp_tech` (detecção de stack via
headers/httpx) — falta usar esse resultado para selecionar automaticamente templates
nuclei por tag/stack (ex.: se detectou WordPress, forçar `-tags wordpress` numa segunda
chamada nuclei; se detectou um CMS específico, idem).
- `nuclei_scan()` ganha uma segunda passada condicional: lê `webapp_tech.txt`, mapeia
  tecnologia → tag nuclei (wordpress, joomla, drupal, jira, confluence, gitlab...), e
  dispara `nuclei -tags <tag>` só nos hosts que detectaram aquela stack.
- **Esforço: médio.** O nuclei já suporta `-tags`; o trabalho é o mapeamento
  tech-detectada → tag, e decidir que subconjunto de hosts cada passada cobre.

### 2.4. S3 bucket scanner (enumeração por permutação + teste de acesso)
Lacuna real — collector não tem nada equivalente hoje. Dado um domínio/nome de app,
gerar permutações plausíveis de nome de bucket S3 (`<empresa>`, `<empresa>-backup`,
`<empresa>-prod`, `<empresa>-assets`, etc.) e testar acesso público via `aws s3 ls
s3://<nome> --no-sign-request` ou request HTTP direto ao endpoint S3 virtual-hosted.
- Novo `scans/s3_bucket_scan.sh`, alimentado pelo nome do domínio + variações comuns.
- Grava `s3_buckets_found.txt` (nome | região | acesso: público-leitura/público-escrita/
  privado-existe/não-existe).
- **Esforço: médio-alto.** Cuidado: gerar permutações demais custa tempo e pode soar
  como enumeração agressiva contra a infra da AWS — manter a lista de sufixos/prefixos
  pequena e configurável via `conf.d/functions.conf`.

### 2.5. Misconfiguration mapper para SaaS comuns (fingerprint HTTP)
AutoAR tem 100+ checks via `templates/services.json` (Slack, Jira, Atlassian etc.) —
essencialmente fingerprints de resposta HTTP pra serviços SaaS mal configurados
(workspace Slack aberto, instância Jira sem auth, etc.). O collector pode replicar o
padrão com um arquivo de fingerprints próprio, bem mais simples que criar um scanner
por serviço.
- `support/runtime/patterns/saas_fingerprints.json` (ou `.txt` simples: path | regex-de-
  resposta | serviço | severidade).
- Função `webapp_saas_misconfig_scan()` reaproveita o mesmo loop de requests de 1.1,
  só que contra esse fingerprint set em vez de lista fixa de paths sensíveis.
- **Esforço: médio-alto.** O scanner em si é simples; o trabalho real é curar o
  fingerprint set (comece pequeno: 10-15 serviços mais comuns, cresça depois).

---

## Etapa 3 — dashboard: do incremental ao estrutural

### 3.1. Página de findings consolidada por achado histórico (depende de 2.1)
Com a tabela `findings` da Etapa 2.1, criar `/findings` (sem domain/run_id na rota) —
visão cross-target: "todos os achados críticos/high de todos os domínios, mais
recentes primeiro", com filtro por severidade/domínio/fonte. Hoje só existe findings
por run isolado (`/targets/<domain>/<run_id>/findings`).
- **Esforço: baixo**, depois que 2.1 existe — é basicamente a mesma query/template de
  `findings()`, só sem o filtro de domain+run_id fixo.

### 3.2. Gráfico de tendência cross-target na home
`index.html` já tem KPIs agregados (soma de todos os targets) e `target.html` já tem
gráfico de tendência por domínio único (Chart.js, já carregado). Falta o gráfico
equivalente agregando todos os domínios na home — "total de findings críticos ao longo
do tempo, todos os alvos somados por data de run".
- Reusa exatamente a mesma infraestrutura de `chart` dict que `target_detail()` já
  monta, só trocando a query de "runs de um domínio" para "soma por `run_date` de todos
  os domínios".
- **Esforço: baixo.** Front-end já existe (Chart.js carregado em `base.html`), é só
  nova query + novo bloco no template.

### 3.3. Exportar relatório em PDF/HTML standalone por run
Hoje o único jeito de levar um resultado para fora do dashboard é copiar
`llm-prompt.txt`/`collector-report-<target>.json` manualmente. Adicionar uma rota
`/targets/<domain>/<run_id>/export` que gera um HTML standalone (sem dependência de
servidor rodando) com o resumo do run — KPIs, findings, lista de subdomínios —
pronto pra anexar num relatório de pentest.
- Reaproveita os templates Jinja já existentes, renderizados para um arquivo único
  (inline CSS, sem HTMX/Tailwind CDN) em vez de servidos via Flask.
- **Esforço: médio.** Trabalho é majoritariamente de template (versão "imprimível" dos
  templates existentes), não lógica nova de dados.

### 3.4. Busca global (subdomínio, URL, secret, IP) cross-target
Hoje toda busca é escopada a um artifact kind de um run específico (`?q=` em
`/targets/<domain>/<run_id>/<kind>`). Não existe um jeito de perguntar "em qual target/
run esse IP ou esse subdomínio apareceu" sem abrir run por run manualmente.
- Rota nova `/search?q=<termo>`: varre `recon_runs.report_dir` dos runs mais recentes
  por domínio (ou, melhor, a tabela `findings`/uma tabela de índice textual simples) e
  retorna onde o termo aparece.
- Opção simples (sem infra nova): grep sob demanda nos artifacts de texto do
  `report_dir` de cada "latest run" por domínio — lento em bases grandes, mas zero
  schema novo.
- Opção robusta: usar o FTS5 que o schema já habilita via `PRAGMA`
  (`support/runtime/schema/collector-results.sql` já comenta "FTS5 already shipped")
  mas nunca usa — criar uma tabela virtual FTS5 populada a partir dos artifacts de
  texto na ingestão.
- **Esforço: médio (grep on-demand) a alto (FTS5 indexado).** Comece pela versão grep
  on-demand; só migre pra FTS5 se a base de runs crescer o bastante pra doer.

### 3.5. Monitoramento contínuo nativo (daemon), não só diff por execução agendada
Hoje `diff_artifacts` + `notify` já avisam sobre mudança — mas só quando alguém
(cron/systemd externo) decide rodar o collector de novo. AutoAR tem um daemon que
monitora continuamente sem depender de agendador externo. Para o collector, isso
significa um modo `--watch` que, dentro do próprio container de `--report-up`, dispara
reconas periódicas (intervalo configurável) para os domínios já conhecidos em
`targets`, sem precisar que o operador reinvoque `collector-docker` a cada ciclo.
- Loop em bash dentro de `_collector_hold_for_dashboard` (ou uma função irmã nova):
  a cada N horas, para cada domínio em `targets`, dispara `domains_recon` de novo com
  os mesmos parâmetros do último run salvo (precisa persistir a linha de comando usada,
  não só o resultado — ver nota abaixo).
- Nota de pré-requisito: hoje `recon_runs` não guarda a linha de comando usada
  (`collector_command_line` existe só em memória, usado no lockfile). Persistir isso
  (nova coluna em `recon_runs` ou tabela `targets`) é o que torna esse watch-mode
  possível sem o operador reconfigurar nada.
- **Esforço: alto.** Não é só "rodar de novo" — precisa lidar com lock por target,
  overlap entre ciclos, e not spamming notify a cada ciclo sem mudança real (o que
  `diff_artifacts` já resolve, então reaproveita).

---

## Como usar este arquivo

Cada etapa é independente das outras dentro do mesmo número (ex.: 1.1 não depende de
1.2), mas a Etapa 3 depende em parte da 2.1 (schema de findings) e a 0.1/0.2 são
pré-requisito direto da 2.1 (mais fontes de achado pra popular a tabela nova). A Etapa
0.5 (regex) é independente de tudo o resto — só precisa que `scan_js_secrets`/
`scan_js_params` já existam, o que já é o caso hoje. Ordem sugerida de ataque:
**0.1 → 0.2 → 0.5.1 → 2.1 → (qualquer coisa da Etapa 0.5, 1 e 2 em paralelo) →
3.1/3.2 → o resto da Etapa 3 conforme a necessidade real aparecer**.

Ao implementar um item, marque aqui com `~~strikethrough~~ **done — <nota curta>**`,
no mesmo padrão já usado em `TODO.md`.
