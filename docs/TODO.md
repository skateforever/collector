# TODO — roadmap & improvement backlog

Lista única de trabalho pendente/concluído para o collector: pequenos ajustes
pontuais na primeira parte, e um backlog maior e mais estruturado nas etapas
seguintes (achados mal aproveitados, reconhecimento web, infraestrutura,
dashboard). Cada item combina o *porquê* (o que falta e qual o ganho) com o
*como* (estrutura de arquivo, assinatura de função, formato de dado, ponto de
integração exato), já que a maioria segue os mesmos padrões já existentes no
collector — nenhuma abstração nova é introduzida (sem classes, sem framework
de plugin, sem config DSL). O collector é bash + um arquivo de pattern + uma
rota Flask por feature, e cada item do backlog abaixo é só mais uma instância
desse mesmo molde.

Ao implementar um item, marque aqui com `~~strikethrough~~ **done — <nota
curta>**`.

---

## Itens pontuais

~~Improve the sources that uses API and put the "Fail" message when API don't get any result~~ **done — `log_source_error()` (`functions/utils.sh`) grava só erro real (HTTP 4xx/5xx ou mensagem de falha no corpo da resposta — nunca resultado vazio, que é legítimo pra muita fonte) no `log_execution_file`, nunca no stdout. O antigo `echo "Fail!"`/`echo "Done!"` pareado com `echo -ne "Executing X... "` foi removido de propósito em `18dd91f` por travar atrás do buffer de linha do `docker logs` (só libera ao ver `\n`) — escrever no log em vez do stdout elimina esse problema pela raiz. Aplicado em bevigil, builtwith, c99, censys, chaos, dnsdumpster, fofa, fullhunt, github, grayhatwarfare, greynoise, hunterhow, intelx, leakix, merklemap, onyphe, publicwww, pulsedive, securitytrails, shodan, virustotal, whoisxmlapi.**</br>
~~Improve the webapp_enum function to use ffuf to get file or directory;~~ **done — ffuf runs in parallel with gobuster/dirsearch inside webapp_enum().**</br>
Improve crawler_js:</br>
~~JS Desobfuscation~~ **done — beautify_js_files() + deobfuscate_js_files() (js_deobfuscator.py) reverse hex/unicode escapes, base64, Dean Edwards packer and javascript-obfuscator's string-array encoding before scan_js_secrets/scan_js_params run; scan_js_api() (js_api_extractor.py) reconstructs API calls into a text report, an OpenAPI 3.0 YAML and a Postman Collection v2.1.**

* ~~sitemap~~ **done — sitemap_xml() expands sitemapindex/urlset recursively into sitemap_urls.txt.**

~~webapp_params function~~ **done — `crawler_params()` já gerava um `.params` por URL em `webapp_params_dir`, mas nunca consolidava isso num arquivo único nem expunha nada na dashboard (diferente de `webapp_js_params.txt`, que já seguia esse padrão) — resultado só existia espalhado em disco, sem jeito de ver de cara se a crawl achou algo. Agora concatena todo `.params` não-vazio em `${report_dir}/webapp_params.txt` (deduplicado), e esse arquivo ganhou entrada `webapp_params` em `ARTIFACT_KINDS` (`support/web-report/app.py`, espelhada em `support/mcp/collector-mcp.py`). Os dois guard clauses de falha (args/urls_file inválido, `webapp_params_dir` ausente) também passaram a chamar `log_source_error()` — antes só faziam `return 1` em silêncio, sem rastro em lugar nenhum.**</br>
~~nmap_scan function~~ **done — era silencioso nos dois caminhos de falha: `infra_ipv4.txt` ausente/vazio não deixava rastro (idêntico a "rodou e não achou nada"), e um nmap com exit code != 0 (lista de alvos inválida, opção incompatível, scan type sem permissão de raw socket) também não deixava rastro — só um `nmap_scan.txt` vazio/parcial. `log_source_error()` (mesmo helper do item anterior) cobre os dois casos agora, só no `log_execution_file`. Também passou a gravar `-oG nmap_scan.gnmap` ao lado do `-oN nmap_scan.txt` já existente (saída grepável, uma linha por host) — sem mudar o conteúdo/formato do arquivo que a dashboard já lê, só adiciona um sibling mais fácil de parsear numa ingestão futura (item 2.1). Não mexi nos dois profiles mortos em `conf.d/functions.conf` (`nmap_default_options`/`nmap_furtive_options`, comentados, sem nada que os leia hoje) — trocar de profile não tem nenhum ponto de entrada (flag de CLI ou config lida em runtime) no pipeline atual, então ligar isso seria inventar uma feature sem demanda real; deixei como está.**</br>
~~Improve the nuclei options in scans/nuclei.sh~~ **done — `nuclei_options` não tinha rate-limit nenhum (`-c` só limita concorrência de templates, não requests/s nem timeout por host), contradizendo o próprio comentário acima dele sobre evitar bloqueio de VPS provider; agora inclui `-rl "${nuclei_rate_limit}"` (150 req/s, default conservador do próprio nuclei), `-timeout "${nuclei_timeout}"` e `-retries "${nuclei_retries}"` (evita um host lento travar um slot de worker pelo timeout bem mais longo do nuclei). `nuclei -update`/`-update-templates` jogavam stderr fora sem checar exit code — um update falho (rede/disco) rodava o scan inteiro contra template desatualizado sem nenhum rastro; agora loga via `log_source_error()` (mesmo helper do item anterior) quando qualquer um dos dois falha. Também removida uma declaração `local url` duplicada (inofensiva, mas morta) no topo da função. Não toquei em `-ept`/`-et` nem adicionei filtro de severidade — nenhum gap concreto achado ali, e mexer seria mudar comportamento default sem necessidade real; `nuclei_options` continua sendo um array base simples, compatível com o `-tags` que o item 2.3 (nuclei por stack) vai precisar anexar depois.**</br>
emails_recon function:</br>

* ~~intelx~~ **done — phonebook target=2 lookup.**
* ~~hunter.io~~ done
* ~~lampary~~ done (lampyre)
* ~~snov~~ done

~~In the future use dnsrecon, gau, massdns, sublist3r and others tools to get more subdomains and others information.~~ **done — sublist3r/subfinder já existiam; massdns já era usado como resolver em `organizing_subdomains()` (`functions/files.sh`), não como fonte de descoberta, então não precisava de `sources/*.sh` próprio. Faltavam só `dnsrecon` (`sources/dnsrecon.sh`, brute-force só com `-t brt`, mesmo gate `dns_wordlists` de `bruteforce.sh` — std/AXFR/crt.sh/Bing/Yandex ficaram de fora por já serem cobertos por `zonetransfer.sh`/`crt.sh`/`bing.sh`) e `gau` (`sources/gau.sh`, mesmo molde de `waybackurls.sh`, com `--subs` pra pegar subdomínios também, não só o domínio raiz). Ambos sourced em `functions/domains_sources.sh`, saída consolidada em `domains_found.tmp` dentro de `joining_subdomains()` (`functions/files.sh`) do mesmo jeito que amass/gobuster/dnssearch (dnsrecon) e waybackurls (gau) já faziam. Falha real (exit != 0) vai pro `log_execution_file` via `log_source_error()`, nunca resultado vazio. `dnsrecon`/`gau` adicionados a `functions/check_binaries.sh` e aos três Dockerfiles (pip/go install).**</br>

~~https://synapsint.com/api.php~~ **done — `sources/synapsint.sh`, mesmo molde de `chaos.sh`/`fullhunt.sh`: `GET /subdomains/<domain>` com header `X-API-KEY`, resposta `{"Subdomains": [...]}`. Sourced em `functions/domains_sources.sh` (ordem alfabética, depois de `sublist3r.sh`), parseado em `joining_subdomains()` (`functions/files.sh`) direto pro `domains_found.tmp`. Só o endpoint de subdomínio foi implementado — os outros 18 endpoints da API (DNS, reverse-IP, ASN, WHOIS, WAF, leak de email, CVE, etc.) são categorias de achado diferentes, ficam de fora deste item. Falha real (HTTP 4xx/5xx) vai pro `log_execution_file` via `log_source_error()`, nunca resultado vazio. O segundo link (`github.com/Vyntral/god-eye`) foi removido — confirmado via API do GitHub que essa conta não tem nenhum repositório público, link morto sem nada pra implementar.**</br>

~~`run_summary()` (`functions/utils.sh`) already notifies unconditionally every run with the same tone regardless of result; add a conditional branch — when `n_found -eq 0 && n_alive -eq 0`, send a differently-toned message ("Run complete but found NOTHING — check target reachability/config") instead of the normal summary line~~ **done — zero subdomínio achado E zero vivo mandava a mesma linha neutra "Run complete: ..." de um run saudável, só com números zerados — o operador só notava a diferença lendo os números com atenção, mesmo sendo um sinal tão forte quanto achar algo (pode ser domínio errado, DNS do container quebrado, API key expirada). Agora `run_summary()` manda "Run complete but found NOTHING: <target> — check target reachability/config (XmYs)" nesse caso específico, reusando as mesmas variáveis (`n_found`/`n_alive`) que a função já calculava — sem emoji/marcador novo, já que nenhum outro `notify` do projeto decora a mensagem (severidade é roteada por canal, não por texto).**</br>

---

## Backlog estruturado

Escopo: só o que fortalece as três áreas já existentes no collector —
descoberta web, infraestrutura e o dashboard (web-report). Fora de escopo de
propósito: agente de IA autônomo, upload para nuvem, Postgres/multi-user/JWT,
auditor de APK/IPA/ADB, integração com plataformas de bug bounty, servidor
MCP próprio como produto, OpenTelemetry — tudo isso é plataforma nova, não
reforço do que já existe.

Decisão de arquitetura pendente, ainda sem esforço estimado: expor um único
`POST /trigger` (ou similar) em `support/web-report/app.py` que dispara
`collector` via subprocess seria a forma mais simples de dar ao dashboard uma
"API própria" — mas isso introduz execução remota de comando numa aplicação
hoje estritamente read-only (`mode=ro` no SQLite, `app.py` nunca escreve nem
executa nada). É mudança de postura de segurança que merece decisão explícita
antes de qualquer esforço de implementação fazer sentido — por isso não entra
como item numerado do backlog abaixo.

Ordenado do mais simples ao mais complexo. Cada item é uma etapa isolada,
pensada pra implementar e validar uma por vez (não é pra fazer tudo de uma
vez).

Convenções que todo item do backlog reaproveita (não repetidas em cada
seção):
- Toda função de scan lê globals já definidas no escopo do `collector` em
  execução (`domain`, `report_dir`, `tmp_dir`, `log_execution_file`,
  `yellow`/`red`/`reset`) — nenhuma passa isso por parâmetro extra, igual ao
  padrão já usado em `functions/webapp_discovery.sh`/`scans/nuclei.sh`.
- Toda saída de scan é um arquivo de texto plano em `${report_dir}/`,
  formato TAB-separated quando tem múltiplas colunas (igual
  `domains_takeover.txt`), uma entrada por linha. Nunca JSON/YAML de saída
  intermediária — só na ingestão final (`llm_json.sh`) isso já é convertido.
- Todo parâmetro configurável (timeouts, listas, thresholds) vai em
  `conf.d/functions.conf`, nunca hardcoded no `.sh`, no mesmo estilo de
  `nuclei_options`/`webapp_http_ports`.
- Toda nova função é chamada a partir de `functions/domains_recon.sh`, no
  mesmo ponto onde a função equivalente mais próxima já é chamada hoje —
  nunca um novo hook/event system.
- Toda exposição na dashboard é mais uma entrada em
  `ARTIFACT_KINDS`/`RAW_FILES` (`support/web-report/app.py`, espelhada em
  `support/mcp/collector-mcp.py`) — nunca uma rota Flask nova, a menos que o
  dado não caiba no modelo "um arquivo de texto por run" (só 3.1/3.4
  precisam de rota própria, e está marcado abaixo).

### Etapa 0 — findings já existentes, mal aproveitados

#### 0.1. ~~Ligar o `scans/takeover.sh` que já existe mas nunca é chamado~~ **done**

`scans/takeover.sh` implementa `takeover_scan()` (detecção de subdomain
takeover por CNAME/provider conhecido + confirmação ativa, com níveis
STRONG/MEDIUM/WEAK, via `subjack`/`subzy`/templates de takeover do nuclei).
`takeover.sh` foi adicionado à lista de scanners sourced em `collector`
(linha ~79); `takeover_scan "${domain}"` é chamado em
`functions/domains_recon.sh` logo depois de `infra_data`, dentro do bloco
`recon_check=yes` (roda em todo `--recon`, sem flag própria, antes do
`vhost_check` — que remove vhosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois). Continua como append simples em `domains_takeover.txt` (formato
original, sem coluna própria em `recon_runs` — ver Etapa 2.1 se isso vier a
ser necessário).

Dashboard + MCP: entrada `subdomains_takeover` em `ARTIFACT_KINDS`,
espelhada em `support/web-report/app.py` e `support/mcp/collector-mcp.py`.
Bundle LLM: `domains_takeover.txt` adicionado ao array `artifacts` de
`functions/llm_prompt.sh::build_llm_prompt()`.

#### 0.2. ~~Severidade do CNAME takeover não aparece nos findings da dashboard~~ **done**

`/targets/<domain>/<run_id>/findings` fazia parse só de `nuclei_scan.result`
+ `nuclei_web_fuzzing.result`. `domains_takeover.txt` (STRONG→high,
MEDIUM→medium, WEAK→info) agora é uma terceira fonte mesclada na rota
`findings()` do `app.py` (`parse_takeover()`, mesmo shape de
`parse_nuclei()`: template/proto/severity/url/extras/raw; linha malformada
cai em severity="unknown" sem quebrar o parse), espelhada em
`get_findings()` do `collector-mcp.py`. Mesma rota, zero mudança de
template — `findings.html`/`_findings_table.html` já iteravam uma lista
genérica de dicts com essas chaves.

#### 0.3. ~~CF-1016 (dangling DNS record atrás de borda Cloudflare)~~ **done**

Um host atrás de uma borda Cloudflare proxied não tem CNAME visível
publicamente (resolve direto para os A records anycast da própria
Cloudflare) — `takeover_cname_chain()` nunca enxergava esse caso
(`chain == fqdn`, mesmo shape que "sem CNAME nenhum"), então essa classe de
takeover (origem apontada no painel da Cloudflare não existe mais; a borda
responde com o erro 1016 em vez de proxyar pro recurso certo) caía só no
fallback genérico de apex/scanner-hit, nunca era identificada como sua
própria categoria.

