# Manual de utilização — collector

## 1. O que é o collector e qual o foco como ferramenta ofensiva

O `collector` é um script em Bash que automatiza a fase de reconhecimento (recon) e coleta de informações durante engajamentos de pentest e bug bounty. Ele roda **exclusivamente dentro de um container Docker**, o que isola dependências (Go, Python, Chromium, nmap, etc.) e garante que cada execução parta de um ambiente limpo e reprodutível.

O foco ofensivo é encadear, em um único pipeline, as etapas que normalmente um atacante executa manualmente no início de um teste contra um perímetro externo:

- enumeração passiva e ativa de subdomínios em ~60 fontes OSINT (crt.sh, securitytrails, shodan, virustotal, alienvault, commoncrawl, dnsdumpster, rapiddns, hackertarget, whoisxmlapi, etc.);
- enriquecimento da infraestrutura do alvo (ASN, blocos IPv4/IPv6, registros DNS, transferência de zona);
- varredura de portas com nmap e Shodan;
- descoberta de serviços HTTP(S) vivos com `httpx` e descoberta de vhosts (cabeçalho `Host` arbitrário), duas flags independentes: `-vc|--vhost-check` (`vhost_check`, classificação STRONG/WEAK via curl+httpx) e `-vp|--vhost-probe` (`vhost_probe`, wordlist genérica com confirmação por reprodutibilidade, exige `-vpw|--vhost-probe-wordlist`) — use uma ou as duas; hits confirmados de qualquer uma injetam automaticamente em `/etc/hosts` do container;
- brute-force de diretórios e arquivos com `gobuster` + `dirsearch`, captura de `robots.txt`, `sitemap.xml`, screenshots com `aquatone`;
- crawling de JS com `katana` + `waybackurls`, desofuscação e formatação de cada bundle baixado, mineração de parâmetros, classificação por sinks (SQLi/XSS/SSRF/XXE/CMD), busca por segredos hardcoded (chaves de API, JWTs, tokens) e reconstrução estática da superfície de API da aplicação em spec OpenAPI 3.0 + collection do Postman;
- coleta de e-mails do alvo via Hunter.io, IntelX, Lampyre, Snov.io e crawl do consolidado;
- detecção de subdomain takeover (`takeover_scan` de `scans/takeover.sh`: roda em todo `--recon`, logo depois de `infra_data`; casamento de cadeia de CNAME contra fingerprints de provedores conhecidos via `subjack`/`subzy`/templates de takeover do nuclei, confiança em níveis STRONG/MEDIUM/WEAK, confirmação ativa pra S3/HTTP);
- scan de vulnerabilidades web com `nuclei`;
- diff por artefato entre runs (apenas deltas são empurrados para o canal de notificação);
- empacotamento de todos os artefatos em um único `llm-prompt.txt` pronto para análise por LLM;
- ingestão idempotente em SQLite e dashboard em Flask + HTMX para consulta posterior (os caminhos de leitura abrem o SQLite com `mode=ro`; a única escrita é o delete explícito de domínio, via `-dd|--delete-domains` ou pela ação de delete do dashboard).

Em outras palavras: o `collector` é o estágio de **descoberta de superfície de ataque** automatizado, projetado para entregar ao operador uma base sólida e organizada antes da fase de exploração.

## 2. Estrutura em árvore do repositório

```
collector/
├── Dockerfile                          symlink → Dockerfile-debian (imagem padrão)
├── Dockerfile-debian                   imagem oficial (python:3.12-slim + Go + Chromium)
├── Dockerfile-archlinux                imagem alternativa baseada em Arch
├── docker-compose.yaml                  serviço pronto: volumes já configurados,
│                                        -p exige -P|--service-ports com `run` (nunca automático)
├── README.md                           documentação completa
│
├── docs/                               documentação estendida (tudo exceto README.md)
│   ├── TODO.md                         roadmap e backlog de melhorias, com notas de implementação por item
│   ├── collector_how_works_en-us.md    espelho em inglês deste arquivo
│   ├── collector_how_works_pt-br.md    este arquivo
│   ├── SEQUENCE-DIAGRAM-en-us.md       arquitetura, diagramas de sequência & guia de integração (Mermaid)
│   ├── SEQUENCE-DIAGRAM-pt-br.md       este guia, em português
│   ├── sequence-diagram-en-us.html     versão navegador do guia acima (SVG inline)
│   ├── sequence-diagram-pt-br.html     versão navegador, em português
│   ├── securitytrails-rapid7-pt-br.md  SecurityTrails, Rapid7 FDNS e collector: o que é cada um e qual usar no pentest
│   ├── securitytrails-rapid7-en-us.md  espelho em inglês do documento acima
│   ├── dns-monitoring-modules-pt-br.md plano dos módulos de monitoramento DNS (-dh e -fs) para rodar via cron
│   ├── dns-monitoring-modules-en-us.md espelho em inglês do plano acima
│   ├── domain-correlation-pt-br.md     correlação horizontal de domínios (hdc): o que era, por que quebrou e o que funciona hoje
│   └── domain-correlation-en-us.md     espelho em inglês do documento acima
│
├── collector                           script Bash principal (entrypoint do container)
├── collector-docker                    wrapper de host: injeta -v sempre, -p só com --report-up,
│                                        além dos subcomandos `-i|--image` (update/pull/build-only/create/rm)
├── conf.d/                             configuração, dividida por assunto:
│   ├── operation.conf                  funcionamento interno (cores, paths, DB, support/web-report)
│   ├── functions.conf                  parâmetros por ferramenta (timeouts, threads, portas)
│   ├── apis-recon.conf.example         chaves de API de recon de subdomínio (template, versionado)
│   ├── apis-recon.conf                 idem, com chaves reais (gitignored)
│   ├── apis-emails.conf.example        chaves de API de recon de e-mail (template, versionado)
│   └── apis-emails.conf                idem, com chaves reais (gitignored)
│
├── functions/                          módulos Bash carregados pelo collector
│   ├── utils.sh                        banner, reset_vars, redact_secrets
│   ├── check_binaries.sh               valida se todas as binárias necessárias existem no PATH
│   ├── check_execution.sh              valida flags + collector_acquire_lock (flock por target)
│   ├── check_structure.sh              cria a estrutura de diretórios do run (recon_YYYYMMDD/…)
│   ├── menu.sh                         parser de CLI e validação de domínios
│   ├── usage.sh                        tela de help
│   ├── message.sh                      mensagens start/finished/failed e integração com notify
│   ├── domains_sources.sh              orquestra a invocação de todos os módulos em sources/
│   ├── domains_recon.sh                pipeline principal para -d/-dl (recon + webapp + scan)
│   ├── url_recon.sh                    pipeline alternativo para -u (apenas webapp)
│   ├── files.sh                        joining/organizing subdomains + build_consolidated_urls (mescla de URLs, injeção em /etc/hosts)
│   ├── diff.sh                         calcula deltas por artefato vs. run anterior
│   ├── infra.sh                        ASN/IPv4/IPv6/netblocks + zone transfer
│   ├── emails_recon.sh                 harvesting de e-mails via APIs + crawl
│   ├── github_recon.sh                 github_repos_scan_and_wordlist + github_secrets_scan +
│   │                                   github_wordlist_build (item 1.8 — chamado logo após
│   │                                   subdomains_recon() retornar; vive em functions/, não em
│   │                                   sources/, porque uma função definida dentro da subshell
│   │                                   `( source ... ) &` de sources/github.sh não sobreviveria a ela)
│   ├── webapp_discovery.sh             httpx + lista de portas + webapp_consolidated.txt
│   ├── webapp_enum.sh                  gobuster + dirsearch + aquatone + robots/sitemap
│   ├── webapp_crawler.sh               katana + waybackurls + extração de JS e parâmetros
│   ├── git.sh                          git-dumper para repositórios .git expostos
│   ├── web_report.sh                   ciclo de vida do dashboard Flask/gunicorn (sob demanda via --report-up, background ou foreground)
│   ├── mcp_server.sh                   ciclo de vida do collector-mcp.py (sob demanda via --mcp-up/--shutdown, mesmo formato background/foreground do web_report.sh)
│   ├── cloudflare_tunnel.sh            quick-tunnel do cloudflared para o dashboard (opt-in)
│   ├── db_usage.sh                     ingestão SQLite idempotente do CSV de histórico por run
│   ├── llm_prompt.sh                   build_llm_prompt + llm_emit_artifact (montador do bundle LLM)
│   ├── llm_json.sh                     build_llm_json (collector-report-<target>.json para LLM/API)
│   ├── dns_history.sh                  módulo -dh: histórico DNS por domínio (hosts + registros, first/last seen em monitor_runs)
│   └── fdns_snapshot.sh                módulo -fs: snapshot FDNS por domínio (universo + wildcard + diff)
│
├── scans/                              scanners chamados pelos pipelines de recon
│   ├── nmap.sh                         scan de portas
│   ├── shodan.sh                       enriquecimento via API Shodan
│   ├── nuclei.sh                       scan de vulnerabilidades web
│   ├── acunetix.sh                     integração opcional com Acunetix (placeholder, não conectado)
│   ├── takeover.sh                     subjack + subzy + fingerprints customizadas, chamado em todo --recon
│   ├── graphql_introspection.sh        graphql_introspection_scan (POST de introspection exposto → webapp_graphql_introspection.txt)
│   ├── mcp_exposure_scan.sh            mcp_exposure_scan (sonda POST /mcp JSON-RPC pra servidores MCP expostos → mcp_exposure_findings.txt)
│   ├── s3_bucket_scan.sh               s3_bucket_scan (enumeração de buckets + checagem de acesso público → s3_buckets_found.txt)
│   └── js_scans.sh                     beautify_js_files + deobfuscate_js_files + scan_js_api + scan_js_secrets + scan_js_params
│
├── sources/                            ~60 módulos OSINT — um arquivo por fonte/técnica
│   ├── alienvault.sh, crt.sh, certspotter.sh, securitytrails.sh, virustotal.sh,
│   ├── shodan.sh, censys.sh, fofa.sh, netlas.sh, leakix.sh, urlscan.sh,
│   ├── amass.sh, subfinder.sh, sublist3r.sh, tlsx.sh, waybackurls.sh, urlfinder.sh,
│   ├── katana.sh, spider.sh, robots-sitemap.sh,
│   ├── bruteforce.sh, ns-brute.sh, nsec-walk.sh, ptr-sweep.sh, asn-sweep.sh,
│   ├── caa-enum.sh, dns-mining.sh, srv-enum.sh, zonetransfer.sh,
│   ├── vhost-check.sh, vhost-probe.sh,
│   ├── hdc.sh                          correlação horizontal de domínios (hdc v2, roda em todo recon, sem flag: RDAP/CNPJ/DNS/CT/web/permutações + adaptadores → domains_correlation_* + correlated_domains)
│   └── …  (cada arquivo expõe uma função, executada por domains_sources.sh)
│
├── support/
│   ├── runtime/                        ativos lidos em tempo de execução
│   │   ├── wordlists/                  vhost-probe-names.txt, user-agents.txt,
│   │   │                               takeover-fingerprints.txt, 403-bypass-headers.txt,
│   │   │                               jwt-common-secrets.txt
│   │   ├── patterns/                   regex de secrets e nomes de parâmetros sensíveis
│   │   ├── prompts/                    cabeçalho do llm-prompt.txt
│   │   ├── schema/                     schema SQL do collector-results
│   │   └── scripts/                    js_deobfuscator.py (reverte ofuscação de JS) +
│   │                                   js_api_extractor.py (reconstrói chamadas de API em
│   │                                   OpenAPI 3.0 YAML + Postman Collection v2.1) +
│   │                                   jwt_forge_confusion.py (conversão JWK→PEM + forja de
│   │                                   token HS256 pro branch de algorithm-confusion do jwt_analyze()) +
│   │                                   hdc_permute.py / hdc_helper.py / favicon_mmh3.py (gerador de candidatos e parsers da correlação horizontal hdc) +
│   │                                   web_report_healthcheck.sh (sonda do HEALTHCHECK Docker da
│   │                                   imagem — só reporta unhealthy se o dashboard foi de fato
│   │                                   pedido via -ru|--report-up e seu /health não responder) +
│   │                                   gen_backup_names.py (gera candidatos de nome de backup pro
│   │                                   wordlist do webapp_enum) + whois_bulk_asn.py (lookup em
│   │                                   lote IP→ASN via whois.cymru.com, chamado pelo infra_data()) +
│   │                                   import_secret_rules.py (curadoria manual: converte o
│   │                                   ruleset público do gitleaks em secrets-imported.txt)
│   ├── docker/                         configuração Docker e volume strategy
│   │   ├── docker.env.template         template de variáveis de ambiente (Docker Compose)
│   │   └── VOLUME_STRATEGY.md          documentação detalhada sobre volumes (code replication)
│   ├── mcp/                            servidor MCP sobre o collector-results — ver MCP.md
│   │   ├── collector-mcp.py            tools read-only: targets, runs, artifacts, findings, diffs
│   │   ├── MCP.md                      setup, referência de tools, reescrita de path container/host
│   │   └── requirements.txt            SDK mcp (<2, FastMCP)
│   ├── database/                       volume (DATABASE_DIR) — collector-results (SQLite),
│   │                                   compartilhado por web-report E collector-mcp.py
│   ├── web-report/                     dashboard (Flask + HTMX + gunicorn) — consultas read-only
│   │                                   (mode=ro) + a ação explícita de delete de domínio
│   │   ├── app.py                      rotas, leitura do collector-results
│   │   ├── requirements.txt            flask, gunicorn
│   │   └── templates/                  index, target, runs, findings, diff, artifact, raw
│   └── templates/                      drop-ins para automação
│       ├── cron/collector              cron diário/semanal
│       ├── systemd/collector@          systemd timer template
│       ├── githooks/post-merge         hook de auto-rebuild para `git config core.hooksPath` (§5.0)
│       ├── gcp-terraform/main.tf       módulo Terraform pra uma VM GCP rodando o collector
│       └── alerts-notify/              templates de provedor de alertas (Discord, Slack, Teams, Telegram, Signal)
│           ├── discord-provider.yaml
│           ├── slack-provider.yaml
│           ├── teams-provider.yaml
│           ├── telegram-provider.yaml
│           ├── signal-provider.yaml
│           ├── README.md               guia de setup para cada provedor
│           └── MIGRATION.md            guia de migração do sistema antigo
│
├── tests/                              suíte automatizada em bash puro (bash 3.2/Linux, sem Docker nem rede)
│   ├── run_tests.sh                    runner — `bash tests/run_tests.sh [tests/test_X.sh ...]`
│   ├── lib.sh                          helpers (t_fail/assert_eq/assert_contains/assert_rc/t_tmpdir/load_env/t_db_env)
│   └── test_*.sh                       test_cli, test_config, test_execution, test_monitor, test_portability, test_utils
├── .github/workflows/ci.yml            CI (GitHub Actions): bash -n, shellcheck e a suíte em ubuntu-latest, Arch (container) e macOS 3.2
│
├── exploits/                            scripts standalone, manuais, de confirmação ativa —
│                                        NÃO são sourced pelo collector, não são alcançáveis por nenhuma flag
│                                        (ver exploits/README.md pro racional completo)
│   ├── aem_dam_ssrf_proxy.sh            confirma a SSRF do AEM em /libs/opensocial|shindig/proxy
│   │                                   (CVE-2018-12809 e correlatos)
│   └── README.md                        por que isso vive fora de functions/ + scans/ + sources/
│
└── demo/                               screenshots de divulgação
```

