# collector — arquitetura, diagramas de sequência & guia de integração

Este documento tem dois objetivos:

1. **Explicar como o collector executa** — o pipeline que um alvo percorre,
   quais processos conversam entre si através da fronteira host/container, e
   a sequência completa de chamadas desde `collector-docker -d <alvo>` até o
   dashboard/servidor MCP servindo os resultados.
2. **Explicar como estender o collector** — as estruturas de dados e
   contratos de chamada que uma nova fonte OSINT, scanner, ou consumidor de
   saída precisa seguir para ser integrado corretamente, com um diagrama de
   sequência próprio para cada ponto de integração.

Tudo aqui é derivado diretamente do código (`collector`, `functions/*.sh`,
`sources/*.sh`, `scans/*.sh`, `conf.d/*.conf`, `support/web-report/app.py`,
`support/mcp/collector-mcp.py`), não dos exemplos de uso do README. Uma
versão para abrir no navegador, com os mesmos diagramas, está em
[`sequence-diagram-pt-br.html`](sequence-diagram-pt-br.html). Existe um
espelho em inglês de ambos os arquivos em
[`SEQUENCE-DIAGRAM-en-us.md`](SEQUENCE-DIAGRAM-en-us.md) /
[`sequence-diagram-en-us.html`](sequence-diagram-en-us.html).

## Sumário