Nova função `takeover_confirm_cf1016()` (mesmo arquivo, mesmo padrão de
`takeover_confirm_s3()`: recebe o vhost, tenta https depois http, grep no
corpo por `Error 1016`/`Origin DNS error`). Checada dentro do branch
`chain == fqdn` do loop principal de `takeover_scan()`, antes do fallback
de `apex_nxdomain`/scanner-hit — é confirmação direta, não heurística, por
isso tem prioridade e não precisa de filtro de range de IP antes de
probar. Resultado entra no mesmo `domains_takeover.txt` (mesmo formato TAB
já existente), `provider=cloudflare-1016`, `confidence=STRONG` (sinal
inequívoco, sem meio-termo MEDIUM aqui). `_TAKEOVER_SEVERITY` (`app.py`/
`collector-mcp.py`) já mapeia STRONG→high — zero mudança de dashboard
necessária.

#### 0.4. ~~Sincronizar as superfícies voltadas a LLM (bundle, header de prompt, docstrings do MCP) com os achados novos~~ **done — `functions/llm_prompt.sh`: array `artifacts` ganhou 20 entradas reais confirmadas contra o código de produção (`webapp_params.txt`, `webapp_reflection_candidates.txt`, `webapp_xss_confirmed.txt`/`webapp_sqli_confirmed.txt`, `webapp_403_bypass.txt`, `webapp_internal_packages.txt`/`dependency_confusion_candidates.txt`, `webapp_jwt_findings.txt`, `webapp_keyhack_results.txt`, `webapp_risky_content.txt`, `webapp_saas_misconfig.txt`, `webapp_graphql_introspection.txt`, `github_secrets_findings.txt`/`github_derived_wordlist.txt`, `s3_buckets_found.txt`) + 7 entradas especulativas marcadas em comentário (itens 1.9/1.10/1.11/1.12/1.13/2.7/2.8, sendo implementados em paralelo nesta rodada — `llm_emit_artifact()` já ignora arquivo ausente, então listar antecipado é seguro). `webapp_pii.txt` NÃO foi adicionado — confirmado que 0.5.4 (split curado/importado) ainda não aterrissou, PII continua dentro de `webapp_js_secrets.txt`. `llm-header.txt`: seção 3 (triagem) e o glossário de artefatos atualizados com as categorias novas, incluindo nota condicional sobre `nuclei_cve_enrichment.txt` (2.8). `collector-mcp.py`: `get_findings()`'s docstring já estava sincronizada com as 6 fontes reais de `ingest_findings()` (mantida por outro item anterior) e `list_artifact_kinds()` já é dinâmica — nenhuma edição necessária em nenhum dos dois, confirmado por leitura, não suposição.**

O collector tem 3 trilhos de exportação pra IA: `llm-prompt.txt`
(`functions/llm_prompt.sh`, whitelist fixa concatenada + header de
instrução), `collector-report-<target>.json` (`functions/llm_json.sh`,
varre `report_dir` inteiro dinamicamente — não tem esse problema) e o
servidor MCP (`support/mcp/collector-mcp.py`, tools read-only sobre o
SQLite). O array `artifacts` de `build_llm_prompt()` é uma whitelist
**fixa** de nomes de arquivo — e não foi atualizado conforme a sessão foi
adicionando scanners novos. Resultado: um LLM recebendo `llm-prompt.txt`
hoje é cego pra ~15 categorias de achado que o collector já produz
(security headers, CORS, open redirect confirmado, métodos HTTP
perigosos, WAF detectado, SaaS misconfig, GraphQL introspection, S3
buckets, dependency confusion, secrets de repositório GitHub, JWT
findings, keyhack, PII/risky-content, JS secrets importados). O header
do prompt (`support/runtime/prompts/llm-header.txt`) tem a mesma lacuna:
pede "triagem de achados do nuclei, nmap e js_secrets/js_params" sem
mencionar nenhuma das categorias novas.

```
functions/llm_prompt.sh                        (array `artifacts`, adicionar as entradas que faltam)
support/runtime/prompts/llm-header.txt         (seção 3 "Triage & Analysis", citar as categorias novas)
support/mcp/collector-mcp.py                   (docstrings de get_findings()/list_artifact_kinds(), citar as fontes novas da tabela findings)
```
- `functions/llm_prompt.sh`: acrescentar ao array `artifacts` (em ordem,
  junto das entradas já existentes do mesmo tema) — `webapp_security_headers.txt`,
  `webapp_cors_findings.txt`, `webapp_open_redirect_confirmed.txt`,
  `webapp_dangerous_methods.txt`, `webapp_waf_detected.txt`,
  `webapp_reflection_candidates.txt`, `webapp_xss_confirmed.txt`,
  `webapp_sqli_confirmed.txt`, `webapp_403_bypass.txt`,
  `webapp_internal_packages.txt`, `dependency_confusion_candidates.txt`,
  `github_secrets_findings.txt`, `github_derived_wordlist.txt`,
  `webapp_jwt_findings.txt`, `webapp_keyhack_results.txt`,
  `webapp_saas_misconfig.txt`, `webapp_graphql_introspection.txt`,
  `s3_buckets_found.txt`, `webapp_pii.txt`, `webapp_risky_content.txt`,
  `webapp_js_secrets_imported.txt` — confirmar nome exato de cada arquivo
  lendo a função real que o produz antes de adicionar (alguns podem ter
  sido nomeados diferente do que o texto do item original sugeria,
  mesmo cuidado já tomado em itens anteriores desta sessão).
- `llm-header.txt`: expandir a seção "## 3. Triage & Analysis of Automated
  Findings" pra citar as categorias novas por nome, e adicionar uma nota
  curta sobre correlacionar o enriquecimento de CVE (item 2.8) quando
  presente.
- `collector-mcp.py`: `get_findings()` já lê a tabela `findings` (item
  2.1), que hoje tem 5 fontes reais (`nuclei_scan.result`,
  `nuclei_web_fuzzing.result`, `domains_takeover.txt`,
  `webapp_saas_misconfig.txt`, `webapp_graphql_introspection.txt`,
  `s3_buckets_found.txt`) — atualizar a docstring pra listar essas fontes
  explicitamente, já que um agente MCP decide se vale chamar a tool
  com base no que a docstring promete.
- **Esforço: baixo.** É sincronização de lista — nenhuma lógica nova,
  nenhum scanner novo; o cuidado real é não esquecer nenhum arquivo e
  confirmar o nome exato de cada um contra o código real.

### Etapa 0.5 — ruleset de regex: secrets/params

Hoje `support/runtime/patterns/secrets.txt` (27 linhas) + `params.txt` (46
linhas) — 73 linhas totais — são tudo que `scan_js_secrets`/`scan_js_params`
(`scans/js_scans.sh`) têm pra trabalhar. O formato de arquivo
(`<label>|<ERE regex>`, lido por `scan_js_secrets`/`scan_js_params` via
`collector_secrets_patterns`/`collector_params_patterns` em
`conf.d/operation.conf`) já suporta receber muito mais linhas sem nenhuma
mudança de código — é só volume e curadoria de padrão, não uma reescrita de
scanner.

#### 0.5.1. ~~Importar um ruleset público de secret-detection (maior ganho, menor esforço)~~ **done — `support/runtime/scripts/import_secret_rules.py` baixa o ruleset público do gitleaks (`gitleaks.toml`, 221 regras), filtra pra ERE-compatível (sem lookahead/lookbehind/named-group/inline-flags `(?i)` — confirmado contra GNU grep real, não um grep PCRE-aware de dev machine) e emite 25 regras em `secrets-imported.txt`. `collector_secrets_patterns` (`conf.d/operation.conf`) virou array (`secrets.txt` + `secrets-imported.txt` + `pii.txt`); `scan_js_secrets()` concatena os arquivos existentes do array antes do loop de grep, em vez de tratar como path único.**

Rulesets públicos de secret-detection (TruffleHog, gitleaks, etc.) publicam
suas regras como dados abertos (regex puro por detector, não código
embutido). Escrever um script de conversão
(`support/runtime/scripts/import_secret_rules.py` ou similar) que baixa/lê
o ruleset público e emite no formato `<label>|<ERE regex>` já esperado por
`secrets.txt`, filtrando pra ERE-compatível (sem lookahead/lookbehind, que
`grep -E` não suporta — padrões PCRE-only precisam ser descartados ou
simplificados):

```python
#!/usr/bin/env python3
"""Fetch a public secret-detection ruleset and emit it in the
<label>|<ERE regex> format secrets.txt already uses. Run manually,
not during recon — this hits the network and is a curation step, not
runtime behavior."""
import re

SOURCE_URL = "<ruleset público escolhido>"
OUTPUT = "support/runtime/patterns/secrets-imported.txt"

def is_ere_compatible(pattern: str) -> bool:
    # Reject lookahead/behind, named groups, atomic groups — anything
    # grep -E can't parse. Keep this list conservative: false negatives
    # (dropping a usable pattern) are fine, false positives (keeping a
    # pattern that breaks grep -E) are not.
    return not re.search(r'\(\?[=!<]|\\K|\(\?P', pattern)

def main():
    raw = fetch(SOURCE_URL)
    with open(OUTPUT, "w") as f:
        f.write("# Auto-generated by import_secret_rules.py — do not hand-edit.\n")
        f.write("# Re-run this script to refresh; manual additions belong in secrets.txt.\n")
        for label, pattern in parse_rules(raw):
            if is_ere_compatible(pattern):
                f.write(f"{label}|{pattern}\n")

if __name__ == "__main__":
    main()
```

- Resultado entra como um arquivo **separado** (`secrets-imported.txt`), não
  mesclado no `secrets.txt` manual — mantém o conjunto curado pequeno de
  alta-confiança separado do import de volume, e dá pra regenerar sem
  perder as adições manuais.