## 3. Fluxo de funcionamento

O entrypoint do container é o script `collector`. Resumidamente o fluxo é:

1. **Bootstrap.** `collector` carrega `functions/utils.sh` (banner, helpers, reset de variáveis globais) e depois faz `source` de `conf.d/operation.conf` e `conf.d/functions.conf` (obrigatórios), seguido de `conf.d/apis-recon.conf` e `conf.d/apis-emails.conf` — caindo para seus templates `.example` se os arquivos reais (gitignored) não existirem — pra herdar timeouts, threads, listas de portas curta/longa e chaves de API.
2. **Carga de módulos.** Em sequência são feitos `source` em todos os arquivos de `functions/` essenciais (`menu.sh`, `usage.sh`, `check_*`, `domains_*`, `url_recon.sh`, `webapp_*`, `emails_recon.sh`, `github_recon.sh`, `git.sh`, `diff.sh`, `files.sh`, `infra.sh`, além dos módulos do dashboard `cloudflare_tunnel.sh`, `web_report.sh`, `mcp_server.sh`, `db_usage.sh`, `llm_prompt.sh`, `llm_json.sh`, `dns_history.sh`, `fdns_snapshot.sh`) e em `scans/` (`acunetix.sh`, `nmap.sh`, `nuclei.sh`, `shodan.sh`, `takeover.sh`, `js_scans.sh`, `graphql_introspection.sh`, `s3_bucket_scan.sh`, `mcp_exposure_scan.sh`) — no shell principal, uma vez, no início, e é exatamente por isso que `github_recon.sh` precisa ser um arquivo de `functions/` e não parte de `sources/github.sh`: suas funções são chamadas *depois* que as subshells `( source ... ) &` por fonte de `subdomains_recon()` já terminaram, e uma função definida dentro de uma dessas subshells não sobrevive a ela.
3. **Validações.** `check_container` confirma que está rodando dentro do Docker (o script aborta fora dele); `check_binaries` valida a presença das ferramentas no PATH.
4. **Parse de CLI.** `menu "$@"` processa as flags (`-d`, `-dl`, `-u`, `-r`, `-wd`, `-we`, `-ws`, `-wc`, `-vc`, `-dr`, etc.). `validate_domain` aplica regex estrita a cada alvo. Sem argumentos, `usage` é exibido.
5. **Coerência.** `check_execution` valida combinações de flags inválidas, `check_parameter_conflicts` impede combinações mutuamente exclusivas, `check_directory_permission` testa se `/opt/collector/outputs` é gravável.
6. **Lock por alvo.** `collector_acquire_lock "${domain}"` usa `flock` para impedir execuções concorrentes contra o mesmo domínio (preserva a integridade dos `*_diff.txt`).
7. **Estrutura de diretórios.** `create_directory_structure` cria `outputs/<domain>/recon_YYYYMMDD/{log,tmp,report/{scan/{nmap,nuclei,shodan},webapp/{aquatone,enum,javascript,params,tech}}}`. Em modo "reuse" (rodando `-we`/`-ws`/`-wc` sem `-r`) ele reaproveita o recon_dir mais recente que tenha `domains_alive.txt`.
8. **Saída dry-run.** Se `-dr` (ou `--dry-run`) for passado, o script imprime um resumo de pré-voo (alvo, IPv4 regex, timeouts, wordlists, lista de portas, proxy, Shodan) e termina com exit 0 sem executar recon.
9. **Roteamento por modo de execução.** `domains_recon` (para `-d`/`-dl`) ou `url_recon` (para `-u`) decidem o subconjunto do pipeline a executar com base nas flags presentes. O fluxo "happy path" completo de `-d --recon --webapp-discovery --vhost-check --vhost-probe --vhost-probe-wordlist <arquivo> --webapp-enum --webapp-crawler --webapp-scan` é:
   1. `subdomains_recon` — dispara em paralelo todas as fontes em `sources/` (APIs OSINT + bruteforce DNS opcional + amass/subfinder/tlsx);
   2. `joining_subdomains` — `files.sh` consolida todas as saídas brutas em `tmp/` num único `domains_found.txt`, deduplicado e filtrado pelo domínio raiz;
   3. `diff_domains` — gera `domains_diff.txt` (delta em relação ao último run);
   4. `organizing_subdomains` — separa em `domains_alive.txt` (resolvem DNS) vs. `domains_without_resolution.txt` (candidatos a vhost), gera `domains_aliases.txt`, `domains_thirdpart.txt`, `domains_excluded.txt`;
   5. `infra_data` — coleta ASN, blocos de IP, IPv4/IPv6 (internos vs. externos), tenta `zone transfer`;
   6. `takeover_scan` — checagem de subdomain takeover contra `domains_without_resolution.txt`: resolução de cadeia de CNAME + casamento de fingerprint de provedor conhecido, `subjack`/`subzy`, e templates de takeover do nuclei, com confirmação ativa S3/HTTP quando possível; grava `domains_takeover.txt` (STRONG/MEDIUM/WEAK) e notifica os canais `critical`/`high` diretamente. Roda aqui, antes do `vhost_check` abaixo, já que `vhost_check` remove vhosts confirmados de `domains_without_resolution.txt`;
   7. `asn_sweep` + `ptr_sweep` — varrem o ASN/netblock e o `/24` reverso (PTR) de **todo** IP de infraestrutura em `infra_ipv4.txt` (não só o IP do domínio raiz, como antes); dedup por ASN/bloco e cap de segurança (`asn_max_targets`/`ptr_max_blocks`) evitam explodir o tempo de execução. Como `joining_subdomains` já rodou (passo 2), os hits novos são mesclados direto em `domains_found.txt` e re-resolvidos aqui mesmo, no mesmo padrão do `spider_src`;
   8. `nmap_scan` + `shodan_scan` — varredura de portas no conjunto de IPs externos;
   9. `webapp_alive` — `httpx` contra `domains_alive.txt` na lista de portas (`webapp_http_ports` com `-wsd`; a união completa `webapp_http_ports`+`webapp_tls_ports`+`webapp_multiple_ports` com `-wld`; ou só `webapp_http_ports`+`webapp_tls_ports` com `-wcp`);
   10. `vhost_check` **(somente quando `-vc|--vhost-check` é passado)** + `vhost_probe` **(somente quando `-vp|--vhost-probe` é passado, exige `-vpw|--vhost-probe-wordlist`)** — dois gates independentes, use um ou os dois, pra descobrir vhosts servidos pelos IPs externos. `vhost_check` testa candidatos com evidência prévia (curl+httpx, classifica STRONG/WEAK); `vhost_probe` testa uma wordlist genérica sem evidência prévia (single-tool, confirma por reprodutibilidade). Hits confirmados dos dois — STRONG do `vhost_check`, ou qualquer hit confirmado do `vhost_probe` — escrevem em `etc_hosts_file.txt` e são adicionados ao `/etc/hosts` do container para que as demais ferramentas resolvam transparentemente, com ou sem DNS público. WEAK do `vhost_check` fica só em `vhost_subdomains_weak.txt`, pra revisão manual. Quando `vhost_use_ffuf=yes` no `conf.d/functions.conf`, `vhost_probe` delega ao `ffuf` para descoberta muito mais rápida via wordlist;
   11. `build_consolidated_urls` — produz `webapp_consolidated.txt` (todas as URLs HTTP(S) vivas, DNS + vhosts STRONG);
   12. `webapp_tech` — captura cabeçalhos de resposta para fingerprinting (em `report/webapp/tech/`);
   13. `emails_recon` — Hunter.io + IntelX (phonebook target=2) + Lampyre + Snov.io + crawl de páginas/JS do consolidado;
   14. `crawler_js` + `crawler_params` — katana + waybackurls extraem JS e parâmetros e expandem `sitemap.xml` recursivamente. `crawler_js` então passa cada `.js` baixado por uma cadeia de pós-processamento: `beautify_js_files` formata e move o arquivo para `<nome>.beautify.js` (cópia de auditoria permanente, ainda ofuscada); `deobfuscate_js_files` reverte hex/unicode escapes, base64, o packer Dean Edwards e a codificação por array de strings do javascript-obfuscator, criando o `<nome>.js` final a partir dessa cópia; `scan_js_api` reconstrói as chamadas de API da aplicação (método/url/body) num relatório texto, num YAML OpenAPI 3.0 e numa Postman Collection v2.1; `scan_js_secrets` busca segredos hardcoded no JS já desofuscado — os tipos de arquivo que ela (e `scan_js_params`) grepam vêm do array `collector_secrets_scan_extensions` em `conf.d/functions.conf` — por default já um array de dez extensões (`*.js`, `*.py`, `*.env`, `*.yml`, `*.yaml`, `*.json`, `*.ts`, `*.properties`, `*.xml`, `*.config`), não um `*.js` fixo no código — pensado pra cobrir tanto `webapp_js_dir` (JS de navegador, quase sempre puro `.js`) quanto um clone git completo (`github_repos_scan_and_wordlist()` abaixo, onde um segredo comumente está fora de um `.js`). Para todo JWT que `scan_js_secrets` encontra, `jwt_analyze` (`scans/js_scans.sh`) decodifica e, pra um token RS256/ES256 cujo host de assinatura expõe o próprio JWKS, chama `jwt_forge_confusion.py` (`collector_jwt_forge_script` em `conf.d/operation.conf`) pra converter esse JWKS em PEM e forjar um token HS256 válido com ele — uma prova real de algorithm-confusion, não só uma nota de "JWKS encontrado" — gravado em `webapp_jwt_forged_tokens.txt` pra confirmação manual contra o endpoint que de fato consome o JWT (nenhuma requisição é feita contra o alvo em si). `crawler_params` então classifica os parâmetros descobertos por sink (`scan_js_params`);
   15. `nuclei_scan` — scan de vulnerabilidades contra o consolidado;
   16. `webapp_enum` — gobuster + dirsearch contra o consolidado, `robots.txt`, `sitemap.xml`; `aquatone_screenshot` em cada lote; `git_rebuild` (git-dumper) se diretórios `.git/` forem encontrados;
   17. `diff_artifacts` — gera `*_diff.txt` para cada artefato relevante;
   18. `build_llm_prompt` — concatena todos os artefatos em `llm-prompt.txt` com cabeçalho de instruções;
   19. `build_llm_json` — percorre `report_dir` recursivamente e empacota todo arquivo em `collector-report-<target>.json` (irmão estruturado, machine-parseable, de `llm-prompt.txt` — mesma run, saída bruta, formato JSON para uma chamada de API em vez de um arquivo de texto colado);
   20. `record_history` — anexa uma linha ao `<domain>_history.csv` (CSV de tendência);
   21. `db_usage` — upsert idempotente da run no `collector-results` (SQLite, WAL, FKs);
   22. `run_summary` — imprime um resumo legível (subdomínios encontrados/vivos, IPs únicos, webapps, findings do nuclei, duração) e envia o mesmo resumo ao canal de notify;
   23. `start_web_report` — inicia (ou reaproveita) o gunicorn na porta 8000 (interna ao container; publicada na 8001 por padrão via `-ru|--report-up`, veja 5.6); opcionalmente sobe um tunnel Cloudflare se `cloudflare_tunnel="yes"`;
   24. `start_mcp_server` — inicia (ou reaproveita) o `collector-mcp.py` via `streamable-http` na porta 8010, quando `-mu|--mcp-up` foi passado (veja 5.7);
   25. `message "${domain}" finished` — envia notificação final via `notify` (Slack/Discord/Telegram/etc., conforme o `<provider>-provider.yaml` apontado por `notify_config` em `conf.d/functions.conf`).

