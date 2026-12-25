# Plano de implementação — dois módulos de monitoramento DNS por domínio (-dh e -fs)

Plano para dois módulos novos do `collector`, pensados para rodar via cron contra **um domínio por invocação**, cobrindo em escala de um alvo o que a SecurityTrails e o Rapid7 FDNS entregam em escala global — ver [`docs/securitytrails-rapid7-pt-br.md`](securitytrails-rapid7-pt-br.md) para a comparação e os números de origem.

- **`-dh | --dns-history`** — o "SecurityTrails por domínio": histórico de hosts e registros DNS do alvo ao longo das execuções (first/last seen, mudança de valor, host que sumiu).
- **`-fs | --fdns-snapshot`** — o "Rapid7 FDNS por domínio": retrato datado de todos os FQDNs conhecidos daquele domínio (nome → RR), com detecção de wildcard e diff contra o retrato anterior.

Escopo: Fases 0–4 **implementadas** (`-dh`/`-fs` em `functions/dns_history.sh` e `functions/fdns_snapshot.sh`, tabelas do banco, flags, cron, docs, página do dashboard, tools MCP, sumário no llm-prompt e seed do recon pelo histórico).

## 1. Contexto e escopo

O que já existe no repo e vai ser reaproveitado, sem reinventar:

- `outputs/<domínio>/recon_YYYYMMDD/report/` já grava, por run, `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `domains_aliases.txt` (CNAME) e `domains_external_ipv4.txt` (`host<TAB>ip`) — é o retrato bruto do que os dois módulos vão passar a normalizar em série temporal.
- `functions/db_usage.sh` + `support/runtime/schema/collector-results.sql` já são o banco de resultados (SQLite, `targets`/`recon_runs`/`findings`/`assets`/`search_index`), e a tabela `assets` já usa o padrão first/last seen (`first_seen_run_id`/`last_seen_run_id`) sem coluna de status.
- `functions/diff.sh` (`diff_file`/`diff_locate_baseline`) já faz diff por artefato contra a execução anterior e dispara `notify`.
- `functions/utils.sh::dig_safe`, `massdns_resolvers_file`, `dns_wordlists` (conf.d/functions.conf) e o padrão de resolução de `organizing_subdomains()` (functions/files.sh) já existem.
- `collector_acquire_lock()` já garante flock por domínio — cron sobreposto a run manual sai com erro claro, não trava nem duplica.
- O shell do host precisa continuar bash 3.2-safe (sem `declare -A`/`mapfile` em `collector-docker`/`functions/menu.sh`).

O que os módulos **não** são: índice global, API de consulta, nem substituição do pipeline de recon. São dois coletores incrementais, um domínio por vez, com estado no banco de resultados.

## 2. Decisões de desenho

### 2.1 Onde o código mora

Os dois módulos ficam em `functions/` (`functions/dns_history.sh`, `functions/fdns_snapshot.sh`), **não** em `sources/`. Regra do contrato (SEQUENCE-DIAGRAM §10.3): `sources/*.sh` roda em subshell disparada por `subdomains_recon()` e uma função definida ali não sobrevive; módulo chamável de fora do pipeline de fontes pertence a `functions/`. Ambos entram na lista de sourcing do `collector` (o mesmo `for file in ...` das funções do núcleo).

### 2.2 Flags e validação

- Flags novas, registradas em `functions/menu.sh` (arrays `collector_options`, padrão da casa) e descritas em `functions/usage.sh`:
  - `-dh | --dns-history`
  - `-fs | --fdns-snapshot`
- Nenhuma das duas consome valor (`collector_option_takes_value` não muda).
- **Só com `-d | --domain`**: com `-u | --url` são rejeitadas em `check_parameter_conflicts()` (mesmo texto de erro do `-s | --subdomain-brute`). `-dl | --domain-list` fica de fora nesta entrega (o pedido é 1 domínio); pode entrar depois sem mudar o módulo — é só um loop no host, como o `-dl` já faz.
- Podem ser usadas juntas (`-dh -fs`): nessa ordem, o snapshot enriquece o universo e o histórico registra o resultado.
- **Independentes de `-r | --recon`**: rodam sozinhas (cron). Combinadas com `-r` rodam dentro do recon, logo após `joining_subdomains()` e antes de `dns_history_seed_recon()`/`organizing_subdomains()` — os nomes que enxergam hoje passam pela resolução/classificação do próprio run (§5, Fase 4).
- Novo estado em `functions/utils.sh::reset_vars`: `dnshistory_check`, `fdnssnapshot_check` (e `dnshistory_dir`/`fdnssnapshot_dir` se persistidos como globais, como `recon_dir`).

### 2.3 Diretório por execução

`outputs/<domínio>/history_YYYYMMDD/` e `outputs/<domínio>/fdns_YYYYMMDD/`, cada um com `log/`, `tmp/`, `report/` — mesma forma do `recon_YYYYMMDD`. Motivo de **não** reusar `recon_YYYYMMDD`: a execução de cron no mesmo dia colidiria com um recon manual (mesmo `run_id`), e o módulo misturaria artefatos no diretório de outra modalidade; `run_id` precisa ser único por `(domain, run_id)` no banco.

Impacto no código: `functions/check_structure.sh` hoje aborta quando não existe `report_dir` e `recon_check != yes` (§ "Basic Execution Check" em `functions/check_execution.sh`). Na Fase 0, o ramo dos módulos cria o próprio diretório e pula a exigência de estrutura do recon.

Efeito colateral resolvido na implementação: `diff_locate_baseline()` passou a excluir o run atual por `grep -Ev "[/_]${date_recon}/"` — casa tanto `recon_YYYYMMDD/`/`history_YYYYMMDD/` (que o padrão antigo `"/${date_recon}/"` não pegava, deixando o baseline ser o próprio arquivo de hoje) quanto um diretório só com a data. O artefato do módulo também leva a data no nome (`dns_history_YYYYMMDD.txt`).

### 2.4 Persistência e modelo de dados

Mesmo banco (`collector-results`), tabelas novas; `CREATE TABLE IF NOT EXISTS` no arquivo de schema é aplicado no próximo `db_usage()` (o arquivo é reaplicado a cada execução — tabelas novas entram sozinhas; colunas novas em tabela existente precisam do bloco `ALTER TABLE` que o `db_usage()` já tem).

Tabela de registro própria (`monitor_runs`), **separada de `recon_runs`**: um run de módulo não pode virar `latest_run` do dashboard nem sujar os contadores do recon (`latest_run` é uma view sobre `recon_runs`). FK para `targets(domain)` com `ON DELETE CASCADE`, e entrada explícita em `db_delete_domains()` (que hoje apaga tabela por tabela, não só confia no cascade). Os módulos fazem upsert do `targets` (insert or ignore) para satisfazer a FK.

```sql
CREATE TABLE IF NOT EXISTS monitor_runs (
    domain      TEXT NOT NULL COLLATE NOCASE,
    run_id      TEXT NOT NULL,          -- 'history_YYYYMMDD' | 'fdns_YYYYMMDD'
    module      TEXT NOT NULL,          -- 'dns-history' | 'fdns-snapshot'
    run_date    TEXT,
    started_at  TEXT,
    finished_at TEXT,
    status      TEXT,                   -- 'finished' | 'failed'
    counters    TEXT,                   -- JSON: hosts, resolved, records, wildcard...
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
```

### 2.5 Idempotência e concorrência

- `run_id` por dia (`history_YYYYMMDD` / `fdns_YYYYMMDD`): rodar duas vezes no mesmo dia **atualiza no lugar**, não cria linha nova. `first_seen_run_id` nunca regride; `last_seen_run_id` avança.
- "ativo" vs "desaparecido" é derivado na leitura (comparar `last_seen_run_id` com o último run do módulo para o domínio) — mesma filosofia da `assets`, sem coluna de status.
- Snapshot é imutável por execução: `DELETE` das linhas daquele `snapshot_run_id` + `INSERT` numa transação; se o módulo falhar no meio, o snapshot do dia fica ausente (não pela metade) e `monitor_runs.status = 'failed'`.
- Concorrência: `collector_acquire_lock` existente (por domínio) já cobre cron × manual.

## 3. Módulo 1 — `-dh | --dns-history`

### 3.1 Objetivo

Responder, para um domínio: *quais hosts já existiram; quando apareceram e quando sumiram; qual era o A/AAAA/CNAME de cada um na data X*. É o histórico de observação — começa vazio no primeiro run e cresce por execução.

### 3.2 Universo de nomes

Em ordem, união (dedupe, tudo escopado ao domínio):

1. Listas do recon mais recente, se existirem: `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `domains_thirdpart.txt` do último `outputs/<domínio>/recon_*`.
2. Todos os FQDNs já gravados no próprio módulo (`dns_history_hosts`).
3. Fallback quando não há nada (primeiro run sem recon): `domínio` e `www.domínio`.
4. *(Opcional, Fase 1.1)* semeadura por `crt.sh` (fonte sem chave, já usada pelo repo) — nomes históricos com `notBefore` do certificado como `first_seen_at` aproximado, marcando `source='ct'`. Não vem ligado por padrão: o módulo registra o que foi **observado**; o "passado anterior ao primeiro run" é uma decisão à parte.

### 3.3 Passos da execução

1. Garantir `targets` (upsert), abrir o banco, registrar `monitor_runs` (start).
2. Criar `outputs/<domínio>/history_YYYYMMDD/{log,tmp,report}` e apontar `tmp_dir`/`report_dir` para ele.
3. Montar a lista de candidatos (§3.2) em `${tmp_dir}/hosts.tmp`.
4. Resolver, com `dig_safe` (timeout 2 s, 1 tentativa), em lotes de 16 hosts em background (mesmo padrão do `organizing_subdomains`, centralizado em `dns_resolve_tsv`/`dns_apex_records_tsv` em `functions/utils.sh`): por host `A`, `AAAA`, `CNAME`; na zona (apex) `NS`, `MX`, `TXT`, `CAA`, `SOA`. O `massdns_resolvers_file` não é usado por esta entrega — a resolução é sempre por `dig_safe`.
5. Normalizar nome (minúsculo, sem ponto final) e filtrar pelo domínio (`^<domínio>$` ou `\.<domínio>$`).
6. Upsert nos dois níveis (`dns_history_hosts`, `dns_history_records`) dentro de transação: insert com first/last = run atual; conflito só avança `last_seen_run_id`/`last_seen_at` (e `value` novo = linha nova em `dns_history_records`, o valor antigo simplesmente deixa de ser tocado — o "sumiu" é derivado).
7. Escrever `report/dns_history_YYYYMMDD.txt` (TSV `fqdn<TAB>rrtype<TAB>value`), `report/dns_history_changes.txt` (novos / mudados / não-respondem hoje vs. último run do módulo) e `monitor_runs` (finish + counters).
8. `message "${domain}" finished` (e `failed` nos erros), como todo branch de `domains_recon()`.

### 3.4 Esquema

```sql
CREATE TABLE IF NOT EXISTS dns_history_hosts (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    source            TEXT,             -- 'observed' | 'recon' | 'ct'
    PRIMARY KEY (domain, fqdn)
);

CREATE TABLE IF NOT EXISTS dns_history_records (
    domain            TEXT NOT NULL COLLATE NOCASE,
    fqdn              TEXT NOT NULL COLLATE NOCASE,
    rrtype            TEXT NOT NULL,    -- A|AAAA|CNAME|NS|MX|TXT|CAA|SOA
    value             TEXT NOT NULL,
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    first_seen_at     TEXT NOT NULL,
    last_seen_at      TEXT NOT NULL,
    PRIMARY KEY (domain, fqdn, rrtype, value)
);
CREATE INDEX IF NOT EXISTS idx_dns_history_records_domain ON dns_history_records(domain, fqdn);
```

### 3.5 Dependências novas

Nenhuma binária nova (dig/host/massdns/sqlite3 já são exigidos), nenhuma chave de API, nenhum config novo em `conf.d/`. Custo de rede: uma resolução por candidato — dezenas a milhares de queries, na mesma ordem do que o `-s` já gera.

## 4. Módulo 2 — `-fs | --fdns-snapshot`

### 4.1 Objetivo

Responder: *quais são todos os FQDNs deste domínio hoje* — retrato datado, com todos os RR de cada nome, e o diff contra o retrato anterior. É a versão de um alvo do que o FDNS do Rapid7 é para o mundo.

### 4.2 Universo de nomes

União de: hosts do módulo 1 (inclui os do recon) ∪ FQDNs de snapshots anteriores ∪ nomes de `crt.sh` (histórico, sem chave) ∪ brute-force sobre `dns_wordlists` (mesma array do `-s | --subdomain-brute`, em conf.d/functions.conf; se vazia, o módulo avisa e segue só com o resto) ∪ `nsec-walk`/zone transfer quando o alvo permitir (os módulos `sources/nsec-walk.sh` e `sources/zonetransfer.sh` já existem — reaproveitar a lógica, não o wrapper de subshell).

### 4.3 Wildcard

Antes de enumerar: resolver 3 labels aleatórios (`<rand>.<domínio>`) com `dig_safe`. Se algum responder:
- montar o conjunto de IPs/CNAME do wildcard;
- toda linha resolvida cujo alvo estiver nesse conjunto é gravada com `wildcard=1`;
- o artefato principal (`fdns_snapshot.tsv`) exclui as linhas wildcard; o material bruto fica no TSV completo (`fdns_snapshot_all.tsv`).

Sem isso o snapshot é uma cópia do problema de qualidade do FDNS (parking/wildcard dominando o dataset).

### 4.4 Passos

1. Autodetecção de wildcard (§4.3).
2. Montar o universo (§4.2) em `${tmp_dir}/universe.tmp`, dedupe + `sort -u`, tudo escopado ao domínio.
3. Resolver: `dns_resolve_tsv` (`dig_safe` por host para `A`/`AAAA`/`CNAME`, lotes de 16) + `dns_apex_records_tsv` na zona (`NS`/`MX`/`TXT`/`CAA`/`SOA`) — os mesmos helpers do módulo 1; `massdns_resolvers_file` não é usado por esta entrega.
4. Marcar wildcard (§4.3) e escrever `report/fdns_snapshot.tsv`, `report/fdns_snapshot_all.tsv`, `report/fdns_snapshot_diff.txt` (novos/desaparecidos vs. snapshot anterior — `diff_file` ou comparação direta no banco).
5. Transação: `DELETE FROM fdns_snapshots WHERE snapshot_run_id = ...` + `INSERT` de tudo; `monitor_runs` finish + counters (`universe`, `resolved`, `wildcard_rows`).
6. `message "${domain}" finished`.

### 4.5 Esquema

```sql
CREATE TABLE IF NOT EXISTS fdns_snapshots (
    domain          TEXT NOT NULL COLLATE NOCASE,
    snapshot_run_id TEXT NOT NULL,      -- 'fdns_YYYYMMDD'
    fqdn            TEXT NOT NULL COLLATE NOCASE,
    rrtype          TEXT NOT NULL,
    value           TEXT NOT NULL,
    wildcard        INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (snapshot_run_id, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_fdns_snapshots_domain ON fdns_snapshots(domain, fqdn);
```

Retenção: manter tudo por padrão (o custo é MB, ver §7). Domínio grande (≥ 100 mil FQDNs) é o caso em que a retenção precisa de política — pergunta aberta (§8).

## 5. Fases, arquivos tocados e critério de aceite

### Fase 0 — fundação (sem lógica de módulo)

Arquivos: `functions/menu.sh` (2 flags), `functions/usage.sh`, `functions/utils.sh` (`reset_vars`), `functions/check_execution.sh` (regras de conflito/exigência), `functions/check_structure.sh` (ramo dos módulos criando `history_YYYYMMDD`/`fdns_YYYYMMDD`), `support/runtime/schema/collector-results.sql` (`monitor_runs` + 3 tabelas), `functions/db_usage.sh` (`db_delete_domains` apagando as 4 tabelas), `collector` (sourcing de `functions/dns_history.sh` e `functions/fdns_snapshot.sh`).

Aceite: `collector -d x -dh` e `-d x -fs` aceitos e roteados; `-u x -dh` rejeitado com mensagem; `-dh -fs` aceito; banco existente ganha as tabelas no próximo `db_usage()` sem perder dados; `db_delete_domains` não deixa linha órfã; `bash -n` em todo `.sh` tocado.

### Fase 1 — módulo 1 (`-dh`)

Arquivos: `functions/dns_history.sh` + branch standalone em `functions/domains_recon.sh` (mesmo formato dos "Only web app X" já existentes) + `functions/diff.sh` se a exclusão de baseline precisar de ajuste (preferência: data no nome do artefato, §2.3).

Aceite: primeiro run sem recon prévio funciona (fallback apex/www); segundo run no mesmo dia não duplica linha nem regride `first_seen`; run no dia seguinte avança `last_seen`; host removido do DNS aparece em `dns_history_changes.txt` como "não responde hoje" e é derivável como inativo na consulta; `-dh` sem Docker é barrado pelo `check_container()` que já existe.

### Fase 2 — módulo 2 (`-fs`) + combinação com `-r`

Arquivos: `functions/fdns_snapshot.sh`, branch standalone + branch combinado `-r -dh/-fs` em `functions/domains_recon.sh`, `functions/check_execution.sh` (ordem/dependência).

Aceite: snapshot com universo vindo de histórico + CT + wordlist; wildcard detectado em domínio de teste com wildcard real (linhas marcadas, `fdns_snapshot.tsv` sem elas); diff contra o snapshot anterior lista novos/desaparecidos; reexecução no mesmo dia substitui o snapshot em transação; `-r -fs` roda dentro do recon (após `joining_subdomains`, antes de `organizing_subdomains`) e alimenta `domains_found.txt`.

### Fase 3 — cron e documentação

Arquivos: `README.md` (tabela de flags + `-dd` + link para este doc), `docs/collector_how_works_{pt-br,en-us}.md` (árvore, lista de módulos carregados, parágrafo do banco, §5.9 tabelas B e C), `docs/index.html`; par PT/EN sempre espelhado, HTML regerado com `docs/tools/md_to_html.py`. O fluxo dos módulos fica documentado aqui (§3/§4) e no manual §5.9 — `SEQUENCE-DIAGRAM` não foi estendido (segue como referência do contrato de dados compartilhado, §10).

Aceite: doc gerada IN SYNC com o md (replay do conversor byte a byte), flags presentes em `menu.sh`, `usage.sh`, README e manual.

### Fase 4 — dentro do collector

Implementado:

- **Dashboard** (`support/web-report/app.py` + `templates/monitor.html`): página `/targets/<domain>/monitor` com os runs de módulo (status/contadores/links de artefato), histórico de hosts com filtro `all|active|gone` + busca e paginação, histórico de registros do host selecionado e os snapshots FDNS (por data, com/sem wildcard, filtro por fqdn). Link "DNS monitor (-dh/-fs)" na página do target. Artefatos dos módulos servidos por `/targets/<domain>/monitor/<run_id>/<kind>` via `MONITOR_ARTIFACT_KINDS` (whitelist própria; `run_id` validado por regex e o `kind` tem que casar com o módulo do run).
- **MCP** (`support/mcp/collector-mcp.py` + `support/mcp/MCP.md`): `list_monitor_runs`, `get_dns_history` (status all/active/gone, `since` run_id ou `YYYYMMDD`, `q`, e registros quando `host` é passado), `list_fdns_snapshots`, `get_fdns_snapshot` (último por default, `include_wildcard`), `list_monitor_artifact_kinds`, `get_monitor_artifact`. `MONITOR_ARTIFACT_KINDS` espelhado (duplicação por design, sem import compartilhado). As consultas aos módulos toleram banco antigo sem as tabelas (leem como vazio).
- **LLM / busca**: rodando combinado com `-r`, os módulos também copiam `dns_history_changes.txt` / `fdns_snapshot_diff.txt` para o `report_dir` do run; os dois entraram na lista de artefatos do `llm_prompt.sh` (aparecem no `llm-prompt.txt` e no índice) e no `search_index` FTS5 (via `ingest_search_index`, que indexa todo `*.txt` do `report_dir`).
- **Recon alimentado pelo histórico**: no modo combinado `-r -dh/-fs`, os módulos rodam no branch `-r` logo após `joining_subdomains()` (snapshot primeiro, histórico depois) e antes de `dns_history_seed_recon()`/`organizing_subdomains()`, então os nomes que descobriram hoje (histórico + CT/NSEC/wordlist) entram no `domains_found.txt` e passam por resolução/infra/takeover/vhost/webapp no mesmo run. `dns_history_seed_recon()` (em `functions/dns_history.sh`) mescla os hosts de `dns_history_hosts` + `fdns_snapshots` (wildcard=0) do domínio em `domains_found.txt` — os candidatos históricos passam pelas etapas normais de resolução/classificação. No-op quando o banco/tabelas ainda não existem.

## 6. Execução via cron

```cron
# snapshot: mais pesado (wordlist/CT) — roda primeiro
10 3 * * * cd /caminho/collector && ./collector-docker -d alvo.com.br -fs >> /var/log/collector-fs.log 2>&1
# histórico: leve — herda os nomes que o snapshot achou no mesmo dia
0 6 * * *  cd /caminho/collector && ./collector-docker -d alvo.com.br -dh >> /var/log/collector-dh.log 2>&1
```

- Uma chamada `-dh -fs` cobre os dois na ordem certa, se preferir um job só.
- `collector-docker -d` já roda o container com os volumes; sem `--report-up`/`--mcp-up` é attached + `--rm`, então o cron espera e sai com o exit code do `collector`. Log adicional: `outputs/<domínio>/{history,fdns}_YYYYMMDD/log/*.log`.
- Sem prompt, sem entrada interativa. Concorrência com run manual: `flock` por domínio, segundo processo sai com erro explícito (exit 1) — aparece no log do cron, não corrompe estado.
- Notificação de mudança: o `notify` (conf.d/functions.conf / `notify_options`) já é usado pelos diffs; o módulo pode chamar no caminho de `diff` na Fase 1/2 — opcional, não bloqueia a entrega.

## 7. Armazenamento e custo (1 domínio, ordem de grandeza)

| | 1.000 hosts | 10.000 hosts | 100.000 hosts |
|---|---|---|---|
| `-dh` estado (4 RR por host, ~120 B/linha) | 0,48 MB | 4,8 MB | 48 MB |
| `-dh` SCD2 1 ano, 100 runs, 5% churn | 2,9 MB | 29 MB | 290 MB |
| `-fs` 1 snapshot (2,5 RR/nome) | 0,30 MB | 3 MB | 30 MB |
| `-fs` 365 snapshots/ano | 110 MB | 1,1 GB | 11 GB |

O número que decide é a tabela `fdns_snapshots` para domínio grande: 11 GB/ano a 100 mil FQDNs com retrato diário. Para os alvos típicos de pentest (dezenas a milhares de hosts), o ano inteiro cabe em centenas de MB. Contraste: um snapshot do FDNS global tem 241 GB.

## 8. Riscos, limites e perguntas abertas

1. **Nomes das flags** — proposta `-dh|--dns-history` e `-fs|--fdns-snapshot`; confirmar antes de codar (as letras não colidem com as 27 opções registradas em `functions/menu.sh`).
2. **Cobertura** — os dois módulos só enxergam o que foi observado/enumerado. Histórico anterior ao primeiro run só existe com a semeadura por CT (§3.2.4), e ainda assim aproximado (`notBefore`, não `first_seen` real). Churn entre execuções é invisível: rodar 1×/mês dá resolução mensal.
3. **Snapshot de domínio grande** — 11 GB/ano a 100k nomes com retrato diário. Decidir na Fase 2: retenção (ex.: manter N diários + 1 por semana) ou frequência menor para domínios acima de um limiar.
4. **Wordlist vazia** — `dns_wordlists` é `()` por padrão em conf.d/functions.conf. Com ela vazia o `-fs` roda só com histórico + CT; decidir se deve avisar (proposto: imprimir aviso) ou falhar.
5. **Carga DNS em cron** — resolução de milhares de nomes/dia contra os autoritativos do alvo. O paralelismo é o mesmo do pipeline atual (lotes de 16 + massdns); sem rate-limit novo. Se o alvo tiver proteção, o cron diário vira ruído visível — decisão de engajamento, não de código.
6. **`-r -dh/-fs` combinado** — ordem definida na Fase 4: os módulos rodam após `joining_subdomains()` (antes do seed e de `organizing_subdomains()`), então os nomes descobertos por eles hoje entram no `domains_found.txt` e percorrem resolução/infra/takeover/vhost/webapp no mesmo run; `diff_artifacts`/`db_usage` continuam no fecho do recon.
7. **`-dl` com os módulos** — fora do escopo (1 domínio por invocação). Depois, é loop no host, sem mudança nos módulos.
8. **`diff_locate_baseline`** — exclusão de baseline era por `/YYYYMMDD/`, que não casava com `history_YYYYMMDD/`/`recon_YYYYMMDD/` (§2.3). Resolvido na implementação: a exclusão agora é `[/_]YYYYMMDD/` (e o artefato do módulo também leva a data no nome).