- Ponto de integração — `conf.d/operation.conf` vira array em vez de path
  único:
  ```bash
  # antes:
  collector_secrets_patterns="${collector_path}/support/runtime/patterns/secrets.txt"
  # depois:
  collector_secrets_patterns=(
      "${collector_path}/support/runtime/patterns/secrets.txt"
      "${collector_path}/support/runtime/patterns/secrets-imported.txt"
  )
  ```
  `scans/js_scans.sh`'s `scan_js_secrets()` hoje faz algo como `grep -Ef
  "${collector_secrets_patterns}"` — vira um loop `for f in
  "${collector_secrets_patterns[@]}"; do cat "$f"; done` concatenado antes
  do grep (ou `grep -Ef <(cat "${collector_secrets_patterns[@]}")`), mudança
  de 2-3 linhas, não um redesenho do scanner.
- **Esforço: baixo-médio.** O trabalho real é o filtro ERE-compatível e
  validar que nenhum padrão novo é patologicamente lento (catastrophic
  backtracking em `grep -E` é possível mesmo em ERE).

#### 0.5.2. ~~Padrões de PII (não só secret técnico)~~ **done — `support/runtime/patterns/pii.txt` (CPF, CNPJ, CEP, telefone BR, cartão de crédito, SSN US), regex verificadas contra GNU grep real e testadas com exemplo sintético por padrão. Entrou no array `collector_secrets_patterns` (0.5.1) — mesmo `scan_js_secrets()`, zero scanner novo.**

Hoje não existe cobertura de PII (CPF/CNPJ, CEP, telefone, cartão de
crédito) como "achado dentro de JS/arquivo exposto" — e-mail já é coberto
indiretamente por `emails_recon`, mas nada mais. Criar
`support/runtime/patterns/pii.txt` no mesmo formato, com foco inicial em
documentos BR + padrões internacionais básicos (SSN, cartão de crédito):

```
# <label>|<ERE regex>
CPF|[0-9]{3}\.[0-9]{3}\.[0-9]{3}-[0-9]{2}
CNPJ|[0-9]{2}\.[0-9]{3}\.[0-9]{3}/[0-9]{4}-[0-9]{2}
CEP|[0-9]{5}-[0-9]{3}
PHONE_BR|\([0-9]{2}\)[[:space:]]*9?[0-9]{4}-[0-9]{4}
CREDIT_CARD|[0-9]{4}[[:space:]-]?[0-9]{4}[[:space:]-]?[0-9]{4}[[:space:]-]?[0-9]{4}
SSN_US|[0-9]{3}-[0-9]{2}-[0-9]{4}
```
```bash
# conf.d/operation.conf
collector_secrets_patterns=(
    "${collector_path}/support/runtime/patterns/secrets.txt"
    "${collector_path}/support/runtime/patterns/secrets-imported.txt"
    "${collector_path}/support/runtime/patterns/pii.txt"
)
```
- Consumido pelo mesmo `scan_js_secrets` (ou uma função irmã
  `scan_js_pii`, se quiser severidade/rótulo diferente de "secret" na
  saída) sobre o mesmo corpus de JS já baixado — zero scanner novo, só mais
  um arquivo de patterns.
- **Esforço: baixo.** É curadoria de regex, puramente aditivo.

#### 0.5.3. ~~Risky content — padrões de risco além de secret/PII~~ **done — `support/runtime/patterns/risky.txt` (debug mode Laravel/Django/Rails, stack trace Python/Java, erro verboso PHP/MySQL, listagem de diretório), regex verificadas contra GNU grep real. `webapp_risky_content_scan()` nova em `functions/webapp_discovery.sh` (mesmo arquivo de `webapp_alive`), chamada em `functions/domains_recon.sh` no mesmo gate de `webapp_alive`. Saída `webapp_risky_content.txt`, entrada `risky_content` em `ARTIFACT_KINDS`/`collector-mcp.py`.**

Sinais de risco mais genéricos (stack traces expostos, debug mode ligado,
mensagens de erro verbosas de framework, paths internos revelados, etc.) não
têm equivalente hoje fora do que `webapp_exposure_scan` (ver 1.1) cobriria
por path fixo. Criar `support/runtime/patterns/risky.txt`: padrões de
**conteúdo de resposta**, não de path — ex. `Whoops\e[A-Za-z]*Error`
(Laravel debug), `Traceback \(most recent call last\)` (stack trace
Python), `Warning: mysql_` (erro PHP/MySQL verboso), `<title>Index
of /</title>` (listagem de diretório exposta), `DEBUG = True` /
`APP_DEBUG=true` em corpo de resposta.

Função nova (único item desta etapa que é scanner novo, não arquivo de
pattern), no mesmo molde de `webapp_alive`:
```bash
webapp_risky_content_scan(){
    local target="$1"
    local urls_file="$2"
    local url response_file
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Scanning response bodies for risky content patterns... "
    [[ -s "${urls_file}" ]] || { echo "Fail!"; return 1; }
    : > "${report_dir}/webapp_risky_content.txt"
    while IFS= read -r url; do
        response_file="$(mktemp -t collector_risky.XXXXXX)"
        curl "${curl_options[@]}" -o "${response_file}" "${url}" 2>>"${log_execution_file}"
        grep -EHof "${collector_risky_patterns}" "${response_file}" \
            | sed "s|^|${url}\t|" >> "${report_dir}/webapp_risky_content.txt"
        rm -f "${response_file}"
    done < "${urls_file}"
    echo "Done!"
}
```
- Decisão de arquivo: colocar em `functions/webapp_discovery.sh` (não um
  `.sh` novo) — reaproveita o loop de request que `webapp_alive` já
  percorre, no mesmo arquivo, em vez de abrir uma segunda passada de
  requests HTTP separada. Chamada em `domains_recon.sh` logo depois de
  `webapp_alive`, mesma linha de raciocínio.
- Esse scanner é diferente de `scan_js_secrets` (que só olha JS baixado) —
  precisa rodar contra o **corpo de resposta HTTP de cada URL viva**.
- **Esforço: médio.** Curadoria de regex é barata; o custo real é decidir
  onde no pipeline existente plugar o grep sem duplicar requests HTTP que
  já foram feitas.

#### 0.5.4. ~~Dashboard: achados de regex aparecem como sua própria categoria~~ **done — `scan_js_secrets()` (`scans/js_scans.sh`) roteia cada hit por ARQUIVO-FONTE (não índice de array, não heurística de label — `basename` contra `secrets.txt`/`secrets-imported.txt`/`pii.txt`, com fallback seguro pro curado se algo não reconhecido entrar no array depois) em 3 saídas: `webapp_js_secrets.txt` (curado, nome inalterado), `webapp_js_secrets_imported.txt` (novo), `webapp_pii.txt` (novo). Pós-processamento de `jwt_analyze()`/`keyhack_validate()` agora itera as 3 saídas (não só a curada), já que um label JWT/key-leak pode aparecer no ruleset importado também. `risky_content` já tinha entrada própria desde 0.5.3 (correção ao texto original do item, que sugeria recriá-la) — não tocado. Testado funcionalmente (não só sintaxe): mesma string literal gerou hits em `secrets.txt` E `secrets-imported.txt` simultaneamente, cada um caindo no arquivo certo; idempotência confirmada em 2 execuções. `ARTIFACT_KINDS` (`app.py`/`collector-mcp.py`) e `functions/llm_prompt.sh` sincronizados com os 2 arquivos novos.**

Depois de 0.5.1-0.5.3, `webapp_js_secrets`/`webapp_js_params` (já existem
como `ARTIFACT_KINDS` no `app.py`) crescem de volume real pela primeira vez
— vale separar visualmente "secret de alta confiança" (curado manual) de
"achado de import" (volume, mais ruído) na própria tabela, e dar PII/risky-
content suas próprias entradas em `ARTIFACT_KINDS`/rotas, no mesmo padrão
dos kinds que já existem:
```python
"js_secrets_curated":  {"file": "webapp_js_secrets.txt",     "label": "JS secrets (curated)",  "hint": "comment"},
"js_secrets_imported":  {"file": "webapp_js_secrets_imp.txt", "label": "JS secrets (imported)", "hint": "comment"},
"pii":                  {"file": "webapp_pii.txt",            "label": "PII found in JS/pages", "hint": "comment"},
"risky_content":        {"file": "webapp_risky_content.txt",  "label": "Risky response content","hint": "comment"},
```
Isso implica `scan_js_secrets` gravar em arquivos de saída separados por
array-index (curado vs. importado vs. pii) em vez de um
`webapp_js_secrets.txt` único — mudança pequena e local dentro da função
existente, trocando um `>>` fixo por um `>>` que escolhe o arquivo de
destino pelo índice do array de patterns que casou.
- **Esforço: baixo.** Puramente trabalho de app.py + template, mesmo padrão
  dos kinds já cadastrados — nenhuma rota nova de verdade, só mais entradas
  no dict existente.

#### 0.5.5. ~~`jwt_analyze()`: decode + confusão de algoritmo RS256→HS256 + crack por wordlist~~ **done — `jwt_analyze()` (`scans/js_scans.sh`) decodifica header/payload via base64url puro, roda sobre cada match `JWT` que `scan_js_secrets()` já encontra. Para HS256, crackeia via `support/runtime/wordlists/jwt-common-secrets.txt` (secrets fracos/default conhecidos, HMAC-SHA256 por candidato via `openssl`, lógica validada contra um token de teste real). Para RS256/ES256, sonda paths comuns de JWKS no próprio domínio — encontrar o JWKS já é o achado (chave pública reaproveitável como secret HS256); o passo de re-assinatura/verificação em si fica documentado como gap explícito (exige conversão JWK→PEM, fora do que vale a pena implementar em bash puro), não fingido como resultado positivo. Saída em `webapp_jwt_findings.txt`.**

O collector já **detecta** JWT como secret (`JWT|eyJ...` em
`support/runtime/patterns/secrets.txt`), mas nunca faz nada com o token
encontrado além de reportar a string crua. Função nova `jwt_analyze()` em
`scans/js_scans.sh` (mesmo arquivo de `scan_js_secrets`, já que o input é o
mesmo — tokens já etiquetados `JWT` ali), rodando só sobre esses matches:

```bash
jwt_analyze(){
    local token="$1"
    # 1. decode header+payload (base64 sem lib externa — bash + base64 -d
    #    já dá pra extrair alg/typ do header)
    # 2. se alg=RS256/ES256, testar confusão: ressassinar com HS256 usando
    #    a chave pública (se disponível em algum endpoint JWKS do mesmo
    #    alvo — passo de descoberta extra, não um lookup fixo)
    # 3. se alg=HS256, crack por wordlist curta (500-1000 secrets comuns
    #    via conf.d, não um conjunto de milhões)
}
```

Resultado grava em `webapp_jwt_findings.txt` (token truncado | alg |
vulnerável-a | secret-se-crackeado).

**Esforço: médio** — o crack por wordlist é simples (HMAC-SHA256 por
candidato, parar no primeiro match); a parte de confusão de algoritmo exige
achar a chave pública (JWKS) do mesmo alvo primeiro, que é um passo de
descoberta a mais.

#### 0.5.6. ~~`keyhack_validate()`: confirmar se uma API key vazada já encontrada ainda está ativa~~ **done — `keyhack_validate()` (`scans/js_scans.sh`) + `support/runtime/patterns/keyhack-templates.txt` (Stripe, SendGrid, GitHub, GitLab, Mailgun — só labels reais já presentes em `secrets.txt`, com chamada de validação verificada por provider). Roda sobre cada match de `scan_js_secrets()` cujo label tem template. Gated por `collector_keyhack_validate="no"` (`conf.d/functions.conf`, default off) — faz chamada autenticada ao vivo contra API de terceiro usando a key encontrada, mesmo princípio de cautela do opt-in já descrito no item 1.5 (dalfox/sqlmap).**

Hoje, quando `scan_js_secrets`/o import de ruleset (item 0.5.1) encontram uma
key (Stripe, AWS, SendGrid, etc.), o collector só reporta a string — não
testa se ela ainda está ativa. Arquivo de mapa novo, mesmo estilo de
`tech-to-nuclei-tag.txt` (item 2.3):

```
support/runtime/patterns/keyhack-templates.txt
# <label do secret (bate com secrets.txt)>|<comando curl, com {key} substituído>
STRIPE_LIVE_SECRET|curl -s -u {key}: https://api.stripe.com/v1/charges -o /dev/null -w '%{http_code}'
SENDGRID_KEY|curl -s -H "Authorization: Bearer {key}" https://api.sendgrid.com/v3/user/account -o /dev/null -w '%{http_code}'
```

Função nova `keyhack_validate()` em `scans/js_scans.sh`, rodando só sobre os
matches já encontrados por `scan_js_secrets` cujo label tem entrada no mapa
acima — chama o curl correspondente e interpreta o status (200/401/403) como
ativo/inválido.

**Esforço: médio** — a curadoria de template por tipo de key é o trabalho
real (como 0.5.1-0.5.3); a função em si é só um `curl` parametrizado por
template.

### Etapa 1 — reconhecimento web: lacunas pontuais e autocontidas

#### 1.1. ~~Exposição de artefatos sensíveis (Swagger/OpenAPI/GraphQL, `.git`, Docker)~~ **done**

**Escopo original revisado:** a varredura direta por paths estáticos
(`/swagger.json`, `/.env`, `/docker-compose.yml`, `/Dockerfile`,
`/.aws/credentials` etc.) é largamente redundante com o que
`webapp_enum()` (dirsearch/gobuster/ffuf) já faz hoje — um dir-buster já
reporta "esse path respondeu não-404" pra qualquer nome que esteja na
wordlist do operador, sem distinção adicional. Um checker dedicado só pra
esses paths estáticos agrega pouco alem do que a escolha de wordlist do
operador já determina. Por isso esse escopo (wordlist fixa de exposição +
`.git`/Docker/`.env`) foi abandonado — não entra como item de backlog.

~~GraphQL introspection~~ **done** — essa é a única parte original de 1.1
que genuinamente não cabe num dir-buster: precisa de POST com corpo JSON
(`{"query":"query{__schema{types{name}}}"}`), não de uma lista de paths
pra GET. Implementado como scanner próprio, `scans/graphql_introspection.sh`
(`graphql_introspection_scan()`) — não como mais uma função em
`functions/webapp_discovery.sh` (que já ganhou `webapp_risky_content_scan()`
e `webapp_exposure_scan()` via itens 0.5.3/2.5/2.6 nesta mesma rodada) nem
como fingerprint em `saas-fingerprints.txt` (2.5/2.6's `webapp_exposure_scan()`
é um prober GET+regex-no-corpo por natureza; introspection não cabe nesse
molde `path|regex|service|severity`). Sourced em `collector` junto dos
outros scanners, chamado em `domains_recon.sh` no mesmo ponto onde
`webapp_alive`/`webapp_risky_content_scan`/`webapp_exposure_scan` já rodam
(ambos os dois gates existentes). Saída: `webapp_graphql_introspection.txt`
(TAB: `url\tintrospection-enabled`), mesclada em `/targets/<domain>/<run_id>/findings`
via `parse_graphql_introspection()` (mesmo shape de `parse_nuclei()`/
`parse_takeover()`/`parse_saas_misconfig()`, severidade fixa `high`),
espelhada em `collector-mcp.py`.

~~Extensão de servidores MCP (Model Context Protocol) expostos~~ **done —
scanner próprio, `scans/mcp_exposure_scan.sh` (`mcp_exposure_scan()`), não
uma segunda função em `graphql_introspection.sh` (protocolo/alvo de probe
diferente — um dos dois checks abaixo nem é POST, então o nome do arquivo
pararia de bater com o conteúdo). Dois checks, duas severidades: (1) POST
de handshake JSON-RPC 2.0 `initialize` em `/mcp` — resposta contendo
`"jsonrpc"` confirma endpoint vivo e funcional (mesmo princípio de
confirmação por marcador do GraphQL), severidade `high`; (2) GET em
`/.well-known/mcp.json` (documento de descoberta estático, não endpoint
RPC — por isso GET+content-type em vez do POST+marcador do check 1) —
200 com JSON revela existência/config sem provar acesso funcional
autenticado, severidade `medium`. Saída: `mcp_exposure_findings.txt` (TAB:
`url\tfinding`, `finding` ∈ {`jsonrpc-handshake-confirmed`,
`well-known-doc-exposed`}). Sourced em `collector`, chamado em
`domains_recon.sh` nos mesmos 2 gates do GraphQL. Mesclado via
`parse_mcp_exposure()` (mesmo shape dos parsers já existentes) nas duas
rotas que leem arquivo direto — `findings()` (per-run) e
`_collect_findings_for_run()` (usado pelo export standalone, item 3.3) —
espelhado em `collector-mcp.py`, incluindo a docstring de `get_findings()`.
**Gap corrigido em follow-up imediato**: `/findings` cross-target
(`findings_global()`, item 3.1) lê da tabela `findings` (item 2.1), não
dos arquivos direto — o achado de MCP não tinha branch de ingestão em
`ingest_findings()` (`functions/db_usage.sh`) quando essa entrega
fechou. Adicionada `_ingest_mcp_exposure_line()` (mesmo shape de
`_ingest_graphql_introspection_line()`, mesmo mapeamento
template/severidade de `parse_mcp_exposure()`), testada ponta a ponta
contra SQLite descartável com achado sintético de cada severidade —
agora aparece em `/findings` e no exposure-score de `/assets` (item 4.3)
também, não só nas duas rotas que já liam arquivo direto.

Bug real corrigido no mesmo follow-up: `graphql_introspection_scan()`
(acima) montava `url="${host}/graphql"` sem prefixo de esquema — como
`domains_alive.txt` só tem hostname nu, isso caía no default `http://`
do curl em vez de `https://`, inconsistente com toda outra função desta
rodada (`webapp_exposure_scan`/`webapp_security_headers_scan`/etc. já
prefixam `https://${host}` explicitamente). Trocado para
`url="https://${host}/graphql"`.

#### 1.2. ~~Backup file discovery com múltiplas estratégias de nome~~ **done — `support/runtime/scripts/gen_backup_names.py` (variações as-is/sem pontos/reverso × 6 sufixos × 6 extensões, 108 candidatos deduplicados, sem produto cartesiano maior) chamado por `webapp_enum()` a cada invocação, concatenado num array LOCAL (`enum_wordlists`) em vez do `webapp_wordlists` global — essa função roda várias vezes por recon (passes consolidated/robots/sitemap), então mutar o array global acumularia wordlists de runs anteriores a cada chamada. Caminho configurável via `collector_backup_name_generator` (`conf.d/operation.conf`).**

O collector hoje depende só de wordlists estáticas passadas via `-ww`/`-s`.
Adicionar um gerador de candidatos a partir do nome do domínio/app (variações
regular, sem pontos, reverso, com sufixos comuns — ex.: `app.tar.gz`,
`app_old.zip`, `app-backup.sql`) e alimentar isso no `webapp_enum`/
`dirsearch` como uma wordlist gerada dinamicamente.