Para `-u <url>`, o pipeline é reduzido a webapp_enum + robots + sitemap + crawler + nuclei + aquatone — sem recon de subdomínios, infraestrutura ou nmap.

## 4. Arquivos esperados ao final e função de cada um

Todos os artefatos finais vivem em `outputs/<domain>/recon_YYYYMMDD/`:

`log/recon_YYYYMMDD.log` — log completo da execução (stderr + stdout das ferramentas), útil para debug e auditoria.

`tmp/` — saídas brutas intermediárias de cada fonte (JSON do crt.sh, HTML de dnsrepo, etc.). Pode ser inspecionado durante a execução com `tail`; é o material que `joining_subdomains` consolida.

### Subdomínios e DNS
`report/domains_found.txt` — todos os subdomínios descobertos, deduplicados e filtrados pelo domínio raiz.
`report/domains_diff.txt` — apenas o delta em relação ao último run (alimenta a notificação).
`report/domains_alive.txt` — subdomínios que resolvem em DNS; é a base para `webapp_alive`.
`report/domains_without_resolution.txt` — candidatos a vhost (não resolvem, mas aparecem em fontes); também é o input do `takeover_scan`.
`report/domains_excluded.txt` — itens filtrados via `-ed`/`-el`.
`report/domains_takeover.txt` — candidatos a subdomain takeover a partir de `domains_without_resolution.txt` (TAB-separated: `vhost cname_chain provider confidence fpr`), confiança STRONG/MEDIUM/WEAK; STRONG notifica o canal `critical`, MEDIUM/WEAK notificam `high`.
`report/domains_aliases.txt` — CNAMEs detectados (útil para takeover).
`report/domains_thirdpart.txt` — hosts apontando para infraestrutura de terceiros (CDN, SaaS).
`report/zone_transfer.txt` — resultado do AXFR (vazio se o servidor não permitir, o que é o esperado).

### Infraestrutura
`report/domains_infrastructure.txt` — visão consolidada da infra do alvo.
`report/domains_internal_ipv4.txt` / `domains_external_ipv4.txt` / `domains_external_ipv6.txt` — IPs separados por contexto (com mapeamento `hostname<TAB>ip`).
`report/infra_as.txt` — ASNs do alvo.
`report/infra_ipv4.txt` / `infra_ipv4_diff.txt` / `infra_ipv6.txt` / `infra_blocks.txt` — IPs e netblocks únicos detectados (com diff).

### Web
`report/webapp_consolidated.txt` — **o artefato central**: lista de todas as URLs HTTP(S) vivas (resolução DNS + vhosts STRONG validados). É o input de gobuster, dirsearch, nuclei, katana, aquatone.
`report/webapp_consolidated_diff.txt` — delta entre runs (foco do operador).
`report/etc_hosts_file.txt` — mapeamento `ip<TAB>hostname` injetado em `/etc/hosts` do container. Leva hits **STRONG** do `vhost_check` **e** hits confirmados do `vhost_probe` (mesma barra: passou pela baseline multi-amostra + reprodutibilidade). WEAK do `vhost_check` nunca entra aqui — é sinal de confiança única (curl e httpx concordam), não dupla.
`report/vhost_subdomains_strong.txt` / `vhost_subdomains_weak.txt` / `vhost_subdomains_diff.txt` — hits de `vhost_check`, classificados por confiança (STRONG = curl e httpx concordam; WEAK = só um dos dois) e o delta de STRONG entre runs. WEAK fica de fora do pipeline automático de propósito — não é injetado em `/etc/hosts` nem alimenta `webapp_consolidated.txt` — mas é persistido pra revisão manual, em vez de ser calculado e descartado.
`report/vhost_probe_hits.txt` — hits confirmados do `vhost_probe`, no mesmo layout de `vhost_subdomains_strong/weak.txt` (`scheme://host<TAB>ip:porta<TAB>Size: N<TAB>Hash: X<TAB>tag`), com o tag sempre `CONFIRMED` — sem tier de confiança real (é ferramenta única, não tem o consenso curl+httpx do `vhost_check` — ou confirma por reprodutibilidade, ou não entra aqui). Também alimenta `etc_hosts_file.txt`/`vhost_urls.txt`, então é testável mesmo sem DNS público.
`report/robots_urls.txt` — URLs extraídas dos `robots.txt` coletados.
`report/sitemap_urls.txt` — URLs colhidas recursivamente de `sitemap.xml`/`sitemapindex`.
`report/webapp_js_secrets.txt` — segredos, tokens, JWTs e chaves de API encontrados no JS já desofuscado.
`report/webapp_jwt_forged_tokens.txt` — para todo JWT RS256/ES256 em que `jwt_analyze` encontrou o JWKS do próprio host de assinatura: o JWT original (truncado), separado por tab do token HS256 que `jwt_forge_confusion.py` forjou a partir desse JWKS via conversão JWK→PEM — uma prova de ataque de algorithm-confusion, pronta pra confirmação manual. Só é gravado quando a forja tem sucesso; um JWKS encontrado mas não forjável fica apenas como nota de candidato em `log/recon_YYYYMMDD.log`.
`report/webapp_js_params.txt` — parâmetros descobertos + classificação por sink (SQLi, XSS, SSRF, XXE, CMD, etc.).
`report/webapp_js_api.txt` — chamadas de API (método/url/body) reconstruídas do JS, como texto-fonte bruto — melhor esforço estático para triagem manual, nunca um valor resolvido/verificado.
`report/webapp_js_api_openapi.yaml` — as mesmas chamadas reconstruídas num documento OpenAPI 3.0; toda operação carrega uma extensão `x-source` apontando para o file:line de origem.
`report/webapp_js_api_postman_collection.json` — as mesmas chamadas reconstruídas numa Postman Collection v2.1, com o alvo como variável de collection `{{baseUrl}}` — importa e roda sem configuração.