**Parte A — Usando o collector**
- [1. O que é](#1-o-que-é)
- [2. Pontos de integração (nível de sistema)](#2-pontos-de-integração-nível-de-sistema)
- [3. Objetivos do alvo (o pipeline de recon)](#3-objetivos-do-alvo-o-pipeline-de-recon)
- [4. Sequência de execução ponta a ponta](#4-sequência-de-execução-ponta-a-ponta)
- [5. Consumo pós-execução (leituras do dashboard & MCP)](#5-consumo-pós-execução-leituras-do-dashboard--mcp)
- [6. Ciclo de vida dos serviços & shutdown](#6-ciclo-de-vida-dos-serviços--shutdown)
- [7. Modos domain-list e URL-only](#7-modos-domain-list-e-url-only)
- [8. Layout de saída](#8-layout-de-saída)

**Parte B — Integrando uma nova ferramenta**
- [9. Visão geral dos pontos de extensão](#9-visão-geral-dos-pontos-de-extensão)
- [10. Estruturas de dados que toda integração toca](#10-estruturas-de-dados-que-toda-integração-toca)
- [11. Integrando uma fonte OSINT (sources/*.sh)](#11-integrando-uma-fonte-osint-sourcessh)
- [12. Integrando um scanner (scans/*.sh)](#12-integrando-um-scanner-scanssh)
- [13. Expondo um novo artefato no dashboard/MCP](#13-expondo-um-novo-artefato-no-dashboardmcp)
- [14. Adicionando uma seção de config ou segredo](#14-adicionando-uma-seção-de-config-ou-segredo)
- [15. Fluxo completo combinado — uma nova ferramenta do source ao dashboard](#15-fluxo-completo-combinado--uma-nova-ferramenta-do-source-ao-dashboard)

---

# Parte A — Usando o collector

## 1. O que é

`collector` é um orquestrador em Bash, executado exclusivamente dentro do
Docker, que automatiza recon para pentest/bug bounty: descoberta de
subdomínios em mais de 60 fontes OSINT, mapeamento de DNS/infra, descoberta e
enumeração de aplicações web, extração de JS/parâmetros, varredura de
vulnerabilidades (nmap/nuclei/shodan), e OSINT de e-mails. A saída de cada
execução é gravada em `outputs/<domínio>/recon_<data>/` e inserida (upsert)
em um banco SQLite compartilhado (`support/database/collector-results`).
Dois serviços podem ser erguidos sobre esse estado: um dashboard Flask+HTMX
e um servidor MCP — nenhum dos dois dispara um scan. O servidor MCP é
somente-leitura; o dashboard abre o SQLite com `mode=ro` em todo caminho de
leitura, e sua única escrita é o delete explícito de domínio
(`POST /targets/delete`, ou `-dd|--delete-domains` na CLI), que remove as
linhas daquele domínio de todas as tabelas. `db_usage()`, dentro do fluxo de
recon, é o único escritor durante uma execução.

## 2. Pontos de integração (nível de sistema)

```mermaid
flowchart TB
    subgraph HostMachine["Máquina host"]
        CD["collector-docker (wrapper)<br/>+ cron / systemd timer"]
        OUT[("outputs/ bind mount")]
        DBVOL[("support/database/ bind mount")]
        MCPRUN[("support/mcp/run/ bind mount")]
        ClientApp["Cliente MCP<br/>Claude Desktop / Claude Code"]
    end

    subgraph Container["Container Docker (collector:latest)"]
        Entry["entrypoint collector<br/>(PID 1)"]
        Conf["conf.d/*.conf"]
        Func["functions/*.sh<br/>(orquestrador)"]
        Scans["scans/*.sh<br/>nmap · nuclei · shodan · acunetix"]
        Sources["sources/*.sh<br/>60+ integrações OSINT"]
        Gunicorn["web-report app.py<br/>sob gunicorn"]
        MCPsrv["collector-mcp.py"]
    end

    subgraph External["Serviços externos"]
        OSINT["APIs OSINT / recon<br/>crt.sh, shodan, censys, virustotal,<br/>github, securitytrails, ..."]
        VulnFeeds["Feeds de scanner<br/>templates nuclei, acunetix, shodan"]
        Notify["webhooks notify<br/>Discord / Slack / Telegram / Teams / Signal"]
        CF["Cloudflare quick tunnel<br/>(opt-in)"]
    end

    CD -- "docker run / exec, monta volumes" --> Entry
    Entry --> Conf
    Entry --> Func
    Func --> Scans
    Func --> Sources
    Sources <-- "HTTPS, chaves de API de<br/>apis-recon.conf / apis-emails.conf" --> OSINT
    Scans <-- "HTTPS" --> VulnFeeds
    Func -- "grava report/ + log/" --> OUT
    Func -- "upsert (idempotente por run_id)" --> DBVOL
    Func -- "início/fim da execução" --> Notify
    Func -. "spawn em background" .-> Gunicorn
    Func -. "spawn em background" .-> MCPsrv
    Gunicorn -- "SELECT latest_run<br/>lê artefatos" --> OUT
    Gunicorn -- "SELECT latest_run" --> DBVOL
    Gunicorn -. "opcional, expõe :8000" .-> CF
    MCPsrv -- "leitura, path traduzido<br/>container → host" --> OUT
    MCPsrv -- "leitura" --> DBVOL
    MCPsrv -- "pidfile/logfile" --> MCPRUN
    ClientApp -- "MCP via stdio ou<br/>streamable-HTTP :8010" --> MCPsrv
    CF -. "URL pública https://*.trycloudflare.com" .-> Internet[("Internet")]
```

Pontos-chave que este diagrama deixa concretos:

- **Os scripts são montados read-only a partir do host** (`collector`,
  `functions/`, `scans/`, `sources/`, `support/runtime/`, `conf.d/`) —
  mudanças de código ficam disponíveis ao vivo sem reconstruir a imagem; só
  binários/pacotes exigem rebuild.
- **O banco SQLite e `outputs/` são o único estado compartilhado** entre o
  fluxo de recon, o dashboard e o servidor MCP. Nada mais os sincroniza.
- **O servidor MCP roda no host**, não dentro do container — ele precisa
  reescrever todo `report_dir` que lê do banco (um path do lado do container,
  como `/opt/collector/outputs/<domínio>/<run>/report`) para o `OUTPUT_DIR`
  do lado do host antes de tocar o filesystem. O dashboard não precisa disso
  porque roda dentro do mesmo container onde os paths foram escritos.
- **Notify e o túnel Cloudflare são opt-in, fire-and-forget**: um webhook ou
  túnel que falha nunca derruba a execução.

## 3. Objetivos do alvo (o pipeline de recon)

Para um único alvo, este é o pipeline que o collector tenta levar até o
final — a saída de cada etapa alimenta a próxima:

```mermaid
flowchart LR
    D["Domínio"] --> SE["Enumeração de subdomínios<br/>60+ fontes + bruteforce"]
    SE --> RES["Resolução DNS<br/>+ vivacidade"]
    RES --> INF["Mapeamento de infra<br/>ASN / CIDR / PTR sweep"]
    INF --> TAKEOVER["Scan de takeover<br/>cadeia CNAME + fingerprint de provedor"]
    TAKEOVER --> WD["Descoberta de webapp<br/>probe HTTP + validação de vhost"]
    WD --> TECH["Fingerprint de tecnologia"]
    TECH --> ENUM["Enumeração<br/>dirsearch / gobuster + robots / sitemap"]
    ENUM --> CRAWL["Crawling<br/>segredos/params de JS + spider"]
    CRAWL --> SCAN["Varredura de vulnerabilidades<br/>nmap / nuclei / shodan"]
    SCAN --> MAIL["OSINT de e-mail"]
    MAIL --> DIFF["Diff vs. execução anterior"]
    DIFF --> LLM["Pacote LLM<br/>prompt + json"]
    LLM --> HIST["Histórico persistido<br/>CSV + SQLite"]
    HIST --> DELIV["Entrega<br/>Dashboard / MCP / Notify"]
```

Duas coisas fazem disso um loop, não um script de passo único:
`diff_artifacts()`/`diff_domains()` comparam todo artefato contra a execução
`recon_*` anterior daquele domínio (alimentando `*_diff.txt` e o canal de
notificação só com o que é novo), e as etapas de infra/vhost realimentam
hosts recém-descobertos de volta para a resolução DNS dentro da mesma
execução (hits do ASN/PTR sweep e hits confirmados de vhost_probe são
reresolvidos e mesclados em `domains_found.txt`/`domains_alive.txt` antes das
etapas de webapp rodarem).

Com `-dh|--dns-history` e/ou `-fs|--fdns-snapshot`, os módulos de
monitoramento DNS entram no pipeline logo **após** `joining_subdomains()` e
antes de `diff_domains()`/`organizing_subdomains()`: `fdns_snapshot_run()`
primeiro, `dns_history_run()` depois, e `dns_history_seed_recon()` mesclando
o que os dois conhecem em `domains_found.txt`, para que esses nomes passem
pela resolução, infra, takeover, vhost e webapp do mesmo run (§4.1). Sem
`-r`, os mesmos módulos rodam sozinhos (modo cron) e gravam em
`outputs/<domain>/{history,fdns}_YYYYMMDD/` e nas tabelas próprias — nunca
viram `latest_run` do dashboard.

## 4. Sequência de execução ponta a ponta

Uma execução única de
`collector-docker -d target.com --recon --webapp-discovery --report-up --mcp-up`,
do comando do operador até os dois serviços estarem no ar e anunciados.

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operador
    participant Host as collector-docker (host)
    participant Ctr as collector (container, PID 1)
    participant Cfg as conf.d/*.conf
    participant Orc as functions/*.sh (orquestrador)
    participant Src as sources/*.sh (60+ OSINT)
    participant Scn as scans/*.sh
    participant FS as outputs/&lt;domínio&gt;/ (filesystem)
    participant DB as SQLite (collector-results)
    participant Ntf as webhooks notify
    participant Dash as web-report (gunicorn)
    participant MCP as collector-mcp.py

    Op->>Host: collector-docker -d target.com --recon --webapp-discovery --report-up --mcp-up
    Host->>Ctr: docker run (injeta volumes + porta, resolve config)
    activate Ctr
    Ctr->>Cfg: source operation.conf, functions.conf,<br/>apis-recon.conf / apis-emails.conf (ou fallback .example)
    Ctr->>Orc: source functions/*.sh, scans/*.sh
    Ctr->>Ctr: check_binaries, check_execution, check_directory_permission
    Ctr->>Orc: menu() despacha para domains_recon()

    rect rgba(100,120,200,0.12)
    Note over Orc,Src: Fase 1 — início & descoberta de subdomínios
    Orc->>Ntf: message(start) → webhook
    Orc->>Orc: create_directory_structure, check_parameter_dependency
    Orc->>Src: subdomains_recon() carrega 60+ scripts
    loop toda fonte OSINT (crt.sh, shodan, censys, virustotal, github, securitytrails, ...)
        Src->>Src: consulta API externa com chave de apis-recon.conf (seguro em branco)
    end
    Src->>FS: anexa hits → domains_found.txt / tmp/*.tmp
    Orc->>Orc: joining_subdomains, diff_domains, organizing_subdomains
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,FS: Fase 2 — mapeamento de infra, scan de porta/IP, descoberta de webapp
    Orc->>Orc: infra_data() → infra_ipv4.txt / infra_as.txt
    Orc->>Scn: takeover_scan() sobre domains_without_resolution.txt
    Scn->>FS: domains_takeover.txt (STRONG/MEDIUM/WEAK)
    Orc->>Src: asn-sweep.sh + ptr-sweep.sh sobre infra_ipv4.txt
    Src->>FS: novos hosts mesclados de volta em domains_found.txt (reresolvidos)
    Orc->>Scn: nmap_scan() / shodan_scan()
    Scn->>FS: scan/nmap/*, scan/shodan/*
    Orc->>Orc: webapp_alive() probe HTTP(S) sobre domains_alive.txt
    Orc->>Orc: vhost-check.sh / vhost-probe.sh<br/>(grava /etc/hosts, hits confirmados mesclados de volta)
    Orc->>FS: build_consolidated_urls → webapp_consolidated.txt
    Orc->>Orc: webapp_tech() fingerprinting
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,Scn: Fase 3 — e-mails, crawling & varredura de vulnerabilidades
    Orc->>Src: emails_recon()
    Orc->>Orc: crawler_js / crawler_params / spider.sh
    Orc->>FS: webapp_js_secrets.txt, webapp_js_params.txt
    Orc->>Scn: nuclei_scan() (quando --webapp-scan)
    Scn->>FS: scan/nuclei/nuclei_scan.result
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,DB: Fase 4 — diff, pacote LLM & persistência
    Orc->>FS: diff_artifacts() vs. execução recon_* anterior deste domínio
    Orc->>FS: build_llm_prompt() / build_llm_json() → llm-prompt.txt
    Orc->>FS: record_history() → &lt;domínio&gt;_history.csv
    Orc->>DB: db_usage() faz upsert em targets/recon_runs (idempotente por run_id)
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,MCP: Fase 5 — entrega dos serviços
    Orc->>Dash: start_web_report() inicia gunicorn (background)
    activate Dash
    Dash-->>Orc: pidfile confirmado vivo → "dashboard está no ar"
    opt cloudflare_tunnel = yes
        Dash->>Dash: start_cloudflare_tunnel() → https://*.trycloudflare.com
    end
    Orc->>MCP: start_mcp_server() inicia collector-mcp.py (background)
    activate MCP
    MCP-->>Orc: pidfile confirmado vivo → "servidor MCP está no ar"
    Orc->>Ntf: message(finished) → webhook
    end

    Ctr->>Ctr: _collector_hold_for_dashboard / _collector_hold_for_mcp_server<br/>(sonda pidfiles, mantém PID 1 vivo para o namespace sobreviver)
    deactivate Ctr
```

Note que as duas chamadas `start_*` acontecem **antes** de
`message(finished)`, e o próprio `message()` imprime sua linha final
imediatamente em vez de postergá-la — ambas são correções deliberadas já no
código atual: postergar a linha "finished!" significava que ela só aparecia
quando o container (e seu hold de dashboard, possivelmente de horas)
parasse.

`takeover_scan()` roda deliberadamente **antes** do sweep ASN/PTR e antes de
`vhost_check`/`vhost_probe`: `vhost_check` remove vhosts confirmados de
`domains_without_resolution.txt` (o próprio input do takeover), o que
esconderia esses hosts do takeover inteiramente se ele rodasse depois.

### 4.1 Monitoramento DNS contínuo (`-dh` / `-fs`)

Os dois módulos são **por domínio** (1 domínio por invocação, pensados para
cron) e independentes do recon — as mesmas funções rodam sozinhas ou
combinadas com `-r|--recon`, gravando em diretórios próprios e em tabelas
próprias (nunca em `recon_runs`).

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operador / cron
    participant Orc as domains_recon.sh
    participant DNS as DNS autoritativo / crt.sh
    participant DB as SQLite (collector-results)
    participant FS as outputs/&lt;domínio&gt;/

    alt standalone (só -dh / -fs, sem -r)
        Op->>Orc: collector -d example.com -dh / -fs
        Orc->>FS: create_directory_structure → {fdns,history}_YYYYMMDD/
    else combinado com -r (dentro do recon)
        Op->>Orc: collector -d example.com -r -dh -fs
        Orc->>Orc: subdomains_recon() → joining_subdomains() → domains_found.txt
    end
    opt -fs|--fdns-snapshot (sempre antes do -dh)
        Orc->>DNS: probe de wildcard (labels aleatórios A/AAAA/CNAME)
        Orc->>DNS: crt.sh + NSEC walk/AXFR + resolução do universo
        Orc->>FS: fdns_snapshot.tsv · fdns_snapshot_all.tsv · fdns_snapshot_diff.txt
        Orc->>DB: tx: monitor_runs (fdns_YYYYMMDD) + fdns_snapshots (substitui o snapshot do dia)
    end
    opt -dh|--dns-history
        Orc->>DNS: resolve A/AAAA/CNAME de cada nome conhecido + registros de apex
        Orc->>FS: dns_history_YYYYMMDD.txt · dns_history_changes.txt
        Orc->>DB: tx: monitor_runs (history_YYYYMMDD) + dns_history_hosts + dns_history_records
    end
    opt combinado com -r
        Orc->>DB: dns_history_seed_recon() lê dns_history_hosts + fdns_snapshots (wildcard=0)
        Orc->>Orc: hosts mesclados em domains_found.txt antes de diff_domains()/organizing_subdomains()
    end
    Orc-->>Op: Monitor Summary (standalone) / Run Summary (recon)
```

- **Idempotente por dia:** `run_id` é `history_YYYYMMDD`/`fdns_YYYYMMDD`; repetir no mesmo dia atualiza no lugar (`first_seen_run_id` nunca regride, `last_seen_run_id` avança; o snapshot do dia é substituído dentro de uma transação).
- **Ativo/desaparecido é derivado, não armazenado:** compara-se o último `run_id` do módulo com `first_seen_run_id`/`last_seen_run_id` — mesma filosofia de `assets`.
- **Ordem no combinado:** `-fs` antes de `-dh` (o universo do snapshot alimenta o histórico), ambos antes do seed e de `organizing_subdomains()` — ver §3.
- **Nunca passam pelo CSV do `db_usage()`:** cada módulo faz as suas próprias transações contra o schema (§10.5).

## 5. Consumo pós-execução (leituras do dashboard & MCP)

Depois que uma execução grava no banco e em `outputs/`, os dois serviços
respondem consultas de forma independente — nenhum dos dois chama de volta
para o fluxo de recon. O dashboard também apaga um domínio por confirmação
explícita do operador (`POST /targets/delete`, mesmo efeito de
`-dd|--delete-domains`; ver §5 no manual de uso) — esse é seu único caminho
de escrita, faz commit da exclusão no banco antes de remover
`outputs/<domain>/`, e nenhum caminho de leitura escreve.

Cada target também tem a página `/targets/<domain>/monitor`, que lê as
tabelas dos módulos (`monitor_runs`, `dns_history_hosts`,
`dns_history_records`, `fdns_snapshots`): runs de módulo com
status/contadores, histórico de hosts com filtro `all|active|gone` + busca,
registros por host e snapshots FDNS por data (com opção de incluir
wildcard). No MCP, seis tools expõem os mesmos dados (`list_monitor_runs`,
`get_dns_history`, `list_fdns_snapshots`, `get_fdns_snapshot`,
`list_monitor_artifact_kinds`, `get_monitor_artifact`), e os artefatos saem
por `/targets/<domain>/monitor/<run_id>/<kind>` via `MONITOR_ARTIFACT_KINDS`
(whitelist própria espelhada em `app.py`/`collector-mcp.py` — §10.6).

```mermaid
sequenceDiagram
    autonumber
    actor User as Analista (navegador)
    actor Agent as Cliente MCP (Claude Desktop/Code)
    participant Dash as web-report (gunicorn :8001→:8000)
    participant MCP as collector-mcp.py (stdio / HTTP :8010)
    participant DB as SQLite (collector-results)
    participant FS as outputs/ (montado do host)

    User->>Dash: GET /target/&lt;domínio&gt;
    Dash->>DB: SELECT latest_run / recon_runs
    Dash->>FS: lê artefatos de report whitelistados
    Dash-->>User: fragmento HTMX (findings, diffs, screenshots)

    Agent->>MCP: chamada de tool, ex. get_findings(domínio)
    MCP->>DB: SELECT report_dir, run_id
    MCP->>MCP: safe_report_path(): reescreve prefixo output_dir<br/>do lado do container → OUTPUT_DIR do lado do host
    MCP->>FS: lê artefato (compartilha parser de nuclei + whitelist com o Dash)
    MCP-->>Agent: resultado JSON
```

## 6. Ciclo de vida dos serviços & shutdown

`--shutdown` substitui as antigas flags separadas `--report-down`/
`--mcp-down`: existe exatamente uma forma de parar qualquer um dos serviços,
seja via `collector --shutdown` ou via `docker stop` no container.

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operador
    participant Host as collector-docker (host)
    participant Ctr as collector (container, PID 1)
    participant Dash as web-report (gunicorn)
    participant MCP as collector-mcp.py

    alt collector --shutdown
        Op->>Host: collector-docker --shutdown
        Host->>Ctr: encaminha --shutdown
        Ctr->>Dash: stop_web_report() SIGTERM → wait → escalada para SIGKILL
        Ctr->>MCP: stop_mcp_server() SIGTERM → wait → escalada para SIGKILL
        Ctr-->>Host: exit 0 se ambos pararam limpos, senão exit 1
    else docker stop (ou Ctrl-C numa execução em foreground)
        Op->>Host: docker stop collector-reconnaissance
        Host->>Ctr: SIGTERM para o PID 1
        Ctr->>Ctr: trap SIGTERM: imprime "Execution terminated.",<br/>stop_web_report, stop_mcp_server, exit 143
    end
    Ctr->>Ctr: cleanup_global(): sinaliza filhos órfãos (exceto o pid do próprio<br/>Dash/MCP), espera-e-sonda até morrerem, descarrega log, libera flock, sai
```

O loop de espera-e-sonda e a exclusão explícita de pid existem por causa de
uma classe de bug concreta, já reproduzida: dentro do Docker, collector é o
PID 1 do container, então os processos de dashboard/MCP que ele acabou de
iniciar são reparentados para ele no instante em que a subshell que os
lançou termina — um `pkill -P $$` cego nesse ponto mataria o serviço segundos
depois de confirmá-lo vivo.

## 7. Modos domain-list e URL-only

Dois pontos de entrada mais estreitos reaproveitam a mesma maquinaria por
alvo:

- **`-dl <arquivo>` (lista de domínios)**: por padrão, **não** roda dentro de
  um container só — `collector-docker` intercepta `-dl` no host, valida o
  registro DNS A de cada alvo (`<stem>.valid` para domínios que resolvem,
  `<stem>.skipped` para os que não resolvem — só `.valid` roda — e recusa
  iniciar se qualquer um dos dois arquivos já existir) e sobe um
  `docker run -d --name collector-dl-<domínio>` independente por alvo
  válido, limitado por `collector_domainlist_max_parallel`
  (`conf.d/operation.conf`, default `10`) e marcado com o label
  `collector.scope=domain-list` (o que `--shutdown domain-list` varre). Cada
  container adquire/libera seu próprio `flock` normalmente
  (`collector_acquire_lock()` já é por-domínio, então containers de verdade
  em paralelo não colidem entre si) e é removido pelo próprio
  `collector-docker` assim que termina. O terminal mostra uma tela que se
  atualiza a cada ~2s com quem está em execução/na fila/concluído, em vez do
  log cru de N containers. Só falhas reais de container são salvas em
  `<stem>.failed` e têm o diretório `recon_YYYYMMDD/` mais recente renomeado
  para `recon_YYYYMMDD.failed/`. Ctrl-C tem dois estágios: o primeiro para
  de lançar novos alvos e deixa os em execução terminarem em background; um
  segundo dentro de 5 s força a remoção só dos containers daquela invocação.
  O loop antigo dentro do próprio `collector` (`collector:638-688`, a
  sequência das Fases 1–5 uma vez por linha numa subshell) continua existindo
  só como fallback — ainda
  é o caminho usado quando `-dl` é combinado com `--report-up`/`--mcp-up`
  (nesse caso o container único persistente de sempre assume, não o
  esquema por-domínio) ou quando alguém executa `collector -dl ...`
  manualmente dentro de um container já de pé.
- **`-u <url>` (URL única)**: pula inteiramente a descoberta de subdomínios e
  o mapeamento de infra — a verificação de alcançabilidade é um único `dig`,
  então roda `webapp_enum → robots/sitemap → tech/crawl/scan → aquatone`
  diretamente contra aquele único alvo, antes das mesmas fases de
  persistência/entrega (4–5 acima).

O próprio loop de orquestração do `-dl`, do comando do operador até o
resultado final:

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operador
    participant Host as collector-docker (host)
    participant Ctr as containers collector-dl-&lt;domínio&gt;

    Op->>Host: collector-docker -dl &lt;arquivo&gt; --recon
    Host->>Host: lê &lt;arquivo&gt; (linhas em branco / # comentário ignoradas)<br/>validação DNS A → &lt;stem&gt;.valid / &lt;stem&gt;.skipped<br/>(recusa iniciar se qualquer um dos dois já existir)
    Host->>Host: monta a fila a partir de &lt;stem&gt;.valid (só alvos que resolvem)
    loop enquanto a fila não estiver vazia ou algum container ainda estiver rodando
        Host->>Ctr: docker run -d --name collector-dl-&lt;domínio&gt;<br/>--label collector.scope=domain-list (sem --rm)<br/>collector -d &lt;domínio&gt; &lt;flags replicadas&gt;<br/>até collector_domainlist_max_parallel concorrentes (default 10)
        Ctr->>Ctr: collector -d &lt;domínio&gt; (PID 1) — pipeline normal de recon,<br/>adquire/libera seu PRÓPRIO flock via collector_acquire_lock()<br/>em outputs/&lt;domínio&gt;/.collector.lock
        Host->>Host: redesenha a tela de status (~2s): rodando / na fila / concluído
        Host->>Ctr: docker ps -f name=^&lt;cname&gt;$ -f status=running<br/>(sondagem — docker run -d desanexa na hora, não há PID no host para observar)
        alt ainda rodando
            Ctr-->>Host: continua sendo acompanhado, sonda de novo no próximo quadro
        else saiu
            Host->>Ctr: docker inspect -f '{{.State.Status}}' / '{{.State.ExitCode}}' &lt;cname&gt;
            Host->>Host: soma sucesso/falha; falha → &lt;stem&gt;.failed<br/>renomeia recon_YYYYMMDD/ → recon_YYYYMMDD.failed/
            Host->>Ctr: docker rm &lt;cname&gt;
        end
    end
    Host->>Op: tally final: N sucesso, M falha

    alt Ctrl-C no meio da execução
        Op->>Host: 1º SIGINT — para de lançar novos alvos,<br/>containers já em execução terminam em background
        Op->>Host: 2º SIGINT em até 5 s — remove à força só os<br/>containers desta invocação (sem gerar .failed)
    else limpeza depois
        Op->>Host: collector-docker --shutdown domain-list
        Host->>Ctr: docker rm -f pelo label collector.scope=domain-list<br/>(--shutdown sem escopo varre todos os escopos)
    end
```

## 8. Layout de saída

```
<domínio>/
├── history_YYYYMMDD/                        módulo -dh (standalone ou combinado no recon)
│   ├── log/history_YYYYMMDD.log
│   ├── tmp/
│   └── report/
│       ├── dns_history_YYYYMMDD.txt         registros resolvidos no run (fqdn<TAB>rrtype<TAB>value)
│       └── dns_history_changes.txt          novos/desaparecidos vs. run anterior do módulo
├── fdns_YYYYMMDD/                           módulo -fs (standalone ou combinado no recon)
│   ├── log/fdns_YYYYMMDD.log
│   ├── tmp/
│   └── report/
│       ├── fdns_snapshot_all.tsv            snapshot inteiro (fqdn<TAB>rrtype<TAB>value<TAB>wildcard)
│       ├── fdns_snapshot.tsv                só linhas wildcard=0
│       └── fdns_snapshot_diff.txt           novos/desaparecidos vs. snapshot anterior
└── recon_YYYYMMDD/
    ├── log/recon_YYYYMMDD.log
    ├── tmp/                                       arquivos intermediários
    └── report/
        ├── <domínio>_history.csv                  log de tendência por execução
        ├── collector-report-<domínio>.json        todo arquivo de report/ empacotado em um JSON, para consumo por LLM/API
        ├── domains_found.txt                      todos os subdomínios descobertos
        ├── domains_diff.txt                        delta vs. execução anterior
        ├── domains_alive.txt                       subdomínios que resolvem
        ├── domains_without_resolution.txt         candidatos a probe de vhost
        ├── domains_excluded.txt
        ├── domains_takeover.txt                   candidatos a subdomain takeover (vhost<TAB>cname_chain<TAB>provider<TAB>confidence<TAB>fpr), STRONG/MEDIUM/WEAK
        ├── domains_aliases.txt
        ├── domains_thirdpart.txt
        ├── domains_infrastructure.txt
        ├── domains_internal_ipv4.txt
        ├── domains_external_ipv4.txt
        ├── domains_external_ipv6.txt
        ├── zone_transfer.txt
        ├── infra_as.txt
        ├── infra_ipv4.txt / infra_ipv4_diff.txt
        ├── infra_ipv6.txt / infra_blocks.txt
        ├── webapp_consolidated.txt                todas as URLs HTTP(S) vivas (DNS + vhosts validados)
        ├── webapp_consolidated_diff.txt
        ├── etc_hosts_file.txt                     mapa vhost→IP (ip<TAB>hostname) injetado em /etc/hosts — hits STRONG do vhost_check + vhost_probe confirmados, combinados
        ├── vhost_subdomains_strong.txt            hits STRONG do vhost_check (curl + httpx ambos divergem da baseline)
        ├── vhost_subdomains_weak.txt              hits WEAK do vhost_check (só curl OU httpx divergiu) — revisão manual apenas, nunca auto-injetado
        ├── vhost_subdomains_diff.txt              hits STRONG novos desde a execução anterior (alimenta o canal de notify)
        ├── vhost_probe_hits.txt                   hits confirmados de vhost_probe, mesmo layout de vhost_subdomains_*.txt (scheme://host<TAB>ip:port<TAB>Size<TAB>Hash<TAB>tag; tag é sempre CONFIRMED) — também mesclado em etc_hosts_file.txt, mesma barra que STRONG
        ├── email_recon.txt / email_recon_diff.txt
        ├── robots_urls.txt
        ├── sitemap_urls.txt                       URLs colhidas de sitemap.xml (sitemapindex recursivo)
        ├── webapp_js_secrets.txt                  chaves/tokens/JWTs hardcoded em JS
        ├── webapp_js_params.txt                   nomes de parâmetro + DOM sinks (SQLi/XSS/SSRF/...)
        ├── webapp_js_api.txt                      chamadas de API reconstruídas do JS (method/url/body), texto bruto
        ├── webapp_js_api_openapi.yaml             mesmas chamadas como doc OpenAPI 3.0 (x-source: file:line)
        ├── webapp_js_api_postman_collection.json  mesmas chamadas como Postman Collection v2.1 (var {{baseUrl}})
        ├── llm-prompt.txt                          pacote LLM: todos os artefatos
        ├── scan/
        │   ├── nmap/nmap_scan.txt
        │   ├── nuclei/nuclei_scan.result
        │   ├── nuclei/nuclei_scan_diff.txt
        │   ├── nuclei/nuclei_web_fuzzing.result
        │   ├── nuclei/nuclei_takeover.txt         execução própria do nuclei http/takeovers/ do takeover_scan() (alimenta domains_takeover.txt)
        │   └── shodan/shodan_scan.txt
        └── webapp/
            ├── aquatone/                          screenshots
            ├── enum/                              saída de gobuster + dirsearch
            ├── javascript/                        arquivos JS baixados
            ├── params/                             saída de katana + waybackurls
            └── tech/                               headers de resposta / fingerprinting
```

Estado compartilhado entre execuções vive **fora** desta árvore:
`support/database/collector-results` (SQLite, lido pelo dashboard e pelo
servidor MCP) e `support/web-report/run/` / `support/mcp/run/` (pidfiles +
logs dos dois serviços em background).

---

# Parte B — Integrando uma nova ferramenta

Esta parte é uma referência de contrato: quais arquivos tocar, qual formato
a saída da sua integração precisa ter, e o que toda etapa posterior assume
sobre esse formato. Toda regra abaixo é imposta por um call site real no
código — os caminhos de arquivo são dados para você poder verificar o
comportamento atual antes de confiar neste documento.

## 9. Visão geral dos pontos de extensão

```mermaid
flowchart TB
    subgraph T1["① Fonte OSINT — novos subdomínios/hosts"]
        direction TB
        S1["sources/&lt;nome&gt;.sh"] --> S2["conf.d/apis-recon.conf(.example)"]
        S2 --> S3["functions/domains_sources.sh<br/>(array source_files)"]
        S3 --> S4["functions/files.sh<br/>case de parser em joining_subdomains()"]
    end
    subgraph T2["② Scanner — nova ferramenta de scan/vuln"]
        direction TB
        C1["scans/&lt;nome&gt;.sh"] --> C2["conf.d/functions.conf<br/>(array de opções)"]
        C2 --> C3["collector (loop de sourcing de topo)"]
        C3 --> C4["functions/domains_recon.sh ou url_recon.sh<br/>(call site)"]
    end
    subgraph T3["③ Consumidor de saída — nova exposição de artefato"]
        direction TB
        A1["functions/llm_prompt.sh / llm_json.sh<br/>(inclusão no pacote)"] --> A2["support/web-report/app.py<br/>ARTIFACT_KINDS / RAW_FILES"]
        A2 --> A3["support/mcp/collector-mcp.py<br/>whitelist espelhada"]
    end
    subgraph T4["④ Config/segredos — novo provedor ou chave"]
        direction TB
        K1["conf.d/*.conf(.example)"] --> K2["functions/check_binaries.sh<br/>(nova dependência de binário)"]
    end

    S4 -. "alimenta" .-> ORG["organizing_subdomains()<br/>(resolução DNS, compartilhada)"]
    C4 -. "lê" .-> CONS["webapp_consolidated.txt<br/>(contrato de entrada compartilhado)"]
    ORG -. "alimenta" .-> DB[("db_usage() / SQLite")]
    A1 -. "lê" .-> DB
```

Quatro pontos de extensão independentes, cada um com seu próprio contrato:

| # | Você está adicionando... | Arquivo de entrada | Precisa integrar com |
|---|---|---|---|
| ① | Uma fonte de descoberta de subdomínio/host | `sources/<nome>.sh` | `domains_sources.sh` (sourcing), `files.sh::joining_subdomains()` (parse para `domains_found.tmp`) |
| ② | Um scanner (portas, vulns, misconfig) | `scans/<nome>.sh` | `collector` (loop de sourcing de topo), `domains_recon.sh`/`url_recon.sh` (call site) |
| ③ | Um novo artefato exposto a jusante | — | `llm_prompt.sh`/`llm_json.sh` (pacote LLM), `app.py`/`collector-mcp.py` (whitelist do dashboard/MCP) |
| ④ | Uma seção de config, chave de API, ou provedor de notify | `conf.d/*.conf(.example)` | `check_binaries.sh` se precisar de um binário novo |

## 10. Estruturas de dados que toda integração toca

### 10.1 Variáveis globais de shell disponíveis a toda integração

Todo arquivo sob `sources/`, `scans/` e `functions/` é carregado com
`source` no **mesmo shell**, não executado como subprocesso (veja os loops
de sourcing no `collector`). Isso significa que toda integração herda estes
globais sem precisar recebê-los como argumento:

| Variável | Definida por | Significado |
|---|---|---|
| `domain` | `menu()` / o loop de recon | FQDN do alvo atual |
| `report_dir` | `check_structure.sh` | `<recon_dir>/report` — artefatos finais, duráveis |
| `tmp_dir` | `check_structure.sh` | `<recon_dir>/tmp` — arquivos de rascunho, limpos ao sair |
| `nuclei_dir`, `webapp_enum_dir`, ... | `check_structure.sh` | Subdiretórios por ferramenta sob `report_dir`/`scan`,`webapp` |
| `log_execution_file` | `operation.conf` | Log de execução append-only — a saída verbosa/debug de toda integração vai aqui, **não** no stdout |
| `curl_options`, `curl_options_fast`, `curl_options_slow` | `functions.conf` | Arrays de flags do curl já montados (timeouts + política de redirect) — reaproveite, não invente um timeout novo |
| `notify_options`, `notify_recon_channel` | `functions.conf` | Flags do CLI `notify` já montadas — veja [§14](#14-adicionando-uma-seção-de-config-ou-segredo) |
| `IPv4_regex`, `IPv6_regex` | `functions.conf` | Regexes compartilhadas para validar/extrair IPs — nunca invente uma nova |
| `yellow`, `red`, `green`, `reset` | `operation.conf` | Códigos ANSI para o formato padrão de linha de log (veja §10.2) |

### 10.2 A linha de log padrão

Toda integração imprime progresso usando exatamente o mesmo formato, para
que a saída ao vivo no log/terminal se leia como uma única voz,
independentemente de qual script está rodando:

```bash
echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <ferramenta>... "
```

Qualquer coisa além dessa linha (saída crua da ferramenta, o comando real
sendo executado) é anexada a `${log_execution_file}`, nunca impressa
diretamente — uma fonte/scanner que "conversa" no stdout poluiria o
resumo de "finished!"/diff que o operador de fato acompanha.

### 10.3 Contrato de arquivo intermediário (`sources/*.sh` → `tmp_dir`)

O único trabalho de uma fonte é depositar a saída crua em `${tmp_dir}` com um
nome que `joining_subdomains()` (`functions/files.sh`) saiba interpretar. Não
há registro de plugin nem descoberta dinâmica — o parser é uma cadeia fixa de
`if [ -s "${tmp_dir}/<nome>_output.<ext>" ]`, um bloco por fonte, então uma
fonte nova é invisível ao pipeline até que um bloco correspondente seja
adicionado ali também (veja [§11](#11-integrando-uma-fonte-osint-sourcessh)).

```
tmp_dir/
├── crtsh_output.json          ← sources/crt.sh grava isto
├── shodan_output.tmp          ← sources/shodan.sh grava isto
├── virustotal_output.json     ← sources/virustotal.sh grava isto
├── domains_found.tmp          ← joining_subdomains() acumula aqui os hostnames
│                                 já interpretados de toda fonte (texto puro, um por linha)
└── ...
```

Nenhuma fonte grava em `domains_found.tmp` diretamente — só
`joining_subdomains()` faz isso, depois de interpretar o arquivo cru de cada
fonte. Essa indireção é o que permite que cada fonte use qualquer formato
cru que sua API upstream devolva (JSON, HTML, CSV, texto puro) sem que o
resto do pipeline precise se importar.

**As funções de um arquivo `sources/*.sh` não sobrevivem à subshell em que
ele roda.** `subdomains_recon()` (`functions/domains_sources.sh`) dispara
cada arquivo de `source_files` como `( source "${collector_path}/sources/${src}" ) &`
— uma subshell em background por fonte. Qualquer função que essa subshell
define desaparece no instante em que ela termina; só os efeitos colaterais
gravados em disco (`${tmp_dir}/...`) sobrevivem. Isso é um contrato real, não
teórico: `sources/github.sh` costumava definir
`github_repos_scan_and_wordlist`/`github_secrets_scan`/`github_wordlist_build`
junto do `github-src` (seu worker paralelo real, de disparo único), o que
funcionava bem enquanto `subdomains_recon()` rodava suas fontes em série, no
shell principal. Depois que as fontes foram paralelizadas nesse padrão de
subshell, toda chamada posterior a `github_secrets_scan` (de
`functions/domains_recon.sh`, logo após `subdomains_recon()` retornar) passou
a quebrar com "command not found" — confirmado num run real. O fix foi mover
essas três funções pra `functions/github_recon.sh`, um arquivo de
`functions/` sourced uma vez, no início, no shell principal (a própria
sequência de bootstrap do `collector`, §4, passo "source functions/*.sh,
scans/*.sh") — então elas continuam definidas sempre que
algo as chama depois. `sources/github.sh` em si agora só define `github-src`,
no mesmo formato de todo outro arquivo em `sources/`. **Regra prática**: se
uma função precisa ser chamável depois que `subdomains_recon()` retorna, ela
pertence a `functions/`, nunca a `sources/`, não importa quão relacionada
esteja aos dados daquela fonte.
Os módulos de monitoramento (`-dh`/`-fs`:
`functions/dns_history.sh`, `functions/fdns_snapshot.sh`) seguem a mesma
regra — vivem em `functions/`, não em `sources/`, porque são etapas
orquestradas (standalone ou dentro do recon), não fontes que depositam um
arquivo em `tmp_dir`.

### 10.4 Os arquivos compartilhados do pipeline de subdomínios

```mermaid
flowchart LR
    RAW["tmp/&lt;fonte&gt;_output.*<br/>(formato cru por fonte)"] -->|"joining_subdomains()<br/>interpreta + normaliza"| FOUND["tmp/domains_found.tmp<br/>(hostnames puros, um por linha)"]
    FOUND -->|merge + sort -u| FOUND2["report/domains_found.txt"]
    FOUND2 -->|"organizing_subdomains()<br/>massdns + dig + host"| RES["tmp/resolution_*.tmp"]
    RES -->|classifica| ALIVE["report/domains_alive.txt"]
    RES -->|classifica| EXT4["report/domains_external_ipv4.txt"]
    RES -->|classifica| ALIAS["report/domains_aliases.txt"]
    RES -->|classifica| THIRD["report/domains_thirdpart.txt"]
    ALIVE -->|"probe HTTP(S) de webapp_alive()"| CONS["report/webapp_consolidated.txt"]
```

Qualquer fonte nova só precisa depositar hostnames em `domains_found.tmp`
(via um bloco em `joining_subdomains()`) — resolução, classificação de
vivacidade, e probe de webapp acontecem de forma genérica a jusante, sem
nenhuma consciência de qual fonte contribuiu com qual hostname.

### 10.5 A linha do banco de resultados (um contrato visível à integração)

`db_usage()` (`functions/db_usage.sh`) ingere exatamente uma linha de CSV por
execução — `<domínio>_history.csv`, gravado por `record_history()`
(`functions/diff.sh`) — no SQLite, coluna a coluna, contra o schema em
`support/runtime/schema/collector-results.sql`:

```sql
CREATE TABLE recon_runs (
    domain, run_id, run_date, started_at, finished_at, mode,
    subdomains, subdomains_alive, subdomains_added,
    ips, ips_added,
    webapp_consolidated, webapp_consolidated_added,
    vhosts_strong, vhosts_added,
    emails, emails_added,
    js_secrets, js_params,
    findings_info, findings_low, findings_medium, findings_high, findings_critical,
    report_dir, llm_prompt_path, status,
    vhosts_weak, vhost_probe_hits,
    ingested_at,
    PRIMARY KEY (domain, run_id)
);
```

Os módulos de monitoramento (`-dh`/`-fs`) **não** passam por esse CSV: cada
um grava as suas tabelas numa transação própria (`db_exec` com `.bail on`/
`BEGIN IMMEDIATE`), reaplicando o schema via `db_ensure()` no início do run
(as tabelas entram sozinhas em bancos antigos). `monitor_runs` fica separada
de `recon_runs` para nunca virar `latest_run` no dashboard, e
ativo/desaparecido não é coluna — é derivado na consulta comparando o
último `run_id` do módulo com `first_seen_run_id`/`last_seen_run_id`:

```sql
CREATE TABLE monitor_runs (
    domain, run_id, module, run_date, started_at, finished_at, status, counters,
    PRIMARY KEY (domain, run_id),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE dns_history_hosts (
    domain, fqdn, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at, source,
    PRIMARY KEY (domain, fqdn),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE dns_history_records (
    domain, fqdn, rrtype, value, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at,
    PRIMARY KEY (domain, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE TABLE fdns_snapshots (
    domain, snapshot_run_id, fqdn, rrtype, value, wildcard,
    PRIMARY KEY (snapshot_run_id, fqdn, rrtype, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
```

`db_delete_domains()` apaga essas quatro tabelas explicitamente (além do
cascade de `targets`).

**Se sua integração adiciona uma nova métrica contável** (ex. uma nova
severidade de finding, uma nova contagem de artefato), ela precisa aparecer
em três lugares que têm que ficar sincronizados — `db_usage()` até confere o
header do CSV contra uma string literal e se recusa a ingerir em caso de
qualquer divergência:

1. A string de header do CSV em `record_history()` (`functions/diff.sh`)
2. A string de header `expected` **e** a definição da tabela
   `recon_runs_stage` em `db_usage()` (`functions/db_usage.sh`)
3. Uma entrada `CREATE TABLE`/`ALTER TABLE ADD COLUMN` em
   `support/runtime/schema/collector-results.sql` **e** no próprio loop de
   migração de `db_usage()` (`for new_col in ...`), para que bancos já
   existentes recebam a coluna sem migração manual.

### 10.6 O contrato de whitelist de artefatos (dashboard + MCP)

Os dois consumidores filtram todo arquivo que podem servir
através de um mapa explícito — nunca um navegador de arquivos genérico — e
**duplicam esse mapa de propósito** (a própria justificativa de
`support/mcp/MCP.md`: o servidor MCP precisa funcionar de forma standalone,
sem app Flask/contexto de requisição):

```python
# support/web-report/app.py            ARTIFACT_KINDS["<slug>"]
# support/mcp/collector-mcp.py          ARTIFACT_KINDS["<slug>"]  (espelho, sincronizado manualmente)
{
    "<slug>": {
        "file": "<caminho/relativo/sob/report_dir>",
        "label": "<rótulo humano>",
        "hint": "host" | "url" | "ip" | "raw" | "comment",
    }
}
```

Um novo arquivo de artefato que sua integração grava é invisível a ambos os
consumidores até que uma entrada seja adicionada em **ambas** as cópias
desse mapa — veja [§13](#13-expondo-um-novo-artefato-no-dashboardmcp).
Os artefatos dos módulos de monitoramento (`dns_history_YYYYMMDD.txt`,
`dns_history_changes.txt`, `fdns_snapshot*.tsv`, `fdns_snapshot_diff.txt`)
seguem a mesma mecânica numa whitelist separada — `MONITOR_ARTIFACT_KINDS`,
espelhada em `app.py` e `collector-mcp.py` — servida em
`/targets/<domain>/monitor/<run_id>/<kind>`, com `run_id` validado por regex
(`^(history|fdns)_\d{8}$`) e o `kind` obrigado a pertencer ao módulo daquele
run.

## 11. Integrando uma fonte OSINT (`sources/*.sh`)

### 11.1 Esqueleto do arquivo

```bash
#!/bin/bash
#############################################################
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * <nome>-src                                            #
#                                                           #
#############################################################

<nome>-src(){
    # fontes sem chave rodam incondicionalmente; fontes com chave travam
    # na própria variável de apis-recon.conf estar não-vazia, ex.:
    if [[ -n "${<nome>_api_key}" ]]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <nome>... "
        unset user_agent
        user_agent="$(get_user_agent)"
        echo -e "\ncurl ${curl_options[@]} ..." >> "${log_execution_file}"
        curl "${curl_options[@]}" -H "User-agent: ${user_agent}" \
            -H "X-Apikey: ${<nome>_api_key}" \
            "https://api.<nome>.example/v1/subdomains/${domain}" \
            > "${tmp_dir}/<nome>_output.json" 2>> "${log_execution_file}"
        sleep 1
    fi
}

<nome>-src
```

A chamada nua no final do arquivo (`<nome>-src`, sem argumentos) é
estrutural: `source "${collector_path}/sources/<nome>.sh"` tanto define a
função quanto a executa imediatamente na mesma instrução — não existe um
passo separado de "chamar toda função carregada" em nenhum outro lugar.

### 11.2 Checklist de registro

1. **Escreva `sources/<nome>.sh`** seguindo o esqueleto acima. Reaproveite
   `curl_options`/`curl_options_fast`/`curl_options_slow` de
   `conf.d/functions.conf` — não invente um novo par de timeout.
2. **Se precisar de chave de API**, adicione `<nome>_api_key=""` (e qualquer
   `<nome>_api_url` companheiro, se o endpoint não for hardcoded) em
   **ambos** `conf.d/apis-recon.conf.example` e no seu próprio
   `conf.d/apis-recon.conf` real, gitignored.
3. **Registre em `functions/domains_sources.sh`**: adicione `<nome>.sh` ao
   array `source_files` dentro de `subdomains_recon()`. Este é o único lugar
   que decide quais arquivos `sources/*.sh` sequer são carregados — omitir
   isso significa que o arquivo existe no disco mas nunca executa.
4. **Adicione um bloco de parser em `functions/files.sh::joining_subdomains()`**:
   um bloco `if [ -s "${tmp_dir}/<nome>_output.<ext>" ]; then ... >>
   "${tmp_dir}/domains_found.tmp"; fi` que transforma sua saída crua em
   hostnames puros, um por linha. Este é o passo que torna a saída da sua
   fonte visível para resolução DNS, descoberta de webapp, e toda etapa
   depois — saltá-lo significa que a chamada de API rodou, gravou um
   arquivo, e nada a jusante jamais a vê.
5. **Respeite o escopo**: filtre pelo domínio atual dentro do seu bloco de
   parser (`grep -Ei "(\.${domain}$|^${domain}$)"` é o padrão da casa), a
   menos que a fonte já venha escopada do lado do servidor (a maioria das
   APIs com chave recebe `domain` como parâmetro de query e só retorna
   matches).

### 11.3 Sequência — uma nova fonte OSINT, uma execução

```mermaid
sequenceDiagram
    autonumber
    participant Orc as domains_sources.sh<br/>subdomains_recon()
    participant Src as sources/&lt;nome&gt;.sh
    participant Ext as api.&lt;nome&gt;.example
    participant Tmp as tmp/&lt;nome&gt;_output.json
    participant Join as files.sh<br/>joining_subdomains()
    participant Found as report/domains_found.txt

    Orc->>Src: source sources/&lt;nome&gt;.sh (membro do array é obrigatório)
    activate Src
    Src->>Src: verifica &lt;nome&gt;_api_key não-vazia (apis-recon.conf)
    Src->>Ext: curl com curl_options[] + header X-Apikey
    Ext-->>Src: resposta JSON/HTML/CSV
    Src->>Tmp: grava resposta crua verbatim
    deactivate Src
    Note over Orc,Join: mais tarde, mesma execução — joining_subdomains() roda uma vez,<br/>depois que TODAS as fontes terminaram
    Orc->>Join: joining_subdomains()
    Join->>Tmp: [ -s tmp/&lt;nome&gt;_output.json ] ?
    Join->>Join: parse jq/grep/sed → hostnames puros
    Join->>Found: anexa hostnames correspondentes, sort -u
    Note over Found: a jusante: organizing_subdomains() resolve toda<br/>linha aqui — genérico, sem conhecer a fonte a partir deste ponto
```

## 12. Integrando um scanner (`scans/*.sh`)

### 12.1 Esqueleto do arquivo

```bash
#!/bin/bash
#############################################################
# <Ferramenta> — <o que ela varre>                            #
#                                                           #
# This file is an essential part of collector's execution!  #
# And is responsible to get the functions:                  #
#                                                           #
#   * <nome>_scan                                           #
#                                                           #
# Input : <quais arquivos lê, ex. webapp_consolidated.txt>
# Output: <quais arquivos grava, sob scan/<nome>/ ou report/>
#############################################################

<nome>_scan(){
    local target="$1"
    local urls_file="$2"
    echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Executing <nome> scan... "
    if [ "$#" != 2 ] || [ ! -s "${urls_file}" ]; then
        echo -e "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Please, specify a valid urls_file."
        echo -e "Please, specify a valid urls_file." | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
        message "${target}" failed
        exit 1
    fi
    # ... roda a ferramenta, grava em "${<nome>_dir}/<nome>_scan.result" ou
    # "${report_dir}/..." — qualquer que seja a convenção de diretório de
    # saída deste scanner (veja check_structure.sh para o que já está
    # definido, ex. ${nuclei_dir}).
}
```

Diferente de uma fonte, um scanner é uma **função com parâmetros
explícitos** (`target`, `urls_file`), chamada diretamente de
`domains_recon.sh`/`url_recon.sh` num ponto específico do pipeline — não
auto-executada ao ser carregada como `sources/*.sh`. Isso importa: um
scanner pode ser invocado várias vezes na mesma execução contra arquivos de
URL diferentes (veja o loop de `url_recon.sh` sobre
`url_test.txt`/`robots_urls.txt`/`sitemap_urls.txt`), enquanto uma fonte roda
exatamente uma vez por recon.

### 12.2 Checklist de registro

1. **Escreva `scans/<nome>.sh`** seguindo o esqueleto acima. Se ler uma
   lista de URLs, aceite-a como `$2` (`urls_file`) — toda chamada existente
   a passa posicionalmente, então um scanner que hardcoda
   `webapp_consolidated.txt` em vez disso não pode ser reaproveitado contra
   `robots_urls.txt`/`sitemap_urls.txt` da forma que
   `nuclei_scan`/`aquatone_screenshot`/`crawler_js` todos são.
2. **Adicione `<nome>.sh` ao loop de sourcing de scanners em `collector`**
   (o bloco `for scan in acunetix.sh nmap.sh nuclei.sh shodan.sh
   js_scans.sh takeover.sh; do`, próximo ao topo do script principal). Este é o único
   lugar onde arquivos `scans/*.sh` são carregados — assim como as fontes,
   a omissão aqui significa que o arquivo existe mas nunca é carregado.
3. **Chame `<nome>_scan` de `functions/domains_recon.sh` e/ou
   `functions/url_recon.sh`** no ponto do pipeline que corresponde ao que
   ela precisa como entrada (scanners de porta/IP entram na fase de infra;
   scanners baseados em URL entram onde `webapp_consolidated.txt` já foi
   montado). Trave a chamada atrás de uma flag de menu se for
   opcional/lenta — siga o padrão `webapp_scan_check`/`recon_check` já
   usado por `nuclei_scan`.
4. **Se introduzir uma nova flag de CLI**, conecte-a em
   `functions/menu.sh` (o array de opções de `check_argument()` **e** o
   bloco `case` que define a variável `*_check="yes"` correspondente) —
   veja `-ws|--webapp-scan` → `webapp_scan_check` como padrão existente.
5. **Se precisar de um binário novo**, adicione-o à lista `for binary in
   ...` em `functions/check_binaries.sh`, para que uma dependência
   ausente falhe rápido com uma mensagem clara em vez de um scanner virar
   no-op silenciosamente.
6. **Parâmetros da ferramenta (timeouts, threads, arrays de opções de
   CLI) vão em `conf.d/functions.conf`**, nunca hardcoded no script do
   scanner — siga a convenção já existente de alfabetização por seção, com
   qualquer variável de array construída a partir de escalares posicionada
   por último na sua seção.

### 12.3 Sequência — um novo scanner, uma execução

```mermaid
sequenceDiagram
    autonumber
    participant Ctr as collector (sourcing de topo)
    participant Orc as domains_recon.sh
    participant Scn as scans/&lt;nome&gt;.sh
    participant Cfg as conf.d/functions.conf
    participant Bin as binário &lt;nome&gt;
    participant FS as report/scan/&lt;nome&gt;/

    Ctr->>Scn: source scans/&lt;nome&gt;.sh (membro do loop de sourcing é obrigatório)
    Note over Orc: mais tarde, mesma execução — depois que webapp_consolidated.txt existe
    Orc->>Orc: [[ "${&lt;nome&gt;_check}" == "yes" ]] && -s webapp_consolidated.txt
    Orc->>Scn: &lt;nome&gt;_scan("${domain}", "${report_dir}/webapp_consolidated.txt")
    activate Scn
    Scn->>Cfg: lê &lt;nome&gt;_options[] (threads/timeouts/flags de CLI)
    Scn->>Bin: invoca por URL ou por alvo, limitado a &lt;nome&gt;_total_processes
    Bin-->>Scn: findings / saída do scan
    Scn->>FS: grava &lt;nome&gt;_scan.result
    deactivate Scn
    Note over Orc: a jusante: diff_artifacts() vai diffar este arquivo<br/>contra a execução anterior SE ele for adicionado à lista de artefatos de diff.sh
```

## 13. Expondo um novo artefato no dashboard/MCP

Um arquivo que sua fonte ou scanner grava sob `report_dir` **não** fica
automaticamente visível em nenhum lugar além do disco. Existem quatro
caminhos de exposição independentes, e um dado artefato pode ser conectado
a qualquer subconjunto deles:

| Caminho de exposição | O que faz | Onde adicionar |
|---|---|---|
| Pacote LLM (texto) | Concatena o arquivo verbatim em `llm-prompt.txt` | `functions/llm_prompt.sh::build_llm_prompt()` — adicione uma chamada `llm_emit_artifact` |
| Pacote LLM (JSON) | Automático — percorre `report_dir` recursivamente | `functions/llm_json.sh::build_llm_json()` — normalmente nada a fazer; adicione um `case` de exclusão só se o arquivo deva ser excluído |
| Dashboard / MCP (página própria) | Serve o arquivo via rota/tool whitelistada | `ARTIFACT_KINDS` (ou `RAW_FILES` para um dump não estruturado) em **ambos** `support/web-report/app.py` e `support/mcp/collector-mcp.py` |
| Dashboard / MCP (mesclado nos findings) | Aparece junto dos findings do nuclei na view/tool de Findings já existente, em vez de ter página própria — só vale a pena quando seu artefato já é uma lista de achados com um conceito de severidade | Uma função `parse_<nome>()` mapeando a confiança/severidade do seu arquivo pro mesmo shape de dict de `parse_nuclei()` (`template`/`proto`/`severity`/`url`/`extras`/`raw`), mesclada em `findings_all` dentro de `findings()`/`get_findings()` — de novo em **ambos** `app.py` e `collector-mcp.py`. `domains_takeover.txt` (de `scans/takeover.sh`) é o artefato conectado dessa forma hoje: `parse_takeover()` mapeia sua confiança STRONG/MEDIUM/WEAK pra high/medium/info, sem precisar mudar nenhum template já que ambos já renderizam uma lista genérica desses dicts |
| Diff vs. execução anterior | Produz um `*_diff.txt` + notifica em linhas novas | `functions/diff.sh::diff_artifacts()` — adicione uma chamada `diff_file` |

### 13.1 Sequência — conectando um novo artefato aos dois consumidores

```mermaid
sequenceDiagram
    autonumber
    participant Dev as Você (autor da integração)
    participant App as support/web-report/app.py
    participant MCPpy as support/mcp/collector-mcp.py
    participant User as Analista (navegador)
    participant Agent as Cliente MCP

    Dev->>App: adiciona ARTIFACT_KINDS["<slug>"] = {file, label, hint}
    Dev->>MCPpy: espelha a MESMA entrada (MCP.md: "passo manual, sinalizado<br/>aqui para não ser esquecido")
    Note over App,MCPpy: sem import compartilhado — cada arquivo mantém sua própria cópia,<br/>por design (servidor MCP precisa rodar sem contexto Flask)

    User->>App: GET /targets/&lt;domínio&gt;/&lt;run&gt;/artifact/&lt;slug&gt;
    App->>App: ARTIFACT_KINDS.get(slug) — 404 se ausente
    App-->>User: artefato renderizado (tabela/lista conforme "hint")

    Agent->>MCPpy: get_artifact(domínio, run_id, kind="<slug>")
    MCPpy->>MCPpy: ARTIFACT_KINDS.get(kind) — mesma whitelist, mesmo comportamento de 404
    MCPpy-->>Agent: JSON {kind, label, items}
```

### 13.2 O que NÃO fazer

- **Não** adicione uma rota genérica "sirva qualquer arquivo sob
  report_dir" — a whitelist é deliberada (comentário do próprio `app.py`:
  "adicionar um novo tipo de arquivo ao dashboard é uma decisão explícita,
  não um navegador de arquivos genérico").
- **Não** adicione a entrada em só um de `app.py`/`collector-mcp.py` e
  assuma que o outro vai captá-la — não há import compartilhado entre eles
  de propósito, então a duplicação é permanente, não um TODO.
- **Não** esqueça a exceção do formato nuclei: se a saída do seu scanner
  precisa de parsing especial (como o formato de linha do nuclei
  `[template] [proto] [severity] url`), esse parser *também* é duplicado
  entre `app.py` e `collector-mcp.py` — espelhe tanto a entrada da
  whitelist quanto o parser.

## 14. Adicionando uma seção de config ou segredo

### 14.1 Responsabilidades dos arquivos de config

| Arquivo | Carrega | Gitignored? |
|---|---|---|
| `conf.d/operation.conf` | Plumbing de runtime: cores, paths, localização do DB, portas de web-report/MCP, toggle de túnel Cloudflare | Não |
| `conf.d/functions.conf` | Parâmetros por ferramenta: timeouts, contagens de thread, perfis de curl, arrays de opções de CLI | Não |
| `conf.d/apis-recon.conf` (+ `.example`) | Chaves de API de descoberta de subdomínio | Sim (arquivo real); `.example` vem com chaves em branco |
| `conf.d/apis-emails.conf` (+ `.example`) | Chaves de API de recon de e-mail | Sim (arquivo real); `.example` vem com chaves em branco |

O próprio bootstrap do `collector` (topo do script) carrega
`operation.conf` e `functions.conf` como **requisitos obrigatórios** —
faltar qualquer um aborta imediatamente — depois cai de `apis-*.conf` para
`apis-*.conf.example` com chaves em branco se o arquivo real estiver
ausente, para que o recon ainda rode sem nenhuma API OSINT configurada, só
sem o enriquecimento daquela fonte.

**Regra**: uma nova chave de API para uma fonte de subdomínio vai em
`apis-recon.conf`; uma nova chave de API para OSINT de e-mail vai em
`apis-emails.conf`; tudo o mais (timeouts, contagens de thread, o array de
opções de CLI de um scanner novo) vai em `functions.conf`. Nunca coloque um
segredo em `functions.conf` ou `operation.conf` — só os dois arquivos
`apis-*.conf` são gitignored.

### 14.2 Adicionando um provedor de notify

`notify_options` (montado em `functions.conf` a partir de `notify_config` +
`notify_recon_channel`) envolve o
[`projectdiscovery/notify`](https://github.com/projectdiscovery/notify), que
é agnóstico de provedor — um provedor novo (Discord/Slack/Telegram/Teams/
Signal já estão templatizados sob `support/templates/alerts-notify/`)
precisa só do seu próprio YAML preenchido e apontado por `notify_config`;
nenhuma mudança de código shell. Toda integração que precisa alertar o
operador faz exatamente da mesma forma que toda existente já faz:

```bash
echo "<mensagem>" | notify "${notify_options[@]}" -id "${notify_recon_channel}" > /dev/null 2>&1
```

### 14.3 Sequência — resolução de config na inicialização

```mermaid
sequenceDiagram
    autonumber
    participant Ctr as collector (entrypoint)
    participant Op as conf.d/operation.conf
    participant Fn as conf.d/functions.conf
    participant Ar as conf.d/apis-recon.conf
    participant ArEx as conf.d/apis-recon.conf.example
    participant Ae as conf.d/apis-emails.conf

    Ctr->>Op: source (requisito obrigatório — exit 1 se ausente)
    Note over Op: define ${red}/${yellow}/${reset} usados por toda<br/>mensagem de erro abaixo, incluindo para os outros 3 arquivos
    Ctr->>Fn: source (requisito obrigatório — exit 1 se ausente)
    Ctr->>Ar: [ -s apis-recon.conf ] ?
    alt arquivo presente
        Ctr->>Ar: source das chaves reais
    else arquivo ausente
        Ctr->>ArEx: source do template de chaves em branco em vez disso
        Ctr->>Ctr: avisa — recon continua, menos o enriquecimento daquela fonte
    end
    Ctr->>Ae: mesma lógica presente/fallback que apis-recon.conf
```

## 15. Fluxo completo combinado — uma nova ferramenta do source ao dashboard

Juntando §11–§13: uma fonte OSINT nova (`sources/newsrc.sh`, com chave,
alimentando subdomínios) **e** um scanner novo (`scans/newscan.sh`,
consumindo `webapp_consolidated.txt`, produzindo findings) integrados ponta
a ponta, do registro até uma execução real, chegando tanto ao dashboard
quanto a um cliente MCP vendo os resultados.

```mermaid
sequenceDiagram
    autonumber
    participant Dev as Autor da integração
    participant Reg as Arquivos de registro<br/>(domains_sources.sh, files.sh,<br/>collector, domains_recon.sh,<br/>menu.sh, app.py, collector-mcp.py)
    participant Ctr as collector (container)
    participant Orc as orquestrador functions/*.sh
    participant NewSrc as sources/newsrc.sh
    participant NewScan as scans/newscan.sh
    participant Ext as APIs externas
    participant FS as outputs/&lt;domínio&gt;/
    participant DB as SQLite
    participant Dash as web-report
    participant MCP as collector-mcp.py
    participant User as Analista
    participant Agent as Cliente MCP

    rect rgba(154,107,0,0.10)
    Note over Dev,Reg: Registro (uma vez, antes de qualquer execução)
    Dev->>Reg: sources/newsrc.sh + entrada em apis-recon.conf.example
    Dev->>Reg: domains_sources.sh: adiciona newsrc.sh ao source_files[]
    Dev->>Reg: files.sh::joining_subdomains(): adiciona bloco de parser → domains_found.tmp
    Dev->>Reg: scans/newscan.sh + array de opções em functions.conf
    Dev->>Reg: collector: adiciona newscan.sh ao loop de sourcing de scanners
    Dev->>Reg: domains_recon.sh: chama newscan_scan() depois que webapp_consolidated.txt existe
    Dev->>Reg: menu.sh: flag opcional --new-scan → new_scan_check
    Dev->>Reg: app.py + collector-mcp.py: ARTIFACT_KINDS["new_findings"] (espelhado)
    end

    rect rgba(100,120,200,0.12)
    Note over Ctr,FS: Execução — a descoberta de subdomínios já pega a fonte nova automaticamente
    Ctr->>Orc: domains_recon() → subdomains_recon()
    Orc->>NewSrc: source + executa (membro de array vindo do registro)
    NewSrc->>Ext: curl com newsrc_api_key
    Ext-->>NewSrc: resposta crua
    NewSrc->>FS: tmp/newsrc_output.json
    Orc->>Orc: joining_subdomains() interpreta → domains_found.tmp → domains_found.txt
    Orc->>Orc: organizing_subdomains(): resolve como qualquer outro hostname
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,FS: Execução — a descoberta de webapp monta a entrada compartilhada que o scanner novo precisa
    Orc->>FS: build_consolidated_urls() → webapp_consolidated.txt
    Orc->>NewScan: [[ "${new_scan_check}" == "yes" ]] → newscan_scan(domain, webapp_consolidated.txt)
    NewScan->>FS: report/scan/newscan/newscan_scan.result
    end

    rect rgba(100,120,200,0.12)
    Note over Orc,DB: Execução — a persistência pega o novo artefato onde quer que tenha sido conectado
    Orc->>FS: diff_artifacts() — se newscan_scan.result foi adicionado à lista de diff.sh
    Orc->>FS: build_llm_prompt()/build_llm_json() — o pacote JSON o inclui automaticamente
    Orc->>DB: db_usage() — só se uma nova métrica contável foi adicionada ao CSV/schema/tabela de stage
    end

    rect rgba(14,116,144,0.10)
    Note over Dash,Agent: Pós-execução — os dois consumidores servem via a entrada de whitelist registrada
    Orc->>Dash: start_web_report()
    Orc->>MCP: start_mcp_server()
    User->>Dash: GET .../artifact/new_findings
    Dash-->>User: findings renderizados (lookup em ARTIFACT_KINDS)
    Agent->>MCP: get_artifact(domínio, run_id, "new_findings")
    MCP-->>Agent: findings em JSON (lookup espelhado em ARTIFACT_KINDS)
    end
```

Este é o loop completo: nada neste diagrama é implícito ou
auto-descoberto — cada seta corresponde a um dos passos de registro em
§11–§14, e pular qualquer um deles (o membro de array, o bloco de parser, o
espelho de whitelist) deixa aquele pedaço da cadeia visivelmente quebrado (a
chamada de API roda mas nada a jusante a vê; o scanner roda mas nenhuma rota
de dashboard serve sua saída) em vez de falhar ruidosamente.