```
support/runtime/scripts/gen_backup_names.py     (script standalone, puro stdout)
functions/webapp_enum.sh                        (ponto de chamada, mudança de 1 linha)
```
```python
#!/usr/bin/env python3
"""Emit plausible backup filenames for a given app/domain name to
stdout, one per line. Called by webapp_enum.sh as a subprocess, piped
into a temp wordlist that gets concatenated with the user's own -ww
wordlist before gobuster/dirsearch/ffuf run. Pure function: no I/O
besides stdout, easy to test standalone with `./gen_backup_names.py
myapp`."""
import sys

EXTENSIONS = [".zip", ".tar.gz", ".sql", ".sql.gz", ".bak", ".old"]
SUFFIXES = ["", "_old", "-backup", "_bak", "-prod", "_v1"]

def variations(name: str):
    stripped = name.replace(".", "").replace("-", "")
    for base in {name, stripped, name[::-1]}:
        for suffix in SUFFIXES:
            for ext in EXTENSIONS:
                yield f"{base}{suffix}{ext}"

if __name__ == "__main__":
    seen = set()
    for v in variations(sys.argv[1]):
        if v not in seen:
            seen.add(v)
            print(v)
```
`webapp_enum.sh`, antes da chamada a gobuster/dirsearch/ffuf:
```bash
local backup_wordlist
backup_wordlist="$(mktemp -t collector_backup_names.XXXXXX)"
python3 "${collector_backup_name_generator}" "${domain%%.*}" > "${backup_wordlist}"
# webapp_wordlists já é um array consumido por gobuster/dirsearch/ffuf —
# backup_wordlist entra como mais um elemento, zero mudança na chamada
# dessas 3 ferramentas em si.
webapp_wordlists+=("${backup_wordlist}")
```
- **Esforço: médio.** Lógica de geração de string é simples; o ponto de
  atenção é não disparar uma wordlist gigante contra todo host (limitar a
  geração a um conjunto pequeno e plausível, não produto cartesiano de
  tudo).

#### 1.3. ~~Reflection scanning dedicado (parâmetros refletidos, candidatos a XSS)~~ **done — `webapp_reflection_scan()` (`functions/webapp_crawler.sh`) injeta um marcador com sufixo `<>"'` por parâmetro e só sinaliza achado quando a substring exata (marcador + tags cruas) sobrevive na resposta — uma resposta corretamente HTML-encoded nunca reproduz essa string crua, então não gera falso-positivo. Saída em `webapp_reflection_candidates.txt`, dashboard (`reflection` em `ARTIFACT_KINDS`/mcp), chamada nos 3 pontos onde `crawler_params()` já roda em `functions/domains_recon.sh`.**

Hoje `scan_js_params`/`crawler_params` capturam parâmetros de URL/DOM, mas
não testam se um valor é refletido na resposta (sinal clássico de candidato
a XSS antes de rodar qualquer payload).

```
functions/webapp_crawler.sh      (função nova, mesmo arquivo de crawler_params)
```
```bash
webapp_reflection_scan(){
    local urls_file="$1"            # webapp_consolidated.txt (urls com query string)
    local marker="c0llectorRFL$$"   # único por execução, evita falso-positivo entre runs
    local url param probe_url response
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Testing reflected parameters... "
    : > "${report_dir}/webapp_reflection_candidates.txt"
    while IFS= read -r url; do
        [[ "${url}" == *"?"* ]] || continue
        # extrai cada nome de parâmetro da query string, testa um por vez
        for param in $(echo "${url}" | grep -oP '(?<=[?&])[^=&]+' ); do
            probe_url="$(echo "${url}" | sed "s/${param}=[^&]*/${param}=${marker}/")"
            response="$(curl "${curl_options_fast[@]}" -s "${probe_url}")"
            if [[ "${response}" == *"${marker}"* ]]; then
                echo -e "${url}\t${param}\treflected_unencoded" >> "${report_dir}/webapp_reflection_candidates.txt"
            fi
        done
    done < "${urls_file}"
    echo "Done!"
}
```
- Mesmo arquivo de `crawler_params` porque consome a mesma lista de
  URLs-com-parâmetro que `crawler_params` já produz/usa — reaproveita o
  `grep -oP` de extração de parâmetro que já existe ali em vez de duplicar
  a lógica.
- Injeta um marcador único inofensivo no parâmetro e verifica se ele volta
  cru no HTML/JS da resposta. Não tenta explorar nem confirmar XSS de fato
  — só sinaliza candidato pra triagem manual (igual ao approach hoje pra JS
  secrets).
- Dashboard: `"reflection": {"file": "webapp_reflection_candidates.txt", "label": "Reflected parameter candidates", "hint": "url"}`.
- **Esforço: médio.** Precisa de cuidado para não gerar falso-positivo
  (reflete mas é HTML-encoded corretamente = não é achado) e para limitar
  taxa de requests.

#### 1.4. ~~Fuzzing com bypass de 403 como modo dedicado~~ **done — `webapp_403_bypass_retry()` (`functions/webapp_enum.sh`) roda ao fim de `webapp_enum()`, filtrando o próprio output de gobuster/dirsearch/ffuf desse run por status 403 (nunca uma segunda enumeração) e re-testando cada hit contra `support/runtime/wordlists/403-bypass-headers.txt` (14 técnicas: headers XFF/X-Original-URL/X-Rewrite-URL/X-Custom-IP-Authorization/etc. + mutações de path como double-slash/semicolon/dot-segment/case-mangle). Saída em `webapp_403_bypass.txt`, dashboard: entrada `bypass_403` em `ARTIFACT_KINDS` (`app.py`, espelhada em `collector-mcp.py`).**

`webapp_enum` já roda gobuster/dirsearch/ffuf em paralelo, mas não tem um
modo específico pra quando o path existe e retorna 403 (bypass via headers
tipo `X-Forwarded-For: 127.0.0.1`, `X-Original-URL`, caminho com `..;/`,
case-mangling).

```
support/runtime/wordlists/403-bypass-headers.txt   (técnica | header-ou-path)
functions/webapp_enum.sh                            (pós-processamento, mesmo arquivo)
```
```bash
# 403-bypass-headers.txt — formato "nome da técnica|header completo OU marcador de path"
XFF_LOCALHOST|X-Forwarded-For: 127.0.0.1
X_ORIGINAL_URL|X-Original-URL: {path}
DOUBLE_SLASH|PATH_DOUBLE_SLASH
SEMICOLON_BYPASS|PATH_SEMICOLON
```
```bash
webapp_403_bypass_retry(){
    # Recebe a mesma lista de "path -> 403" que gobuster/dirsearch/ffuf
    # já produziram (filtrado do output deles por status), não dispara
    # scan novo contra todo o site — só re-testa o que já deu 403.
    local forbidden_file="$1"       # linha: url<TAB>403
    local url technique header_or_marker result_status
    : > "${report_dir}/webapp_403_bypass.txt"
    while IFS=$'\t' read -r url _; do
        while IFS='|' read -r technique header_or_marker; do
            case "${header_or_marker}" in
                PATH_DOUBLE_SLASH) result_status=$(curl "${curl_options_fast[@]}" -s -o /dev/null -w '%{http_code}' "${url//\///\/\/}") ;;
                PATH_SEMICOLON)    result_status=$(curl "${curl_options_fast[@]}" -s -o /dev/null -w '%{http_code}' "${url};/") ;;
                *)                 result_status=$(curl "${curl_options_fast[@]}" -s -o /dev/null -w '%{http_code}' -H "${header_or_marker/\{path\}/${url}}" "${url}") ;;
            esac
            [[ "${result_status}" == "200" ]] && echo -e "${url}\t${technique}\t${result_status}" >> "${report_dir}/webapp_403_bypass.txt"
        done < "${collector_403_bypass_wordlist}"
    done < "${forbidden_file}"
}
```
- Adicionar um pós-processamento: toda linha 403 encontrada por
  gobuster/dirsearch/ffuf alimenta uma segunda rodada curta só com esse
  conjunto de bypass headers/paths. Chamado no fim de `webapp_enum()`,
  filtrando o output já salvo por `grep '\s403$'` antes de passar pra
  função acima — sem duplicar nenhuma enumeração.
- **Esforço: médio.** Lista de técnicas de bypass é conhecida e pequena
  (10-15 headers/variações de path); o trabalho real é no loop de re-teste
  e dedup.

#### 1.5. ~~`webapp_xss_confirm()` / confirmação de SQLi via Dalfox/SQLMap (opt-in)~~ **done — `webapp_xss_confirm()`/`webapp_sqli_confirm()` (`functions/webapp_crawler.sh`), gated por `-wxc|--webapp-xss-confirm` (`webapp_xss_confirm_check`, parseado em `functions/menu.sh`, nunca automático em `--webapp-scan`). XSS consome só `webapp_reflection_candidates.txt` (saída de 1.3); SQLi reaproveita o corpus de `webapp_consolidated.txt` filtrado por achado `SQLi:` em `webapp_js_params.txt`. dalfox/sqlmap adicionados a `functions/check_binaries.sh` e aos 3 Dockerfiles (dalfox via `go install`, sqlmap via pacote apt/pacman nativo) — único item do backlog com binário novo na imagem, confirmado.**

O item 1.3 (reflection scan) para na detecção de candidato — marca que um
parâmetro é refletido sem encoding, não confirma que é de fato explorável.
Função `webapp_xss_confirm()` em `functions/webapp_crawler.sh` (mesmo
arquivo de 1.3), consumindo `webapp_reflection_candidates.txt` como input —
só URLs/parâmetros já sinalizados como candidato passam pro Dalfox, não todo
o `webapp_consolidated.txt`:

```bash
webapp_xss_confirm(){
    while IFS=$'\t' read -r url param _; do
        dalfox url "${url}" --param "${param}" --silence >> "${report_dir}/webapp_xss_confirmed.txt"
    done < "${report_dir}/webapp_reflection_candidates.txt"
}
```

Equivalente para SQLi também em `functions/webapp_crawler.sh`, consumindo os
parâmetros já sinalizados como `SQLi`-shaped pelo pattern set existente
(`support/runtime/patterns/params.txt`), rodando `sqlmap --batch` contra
eles.

Precisa ser opt-in via flag própria (ex. `-wxc|--webapp-xss-confirm`), nunca
automático dentro de `--webapp-scan`. Este é o ÚNICO item de todo o backlog
que exige adicionar binários novos à imagem Docker (dalfox, sqlmap) — ver
`functions/check_binaries.sh` (lista `binary` verificada no início da
execução) pro ponto certo de adicionar os dois.

**Esforço: médio-alto** — mudança de imagem/binário mais o cuidado de
rate-limit/escopo que rodar ferramenta de exploração automática exige (isso
é exploração ativa, não detecção passiva).

#### 1.6. ~~Fuzzing recursivo como modo de primeira classe em `webapp_enum()`~~ **done — `webapp_enum()` ganhou um 3º argumento opcional (`depth`, default 0, todos os call sites existentes continuam passando só 2 args) e `webapp_enum_recursive()` chama a própria `webapp_enum()` de novo em `depth+1` (não uma função "enum real" separada), pra cada nível recursivo passar pelo mesmo tratamento de backup-wordlist/403-bypass do nível raiz. Filtra hits 2xx/3xx do ffuf que parecem diretório (termina em `/`, sem extensão), bounded por `webapp_fuzz_recursion_depth` (`conf.d/functions.conf`, default 2) — o risco real é fan-out exponencial por nível, não a profundidade em si.**

O item 1.4 cobre só bypass de 403. Fuzzing **recursivo** — ao encontrar um
diretório via ffuf, refazer o fuzz dentro dele automaticamente, em
profundidade, sem o operador precisar reinvocar manualmente. Arquivo:
`functions/webapp_enum.sh`. Nova config `webapp_fuzz_recursion_depth` em
`conf.d/functions.conf`.

Recursão: filtra respostas 2xx/3xx do ffuf que parecem diretório (termina em
`/`, sem extensão de arquivo), realimenta numa segunda chamada de
`webapp_enum()` com profundidade limitada:

```bash
# conf.d/functions.conf
webapp_fuzz_recursion_depth=2

# webapp_enum.sh, depois da chamada de ffuf já existente:
webapp_enum_recursive(){
    local base_url="$1" depth="$2"
    [[ "${depth}" -ge "${webapp_fuzz_recursion_depth}" ]] && return 0
    grep -E '/$' "${report_dir}/webapp/enum/ffuf_${base_url//[:\/]/_}.json" \
        | while read -r found_dir; do
            webapp_enum "${domain}" "${found_dir}"
            webapp_enum_recursive "${found_dir}" "$((depth + 1))"
        done
}
```

**Esforço: médio** — a lógica de recursão em si é simples; o cuidado real é
limitar profundidade/tempo total (um alvo com muitos diretórios pode gerar
fan-out exponencial sem o limite bem calibrado).

#### 1.7. ~~Dependency confusion scanner~~ **done — `extract_internal_packages()` (`scans/js_scans.sh`) faz uma passada separada sobre `webapp_js_dir` (já baixado por `crawler_js`), não um grep injetado no loop de download — grava nomes `@escopo/pacote` únicos em `webapp_internal_packages.txt`. `dependency_confusion_scan()`, mesmo arquivo, checa cada nome contra `https://registry.npmjs.org/<nome>`; HTTP 404 = candidato, grava em `dependency_confusion_candidates.txt`. Zero achado é resultado normal (maioria dos corpora JS não referencia pacote de escopo privado), não logado como erro; falha real de conexão ao registro vai por `log_source_error()`. Chamada em `functions/domains_recon.sh` logo depois de `crawler_params()` nos dois gates de URL única; no gate com loop sobre múltiplos arquivos de URL, chamada uma única vez após o loop (evita re-escanear o mesmo corpus crescente a cada iteração). Dashboard: entrada `dependency_confusion` em `ARTIFACT_KINDS`, espelhada em `collector-mcp.py`.**

Lacuna real, sem equivalente nenhum no collector hoje. Testa se um pacote
interno (nome de dependência privada encontrado em JS já baixado) tem um
nome livre num registro público (npm) — se sim, é candidato a dependency
confusion. Dois passos:

1. Durante `crawler_js`/`scan_js_params` (que já baixa e processa JS),
   também grepar por `require(['"]`/`import .* from ['"]` com prefixo de
   escopo privado comum (`@<empresa>/`), gravando
   `webapp_internal_packages.txt`.
2. `dependency_confusion_scan()` nova em `scans/js_scans.sh`, consumindo
   esse arquivo:

```bash
dependency_confusion_scan(){
    while IFS= read -r package_name; do
        status="$(curl -s -o /dev/null -w '%{http_code}' "https://registry.npmjs.org/${package_name}")"
        [[ "${status}" == "404" ]] && echo "${package_name}" >> "${report_dir}/dependency_confusion_candidates.txt"
    done < "${report_dir}/webapp_internal_packages.txt"
}
```

**Esforço: médio** — o passo 1 (achar nome de pacote interno dentro de JS já
baixado) é o trabalho real; o passo 2 (checar 404 no registro público) é um
loop de curl trivial.