### E-mails
`report/email_recon.txt` / `email_recon_diff.txt` — endereços de e-mail do alvo (APIs + crawl), filtrados pelo domínio.

### Scans
`report/scan/nmap/nmap_scan.txt` — saída do nmap nos IPs externos.
`report/scan/shodan/shodan_scan.txt` — enriquecimento via API Shodan (portas, banners, CVEs).
`report/scan/nuclei/nuclei_scan.result` — findings do nuclei contra `webapp_consolidated.txt`.
`report/scan/nuclei/nuclei_scan_diff.txt` — delta dos findings entre runs.
`report/scan/nuclei/nuclei_web_fuzzing.result` — saída específica dos templates de fuzzing.

### Webapp enum
`report/webapp/aquatone/` — screenshots HTML+PNG de todas as URLs vivas (visão rápida da superfície).
`report/webapp/enum/` — saída bruta de gobuster e dirsearch por host.
`report/webapp/javascript/` — um `<nome>.js` (desofuscado, final) + `<nome>.beautify.js` (formatado mas ainda ofuscado, cópia de auditoria permanente) por arquivo baixado. `<nome>.js` é o input de `webapp_js_secrets`/`webapp_js_params`/`webapp_js_api`; `*.beautify.js` é excluído dos três.
`report/webapp/params/` — saída bruta de katana e waybackurls.
`report/webapp/tech/` — cabeçalhos de resposta para fingerprinting (Server, X-Powered-By, etc.).

### Síntese e persistência
`report/llm-prompt.txt` — bundle único com todos os artefatos acima e cabeçalho de instruções; pronto para colar em qualquer LLM e seguir com análise.
`<domain>_history.csv` (dentro deste `report/`) — uma linha por run, alimenta tendência no dashboard.
`support/database/collector-results` (volume próprio, `DATABASE_DIR`, compartilhado por web-report e collector-mcp.py) — SQLite com `targets(domain PK)` + `recon_runs(domain, run_id, ...)` + view `latest_run`, mais uma tabela virtual FTS5 `search_index` (uma linha por linha de todo arquivo `*.txt` dentro do `report_dir` de um run, populada por `ingest_search_index()` em `db_usage.sh`) que alimenta a rota `/search` do dashboard — só o run mais recente por domínio fica indexado, o mesmo escopo que a rota sempre teve. Idempotente: re-rodar o mesmo `run_id` só grava se o payload mudou. Os módulos de monitoramento (`-dh`/`-fs`) gravam no mesmo banco as tabelas próprias — `monitor_runs` (registro de execução do módulo, separado de `recon_runs` para não virar `latest_run`), `dns_history_hosts`, `dns_history_records` e `fdns_snapshots` — sem passar pelo CSV do `db_usage()` (detalhes em `docs/dns-monitoring-modules-pt-br.md`).

## 5. Comandos para executar o collector

### 5.0. Mantendo o collector atualizado

`collector-docker --image <subcomando>` automatiza o pull de mudanças e rebuild da imagem Docker **apenas quando necessário**:

```bash
./collector-docker --image update              # git pull + rebuild condicional
./collector-docker --image pull                # apenas git pull, sem rebuild
./collector-docker --image build-only          # apenas rebuild, sem pull
./collector-docker --image update --force-build # força rebuild mesmo sem mudanças estruturais
./collector-docker --image create              # rebuild limpo do zero: --no-cache --pull, ignora o git
./collector-docker --image rm                  # remove a imagem local (docker rmi)
./collector-docker --image rm --force          # força remoção mesmo com container parado referenciando a imagem
```

Os subcomandos `update`/`pull` inspecionam os arquivos modificados e só disparam rebuild da imagem quando **arquivos estruturais** mudam (Dockerfiles, `functions/check_binaries.sh`). Mudanças apenas em scripts são servidas instantaneamente via montagem de volumes no `collector-docker`, então não precisam de rebuild. Já o `create` sempre reconstrói do zero, ignorando tanto o git quanto o cache de build do Docker. `rm` (alias `remove`) só remove a imagem local.

Opcional: instale o hook git `post-merge` para auto-rebuild após cada `git pull`:

```bash
git config core.hooksPath support/templates/githooks
# Agora git pull dispara rebuild automaticamente quando arquivos estruturais mudam (via collector-docker --image build-only)
```

**Nota importante:** O `collector-docker` monta os scripts (`collector`, `functions/`, `scans/`, `sources/`, `support/runtime/`) como volumes read-only do host. Isso significa que alterações de código ficam disponíveis instantaneamente sem rebuild da imagem Docker. A imagem só precisa ser reconstruída quando binários ou pacotes do sistema mudam.

A imagem compila e roda nativamente na arquitetura do host: `collector_platform` em `conf.d/operation.conf` (default `auto`, resolvido do host para `linux/arm64` ou `linux/amd64`; sobrescreva por invocação com a variável de ambiente `COLLECTOR_PLATFORM`) é passado a `docker build`/`docker run`, e os Dockerfiles selecionam os binários de Go/aquatone/cloudflared por `TARGETARCH`.

### 5.1. Validação pré-voo (dry run)

Antes de disparar um pipeline demorado, use `-dr` (ou `--dry-run`) para validar que configuração, locks e permissões estão corretos:

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection -dr
```

Isso executa todas as validações pré-voo (parse de CLI, validação de domínio, criação de diretórios, aquisição de lock) e imprime um resumo dos parâmetros resolvidos. Termina com exit 0 sem gerar tráfego.

Os exemplos abaixo usam exclusivamente o wrapper `collector-docker`, que injeta automaticamente os volumes (`outputs`, `wordlists`, `conf.d/`) — e o `-p 0.0.0.0:8001:8000` (porta-host:porta-container, conforme os defaults de `conf.d/operation.conf`), mas **apenas** quando `-ru|--report-up` está presente (o dashboard nunca sobe de outra forma, veja a seção 5.6). Rodar o collector via `docker run`/`docker compose` direto também é possível — `collector` é, por baixo, só um entrypoint de container — mas significa gerenciar manualmente cada volume, a porta do dashboard e o nome/ciclo de vida do container, exatamente a burocracia que o `collector-docker` existe pra eliminar; este guia não mostra mais esse caminho, já que flags montadas manualmente de forma inconsistente eram a causa mais comum de confusão relatada com o dashboard.

O wrapper também injeta o timezone automaticamente, como `-e TZ=...` em todo container que ele lança (`-d`, `-dl`, dashboard/MCP persistente). Prioridade: variável de ambiente `TZ` no momento da chamada > `collector_container_tz` em `conf.d/operation.conf` (fixa o timezone de todo container independente do clock do host — confira o valor atual direto no arquivo) > auto-detecção a partir do `/etc/localtime` do host (lê o alvo do symlink, funciona tanto em Linux quanto em macOS). Sem nenhuma das três, cai no default do próprio container (UTC) — mesmo comportamento de sempre, não é uma nova forma de falha.

### 5.2. Etapas Encadeadas (com dependência explícita)

O comando mais completo possível numa chamada só — todo o pipeline contra um domínio, de ponta a ponta — é:

```
collector-docker -d dominio.com -r -wd -wsd -vc -vp -vpw wordlist_vhost.txt -we -ww wordlist_dirs.txt -wc -wxc -ws
```

Antes de ver como ele se divide em etapas, vale decompor essa linha flag por flag, na ordem em que aparecem — cada uma soma uma capacidade sobre a anterior (a tabela **A**, em §5.9 abaixo, detalha para cada flag exatamente quais funções e arquivos ela acrescenta; aqui o resumo é só o suficiente para entender o comando):

- `-d dominio.com` — define o domínio alvo.
- `-r` — recon puro: descobre subdomínios, infraestrutura, ASN/IPs, e roda nmap/Shodan. É o ponto de partida; nenhuma flag depois funciona sem ele (ou sem um `domains_alive.txt` de uma execução anterior).
- `-wd -wsd` — descoberta de aplicações web vivas na lista curta de portas HTTP. Gera `webapp_consolidated.txt`, o arquivo do qual praticamente todas as etapas seguintes dependem.
- `-vc -vp -vpw wordlist_vhost.txt` — validação de vhost: `-vc` cruza curl+httpx contra cada IP de `infra_ipv4.txt`; `-vp` testa uma wordlist genérica (por isso exige `-vpw`). São duas flags independentes, aqui usadas juntas.
- `-we -ww wordlist_dirs.txt` — enumeração de diretórios/arquivos (gobuster + dirsearch) contra `webapp_consolidated.txt`; exige uma wordlist via `-ww`.
- `-wc` — crawler de JS e mineração de parâmetros, incluindo detecção de segredos/JWT e reconstrução de API.
- `-wxc` — confirmação ativa (dalfox/sqlmap) dos candidatos a XSS/SQLi que o crawler já sinalizou; só tem efeito combinada com `-wc`.
- `-ws` — scan de vulnerabilidades (nuclei) contra o consolidado.

Dá pra quebrar esse mesmo pipeline em etapas separadas — por exemplo, pra revisar os achados de uma etapa antes de decidir rodar a próxima, ou rodá-las em janelas de tempo diferentes:

| # | Comando | Depende de | Erro se a dependência faltar |
|---|---|---|---|
| 1 | `collector-docker -d dominio.com -r` | nada — é o ponto de partida | — |
| 2 | `collector-docker -d dominio.com -wd -wsd -vc -vp -vpw wordlist_vhost.txt` | `domains_alive.txt` da etapa 1 | *"The -wd\|--webapp-discovery option requires -r\|--recon to discover alive domains first..."* |
| 3 | `collector-docker -d dominio.com -we -ww wordlist_dirs.txt` | `webapp_consolidated.txt` da etapa 2 | *"The -we\|--webapp-enum option requires -wd\|--webapp-discovery to discover web applications first..."* |
| 4 | `collector-docker -d dominio.com -wc -wxc` | `webapp_consolidated.txt` da etapa 2 (não da 3) | *"The -wc\|--webapp-crawler option requires -wd\|--webapp-discovery to discover web applications first..."* |
| 5 | `collector-docker -d dominio.com -ws` | `webapp_consolidated.txt` da etapa 2 (não da 3 ou 4) | *"The -ws\|--webapp-scan option requires -wd\|--webapp-discovery to discover web applications first..."* |

**Cada etapa depende da anterior ter rodado contra o mesmo domínio — isso é dependência de dado, não bug.** Cada uma checa se o arquivo que ela precisa já existe no run mais recente daquele domínio (`create_directory_structure` escolhe automaticamente o `recon_*/` mais recente que tenha o arquivo certo — veja §3, passo 7). Pular uma etapa (por exemplo, rodar a etapa 3 sem nunca ter rodado a etapa 2 antes) **não trava nem falha silenciosamente** — o collector imprime a mensagem de erro exata da coluna acima e para, antes de tentar qualquer coisa. Rodar fora de ordem não é "o collector não funciona", é a checagem de dependência fazendo exatamente o que ela deveria fazer.

Duas ressalvas sobre separar em etapas assim:

- **A etapa 2 não dá pra quebrar mais** — `-vc`/`-vp` exigem a **flag** `-wd` presente na própria chamada (não um `webapp_consolidated.txt` já existente), diferente das etapas 3-5. Não existe jeito de rodar vhost numa chamada separada reaproveitando um `-wd` anterior; elas têm que vir sempre juntas.
- **Rodar as etapas 4/5 separadas da 3 cobre menos URL do que rodá-las juntas.** `-wc`/`-ws` sozinhas processam só `webapp_consolidated.txt`; não pegam as URLs que a etapa 3 (`-we`) descobriu via `robots.txt`/`sitemap.xml` (`robots_urls.txt`/`sitemap_urls.txt`). Pra cobertura completa incluindo essas URLs, rode `-wc`/`-ws` **junto** com `-we` na mesma chamada: `collector-docker -d dominio.com -we -ww wordlist_dirs.txt -wc -wxc -ws`.

### 5.3. Comandos básicos de reconhecimento

Recon "puro" — só descobre subdomínios, infra, ASN, IPs e roda nmap/Shodan. Não toca em HTTP:

```bash
collector-docker -d example.com --recon
```

O que entrega: `domains_found.txt`, `domains_alive.txt`, `domains_without_resolution.txt`, `infra_*.txt`, `scan/nmap/nmap_scan.txt`, `scan/shodan/shodan_scan.txt`, `email_recon.txt`. Bom como primeiro passo para mapear o perímetro sem gerar tráfego HTTP barulhento.

Recon + descoberta de aplicações web na lista de portas HTTP fixas (definida em `conf.d/functions.conf` como `webapp_http_ports`):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection
```

O que entrega: tudo do comando anterior + `webapp_consolidated.txt` (URLs HTTP(S) vivas) e `webapp/tech/` com cabeçalhos de fingerprinting. Este é o ponto de entrada típico para qualquer alvo novo. **Nota:** a descoberta de vhosts (`vhost_subdomains_strong.txt`, `etc_hosts_file.txt`) exige `-vc|--vhost-check` e/ou `-vp|--vhost-probe` (que também exige `-vpw|--vhost-probe-wordlist`) — duas flags independentes, veja abaixo.

Recon + descoberta de aplicações web **com validação de vhost** (`-vc` e `-vp` juntos — cada uma funciona sozinha também):

```bash
collector-docker -d example.com --recon --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt
```

O que entrega: tudo acima + `vhost_subdomains_strong.txt`, `vhost_subdomains_weak.txt` (de `-vc`), `vhost_probe_hits.txt` (de `-vp`), `etc_hosts_file.txt`. `vhost_check` sonda cada IP de `infra_ipv4.txt` usando validação cruzada dual-tool (curl + httpx); `vhost_probe` testa uma wordlist genérica com uma ferramenta só (ou `ffuf`, se habilitado), confirmando por reprodutibilidade. STRONG (vhost_check) e qualquer hit confirmado (vhost_probe) são injetados em `/etc/hosts` e alimentam `webapp_consolidated.txt`; WEAK (vhost_check) fica persistido só pra revisão manual.

### 5.4. Comandos intermediários

Enumeração de diretórios/arquivos contra um recon já feito (reuso do `recon_YYYYMMDD/` mais recente):

```bash
collector-docker -d example.com --webapp-enum \
  --webapp-wordlists /opt/collector/wordlists/common.txt
```

O que entrega: `webapp/enum/` (gobuster + dirsearch), `robots_urls.txt`, `sitemap_urls.txt`, `webapp/aquatone/` (screenshots), e se algum `.git/` for exposto, `git-dumper` reconstrói o repositório.

> **Os paths de wordlist são resolvidos dentro do container.** O argumento de `--webapp-wordlists` (e de `-s|--subdomain-brute`) é validado por um `[[ -s ... ]]` do bash que roda *dentro* do container — então um path do host como `~/minha.txt` falha mesmo o arquivo existindo. Copie a wordlist para `${WORDLISTS_DIR}` no host (default: `<root>/wordlists`, montado em `/opt/collector/wordlists`) e passe o path do container (como no exemplo acima), ou sobrescreva `WORDLISTS_DIR=<diretório-do-seu-arquivo>` ao invocar o `collector-docker` para que o wrapper monte esse diretório.

Crawler de JS e mineração de parâmetros (também reuso):

```bash
collector-docker -d example.com --webapp-crawler
```

O que entrega: `webapp/javascript/` (JS desofuscado como `<nome>.js`, mais a cópia de auditoria ainda ofuscada `<nome>.beautify.js`), `webapp/params/` (saída de katana + waybackurls), `webapp_js_secrets.txt` (chaves/tokens/JWTs hardcoded) + `webapp_jwt_forged_tokens.txt` (tokens HS256 forjados pra todo JWT cujo host de assinatura RS256/ES256 expôs o próprio JWKS), `webapp_js_params.txt` (parâmetros com classificação por sink), `webapp_js_api.txt` + `webapp_js_api_openapi.yaml` + `webapp_js_api_postman_collection.json` (as chamadas de API da aplicação reconstruídas do JS — importe a collection do Postman direto, ou o spec OpenAPI em qualquer client). Foco em achar vetores de injeção e mapear a superfície de API para a fase ofensiva.

Scan de vulnerabilidades isolado (também reuso):

```bash
collector-docker -d example.com --webapp-scan
```

O que entrega: `scan/nuclei/nuclei_scan.result` e `nuclei_scan_diff.txt` contra `webapp_consolidated.txt`.

Recon contra uma lista de alvos, em paralelo (cron/agenda em massa) com filtro de escopo — **este é o caminho certo para escalar o collector contra múltiplos domínios ao mesmo tempo**, em vez de disparar vários `-d` manualmente:

```bash
collector-docker -dl /opt/collector/outputs/targets.list \
  --recon --webapp-discovery --webapp-short-detection \
  -el /opt/collector/outputs/exclude.list
```

O que entrega: o pipeline completo executado por alvo, com lock independente por domínio e cada alvo gerando seu próprio `outputs/<domain>/recon_YYYYMMDD/`. `collector-docker` roda cada alvo num **container Docker real e independente** (`collector-dl-<domínio>`), não dentro de um container só — e é exatamente por serem containers de verdade, não threads de um script, que `-dl` escala: o grau de paralelismo é controlado por `collector_domainlist_max_parallel` em `conf.d/operation.conf` (default `10`), reduzível para `1` (série) se o rate-limit das APIs OSINT do alvo exigir, ou aumentável além de `10` com cautela (veja o aviso abaixo). Enquanto roda, o terminal mostra uma tela que se atualiza a cada ~2s com quem está em execução/na fila/concluído em vez do log cru de N containers; acompanhar um alvo específico: `docker logs -f collector-dl-<domínio-com-hífen>` (narração de progresso) ou `tail -f outputs/<domínio>/recon_*/log/recon_*.log` (log completo). `collector-docker --shutdown domain-list` (ou `--shutdown` sem escopo, que também encerra tudo o mais) para e remove qualquer `collector-dl-*` ainda rodando, inclusive depois de um Ctrl-C no meio da lista.

> **Aviso:** acima de **10 containers** paralelos (`collector_domainlist_max_parallel` > 10) é comum notar lentidão e travamento. Cada container roda ferramentas pesadas por conta própria (nmap, nuclei, as ~60 fontes OSINT de `subdomains_recon()` já paralelizadas internamente, etc.), e todos competem pelos mesmos recursos de CPU, rede e Docker daemon do host rodando `collector-docker`. Suba esse valor de forma incremental e observe a carga da máquina antes de ultrapassar esse limite.

Antes de lançar qualquer coisa, o `-dl` valida o DNS (registro A) de cada alvo: domínios que não resolvem não rodam e vão para `<stem>.skipped`, enquanto os que resolvem vão para `<stem>.valid` e são os únicos iniciados. Se `<stem>.valid` ou `<stem>.skipped` já existirem, o `-dl` se recusa a iniciar e imprime o comando `rm -f` — remova-os antes de validar aquela lista de novo. Só falhas reais de container terminam em `<stem>.failed` (um arquivo-irmão pronto pra reexecução direta via `collector-docker -dl <stem>.failed ...`), e o diretório `recon_YYYYMMDD/` mais recente de um alvo que falhou é renomeado para `recon_YYYYMMDD.failed/` pra não ser confundido com uma execução boa.

Enquanto a lista roda, a tela (atualizada a cada ~2s) mostra no topo o comando que a invocou e o banner do collector, seguidos de `Started: <timestamp>` e as listas "Running"/"Queued"/"Completed" (todo output do collector é padronizado em inglês, independente do idioma desta doc); ao terminar, a mesma tela troca a linha de status ao vivo por `Finished: <timestamp>` e `Total duration: <Xh Ym Zs>`. Qualquer domínio que falhe (exit code não-zero, ou status de container que não pôde ser confirmado após 3 tentativas seguidas de `docker inspect` — um daemon Docker sob carga pesada pode devolver uma leitura vazia pra um container que continua rodando) entra no resumo final **e** é salvo em `<arquivo-da-lista-sem-extensão>.failed`, um arquivo-irmão da lista original pronto pra reexecução direta: `collector-docker -dl <arquivo-sem-extensão>.failed ...`. Ctrl-C tem dois estágios: o primeiro sinaliza pra parar de lançar novos alvos e deixa os já em execução terminarem sozinhos em background, com uma janela de 5 segundos pra apertar de novo; um segundo Ctrl-C dentro dessa janela força `docker rm -f` imediato só nos containers daquela chamada específica, sem esperar nada (e sem gerar arquivo `.failed` pra essa interrupção).

URL única (sem recon de subdomínios, sem nmap/Shodan, sem vhost):

```bash
collector-docker -u https://app.example.com \
  --webapp-wordlists /opt/collector/wordlists/common.txt
```

O que entrega: pipeline de webapp completo (enum + robots + sitemap + crawler + nuclei + aquatone) contra apenas a URL informada. Ideal para escopos restritos a uma única aplicação.