#### 1.8. ~~GitHub recon: secrets por repo/org + wordlist do código-fonte~~ **done — `github_repos_scan_and_wordlist()` (`sources/github.sh`, chamada por `github_secrets_scan()`/`github_wordlist_build()`, que apontam pra mesma passada combinada) clona (`--depth 1`, `github_max_repos_clone` repos, default 15, mesmo espírito do cap de páginas de `github-src()`) cada repo distinto retornado pela code search já existente, roda `scan_js_secrets()` sem modificação contra o checkout (`${repo}:` prefixado em `github_secrets_findings.txt`) e extrai identificador/rota via grep em `github_derived_wordlist.txt`. Limitação real documentada: `scan_js_secrets()` só varre `*.js` via `--include`, então segredo em `.py`/`.env`/config não é pego por este reuso — aceito, não é lacuna desta entrega. Limpeza por `trap ... RETURN` por clone, não accumula em `tmp_dir`. Chamada logo depois de `subdomains_recon()` em `functions/domains_recon.sh` (mesmo ponto onde `github_output.json` acaba de ser populado).**

`sources/github.sh` já existe (função `github-src`), mas só faz **code
search** pra achar menções de domínio em repositórios públicos — não
baixa/varre o conteúdo de repositório em busca de secret, e não constrói
wordlist a partir do código-fonte da organização. Duas funções novas, mesmo
arquivo (`sources/github.sh`), reaproveitando o `github_token` já configurado:

```bash
github_secrets_scan(){
    # Para cada repo retornado pela code search já existente, git clone
    # --depth 1 e roda o MESMO scan_js_secrets() já usado em JS baixado —
    # zero scanner de secret novo, só um corpus de arquivo diferente
    # (repo clonado em vez de JS baixado do navegador).
}

github_wordlist_build(){
    # Dos repos clonados acima, extrai identificadores (nomes de função,
    # variável, rota) via grep/awk simples e grava um wordlist candidato
    # — alimenta -ww da mesma forma que qualquer wordlist do operador.
}
```

**Esforço: médio** — o clone+limpeza (não deixar repositórios clonados
acumulando em `tmp_dir` entre runs) é o trabalho real; `scan_js_secrets` em
si precisa de zero mudança.

#### 1.9. ~~Security headers check (HSTS, CSP, X-Frame-Options, X-Content-Type-Options)~~ **done — `webapp_security_headers_scan()` nova em `functions/webapp_discovery.sh` (mesmo arquivo de `webapp_alive`), checa os 4 headers via `curl -I` por host vivo. Ausência é resultado normal (não logado como erro); falha real de curl vai por `log_source_error()`. Saída `webapp_security_headers.txt`, entrada `security_headers` em `ARTIFACT_KINDS`/`collector-mcp.py`. Chamada nos 2 call sites onde `webapp_alive` já roda.**

Nenhum equivalente hoje. Cabeçalhos de segurança ausentes por subdomínio vivo
— sinal de baixo custo, alto volume (praticamente todo host tem alguma
lacuna) que serve de triagem rápida de postura de segurança.

```
functions/webapp_discovery.sh      (função nova, mesmo arquivo de webapp_alive)
```
```bash
webapp_security_headers_scan(){
    local alive_file="$1"          # domains_alive.txt
    local url headers missing
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking security headers... "
    : > "${report_dir}/webapp_security_headers.txt"
    while IFS= read -r url; do
        headers="$(curl "${curl_options_fast[@]}" -s -I "https://${url}")"
        missing=""
        echo "${headers}" | grep -qi "strict-transport-security" || missing+="HSTS,"
        echo "${headers}" | grep -qi "content-security-policy"    || missing+="CSP,"
        echo "${headers}" | grep -qi "x-frame-options"            || missing+="X-Frame-Options,"
        echo "${headers}" | grep -qi "x-content-type-options"     || missing+="X-Content-Type-Options,"
        [[ -n "${missing}" ]] && echo -e "${url}\t${missing%,}" >> "${report_dir}/webapp_security_headers.txt"
    done < "${alive_file}"
    echo "Done!"
}
```
- Chamada em `domains_recon.sh`, mesmo ponto onde `webapp_alive` já roda.
- Dashboard: `"security_headers": {"file": "webapp_security_headers.txt", "label": "Missing security headers", "hint": "host"}`.
- **Esforço: baixo.** Loop de curl + grep contra um cabeçalho HTTP já obtido em toda
  outra chamada — a única decisão real é quais headers valem o ruído (começar pelos 4
  mais comuns evita listar HPKP/Expect-CT, já obsoletos).

#### 1.10. ~~Open Redirect: confirmação ativa, não só candidato~~ **done — `webapp_open_redirect_confirm()` (`functions/webapp_crawler.sh`, irmã de `webapp_reflection_scan()` — 1.3) testa só nomes de parâmetro em `collector_open_redirect_params` (`conf.d/functions.conf`, array curto, não wordlist), substitui o valor por uma URL `.invalid` (impossível resolver de verdade) e confirma via `%{redirect_url}` do próprio curl — comparação de string exata contra o destino real do redirect, não suposição sobre o corpo da resposta. Saída em `webapp_open_redirect_confirmed.txt`, dashboard (`open_redirect` em `ARTIFACT_KINDS`/`collector-mcp.py`), chamada nos mesmos 3 pontos onde `webapp_reflection_scan()` já roda em `functions/domains_recon.sh`.**

`support/runtime/patterns/params.txt`'s `OPEN_REDIRECT` já marca candidato via grep em
JS baixado (passivo) — mas nunca testa se o redirect de fato acontece. Mesmo
princípio de "candidato → confirmação" já usado pelo item 1.3 (reflection scanning) e
1.5 (XSS/SQLi confirm).

```
functions/webapp_crawler.sh      (função nova, mesmo arquivo de webapp_reflection_scan — item 1.3)
```
```bash
webapp_open_redirect_confirm(){
    local urls_file="$1"            # webapp_consolidated.txt (urls com query string)
    local marker="https://c0llector-redirect-probe.invalid/"
    local url param probe_url location
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Confirming open redirect candidates... "
    : > "${report_dir}/webapp_open_redirect_confirmed.txt"
    while IFS= read -r url; do
        [[ "${url}" == *"?"* ]] || continue
        for param in $(echo "${url}" | grep -oP '(?<=[?&])(url|redirect|next|return|dest|continue)(?==)'); do
            probe_url="$(echo "${url}" | sed "s/${param}=[^&]*/${param}=$(printf '%s' "${marker}" | sed 's/[&/\]/\\&/g')/")"
            location="$(curl "${curl_options_fast[@]}" -s -o /dev/null -w '%{redirect_url}' "${probe_url}")"
            [[ "${location}" == "${marker}"* ]] && echo -e "${url}\t${param}" >> "${report_dir}/webapp_open_redirect_confirmed.txt"
        done
    done < "${urls_file}"
    echo "Done!"
}
```
- Lista de nomes de parâmetro (`url`, `redirect`, `next`, etc.) fica em
  `conf.d/functions.conf` (`collector_open_redirect_params`), não hardcoded.
- Dashboard: `"open_redirect": {"file": "webapp_open_redirect_confirmed.txt", "label": "Confirmed open redirects", "hint": "url"}`.
- **Esforço: médio.** A lógica de confirmação é simples (um curl + comparação de
  `%{redirect_url}`); o cuidado real é a lista de nomes de parâmetro não virar uma
  wordlist gigante testada contra todo parâmetro de toda URL — restringir a nomes
  plausíveis mantém o custo de request baixo.

#### 1.11. ~~CORS misconfiguration (origin wildcard + credentials)~~ **done — `webapp_cors_scan()` nova em `functions/webapp_discovery.sh` (mesmo arquivo de 1.9), manda `Origin` forjado e checa reflexão em `Access-Control-Allow-Origin` + `Access-Control-Allow-Credentials: true`. Saída `webapp_cors_findings.txt`, entrada `cors` em `ARTIFACT_KINDS`/`collector-mcp.py`.**

Nenhum equivalente hoje. Checagem simples e de alto valor: enviar um `Origin`
arbitrário e verificar se a resposta reflete esse origin em
`Access-Control-Allow-Origin` junto com `Access-Control-Allow-Credentials: true` —
combinação clássica de CORS mal configurado que permite roubo de sessão
cross-origin.

```
functions/webapp_discovery.sh      (função nova, mesmo arquivo de 1.9)
```
```bash
webapp_cors_scan(){
    local alive_file="$1"
    local url probe_origin headers
    probe_origin="https://c0llector-cors-probe.invalid"
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking CORS misconfiguration... "
    : > "${report_dir}/webapp_cors_findings.txt"
    while IFS= read -r url; do
        headers="$(curl "${curl_options_fast[@]}" -s -I -H "Origin: ${probe_origin}" "https://${url}")"
        if echo "${headers}" | grep -qi "access-control-allow-origin: ${probe_origin}"; then
            if echo "${headers}" | grep -qi "access-control-allow-credentials: *true"; then
                echo -e "${url}\treflects-origin-with-credentials" >> "${report_dir}/webapp_cors_findings.txt"
            else
                echo -e "${url}\treflects-origin" >> "${report_dir}/webapp_cors_findings.txt"
            fi
        fi
    done < "${alive_file}"
    echo "Done!"
}
```
- Dashboard: `"cors": {"file": "webapp_cors_findings.txt", "label": "CORS misconfiguration", "hint": "host"}`.
- **Esforço: baixo.** Mesma forma de 1.9 — um request extra com header forjado por
  host vivo, sem nenhum scanner novo.

#### 1.12. ~~Dangerous HTTP methods (PUT, DELETE, TRACE habilitados)~~ **done — `webapp_http_methods_scan()` nova em `functions/webapp_discovery.sh` (mesmo arquivo de 1.9/1.11), `curl -X OPTIONS` + grep no header `Allow`. Ausência de `Allow` é resultado comum, não erro. Saída `webapp_dangerous_methods.txt`, entrada `http_methods` em `ARTIFACT_KINDS`/`collector-mcp.py`.**

Nenhum equivalente hoje. `OPTIONS` revela quais métodos o servidor aceita — presença
de `PUT`/`DELETE`/`TRACE` sem autenticação é achado de triagem rápida.

```
functions/webapp_discovery.sh      (função nova, mesmo arquivo de 1.9/1.11)
```
```bash
webapp_http_methods_scan(){
    local alive_file="$1"
    local url allowed
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Checking dangerous HTTP methods... "
    : > "${report_dir}/webapp_dangerous_methods.txt"
    while IFS= read -r url; do
        allowed="$(curl "${curl_options_fast[@]}" -s -X OPTIONS -o /dev/null -D - "https://${url}" | grep -i '^allow:')"
        echo "${allowed}" | grep -qiE 'PUT|DELETE|TRACE' && echo -e "${url}\t${allowed#*: }" >> "${report_dir}/webapp_dangerous_methods.txt"
    done < "${alive_file}"
    echo "Done!"
}
```
- Dashboard: `"http_methods": {"file": "webapp_dangerous_methods.txt", "label": "Dangerous HTTP methods enabled", "hint": "host"}`.
- **Esforço: baixo.** Request `OPTIONS` + grep no header `Allow` — nenhuma lógica
  nova, mesmo padrão de 1.9.

#### 1.13. ~~Surfacar detecção de WAF como achado, não só como filtro interno~~ **done — uma linha extra dentro do loop de WAF que já existia em `webapp_alive()` (`functions/webapp_discovery.sh`): quando `webapp_waf_regex` casa, grava `${url}\tWAF detected` em `webapp_waf_detected.txt` em vez de só descartar e excluir a URL de `webapp_urls.txt` (que continua acontecendo, comportamento de filtro inalterado). Entrada `waf_detected` em `ARTIFACT_KINDS`/`collector-mcp.py`.**

`webapp_waf_regex` (`conf.d/functions.conf`) já existe e já roda dentro de
`functions/webapp_discovery.sh` — mas hoje só serve para **excluir** URLs
WAF-protegidas de `webapp_urls.txt` (provavelmente pra evitar poluir a lista de
alvos de scan ativo com hosts que vão bloquear a maioria das requests). O dado
"esse host está atrás de WAF X" nunca é reportado — é descartado depois de usado
como filtro.

```
functions/webapp_discovery.sh      (mesma função que já roda o grep de webapp_waf_regex)
```
```bash
# dentro do loop que já existe em functions/webapp_discovery.sh (linha ~100):
if curl "${curl_options[@]}" "${curl_proxy_args[@]}" -H "User-agent: ${user_agent}" "${url}" 2>/dev/null \
    | grep -qiE "${webapp_waf_regex}"; then
    echo -e "${url}\tWAF detected" >> "${report_dir}/webapp_waf_detected.txt"   # linha nova
else
    echo "${url}"
fi
```
- Dashboard: `"waf_detected": {"file": "webapp_waf_detected.txt", "label": "WAF detected (excluded from active scan)", "hint": "host"}`.
- **Esforço: baixo.** Uma linha extra dentro de um `if` que já existe e já faz
  exatamente essa checagem — hoje o resultado positivo é simplesmente descartado, só
  precisa de um `echo` pra um arquivo novo no lugar onde já é descartado.

### Etapa 2 — infraestrutura: dados que já existem e podem virar sinal melhor

#### 2.1. ~~Esquema do banco: granularidade por achado, não só contagem agregada (pré-requisito de boa parte da Etapa 3)~~ **done — tabela `findings` nova em `collector-results.sql` (CREATE TABLE IF NOT EXISTS, cobre DB novo e existente sem migração extra). `ingest_findings()` em `functions/db_usage.sh` popula uma linha por achado das 4 fontes reais já existentes (nuclei_scan.result, nuclei_web_fuzzing.result, domains_takeover.txt, webapp_saas_misconfig.txt, webapp_graphql_introspection.txt — TODO.md original só previa nuclei+takeover; saas-misconfig/graphql-introspection já existiam por 2.5/2.6/1.1 quando este item foi implementado), com parser bash/awk próprio por fonte espelhando (não compartilhando código com) os parsers Python já existentes em `app.py`. Idempotente por `(domain, run_id, source)` via DELETE antes do INSERT — re-ingerir o mesmo run_id não duplica linha. `first_seen_run_id` carrega o run_id mais antigo entre linhas com o mesmo `(domain, template, url)`, não só repete o run atual — testado de ponta a ponta com dados sintéticos das 4 fontes, confirmando parsing correto, idempotência e o carry-forward do first_seen_run_id entre dois runs.**

Hoje `recon_runs` só guarda contadores (`findings_critical`, `findings_high`,
...). Não existe uma tabela `findings` com uma linha por achado (template,
severidade, url, run_id). Isso bloqueia qualquer filtro histórico tipo "esse
CVE específico apareceu em quais runs/domínios" ou "quando esse finding
crítico apareceu por primeira vez".