Duas outras flags restringem ou redirecionam tráfego em vez de adicionar uma etapa ao pipeline: `-l|--limit-urls <n>` limita quantas URLs o `webapp_enum` de fato testa (o loop em `functions/webapp_enum.sh` para assim que `urls_tested` alcança `limit_urls`) — útil pra validar uma wordlist contra um punhado de URLs antes de rodar contra o `webapp_consolidated.txt` completo. `-p|--proxy <ip:porta>` roteia toda requisição curl/httpx/gobuster/ffuf/git-dumper feita durante a run (`webapp_discovery.sh`, `webapp_enum.sh`, `git.sh`) por aquele proxy — útil pra inspecionar o próprio tráfego do collector no Burp/mitmproxy ou pra manter um caminho de saída controlado.

### 5.5. Comando completo do collector

Pipeline end-to-end — recon + descoberta web + vhost + enumeração + crawler + scan de vulnerabilidades — em um único disparo:

```bash
collector-docker -d example.com \
  --recon \
  --webapp-discovery --webapp-short-detection \
  --vhost-check --vhost-probe --vhost-probe-wordlist /opt/collector/support/runtime/wordlists/vhost-probe-names.txt \
  --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt \
  --webapp-crawler \
  --webapp-scan
```

O que entrega: **todos** os artefatos descritos na seção 4, incluindo `llm-prompt.txt`, `<domain>_history.csv` atualizado e ingestão no `collector-results`. Adicione `--report-up` a esse comando se também quiser o dashboard no ar depois (veja abaixo) — normalmente fica de fora na invocação agendada em cron/systemd (semanal), onde só o diff por artefato precisa chegar ao canal de notificação.

### 5.6. O dashboard — sob demanda, via `--report-up`

O dashboard nunca sobe por conta própria. O `collector` roda como PID 1 do container, então um dashboard apenas deixado em background seria derrubado no instante em que o recon termina e o PID 1 sai — o kernel destrói todo o namespace de PIDs no momento em que seu processo init morre, independente de `docker run --rm`. Por isso o dashboard só sobe quando `-ru|--report-up` é explicitamente passado, e quando isso ocorre, o próprio container permanece vivo (em background, sem `--rm`, porta publicada) por exatamente o tempo que o dashboard deve continuar servindo:

```bash
# Dashboard isolado, lendo resultados de um scan anterior (sem novo recon):
collector-docker --report-up          # background, http://0.0.0.0:8001, persiste até ser parado
collector-docker --shutdown           # encerra a partir de outro shell

# Ou combinado com um recon novo, no mesmo container:
collector-docker -d example.com --recon --report-up
collector-docker --shutdown           # encerra quando terminar
```

`--report-up` isolado exige um `collector-results` dentro de `support/database/` (aborta com mensagem clara caso contrário, antes mesmo de iniciar um container); combinado com um recon, é esse recon que cria o DB, então essa verificação não se aplica. De qualquer forma, recusa iniciar quando outra instância já estiver rodando (via colisão de nome de container + pidfile), e os caminhos de leitura do dashboard são read-only — o Flask abre o SQLite com `mode=ro` (seu único caminho de escrita é o delete explícito de domínio documentado ao final desta seção). O wrapper nomeia o container como `collector-reconnaissance` (sobrescreva via `COLLECTOR_CONTAINER_NAME=<nome>` no ambiente), que é o alvo de `--shutdown` no host independente de qual das duas formas acima o iniciou (e independente de o servidor MCP também estar rodando ali — veja 5.7 abaixo).

`--shutdown` tem que ser usado isolado, **opcionalmente seguido de um escopo**: `recon|url|report|mcp|domain-list|all` (sem escopo = `all`, o comportamento de sempre — derruba tudo). Passar qualquer outra flag junto dele (uma flag de alvo, `--report-up`, qualquer uma) é rejeitado com erro de uso em vez de ser silenciosamente ignorado. Isso é verificado duas vezes: pelo `collector-docker` no host (antes de tocar no Docker) e pelo próprio `collector` dentro do container (então a regra vale mesmo chamando o `collector` direto, sem passar pelo wrapper). Os escopos `report`/`mcp` são o que esta seção e a 5.7 abaixo detalham — pare só o dashboard ou só o MCP sem derrubar o outro.

As duas imagens Docker (`Dockerfile-debian`/`Dockerfile-archlinux`) também declaram um `HEALTHCHECK` nativo do Docker (`--interval=30s --timeout=5s --start-period=15s --retries=3`) que roda `support/runtime/scripts/web_report_healthcheck.sh` dentro do container. Como a maioria dos containers que essa imagem roda é recon simples sem `--report-up`, a sonda trata a ausência do pidfile do dashboard (`support/web-report/run/web-report.pid`) como "nada pra checar" e responde saudável — só um container que de fato subiu o gunicorn (via `-ru|--report-up`) tem seu `/health` efetivamente curlado, e só esse container pode ficar `unhealthy`. O status aparece em `docker ps`/`docker inspect`, não em nenhum comando do `collector-docker`.

Sem `--report-up`, nada muda em relação a um recon simples: o container roda em foreground, usa `--rm`, e a porta do dashboard nunca é publicada — não há dashboard para alcançar de qualquer forma, então publicar a porta seria inútil. Quando `--report-up` *é* passado e a porta host já está ocupada, o `collector-docker` agora falha rápido com uma mensagem clara em vez de omitir silenciosamente o `-p` — um container persistente, sem `--rm`, que nunca publicou de fato sua porta ficaria ali sem utilidade.

Toda configuração que afeta a exposição do dashboard mora em `conf.d/operation.conf` — o `collector-docker` lê esse arquivo em vez de fixar seus próprios valores; um fallback fixo de `127.0.0.1`/`8000` só entra em cena como último recurso, se esse arquivo não existir ou não puder ser lido (um caso bem mais raro que o default normal de operação abaixo). A porta é dividida em duas variáveis independentes: `web_report_container_port` (default `8000`) é o que o gunicorn vincula *dentro* do container, e `web_report_host_port` (default `8001`) é o que é publicado do lado host do `-p` — o `collector-docker` lê as duas do mesmo arquivo pra montar o `-p`, e `web_report_host_port` cai pro valor de `web_report_container_port` se não for definida, então mudar só uma mantém a outra sincronizada. O endereço publicado, `web_report_host_address`, **tem default `0.0.0.0`** (publicado em toda interface) — essa é a ÚNICA variável que controla se outra máquina consegue acessar o dashboard; defina como `127.0.0.1` pra restringir à máquina que roda o collector, ou pro IP de LAN/público daquela máquina pra publicar numa interface específica — a URL impressa sempre usa esse mesmo valor, então ela já fica acessível automaticamente de onde você está acessando. `web_report_container_address` no mesmo arquivo é uma configuração diferente, interna ao container (o próprio endereço de bind do gunicorn dentro do namespace de rede do container), e não precisa mudar pra isso. As variáveis de ambiente `WEB_REPORT_HOST_ADDRESS`/`WEB_REPORT_HOST_PORT` existem só pra sobrescrever isso numa única invocação do `collector-docker`, tendo prioridade sobre `conf.d/operation.conf` quando definidas. O `docker-compose.yaml` não consegue executar lógica de shell pra ler o `conf.d/operation.conf`, então a linha `ports:` carrega seu próprio fallback `127.0.0.1`/`8000` fixado direto no YAML (`${WEB_REPORT_HOST_ADDRESS:-127.0.0.1}:${WEB_REPORT_CONTAINER_PORT:-8000}`) — mantido em sincronia com o `operation.conf` manualmente via `.env`, não lido dele.

Vale notar que `--report-up` nomeia um único container fixo (`COLLECTOR_CONTAINER_NAME`, default `collector-reconnaissance`) e publica uma única porta fixa — é feito pra rodar uma vez, não várias em paralelo. Rodar vários recons ao mesmo tempo contra domínios diferentes funciona bem sem `--report-up` (lock por alvo + containers anônimos + banco de resultados em modo WAL tornam isso seguro); suba um único dashboard compartilhado depois pra ver todos juntos.

O dashboard não é estritamente read-only: sua tabela `Targets — latest run` permite selecionar um ou mais domínios e apagá-los após confirmação (`POST /targets/delete`), e o equivalente na CLI é `-dd|--delete-domains d1,d2` (separados por vírgula, pode repetir; `-dd` tem que ser usado isolado — o `collector` rejeita qualquer outra flag junto). Os dois caminhos removem as linhas do domínio de todas as tabelas (`findings`, `search_index`, `assets`, `recon_runs`, `monitor_runs`, `dns_history_hosts`, `dns_history_records`, `fdns_snapshots`, `targets`) e apagam `outputs/<domain>/` por completo; a transação do banco faz commit antes de qualquer remoção no filesystem, então uma falha de escrita no banco deixa os outputs intactos. Essa é a única escrita que o app Flask faz — todo caminho de leitura continua abrindo o SQLite com `mode=ro`.

Cada target tem também a página `/targets/<domain>/correlation`, que lê `correlated_domains` (fonte `sources/hdc.sh`, que roda em todo recon): cards accepted/review/total, abas accepted/review/all, filtro por domínio/sinal/evidência e paginação; os arquivos `domains_correlation_*.txt/.tsv` ficam disponíveis pelos kinds `correlation_found`, `correlation_review`, `correlation_candidates`, `correlation_evidence` e `correlation_summary` em `ARTIFACT_KINDS`, e a tool MCP `get_correlated_domains(domain, level?, q?, min_score?, page?, per_page?)` expõe as mesmas linhas.

Cada target tem também a página `/targets/<domain>/monitor`, que lê as tabelas dos módulos de monitoramento (`-dh`/`-fs`, veja `docs/dns-monitoring-modules-pt-br.md`): os runs de módulo com status/contadores, o histórico de hosts com filtro `all|active|gone` e busca, o histórico de registros de um host (clicando no fqdn) e os snapshots FDNS (por data, com opção de incluir linhas wildcard). Os artefatos dos módulos (`dns_history_*.txt`, `dns_history_changes.txt`, `fdns_snapshot*.tsv`, `fdns_snapshot_diff.txt`) são servidos por `/targets/<domain>/monitor/<run_id>/<kind>` com uma whitelist própria (`MONITOR_ARTIFACT_KINDS`) — mesma regra de `ARTIFACT_KINDS`: só tipo listado é servido. Se o banco for anterior a essas tabelas, a página lê como vazia até o próximo run de módulo aplicar o schema.

### 5.7. O servidor MCP — sob demanda, via `--mcp-up`

`support/mcp/collector-mcp.py` (veja `support/mcp/MCP.md`) expõe os resultados do collector como tools MCP pra um cliente de agente — incluindo as seis tools dos módulos de monitoramento (`list_monitor_runs`, `get_dns_history`, `list_fdns_snapshots`, `get_fdns_snapshot`, `list_monitor_artifact_kinds`, `get_monitor_artifact`), que leem `monitor_runs`/`dns_history_*`/`fdns_snapshots`. Normalmente um cliente MCP (Claude Desktop/Code) sobe esse script sozinho via stdio — nada no CLI do `collector` entra nessa jogada. `-mu|--mcp-up` acrescenta uma segunda forma de rodá-lo: como um serviço `streamable-http` de longa duração, gerenciado exatamente como o dashboard, útil pra um cliente em outra máquina ou só pra manter o servidor no ar independente do ciclo de vida de um cliente específico.