```
support/runtime/schema/collector-results.sql     (ALTER, não um .sql novo)
functions/db_usage.sh                            (mesma função, novo bloco de INSERT)
```
Schema — adicionado ao arquivo existente, mesmo estilo das tabelas já lá:
```sql
CREATE TABLE IF NOT EXISTS findings (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    domain        TEXT    NOT NULL COLLATE NOCASE,
    run_id        TEXT    NOT NULL,
    source        TEXT    NOT NULL,   -- 'nuclei_scan.result' | 'domains_takeover.txt' | ...
    template      TEXT,
    severity      TEXT,
    url           TEXT,
    raw           TEXT,
    first_seen_run_id TEXT,
    ingested_at   TEXT NOT NULL DEFAULT (datetime('now')),
    FOREIGN KEY (domain, run_id) REFERENCES recon_runs(domain, run_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_findings_domain   ON findings(domain, severity);
CREATE INDEX IF NOT EXISTS idx_findings_template ON findings(template);
```
`db_usage()` (bash) hoje monta um `recon_runs_stage` via `.import` de um CSV
de uma linha — findings não cabe nesse padrão de "uma linha por run" porque
são N linhas por run. Em vez de reusar o mesmo mecanismo de stage table, é
mais simples (e mais fácil de ler depois) um loop puro de `sqlite3 ...
"INSERT INTO findings (...) VALUES (...)"` por linha de finding, logo depois
do bloco que já faz o `INSERT OR REPLACE` em `recon_runs`:
```bash
# dentro de db_usage(), depois do INSERT em recon_runs:
if [[ -s "${report_dir}/scan/nuclei/nuclei_scan.result" ]]; then
    while IFS= read -r raw_line; do
        # parse_nuclei_line() — função pura nova, mesma regex que
        # app.py's parse_nuclei() já usa, só que em bash/awk para
        # rodar no lado da ingestão. Evita duplicar essa regex seria
        # ideal, mas Python (app.py) e bash (db_usage.sh) não
        # compartilham código hoje — aceitar a duplicação pequena
        # (uma regex) é mais simples que introduzir um passo de
        # subprocess Python dentro do pipeline bash só para isso.
        parse_nuclei_line_and_insert "${domain}" "${run_id}" "nuclei_scan.result" "${raw_line}"
    done < "${report_dir}/scan/nuclei/nuclei_scan.result"
fi
```
- `db_usage()` passa a inserir uma linha por finding (nuclei + takeover, já
  que 0.1/0.2 estão prontos), além de manter os contadores agregados em
  `recon_runs` (não quebra o que já existe).
- Isso é pré-requisito de várias melhorias de dashboard na Etapa 3.
- **Nota de simplicidade**: aceitar que isso duplica a regex de parse do
  nuclei entre `app.py` (Python) e `db_usage.sh` (bash) é uma escolha
  deliberada — introduzir uma dependência cross-language só para não
  repetir uma regex de 1 linha pesaria mais na manutenção do que a
  duplicação em si.
- **Esforço: médio.** Mudança de schema é simples (`CREATE TABLE IF NOT
  EXISTS`), o cuidado é popular isso de forma idempotente, igual ao padrão
  já usado pra `recon_runs` (INSERT OR REPLACE com comparação de conteúdo).

#### 2.2. ~~AS/Netblock enrichment mais explícito no relatório~~ **done — `_llm_infra_summary()` nova em `functions/llm_prompt.sh`, chamada dentro de `build_llm_prompt()` antes do índice de artefatos, zero arquivo novo. `infra_as.txt` real é pipe-separated (`whois.cymru.com -v`), não o 2º campo espaço-separado que o sketch original assumia — a 7ª coluna (AS Name) é o campo útil pro resumo "Hosted on", extraído via `awk -F'|'`. `infra_blocks.txt` é mesmo uma linha de CIDR por linha, como assumido, extraído via `grep -oE` pra tolerar linhas de whois com prefixo variável (`inetnum:` etc.) em vez de assumir sempre bare CIDR.**

`infra.sh` já coleta AS/BGP e netblocks (`infra_as.txt`, `infra_blocks.txt`),
mas isso não aparece resumido em lugar nenhum visível — só como artifact
cru. Zero arquivo novo — só uma função helper em `functions/llm_prompt.sh`:
```bash
_llm_infra_summary(){
    # Lê infra_as.txt/infra_blocks.txt (já existem em disco) e formata
    # um parágrafo de 2-3 linhas. Chamada de dentro de build_llm_prompt(),
    # concatenada no ponto onde o prompt já lista infra.
    [[ -s "${report_dir}/infra_as.txt" ]] || return 0
    echo "Hosted on: $(cut -f2 "${report_dir}/infra_as.txt" | sort -u | paste -sd, -)"
    echo "Netblocks: $(cat "${report_dir}/infra_blocks.txt" | paste -sd, -)"
}
```
- **Esforço: baixo.** É leitura + formatação de arquivos que já existem,
  sem scan novo.

#### 2.3. ~~Nuclei por stack detectada~~ **done — `nuclei_scan_by_stack()` nova em `scans/nuclei.sh`, `support/runtime/patterns/tech-to-nuclei-tag.txt` com 13 mapeamentos reais (WordPress, Joomla, Drupal, Jira, Confluence, GitLab, Jenkins, Grafana, Magento, Tomcat, Kibana, Elasticsearch, phpMyAdmin). O sketch original tinha um bug real: `grep -l` contra um único arquivo assumido (`webapp_tech.txt`) devolve o próprio nome do arquivo, não uma lista de hosts — `webapp_tech()` na prática grava um `.tech` por URL em `webapp_tech_dir`, não um arquivo consolidado. Corrigido recomputando o nome de arquivo de cada URL com a mesma transformação sed que `webapp_tech()` usa, depois grepando o CONTEÚDO desse arquivo específico pela fingerprint — testado com dado sintético confirmando que o match por stack funciona e que uma fingerprint sem match não entra na lista. Chamada nos 3 call sites de `nuclei_scan()` em `domains_recon.sh`.**

O collector já tem `webapp_tech` (detecção de stack via headers/httpx) —
falta usar esse resultado para selecionar automaticamente templates nuclei
por tag/stack (ex.: se detectou WordPress, forçar `-tags wordpress` numa
segunda chamada nuclei; se detectou um CMS específico, idem).

```
support/runtime/patterns/tech-to-nuclei-tag.txt     (mapa simples texto)
scans/nuclei.sh                                      (segunda chamada condicional)
```
```
# tech-to-nuclei-tag.txt — <substring do fingerprint em webapp_tech.txt>|<tag nuclei>
WordPress|wordpress
Joomla|joomla
Drupal|drupal
Jira|jira
Confluence|confluence
GitLab|gitlab
```
```bash
# scans/nuclei.sh — depois da chamada principal de nuclei_scan():
nuclei_scan_by_stack(){
    local target="$1"
    local tech_file="${report_dir}/webapp_tech.txt"
    local fingerprint tag matched_hosts
    [[ -s "${tech_file}" ]] || return 0
    while IFS='|' read -r fingerprint tag; do
        matched_hosts="$(grep -il "${fingerprint}" "${tech_file}" | true)"
        [[ -n "${matched_hosts}" ]] || continue
        echo "${matched_hosts}" | nuclei "${nuclei_options[@]}" -tags "${tag}" >> "${nuclei_scan_file}" 2>>"${log_execution_file}"
    done < "${collector_tech_nuclei_map}"
}
```
- Chamada logo após `nuclei_scan()` nos mesmos 2 pontos de
  `domains_recon.sh` onde ela já é chamada hoje.
- **Esforço: médio.** O nuclei já suporta `-tags`; o trabalho é o
  mapeamento tech-detectada → tag, e decidir que subconjunto de hosts cada
  passada cobre.

#### 2.4. ~~S3 bucket scanner (enumeração por permutação + teste de acesso)~~ **done — `scans/s3_bucket_scan.sh` novo, `s3_bucket_suffixes` em `conf.d/functions.conf` com a mesma lista curta do sketch (6 sufixos). Sourced em `collector`, chamado em `domains_recon.sh` junto de `nmap_scan`/`shodan_scan`. Erro de conexão real (não 404) vai pro `log_source_error()`, nunca stdout. Como o padrão de `ingest_findings()` (item 2.1) já estava pronto pra replicar, achados de bucket público entram nos findings via `parse_s3_bucket_scan()` (mesmo shape de `parse_takeover()`/`parse_saas_misconfig()`) — `public-read`→high, `exists-private`→info — espelhado em `collector-mcp.py`, mais o 5º branch de ingestão em `functions/db_usage.sh` (testado ponta a ponta com DB sintético: insere 2 achados corretamente e não duplica em re-ingestão do mesmo run_id).**

Lacuna real — collector não tem nada equivalente hoje. Dado um domínio/nome
de app, gerar permutações plausíveis de nome de bucket S3
(`<empresa>`, `<empresa>-backup`, `<empresa>-prod`, `<empresa>-assets`,
etc.) e testar acesso público via `aws s3 ls s3://<nome> --no-sign-request`
ou request HTTP direto ao endpoint S3 virtual-hosted.

```
scans/s3_bucket_scan.sh       (arquivo novo, mesmo padrão de scans/nuclei.sh)
```
```bash
#!/bin/bash
#############################################################
# S3 bucket enumeration + public-access check               #
# Exposes: s3_bucket_scan                                   #
#############################################################
s3_bucket_scan(){
    local target="$1"
    local base="${target%%.*}"
    local suffix bucket status
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Probing S3 bucket name permutations... "
    : > "${report_dir}/s3_buckets_found.txt"
    for suffix in "${s3_bucket_suffixes[@]}"; do          # array, conf.d/functions.conf
        bucket="${base}${suffix}"
        status="$(curl -s -o /dev/null -w '%{http_code}' "https://${bucket}.s3.amazonaws.com")"
        case "${status}" in
            200) echo -e "${bucket}\tpublic-read" >> "${report_dir}/s3_buckets_found.txt" ;;
            403) echo -e "${bucket}\texists-private" >> "${report_dir}/s3_buckets_found.txt" ;;
            # 404 = não existe, não registra
        esac
    done
    echo "Done!"
}
```
`conf.d/functions.conf`:
```bash
s3_bucket_suffixes=("" "-backup" "-prod" "-assets" "-dev" "-staging")
```
- Sourced junto dos outros scanners em `collector` (`for scan in ...
  s3_bucket_scan.sh`), chamado em `domains_recon.sh` no mesmo bloco de
  infra (junto de `infra_data`).
- **Esforço: médio-alto.** Cuidado: gerar permutações demais custa tempo e
  pode soar como enumeração agressiva contra a infra da AWS — manter a
  lista de sufixos/prefixos pequena e configurável via
  `conf.d/functions.conf`.

#### 2.5. ~~Misconfiguration mapper para SaaS comuns (fingerprint HTTP)~~ **done — `webapp_exposure_scan()` nova em `functions/webapp_discovery.sh` (versão mínima, escopo estrito pra essa fingerprint — não o 1.1 completo: sem wordlist genérica de exposição, sem GraphQL introspection, sem checks de `.env`/`.git`/Dockerfile; comentário no código documenta isso pra quem implementar 1.1 depois). `support/runtime/patterns/saas-fingerprints.txt` com 14 fingerprints reais (security.txt, Jira, Confluence, Grafana (x2), Kibana, Jenkins (x2), Elasticsearch (x2), Tomcat, phpMyAdmin, `.git/config`, Apache mod_status). Achados com severidade entram nos findings via `parse_saas_misconfig()` (mesmo shape de `parse_takeover()`/`parse_nuclei()`, zero mudança de template), espelhado em `collector-mcp.py`.**

Fingerprints de resposta HTTP pra serviços SaaS mal configurados (workspace
Slack aberto, instância Jira sem auth, etc.) — mesma estrutura de 1.1
(`webapp_exposure_scan`), reaproveitando literalmente a mesma função — só
troca o arquivo de input:
```
support/runtime/patterns/saas-fingerprints.txt     (path|regex-de-resposta|serviço|severidade)
```
```
/.well-known/security.txt|||info
api.slack.com/apps|Open Workspace|Slack|medium
/secure/Dashboard.jspa|Log in - Jira|Jira (unauthenticated)|high
```
- Reusa `webapp_exposure_scan` passando um segundo wordlist de paths + grep
  de assinatura no corpo da resposta (em vez de só checar status 200) —
  mesma função, parametrizada por qual arquivo de definição ela recebe, não
  uma função irmã nova.
- **Esforço: médio-alto.** O scanner em si é simples; o trabalho real é
  curar o fingerprint set (comece pequeno: 10-15 serviços mais comuns,
  cresça depois).

#### 2.6. ~~Scanner AEM (Adobe Experience Manager) — extensão de 2.5, não scanner próprio~~ **done — 3 fingerprints AEM (`/content/dam`, `/crx/de`, `/libs/granite/core/content/login.html`) adicionadas em `saas-fingerprints.txt`, mesmo scanner de 2.5. SSRF via callback do DAM documentado como caveat explícito no header do arquivo, não implementado (não cabe no formato path+regex).**

Produto de nicho (CMS corporativo), mas com superfície de ataque bem
documentada (`/content/dam`, `/crx/de`,
`/libs/granite/core/content/login.html`). Não entra como scanner isolado —
entra como mais um "produto" dentro do item 2.5 (misconfiguration mapper de
SaaS): adicionar as assinaturas AEM (paths + regex de resposta) em
`support/runtime/patterns/saas-fingerprints.txt`, no mesmo formato
`path|regex|serviço|severidade` que 2.5 já propõe.

Nota: o SSRF via callback do DAM (`.dam` callback) não cabe nesse formato
simples de path+regex — fica registrado aqui só como caveat, não como
feature própria.

**Esforço: baixo**, condicionado a 2.5 já existir (reaproveita a função, só
adiciona linhas de fingerprint).

#### 2.7. ~~Rotular provider de nuvem a partir do ASN/CNAME já coletado~~ **done — `infra_cloud_provider_label()` nova em `functions/infra.sh`, chamada logo depois de `infra_data()` em `functions/domains_recon.sh`. `infra_as.txt` confirmado pipe-separated (`whois.cymru.com -v`, campo 7 = AS Name, mesmo formato que `_llm_infra_summary()` do item 2.2 já documenta) — reaproveita exatamente os mesmos 6 substrings (Google/Microsoft/Azure/AWS/Amazon/Cloudflare) que `infra_data()`'s próprio sweep de netblock já usa pra EXCLUIR IP de cloud provider do whois de bloco, agora como mapa de label em vez de filtro de exclusão. `support/runtime/patterns/asn-to-provider.txt` com 12 providers reais (os 6 do item + Akamai/Fastly/OVH/Oracle Cloud/Vultr/Linode). Saída `<ip>\t<as_name>\t<provider>` em `infra_cloud_providers.txt` (não o dump da linha raw do whois — formato mais consistente com os outros arquivos TAB do projeto), dashboard `cloud_providers` em `ARTIFACT_KINDS`/`collector-mcp.py`. Zero rede, zero scan novo — `index(toupper(...))` em awk em vez de regex, pra não quebrar se um provider tiver caractere especial no nome.**

`sources/asn-sweep.sh` já coleta ASN por IP, mas não classifica isso em "AWS",
"Cloudflare", "Azure", etc. — fica como número de ASN cru, exigindo lookup manual do
operador.

```
support/runtime/patterns/asn-to-provider.txt     (mapa simples: <substring do nome do ASN>|<provider>)
functions/infra.sh                                (função nova, consome infra_as.txt já existente)
```
```
# asn-to-provider.txt
AMAZON|AWS
CLOUDFLARENET|Cloudflare
MICROSOFT-CORP|Azure
GOOGLE|GCP
DIGITALOCEAN|DigitalOcean
HEROKU|Heroku
```
```bash
infra_cloud_provider_label(){
    local as_file="${report_dir}/infra_as.txt"     # já existe, coletado por infra_as()
    [[ -s "${as_file}" ]] || return 0
    : > "${report_dir}/infra_cloud_providers.txt"
    while IFS='|' read -r fragment provider; do
        [[ -z "${fragment}" || "${fragment}" =~ ^[[:space:]]*# ]] && continue
        grep -i "${fragment}" "${as_file}" | while IFS= read -r line; do
            echo -e "${line}\t${provider}" >> "${report_dir}/infra_cloud_providers.txt"
        done
    done < "${collector_asn_provider_map}"
}
```
- Chamada em `domains_recon.sh`, logo depois de `infra_as` já rodar — zero scan novo,
  é só rotulagem de dado que já existe em disco.
- Dashboard: `"cloud_providers": {"file": "infra_cloud_providers.txt", "label": "Cloud provider by ASN", "hint": "raw"}`.
- **Esforço: baixo.** Mesmo espírito do item 2.2 (AS/Netblock enrichment) — leitura +
  formatação de arquivo que já existe, sem scan novo. A curadoria do mapa
  ASN→provider é o único trabalho real, e pode começar pequeno (5-10 providers mais
  comuns).

#### 2.8. ~~Enriquecimento de CVE via NVD API (dado determinístico, sem IA embutida)~~ **done — `nuclei_cve_enrich()` (`scans/nuclei.sh`) extrai IDs `CVE-YYYY-NNNNN` únicos de `nuclei_scan_file`/`nuclei_web_fuzzing_file` (dedup via `sort -u` antes de consultar), consulta a NVD pública (testado contra a API real com `CVE-2021-44228` — CVSS `10.0` e descrição extraídos corretamente), grava `nuclei_cve_enrichment.txt`. Corrigido um bug real no sketch original: `"${nvd_api_key:+0.6}${nvd_api_key:-6}"` com a key setada produz `"0.6<valor-da-key>"` (lixo), não `"0.6"` — `${var:-default}` só substitui quando a variável está vazia, não quando setada; trocado por um `if` simples. Chamada nos 3 call sites reais de `nuclei_scan_by_stack()` em `domains_recon.sh`. Dashboard: entrada `cve_enrichment` em `ARTIFACT_KINDS`/`collector-mcp.py`.**

O God's Eye faz correlação de CVE via function-calling contra a NVD dentro
da sua camada de IA local (Ollama) — mas o valor real (CVSS/descrição por
CVE) não depende de LLM nenhum, é só consulta a uma API pública. `template`
nos resultados de `nuclei_scan.result`/`nuclei_web_fuzzing.result` já
carrega o ID do template nuclei entre `[...]` (ver `_NUCLEI_RE` em
`app.py`), e boa parte dos templates de CVE do nuclei usa o próprio ID do
CVE como nome de template (`CVE-YYYY-NNNNN`). Extrair esses IDs e
consultar a NVD (`https://services.nvd.nist.gov/rest/json/cves/2.0`, API
pública, sem key — key opcional só aumenta o rate limit de 5 req/30s pra
50 req/30s) dá o mesmo enriquecimento que o God's Eye entrega, sem
nenhuma dependência de modelo/runtime nova.

```
scans/nuclei.sh                                   (função nova, mesmo arquivo de nuclei_scan/nuclei_scan_by_stack)
conf.d/functions.conf                             (nvd_api_key opcional, cap de rate limit)
```
```bash
nuclei_cve_enrich(){
    local result_files=("${nuclei_scan_file}" "${report_dir}/scan/nuclei/nuclei_web_fuzzing.result")
    local cve_ids cve_id response cvss desc
    local -a nvd_auth=()
    [[ -n "${nvd_api_key}" ]] && nvd_auth=(-H "apiKey: ${nvd_api_key}")
    echo -ne "${yellow}$(date +"%d/%m/%Y %H:%M")${reset} ${red}>>${reset} Enriching CVE findings via NVD... "
    : > "${report_dir}/nuclei_cve_enrichment.txt"
    cve_ids="$(grep -ohE '^\[CVE-[0-9]{4}-[0-9]+\]' "${result_files[@]}" 2>/dev/null \
        | tr -d '[]' | sort -u)"
    [[ -z "${cve_ids}" ]] && { echo "Done! (no CVE-tagged findings)"; return 0; }
    while IFS= read -r cve_id; do
        [[ -z "${cve_id}" ]] && continue
        echo "curl ${nvd_auth[*]} \"https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=${cve_id}\"" >> "${log_execution_file}"
        response="$(curl "${curl_options[@]}" "${nvd_auth[@]}" \
            "https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=${cve_id}" 2>>"${log_execution_file}")"
        cvss="$(echo "${response}" | jq -r '.vulnerabilities[0].cve.metrics.cvssMetricV31[0].cvssData.baseScore // .vulnerabilities[0].cve.metrics.cvssMetricV2[0].cvssData.baseScore // "n/a"' 2>/dev/null)"
        desc="$(echo "${response}" | jq -r '.vulnerabilities[0].cve.descriptions[0].value // "n/a"' 2>/dev/null | tr '\t\n' '  ')"
        if [[ "${cvss}" != "n/a" || "${desc}" != "n/a" ]]; then
            echo -e "${cve_id}\t${cvss}\t${desc:0:200}" >> "${report_dir}/nuclei_cve_enrichment.txt"
        else
            log_source_error "nuclei_cve_enrich" "no NVD data for ${cve_id}"
        fi
        # Sem key: 5 req/30s (6s de intervalo) — com key: 50 req/30s (0.6s).
        sleep "${nvd_api_key:+0.6}${nvd_api_key:-6}"
    done <<< "${cve_ids}"
    echo "Done! → ${report_dir}/nuclei_cve_enrichment.txt"
}
```
- Chamada logo depois de `nuclei_scan_by_stack()` nos 3 call sites onde
  `nuclei_scan()` já roda — reaproveita os mesmos 2 arquivos de resultado,
  nenhuma chamada de rede duplicada por CVE (dedup via `sort -u` antes do
  loop).
- Dashboard: `"cve_enrichment": {"file": "nuclei_cve_enrichment.txt", "label": "CVE details (NVD)", "hint": "comment"}`.
- Sem CVE encontrado é resultado normal (maioria dos templates nuclei não
  é CVE-named), não é erro; falha real de consulta à NVD (timeout, 404,
  rate-limit) vai por `log_source_error()`.
- **Esforço: médio.** A extração de ID é trivial; o cuidado real é o rate
  limit da NVD sem key (5 req/30s é restritivo pra um alvo com muitos
  CVEs distintos) — por isso o `sleep` condicional e a key opcional via
  `conf.d/functions.conf`.

### Etapa 3 — dashboard: do incremental ao estrutural

#### 3.1. ~~Página de findings consolidada por achado histórico (ROTA NOVA, depende de 2.1)~~ **done — `/findings` nova em `app.py`, lendo direto a tabela `findings` (2.1) em vez de reabrir arquivo de report_dir — por isso insulado do trabalho concorrente em `s3_bucket_scan.sh`/`parse_s3_bucket_scan` (fonte nova de finding aparece automaticamente, zero mudança de rota). Filtro por severidade/domínio/`source` (coluna já existia na tabela, adicionado além do que o sketch original previa) + busca livre por template/url. Chip row de contagem por severidade calculado sobre o mesmo filtro base (domínio/source/q), sem reaplicar severidade, pra não mentir pro operador quando ele troca o filtro de severidade. `findings_global.html` é fork de `findings.html` sem o header "run X de domain Y", com coluna extra de domínio/run linkando de volta pro findings per-run. Link "Findings" adicionado à nav em `base.html`. Testado de ponta a ponta contra DB sintético via Flask test client: filtro de severidade/domínio/source/texto confirmados funcionando corretamente, não só sintaxe.**

Com a tabela `findings` da Etapa 2.1, criar `/findings` (sem domain/run_id
na rota) — visão cross-target: "todos os achados críticos/high de todos os
domínios, mais recentes primeiro", com filtro por severidade/domínio/fonte.
Hoje só existe findings por run isolado (`/targets/<domain>/<run_id>/findings`).

```python
# app.py — nova rota, mas reaproveita a MESMA query shape de findings() hoje,
# só sem o filtro domain+run_id. Depende de 2.1 (tabela findings) existir —
# sem isso teria que reabrir todo arquivo de report_dir de todo run, lento.
@app.route("/findings")
def findings_global():
    sev_filter = set(s.lower() for s in request.args.getlist("severity") if s)
    domain_filter = request.args.get("domain", "").strip()
    where = []
    params = []
    if sev_filter:
        where.append(f"severity IN ({','.join('?' * len(sev_filter))})")
        params.extend(sev_filter)
    if domain_filter:
        where.append("domain LIKE ? COLLATE NOCASE")
        params.append(f"%{domain_filter}%")
    where_sql = ("WHERE " + " AND ".join(where)) if where else ""
    rows = query(f"SELECT * FROM findings {where_sql} ORDER BY ingested_at DESC LIMIT 200", tuple(params))
    return render_template("findings_global.html", findings=rows, sev_filter=sev_filter, domain=domain_filter)
```
- `findings_global.html` — cópia estrutural de `findings.html` sem a seção
  de header "run X de domain Y" (não um template do zero, um fork pequeno
  do existente).
- **Esforço: baixo**, depois que 2.1 existe — é basicamente a mesma
  query/template de `findings()`, só sem o filtro de domain+run_id fixo.

#### 3.2. ~~Gráfico de tendência cross-target na home~~ **done — `index()` ganhou uma query `SUM(...) GROUP BY run_date` sobre `recon_runs` (todos os domínios, não um só), mesmo dict `chart` que `target_detail()` já monta pra `target.html`. `index.html` ganhou `<canvas id="global-trend">` + bloco `<script>` idêntico ao de `target.html` (mesmo guard de `typeof Chart === 'undefined'` pra CDN indisponível), só trocando a fonte dos dados. Testado via Flask test client contra DB sintético com 2 domínios/run_dates diferentes — `/` renderiza o canvas corretamente.**

`index.html` já tem KPIs agregados (soma de todos os targets) e
`target.html` já tem gráfico de tendência por domínio único (Chart.js, já
carregado). Falta o gráfico equivalente agregando todos os domínios na home
— "total de findings críticos ao longo do tempo, todos os alvos somados por
data de run".