`functions/mcp_server.sh` espelha `functions/web_report.sh` ponto a ponto — o mesmo `run_mcp_server()` de modo duplo background/foreground, o mesmo pidfile compartilhado (`support/mcp/run/collector-mcp.pid`, montado via `MCP_RUN_DIR`) pra que `--shutdown` consiga parar qualquer um dos dois modos de início, a mesma desambiguação via `/proc/<pid>/cmdline` pra evitar confundir o PID 1 do container com o processo de um pidfile obsoleto, e o mesmo SIGTERM→espera de 5s→SIGKILL pra parar:

```bash
# Servidor MCP isolado:
collector-docker --mcp-up             # background, http://0.0.0.0:8010, persiste até ser parado
collector-docker --shutdown           # encerra a partir de outro shell

# Ou combinado com um recon novo, no mesmo container, depois do próprio dashboard de --report-up se ambos forem passados:
collector-docker -d example.com --recon --report-up --mcp-up
collector-docker --shutdown           # encerra o container inteiro (os dois serviços)
```

Um requisito obrigatório só do `--mcp-up`: `collector_mcp_transport` em `conf.d/operation.conf` já precisa estar como `"streamable-http"`, não o default `"stdio"` — stdio é um subprocesso por cliente, sem porta de rede, não há o que um serviço em background/foreground vincule. `--mcp-up` recusa iniciar com uma mensagem clara nomeando a correção, verificado tanto pelo `collector-docker` no host (antes de tocar no Docker) quanto pelo próprio `collector` dentro do container (`run_mcp_server()` em `functions/mcp_server.sh`).

As portas seguem a mesma divisão container-vs-host do dashboard acima: `collector_mcp_container_port` (default `8010`) é a porta que o `collector-mcp.py` vincula *dentro* do container; `collector_mcp_host_address`/`collector_mcp_host_port` (com default `0.0.0.0`/`collector_mcp_container_port`) são o que é publicado e impresso na mensagem "servidor MCP está no ar". As variáveis de ambiente `MCP_HOST_ADDRESS`/`MCP_HOST_PORT` sobrescrevem esse segundo par numa única invocação, mesmo padrão de `WEB_REPORT_HOST_ADDRESS`/`WEB_REPORT_HOST_PORT`.

`--mcp-up` e `--report-up` compartilham o MESMO container persistente e o mesmo nome (`COLLECTOR_CONTAINER_NAME`) quando ambos são passados — um único container publicando as duas portas, não dois containers. `collector-docker --shutdown` (sem escopo, ou com `all`) encerra o container inteiro, os dois serviços inclusos — a trap SIGTERM do `collector` chama `stop_web_report` e `stop_mcp_server` antes de sair, então isso é gracioso, não um SIGKILL do kernel. Pra parar só um dos dois, sem afetar o outro, use `collector-docker --shutdown report` ou `collector-docker --shutdown mcp`: o wrapper faz `docker exec <container> /opt/collector/collector --report-down` (ou `--mcp-down`) — flags internas, não listadas em `--help`, que existem só pra esse `docker exec` cirúrgico — em vez do `docker stop` do container inteiro. É a volta de um modo restrito que já tinha existido antes (um `--mcp-down` anterior fazia algo parecido) e foi reintroduzido via os escopos de `--shutdown` em vez de flags soltas na CLI do `collector-docker`.

Quando combinado com um alvo de recon, a ordem importa: `start_web_report` sempre roda antes de `start_mcp_server` no final de `domains_recon`/`url_recon` (veja `functions/domains_recon.sh`/`functions/url_recon.sh`), então a linha "está no ar" do dashboard aparece antes da do servidor MCP, independente de qual flag foi digitada primeiro na linha de comando.

`--report-up --mcp-up` passados juntos sem nenhuma flag de alvo é tratado como caso especial dentro do `collector`: os dois serviços sobem em BACKGROUND, e o `collector` mantém o processo aberto depois (`_collector_hold_for_dashboard` + `_collector_hold_for_mcp_server`) em vez de fazer `exec` substituindo a si mesmo por um dos dois serviços em foreground — não existe forma de fazer `exec` do PID 1 por dois programas ao mesmo tempo, então rodar os dois exige esse formato background+hold, independente de como `--shutdown` vá pará-los depois.

### 5.8. Configuração específica de vhost (conf.d/functions.conf)

A descoberta de vhosts tem sua própria seção de tuning no `conf.d/functions.conf`. `vhost_baseline_samples`/`vhost_connect_timeout`/`vhost_max_time`/`vhost_prefilter_timeout`/`vhost_fingerprint_cluster_min` são compartilhadas pelas duas ferramentas; `vhost_check_*` só importa com `-vc|--vhost-check`, `vhost_probe_*`/`vhost_use_ffuf` só com `-vp|--vhost-probe`:

```bash
# vhost - performance tuning
vhost_baseline_samples=3           # amostras independentes (host aleatório cada) que formam a baseline "vhost não existe"
vhost_fingerprint_cluster_min=3    # candidatos compartilhando um fingerprint antes de ser tratado como catch-all, não N vhosts
vhost_check_processes=16           # workers paralelos para vhost_check (cada worker roda um lote de nomes)
vhost_check_batch_size=20          # nomes por worker no vhost_check (curl+httpx por nome, por isso é menor que o do probe)
vhost_probe_processes=50           # workers paralelos para vhost_probe (single curl leve cada)
vhost_probe_batch_size=50          # words por worker no vhost_probe (reduz overhead de fork)
vhost_connect_timeout=3            # timeout de connect do curl para vhost (segundos)
vhost_max_time=5                   # max-time do curl para vhost (segundos)
vhost_prefilter_timeout=3          # timeout do pré-filtro TCP (segundos) — descarta portas sem resposta
vhost_use_ffuf="no"                # usar ffuf para vhost_probe em vez do loop bash (yes/no)
vhost_ffuf_threads=50              # threads do ffuf quando habilitado
```

Não há lista de portas própria do vhost: `vhost_check`/`vhost_probe` sempre usam `webapp_port_detect` — a mesma lista definida pela flag de webapp-detection escolhida na execução (`-wsd`/`-wcp`/`-wld`).

Comportamentos chave controlados por essas variáveis:

- **Pré-filtro TCP:** antes de forçar uma porta, um teste rápido de TCP connect (`vhost_prefilter_timeout`) descarta portas fechadas — evita milhares de timeouts desperdiçados na lista longa de portas.
- **Early-exit em baselines mortos:** se todas as amostras de baseline (hosts aleatórios) retornam status `000` (connection refused), aquele par (IP, porta) é inteiramente ignorado.
- **Baseline por múltiplas amostras:** uma única amostra não distingue um alvo com resposta padrão estável de um alvo cuja página padrão varia a cada request (token CSRF, timestamp, request-id) — nesse segundo caso, todo candidato pareceria "diferente" da amostra única, gerando avalanche de falso positivo. `vhost_baseline_samples` amostras (host aleatório cada) formam um conjunto; um candidato só é tratado como diferente se não bater com **nenhuma** amostra do conjunto, e mesmo assim é testado de novo (mesma pergunta, mesmo host) antes de ser reportado — um vhost real reproduz a mesma resposta; ruído normalmente não.
- **Dedup por cluster de fingerprint:** o handler "vhost não existe" de um alvo às vezes retorna a página byte-idêntica para qualquer `Host` plausível — estável, então passa pela baseline+reprodutibilidade pra *todo* candidato, mas é uma página genérica, não dezenas de aplicações reais. `vhost_dedupe_fingerprint_clusters()` (`functions/utils.sh`) descarta todo hit que compartilha uma tupla (IP, porta, fingerprint) atingida por `vhost_fingerprint_cluster_min` ou mais hostnames candidatos distintos — dois ou três vhosts reais legitimamente servindo conteúdo idêntico (aliases do mesmo app) acontece por acaso; dezenas de entradas de wordlist caindo nos mesmos bytes exatos não.
- **Modo ffuf:** configurar `vhost_use_ffuf=yes` substitui o loop Bash do probe por uma única invocação de `ffuf` por par (IP, porta) — ordens de magnitude mais rápido para wordlists grandes. O `-fs` recebe a lista de tamanhos de todas as amostras de baseline (separados por vírgula), e cada candidato que passar o filtro do ffuf ainda é reverificado (tamanho + hash + reprodutibilidade) antes de entrar no resultado. Cai no loop Bash se `ffuf` não estiver no PATH.

### 5.9. Fluxo progressivo e retomada por etapa

Esta seção não introduz nenhum artefato ou regra nova — é um resumo de referência rápida que reúne, em duas tabelas e uma lista, combinações de flags já documentadas em prosa nas seções 5.0, 5.1 e 5.3-5.8 acima. (A 5.2, imediatamente anterior, já mostrou um exemplo guiado de etapas encadeadas — a tabela **A** abaixo detalha o que cada flag usada ali acrescenta.) Onde algo já foi explicado em detalhe, o texto abaixo aponta de volta em vez de repetir.

**A. Do comando mais simples ao mais completo**

Cada linha adiciona exatamente uma capacidade sobre a anterior. Confirme a ordem real das chamadas em `functions/domains_recon.sh` antes de assumir que uma flag nova muda a ordem de uma existente — ela não muda, só insere uma chamada extra no ponto já documentado no passo 9 do fluxo em §3.

| Comando | O que adiciona sobre a linha anterior | Funções/artefatos novos |
|---|---|---|
| `collector-docker -d example.com --recon` | Ponto de partida: recon puro de perímetro | `subdomains_recon`, `github_secrets_scan`, `joining_subdomains`, `diff_domains`, `organizing_subdomains`, `infra_data`, `infra_cloud_provider_label`, `takeover_scan`, `asn_sweep`+`ptr_sweep`, `nmap_scan`, `shodan_scan`, `s3_bucket_scan` → `domains_found.txt`, `domains_alive.txt`, `infra_*.txt`, `infra_cloud_providers.txt`, `domains_takeover.txt`, `s3_buckets_found.txt`, `github_secrets_findings.txt`, `github_derived_wordlist.txt` |
| `... --webapp-discovery --webapp-short-detection` | Descoberta de app web viva na lista curta de portas | `webapp_alive`, `webapp_risky_content_scan`, `webapp_exposure_scan`, `graphql_introspection_scan`, `mcp_exposure_scan`, `webapp_security_headers_scan`, `webapp_cors_scan`, `webapp_http_methods_scan`, `build_consolidated_urls`, `webapp_tech` → `webapp_consolidated.txt`, `mcp_exposure_findings.txt`, `webapp_security_headers.txt`, `webapp_cors_findings.txt`, `webapp_dangerous_methods.txt`, `webapp_waf_detected.txt` |
| `... --vhost-check --vhost-probe --vhost-probe-wordlist <arquivo>` | Descoberta de vhosts (duas flags independentes, ambas aqui) | `vhost_check`, `vhost_probe` → `vhost_subdomains_strong/weak.txt`, `vhost_probe_hits.txt`, `etc_hosts_file.txt` (realimenta `build_consolidated_urls`) |
| `... --webapp-enum --webapp-wordlists <arquivo>` | Brute-force de diretórios/arquivos + screenshots | `webapp_enum`, `robots_txt`, `sitemap_xml`, `aquatone_screenshot`, `git_rebuild` (se houver `.git/` exposto) → `webapp/enum/`, `robots_urls.txt`, `sitemap_urls.txt`, `webapp/aquatone/` |
| `... --webapp-crawler` | Crawler de JS, mineração de parâmetros, reflexão | `crawler_js` (+ `beautify_js_files`/`deobfuscate_js_files`/`scan_js_api`/`scan_js_secrets`), `crawler_params` (+ `scan_js_params`), `extract_internal_packages`, `dependency_confusion_scan`, `webapp_reflection_scan`, `webapp_open_redirect_confirm`, `spider_src` → `webapp/javascript/`, `webapp_js_secrets.txt` (curado) + `webapp_js_secrets_imported.txt`/`webapp_pii.txt` (demais tiers), `webapp_js_params.txt`, `webapp_js_api*`, `webapp_reflection_candidates.txt`, `webapp_open_redirect_confirmed.txt` |
| `... --webapp-xss-confirm` | **Exploração ativa, opt-in**: confirma com dalfox/sqlmap os candidatos que `webapp_reflection_scan` já sinalizou — não escaneia o corpus inteiro de novo | `webapp_xss_confirm` (dalfox), `webapp_sqli_confirm` (sqlmap) → `webapp_xss_confirmed.txt`, `webapp_sqli_confirmed.txt` |
| `... --webapp-scan` | Scan de vulnerabilidades contra o consolidado | `nuclei_scan`, `nuclei_scan_by_stack`, `nuclei_cve_enrich` → `scan/nuclei/nuclei_scan.result`, `nuclei_web_fuzzing.result`, `nuclei_cve_enrichment.txt` |
| `collector-docker --report-up --watch` (sem flag de alvo; cada alvo já conhecido precisa ter rodado ao menos uma vez antes, com qualquer subconjunto das linhas acima) | Deixa o dashboard no ar e passa a re-rodar recon periodicamente para **todo** alvo já presente na tabela `targets`, reaproveitando a combinação de flags recon-shaping do último run de cada um (persistida em `targets.last_recon_args`) — sem precisar reinvocar `collector-docker` a cada ciclo | `start_web_report`, `_collector_watch_loop_start` → `_collector_watch_cycle` (a cada `watch_interval_hours`, default 24h em `conf.d/operation.conf`) dispara `collector -d <alvo> <últimas flags>` por alvo |

A última linha é a combinação mais completa em outro sentido: não soma mais uma etapa de scan, soma a automação de repetir qualquer uma das etapas acima indefinidamente, sem operador presente.

**B. Retomando por etapa — "já fiz X, agora só quero Y"**

Toda reutilização abaixo depende do `recon_YYYYMMDD/` (ou `url_YYYYMMDD/`) mais recente contra o mesmo alvo — `create_directory_structure` escolhe automaticamente o mais recente que tenha `domains_alive.txt` (veja §3, passo 7). As mensagens de erro citadas são o texto literal de `check_parameter_dependency()` em `functions/check_execution.sh`.

| Quero fazer | Comando | Depende de | Erro se faltar |
|---|---|---|---|
| Já rodei `-r`, agora só quero `-wd` | `collector-docker -d example.com --webapp-discovery --webapp-short-detection` | `domains_alive.txt` de um `-r` anterior | *"The -wd\|--webapp-discovery option requires -r\|--recon to discover alive domains first. Run with -r\|--recon to generate domains_alive.txt, then run web application discovery."* |
| Já tenho `-wd`, agora só quero `-wc` | `collector-docker -d example.com --webapp-crawler` | `webapp_consolidated.txt` de um `-wd` anterior | *"The -wc\|--webapp-crawler option requires -wd\|--webapp-discovery to discover web applications first. Run with -wd\|--webapp-discovery (and -wsd, -wld, or -wcp) to generate webapp_consolidated.txt, then run crawler."* |
| Só quero `-ws` (nuclei) contra as URLs já existentes | `collector-docker -d example.com --webapp-scan` | `webapp_consolidated.txt` de um `-wd` anterior | *"The -ws\|--webapp-scan option requires -wd\|--webapp-discovery to discover web applications first. Run with -wd\|--webapp-discovery (and -wsd, -wld, or -wcp) to generate webapp_consolidated.txt, then run scan."* |
| Só quero `-we` (fuzzing de diretórios/arquivos) isolado | `collector-docker -d example.com --webapp-enum --webapp-wordlists /opt/collector/wordlists/common.txt` | `webapp_consolidated.txt` de um `-wd` anterior **e** `-ww` na própria chamada | *"The -we\|--webapp-enum option requires -wd\|--webapp-discovery to discover web applications first..."* (sem `webapp_consolidated.txt`) ou *"The -we\|--webapp-enum option requires at least one wordlist for directory and file discovery. Add -ww\|--webapp-wordlists /path/to/wordlist to specify wordlists for enumeration."* (sem `-ww`) |
| Só quero o dashboard no ar contra resultados existentes, sem recon novo | `collector-docker --report-up` | um `collector-results` existente em `support/database/` | mensagem de `run_web_report`: *"${tag}: ${collector_db_name} not found at ${db}."* seguida de *"no scan has completed on this outputs dir, so there is nothing to render."* (veja §5.6) |
| Só quero o servidor MCP, sem recon | `collector-docker --mcp-up` | `collector_mcp_transport="streamable-http"` em `conf.d/operation.conf` (default é `"stdio"`) | *"${tag}: collector_mcp_transport is '${collector_mcp_transport}', not 'streamable-http'."* seguida da dica para ajustar o config (veja §5.7) |
| `-sd\|--shutdown` isolado (opcionalmente com um escopo: `recon\|url\|report\|mcp\|domain-list\|all`) | `collector-docker --shutdown` (ou `--shutdown report`/`mcp`/`recon`/`url`/`domain-list`) | nada — encerra o que estiver no ar no escopo pedido (`all` por default), é no-op para o que já estiver parado | combinar com qualquer outra flag é rejeitado: *"-sd\|--shutdown must be used alone, with no other parameters."* (checado tanto pelo `collector-docker` no host quanto pelo `collector` dentro do container — veja §5.6) |
| Só rodar o monitoramento DNS do alvo (cron), sem recon | `collector-docker -d example.com --dns-history` e/ou `--fdns-snapshot` (combináveis) | nada — o módulo cria `outputs/<domain>/{history,fdns}_YYYYMMDD/` e grava em `collector-results` (veja `docs/dns-monitoring-modules-pt-br.md`) | *"You can only use -dh\|--dns-history and -fs\|--fdns-snapshot with -d\|--domain!"* se usado com `-u` ou `-dl` |
| Só validar a configuração, sem gerar tráfego | — | ver **§5.1** (`-dr\|--dry-run`) — não repetido aqui | — |

**C. Regras de dependência entre flags — referência rápida**

- `-wd|--webapp-discovery` exige `-r|--recon` (ou um `domains_alive.txt` de um `-r` anterior) **e** um modo de detecção de porta: `-wsd`, `-wld` ou `-wcp`.
- `-wc|--webapp-crawler`, `-ws|--webapp-scan` e `-we|--webapp-enum` exigem `-wd|--webapp-discovery` (ou um `webapp_consolidated.txt` de um `-wd` anterior); `-we` exige também `-ww|--webapp-wordlists`.
- `-vc|--vhost-check` e `-vp|--vhost-probe` exigem `-wd|--webapp-discovery`; `-vp` exige também `-vpw|--vhost-probe-wordlist`. São independentes entre si — use uma ou as duas.
- `-dh|--dns-history` e `-fs|--fdns-snapshot` só são aceitas com `-d|--domain` (rejeitadas com `-u` ou `-dl`) e rodam sozinhas (modo cron) ou combinadas com `-r|--recon`; no modo combinado rodam **dentro** do recon, logo após `joining_subdomains()` e antes de `organizing_subdomains()` — os nomes que descobrem hoje são semeados no `domains_found.txt` (`dns_history_seed_recon()`) e passam pela resolução/classificação do mesmo run — ver `docs/dns-monitoring-modules-pt-br.md`.
- `-wxc|--webapp-xss-confirm` só dispara combinada com `-wc|--webapp-crawler` — sem crawler não há `webapp_reflection_candidates.txt` para confirmar, então a flag simplesmente não tem efeito sozinha (não há uma checagem dedicada rejeitando a combinação; o gate real é `webapp_xss_confirm_check` só ser consultado dentro dos blocos de crawler em `functions/domains_recon.sh`).
- `-w|--watch` só é aceito combinado com `-ru|--report-up` **sem** nenhuma flag de alvo (`-d`/`-dl`/`-u`) — qualquer outra combinação é rejeitada: *"The -w\|--watch option requires -ru\|--report-up — a watch cycle is only useful while the dashboard container stays up to run it."*
- `-ru|--report-up` e `-mu|--mcp-up` sozinhos (sem flag de alvo) não disparam nenhum recon — apenas sobem o serviço correspondente contra o que já existe em `support/database/`.
- `-sd|--shutdown` precisa ser usado isolado, opcionalmente seguido de um escopo (`recon|url|report|mcp|domain-list|all`, default `all`) — qualquer outra flag junto é rejeitada com erro de uso, verificado tanto no `collector-docker` (host) quanto no `collector` (dentro do container).

## 6. Mais detalhes

Para a referência completa de todas as flags, variáveis de ambiente do wrapper (`COLLECTOR_IMAGE`, `OUTPUTS_DIR`, `WORDLISTS_DIR`, `DATABASE_DIR`, `CONF_D_DIR`, `WEB_REPORT_HOST_ADDRESS`, `WEB_REPORT_HOST_PORT`, `MCP_HOST_ADDRESS`, `MCP_HOST_PORT`, `TZ`, `NOTIFY_CONFIG`), parâmetros do `conf.d/*.conf` (timeouts, threads, listas de portas, chaves de API, opções do Cloudflare quick-tunnel), templates de cron/systemd, integração com o `projectdiscovery/notify`, schema do banco SQLite e consultas prontas, **consulte o `README.md` do repositório do collector**.

> **Aviso:** o collector gera um volume significativo de tráfego. Use apenas contra alvos para os quais você tenha autorização explícita.