Zero rota nova — `index()` já existente ganha mais uma query, `index.html`
ganha mais um `<canvas>` + bloco `<script>` Chart.js (copiado do que
`target.html` já tem, trocando a query de "um domínio" por "SUM agrupado por
run_date"):
```python
# dentro de index(), ao lado do cálculo de totals/rows já existente:
trend_rows = query("""
    SELECT run_date,
           SUM(findings_critical) AS findings_critical,
           SUM(findings_high)     AS findings_high
    FROM recon_runs GROUP BY run_date ORDER BY run_date
""")
```
- Reusa exatamente a mesma infraestrutura de `chart` dict que
  `target_detail()` já monta, só trocando a query de "runs de um domínio"
  para "soma por `run_date` de todos os domínios".
- **Esforço: baixo.** Front-end já existe (Chart.js carregado em
  `base.html`), é só nova query + novo bloco no template.

#### 3.3. ~~Exportar relatório em HTML standalone por run~~ **done — `/targets/<domain>/<run_id>/export` (`app.py`) reaproveita `_collect_findings_for_run()` (helper extraído da lógica que `findings()` já montava, sem re-query) + a mesma leitura de `domains_alive.txt` via `ARTIFACT_KINDS`. `export_standalone.html` é um template novo (não um fork literal de `target.html`/`findings.html`) com CSS inline, zero `<script>`/CDN/`hx-*` — abre offline. Download via `Content-Disposition: attachment`.**

Hoje o único jeito de levar um resultado para fora do dashboard é copiar
`llm-prompt.txt`/`collector-report-<target>.json` manualmente. Adicionar uma
rota `/targets/<domain>/<run_id>/export` que gera um HTML standalone (sem
dependência de servidor rodando) com o resumo do run — KPIs, findings, lista
de subdomínios — pronto pra anexar num relatório de pentest.

```python
# app.py
@app.route("/targets/<domain>/<run_id>/export")
def export_run(domain: str, run_id: str):
    run = _get_run_or_404(domain, run_id)
    # reaproveita os MESMOS dicts que target_detail()/findings() já montam —
    # não uma nova leitura de dados, só um template de saída diferente.
    html = render_template("export_standalone.html", run=run, findings=..., subdomains=...)
    return Response(html, mimetype="text/html",
                     headers={"Content-Disposition": f"attachment; filename={domain}-{run_id}.html"})
```
- `export_standalone.html` — mesmo conteúdo de `target.html` +
  `findings.html` combinados, mas com CSS inline (`<style>` no próprio
  arquivo, sem `<script src="tailwindcdn">`) e sem nenhum atributo `hx-*` —
  é a única diferença estrutural: mesmos dados, apresentação sem
  dependência de rede/JS externo.
- **Esforço: médio.** Trabalho é majoritariamente de template (versão
  "imprimível" dos templates existentes), não lógica nova de dados.

#### 3.4. ~~Busca global (subdomínio, URL, secret, IP) cross-target (ROTA NOVA)~~ **done — `/search` (`app.py`), versão grep on-demand (FTS5 deliberadamente não implementado, igual ao texto original pede). Busca só no `latest_run` de cada domínio (não todo histórico), cap de 200 resultados, guarda de `len(q) >= 3` pra evitar varredura completa com query de 1-2 char. Reusa `safe_report_path()` real (guard de path traversal já existente) pra abrir cada `*.txt`. Template `search.html` novo, linkado na nav de `base.html`.**

Hoje toda busca é escopada a um artifact kind de um run específico (`?q=`
em `/targets/<domain>/<run_id>/<kind>`). Não existe um jeito de perguntar
"em qual target/run esse IP ou esse subdomínio apareceu" sem abrir run por
run manualmente.

Versão simples (grep on-demand), sem schema novo:
```python
@app.route("/search")
def search():
    q = request.args.get("q", "").strip()
    if not q:
        return render_template("search.html", results=[], q=q)
    results = []
    for run in query("SELECT domain, run_id, report_dir FROM latest_run"):
        base = safe_report_path(run["report_dir"])
        for txt_file in base.glob("*.txt"):
            for line_no, line in enumerate(txt_file.read_text(errors="replace").splitlines(), 1):
                if q.lower() in line.lower():
                    results.append({"domain": run["domain"], "run_id": run["run_id"],
                                     "file": txt_file.name, "line_no": line_no, "line": line})
    return render_template("search.html", results=results[:200], q=q)
```
- Opção robusta (só se a versão grep começar a doer em runtime — não
  implementar antes de precisar): usar o FTS5 que o schema já habilita via
  `PRAGMA` (`support/runtime/schema/collector-results.sql` já comenta "FTS5
  already shipped") mas nunca usa — criar uma tabela virtual FTS5 populada
  a partir dos artifacts de texto na ingestão, mesmo padrão de "um INSERT
  por linha relevante" de 2.1.
- **Esforço: médio (grep on-demand) a alto (FTS5 indexado).** Comece pela
  versão grep on-demand; só migre pra FTS5 se a base de runs crescer o
  bastante pra doer.

#### 3.5. ~~Monitoramento contínuo nativo (daemon), não só diff por execução agendada (item mais caro — único que toca o script `collector` principal)~~ **done — implementado SEM o `eval` que esse mesmo item já apontava como a parte mais arriscada: em vez de persistir `collector_command_line` (`"$0 $*"` cru, que poderia conter `-ru`/`-mu`/`--watch` da invocação original e re-disparar um serviço já rodando se re-`eval`ado depois), `functions/menu.sh` monta `recon_replay_args` por invocação — whitelist explícita, com reconhecimento de aridade por flag, só do que é recon-shaping (exclui seleção de target E todo flag de lifecycle/meta: `-ru`/`-mu`/`-sd`/`-dr`/`-w`). `functions/db_usage.sh` persiste esse array em `targets.last_recon_args` (uma linha por arg, não um byte de controle ASCII — 0x1E/0x1F pareciam a escolha óbvia mas o CLI do sqlite3 re-escapa qualquer byte abaixo de 0x20 fora tab/newline como `^X` literal na saída de `SELECT`, corrompendo silenciosamente o valor; newline sobrevive intacto, confirmado empiricamente), atualizado via `UPDATE` em todo run, não só no primeiro. `_collector_watch_cycle()` (`collector`) lê de volta via `mapfile`, um `SELECT` por target pra não ambiguar a fronteira entre linhas/args (os dois níveis usam newline), e invoca `"${collector_path}/collector" -d "${domain}" "${args[@]}"` como argv real de subprocesso — nunca `eval`/`sh -c`. `_collector_watch_loop_start()` só entra na branch `-ru` sozinho (sem target) já que `-ru` sozinho hoje faz `exec` pra gunicorn (nunca retorna) — por isso a branch "both services alone" (antes só `-ru`+`-mu`) passou a aceitar `-ru`+`-w` também, startando o dashboard em modo background em vez de foreground quando `--watch` está presente. Roda como job filho backgrounded, sem pidfile próprio — o sweep genérico de `cleanup_global()` já SIGTERM todo filho direto de `$$` em qualquer saída. Reaproveita o mesmo `collector_acquire_lock()`/`flock` por target (o subprocesso passa pelo dispatch normal) e o mesmo `diff_artifacts`/`notify` que todo recon já dispara — zero lógica nova pra isso. Validação testada ponta a ponta contra SQLite descartável real (join→store→extract→round-trip), não só sintaxe.**

Hoje `diff_artifacts` + `notify` já avisam sobre mudança — mas só quando
alguém (cron/systemd externo) decide rodar o collector de novo. Um modo
`--watch` que, dentro do próprio container de `--report-up`, dispara reconas
periódicas (intervalo configurável) para os domínios já conhecidos em
`targets`, sem precisar que o operador reinvoque `collector-docker` a cada
ciclo.

Pré-requisito: persistir a linha de comando usada por target.
```sql
-- ALTER TABLE targets ADD COLUMN last_command TEXT;
```
```bash
# functions/db_usage.sh, no bloco que já faz INSERT OR IGNORE INTO targets:
sqlite3 "${db}" "UPDATE targets SET last_command = '${collector_command_line//\'/\'\'}' WHERE domain = '${target_safe}';"
```
Loop de watch — função nova, irmã de `_collector_hold_for_dashboard` (mesmo
arquivo, `collector`), só roda se um novo flag `--watch` (com intervalo via
`conf.d/operation.conf`, `watch_interval_hours`) for passado junto de
`--report-up`:
```bash
_collector_watch_loop(){
    [[ "${watch_check:-}" == "yes" ]] || return 0
    local interval_seconds=$(( ${watch_interval_hours:-24} * 3600 ))
    while kill -0 "$(cat "$(web_report_pidfile)")" 2>/dev/null; do
        sleep "${interval_seconds}" &
        wait $!                      # mesmo padrão de polling interruptível já usado em _collector_hold_for_dashboard
        sqlite3 "${collector_db}" "SELECT domain, last_command FROM targets" | while IFS='|' read -r d cmd; do
            eval "${cmd}"             # re-executa exatamente a invocação original
        done
    done
}
```
- Não é só "rodar de novo" — precisa lidar com lock por target, overlap
  entre ciclos, e not spamming notify a cada ciclo sem mudança real (o que
  `diff_artifacts` já resolve, então reaproveita).
- **Nota de simplicidade**: `eval` sobre uma string de comando persistida é
  a parte mais arriscada deste item — funciona porque
  `collector_command_line` já é só os argumentos do próprio `collector`,
  nunca input de rede, mas é o único ponto de todo este plano onde uma
  leitura mais cuidadosa (ou um parser de args em vez de `eval`) vale o
  esforço extra antes de implementar de verdade.
- **Esforço: alto.**

### Etapa 4 — attack surface management / asset inventory

Hoje não existe em lugar nenhum do projeto o conceito de um "asset" com
identidade persistente entre runs (confirmado via grep por "attack
surface"/"asset inventory"/"ASM" — zero hits). A tabela `targets` é uma
linha por domínio raiz; `recon_runs` é puro contador agregado por run; os
artefatos (`domains_alive.txt`, `infra_ipv4.txt`, `webapp_consolidated.txt`)
são snapshots por run, sem noção de "desde quando esse host existe" ou "ele
ainda está vivo". A lacuna real não é descoberta — o collector já descobre
hosts/IPs/webapps/serviços — é identidade persistente cross-run sobre o que
já é descoberto. Mesmo espírito dos itens 2.1 e 3.1: mais uma visão sobre
dado que o collector já coleta, não uma plataforma nova, consistente com a
declaração de fora-de-escopo no topo deste backlog.

#### 4.1. ~~Tabela `assets`: identidade cross-run + lifecycle (depende de 2.1)~~ **done — tabela `assets` (`support/runtime/schema/collector-results.sql`) + `ingest_assets()`/`_asset_upsert()` em `functions/db_usage.sh`, chamada ao lado de `ingest_findings()`. Sem coluna status: `UPSERT` seta `last_seen_run_id` em conflito mas nunca toca `first_seen_run_id` (omitido do `SET`, SQLite mantém o valor existente) — mesmo princípio first-seen-vs-last-touched de `findings.first_seen_run_id` (2.1), só que como UPSERT único em vez de SELECT-then-INSERT, já que `assets` tem `UNIQUE(domain, asset_type, value)` pra upsertar contra. Verificado ponta a ponta contra SQLite descartável em 2 runs simulados: `first_seen_run_id` fica fixo enquanto `last_seen_run_id` avança, e um asset ausente num run posterior permanece na tabela (status deriva pra "stale" em query, nunca é deletado).**

Schema novo em `support/runtime/schema/collector-results.sql` (ALTER do
arquivo existente, não um `.sql` novo), mesmo estilo das tabelas já lá
(inclusive da VIEW `latest_run` já existente):

```sql
CREATE TABLE IF NOT EXISTS assets (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    domain          TEXT NOT NULL COLLATE NOCASE,
    asset_type      TEXT NOT NULL,   -- 'subdomain' | 'ip' | 'webapp'
    value           TEXT NOT NULL,   -- host/ip/url
    first_seen_run_id TEXT NOT NULL,
    last_seen_run_id  TEXT NOT NULL,
    UNIQUE(domain, asset_type, value),
    FOREIGN KEY (domain) REFERENCES targets(domain) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_assets_domain ON assets(domain, asset_type);
```

Sem coluna `status` armazenada — "ativo" vs "obsoleto" é derivado em tempo de
query comparando `last_seen_run_id` com o run mais recente do domínio, mesmo
espírito da VIEW `latest_run` já existente, evitando mais um caminho de
UPDATE além do que `db_usage()` já faz.

Populada em `functions/db_usage.sh` (mesmo estilo idempotente já usado contra
`recon_runs` — `INSERT OR REPLACE`), logo depois do insert existente em
`recon_runs`: um loop simples de `INSERT INTO assets (...) VALUES (...) ON
CONFLICT(domain, asset_type, value) DO UPDATE SET last_seen_run_id =
excluded.last_seen_run_id` por linha de `domains_alive.txt` /
`infra_ipv4.txt` / `webapp_consolidated.txt` do run atual.

**Esforço: médio** — schema é simples, o cuidado real é a população
idempotente, igual ao padrão já usado para `recon_runs`.

#### 4.2. ~~Rota `/assets` (cross-target, rota Flask nova — mesma classe de exceção de 3.1/3.4)~~ **done — `/assets` em `app.py`, mesmo padrão de filtro via `request.args` que `findings_global()` (3.1) já usa (domain/q nos chip-row counts + asset_type/status só no listing principal). Status ("active"/"stale") é coluna computada por `CASE` comparando `last_seen_run_id` com `latest_run` do domínio, nunca armazenado. Template `assets_global.html` é fork pequeno de `findings_global.html`. Link "Assets" adicionado à nav em `base.html`. Sem espelho em `collector-mcp.py` — mesmo precedente de `findings_global()`/3.1, que também não tem equivalente MCP cross-target (só `get_findings()` por-run). Testado ponta a ponta via Flask test client contra DB sintético: filtro por status/asset_type/domain/q confirmados, incluindo combinação de múltiplos filtros.**

#### 4.3. ~~Exposure score por asset (depende de 2.1 E 4.1)~~ **done — coluna `exposure_score` na mesma rota `/assets` (subquery correlacionada contando `findings` por `domain` + `url LIKE '%'||value||'%'`, já que `findings.url` é URL completa ou host nu dependendo da fonte, e `assets.value` é host/IP nu para subdomain/ip mas URL completa para webapp — `LIKE` é o que alinha os dois formatos, igualdade exata erraria o caso webapp). Pura visão adicional sobre 2.1+4.1, zero scanner novo. Ordenação por exposure_score desc. Testado via Flask test client: asset com 2 findings reais aparece com link de volta pra `/findings?q=<value>`.**

**Dependências e ordem**: 4.1 não depende de nada novo (só do schema e dos
artefatos que já existem hoje); 4.2 depende de 4.1; 4.3 depende de 4.1 E 2.1.
Ordem sugerida: 2.1 → 4.1 → 4.2 → 4.3.

### Resumo: arquivos novos vs. arquivos só editados

| Tipo | Itens |
|---|---|
| **Zero arquivo novo** (só edita existente) | 0.1, 0.2, 2.2, 3.1*, 3.2, 3.3, 3.4*, 4.2*, 4.3 |
| **1 arquivo de dados novo** (pattern/wordlist/mapa, sem lógica) | 0.5.2, 0.5.6 (mapa), 1.1 (wordlist), 1.4 (wordlist), 2.3 (mapa), 2.5 (fingerprints), 2.6 (fingerprints) |
| **1 script novo, função pura sem estado** | 0.5.1, 1.2 |
| **1 função nova num `.sh` existente** | 0.3, 0.5.3, 0.5.5, 0.5.6, 1.1, 1.3, 1.5**, 1.6, 1.7, 1.8, 2.2 |
| **1 arquivo `.sh` novo** (scanner standalone) | 2.4** |
| **Schema + função de ingestão** | 2.1, 4.1 |
| **Toca o script `collector` principal** | 3.5 (único) |

\* 3.1, 3.4 e 4.2 precisam de rota Flask nova — são os únicos três itens de
todo o plano onde "mais uma entrada em `ARTIFACT_KINDS`" não é suficiente,
porque o dado é cross-target, não por-run.

\*\* 1.5 e 2.4 são os únicos dois itens de todo o plano que exigem binário
novo na imagem Docker (dalfox/sqlmap para 1.5) — ver
`functions/check_binaries.sh` pro ponto certo de adicionar.

A leitura dessa tabela é o argumento prático de ordem: comece pela primeira
linha (zero risco de arquitetura, só lógica local) antes de qualquer coisa
que precise de arquivo novo — e só chegue em 2.1/3.5 depois do resto, porque
são os dois únicos itens que tocam, respectivamente, o schema do banco e o
script principal.

Cada etapa é independente das outras dentro do mesmo número (ex.: 1.1 não
depende de 1.2), mas a Etapa 3 depende em parte da 2.1 (schema de findings)
e a 0.1/0.2 são pré-requisito direto da 2.1 (mais fontes de achado pra
popular a tabela nova). A Etapa 0.5 (regex) é independente de tudo o resto —
só precisa que `scan_js_secrets`/`scan_js_params` já existam, o que já é o
caso hoje. A Etapa 4 depende da 2.1 (4.1 e 4.3) e é o estágio natural depois
da Etapa 3. Ordem sugerida de ataque: **0.5.1 → 2.1 → (qualquer coisa da
Etapa 0.5, 1 e 2 em paralelo) → 3.1/3.2 → o resto da Etapa 3 conforme a
necessidade real aparecer → Etapa 4 (4.1→4.2→4.3) depois da 3**.
