# Plano de implementação — expansão de recall do hdc (outras possibilidades)

O `hdc v2` (`sources/hdc.sh`) já roda em todo recon, sem flag, e tem os **3 caminhos** combinados: adapters pagos/histórico (WhoisXMLAPI reverse whois `historic` + paginação, Shodan, Censys, FOFA, BuiltWith, SecurityTrails), importação de dataset/zone local (`hdc_zone_files`) e probe de registro para candidatos sem A (`hdc_probe_unresolved`). No benchmark `c6bank.com` (27/12/2026) isso deu **71 accepted + 8 review = 79 domínios**, contra `domaincount: 319` do CNPJ `31.872.495/0001-72` no Registro.br (contador, não lista — ver [`domain-correlation-pt-br.md`](domain-correlation-pt-br.md) §6).

Este plano cobre as **outras fontes** para atacar a distância que resta: domínios que não resolvem, não estão em CT, não linkam entre si e não aparecem nas permutações de marca. O princípio continua o mesmo do hdc v2: **fonte nova = função `hdc_pivot_*` em `sources/hdc.sh` + sinal/score em `conf.d/functions.conf` + teste offline em `tests/test_hdc.sh`**, sem flag nova, sem tabela nova; tudo cai em `correlated_domains` (accepted/review/candidates) com `signals`/`evidence`.

## 1. Possibilidades e prioridade

| # | Fonte/pivô | Como funciona | Custo/chave | Ganho esperado | Risco |
|---|---|---|---|---|---|
| 1 | ID de analytics/tags | Buscar `GTM-WPNQXBF`, `UA-*`/`G-*`, `pub-*` (AdSense), `AW-*` (meta `pixel:`/`verify`) já extraídos de seed/domínios-irmãos em PublicWWW/SpyOnWeb/BuiltWith relationships | source `publicwww.sh`/chave em `apis-recon.conf` (verificar se a chave está configurada); SpyOnWeb scraping; BuiltWith pago | Médio-alto: sites de produto/defensivos usam o mesmo container GTM ou GA do grupo | IDs compartilhados por agência/terceiro; exigir 2º sinal ou revisão |
| 2 | App stores (Play/Apple) | Localizar apps do C6 por developer/package, extrair URLs de privacidade/site/descrição e “outros apps do desenvolvedor” | Keyless (JS/HTML), throttle | Médio: produto lançado fora do domínio principal aparece na ficha do app | Scraping sensível a layout/ToS; cachear e limitar |
| 3 | GitHub / código público | Org `C6Bank`/repos + code search por domínio, arquivos de config/CI, READMEs; reusar `sources/github.sh` como base | API GitHub (token/rate limit); keyless com baixo volume | Médio: configs internas citam domínios de produto (já apareceu `gondor.infra` em página do `c6globalinvest`) | Muito ruído (forks, libs, exemplos); só contar domínio citado com marca/família ou validação RDAP/DNS |
| 4 | ASN / inetnum / PTR | Registro.br informa `inetcount: 1` para `BANCO C6 S/A`; obter bloco via RDAP/WHOIS LACNIC+Registro.br e varrer PTR/reverse DNS, Shodan/FOFA/Censys `net:` | Keyless para WHOIS/PTR + consultas pagas limitadas | Baixo-médio: C6 é Cloudflare/Akamai, mas bloco próprio pode ter API/VPN/serviços | Range grande/ruidoso; cap baixo, só PTR com marca/tenant conhecido |
| 5 | Crawl recursivo de sites de produto + JS + Wayback | Expandir `link_pivot` para homepages de accepted/linked (profundidade 1), extrair hosts de bundles JS, `robots.txt`/sitemap e links antigos via Wayback CDX | Keyless; reutilizar `katana`/`spider`/`waybackurls`/`gau`/`robots-sitemap` | Baixo: teste nas homepages de produto voltou aos mesmos roots (`c6bank.com.br`, `c6beneficios`, `c6globalinvest`, `c6consig`, `c6imobiliario`, `premioc6`) | Pouco retorno; limitar nº de páginas/hosts e tempo |
| 6 | Certificados OV/EV por organização | Já coberto pelos adapters Censys/FOFA/Shodan/Netlas (`cert O`/`org`) | Chaves pagas (algumas ausentes) | Baixo para C6: CDN/DV (Let's Encrypt/Cloudflare) sem `O` | Zero se DV; manter como sinal auxiliar |
| 7 | Reverse whois/histórico pago + bases | Adicionar Whoxy, WhoisDS, DomainTools Iris e WHOIS history; usar WhoIsXMLAPI `historic` já implementado; dataset `.br` com owner (comercial) via `hdc_zone_files` | Pago/licença; chaves em `conf.d/apis-recon.conf` | Alto — é a única via para os ~319 `.br` e gTLDs redigidos/históricos | Custo; dados de terceiros e LGPD/uso; adapter deve reportar status (`auth_error`/`credit_error`/`disabled`) |
| 8 | Dorks em busca (Bing/DDG) | Buscar ID de analytics/legal entity entre aspas, nomes de produtos, `-site:` do alvo | Keyless scraping ou API Bing existente (`sources/bing.sh`) | Baixo-médio: acha site de produto/parceiro indexado | Bloqueio/captcha; ruído; usar como candidato/review |
| 9 | Listas/zone públicas e abertas | Tranco/Crux/Common Crawl/URL lists e CZDS (gTLDs) alimentando `hdc_zone_files`; nunca versionar a lista | Grátis (CZDS exige aprovação) | Médio para gTLDs; baixo para `.br` (sem owner) | Volume; filtro por token/owner antes de candidatar |

Não estão na lista, por já estarem cobertos (ou não valerem a pena): DNS/TXT cluster (SPF/DMARC/DKIM/NS/MX), RDAP/WHOIS por domínio, CT `crt.sh`, favicon/HTML fingerprint, permutações e ViewDNS por titular/email. Brute force cego nos 6M+ nomes `.br` via WHOIS/RDAP fica fora: rate limit, política do Registro.br e custo sem retorno garantido.

## 2. Fases de implementação

### Fase 5 — pivôs keyless/baratos sobre o que o hdc já coleta

Objetivo: transformar identificadores já extraídos (`analytics_ids`, links, tokens meta) e fontes públicas em candidatos com proveniência.

- **`hdc_pivot_analytics`**: consultar cada ID de `HDC_ANALYTICS` (GTM/GA/AdSense/AW) e `tokens` de verificação; PublicWWW quando houver chave (reusar formatação `websites/<query>/?export=csv&k=`), SpyOnWeb scraping como fallback; extrair domínios da resposta; sinal `analytics_id` (peso proposto 70, review por padrão) com evidência `id=GTM-...;source=publicwww`. Cache por ID em `${HDC_WORK}`; respeitar cap `hdc_analytics_max_queries`.
- **`hdc_pivot_appstores`**: buscar apps por nome/developer do alvo (Play Store HTML + Apple Search API `itunes.apple.com/search` ou lookup); extrair URLs/domínios das fichas e links de privacidade; sinal `app_store_link` (60) com `app=<package/name>`; limite `hdc_appstore_max_apps`.
- **`hdc_pivot_github`**: buscar org/repos pelo nome do alvo (`api.github.com/orgs/<org>/repos`, code search se token `github_token` disponível), baixar README/configs e extrair domínios que batem com marca/família; sinal `github_ref` (50); cap `hdc_github_max_repos`; ignorar `*.github.io`, `github.com` e domínios de terceiros sem match de marca.
- **`hdc_pivot_weblinks`**: aprofundar `hdc_profile_links` em accepted/linked (`hdc_crawl_max_hosts`, profundidade 1), pegar hosts de `<script src>`, `robots.txt`, sitemap e Wayback CDX (`web.archive.org/cdx/search/cdx?url=...&output=txt&fl=original&collapse=urlkey&limit=...`); sinal `wayback_link`/`js_link` (40) para revisão; alimentar também os tokens de família.
- **Dorks** (`hdc_pivot_search`): usar fonte `bing.sh`/DuckDuckGo HTML para `"<analytics_id>"`, `"<owner legal name>"`, `"<produto>"` com `-site` do seed; sinal `search_ref` (40); cap curto e backoff.

Cada pivô: função em `sources/hdc.sh`, chamada em `hdc_src()` depois de `hdc_profile_web`/`hdc_profile_links` (analytics/appstores/github/search) ou após `hdc_build_name_tokens` (weblinks), status em `${HDC_WORK}/status_<fonte>`, pesos `hdc_w_*` em `conf.d/functions.conf`, testes offline com fixtures HTML/JSON em `tests/test_hdc.sh`.

Aceite da Fase 5: todos os pivôs tolerantes a falha (HTTP 403/429 → `source-error` + status, nunca derrubam o hdc); nenhum candidato novo entra em `accepted` com um único sinal de peso < 80; `domains_correlation_summary.txt` lista os novos status; rodar em `c6bank.com` em scratch e comparar com a linha de base 71+8 (sem perder accepted existente; novos em review/evidence auditável).

### Fase 6 — ASN/inetnum/PTR

- **`hdc_pivot_inetnum`**: a partir do `whois -h whois.registro.br <CNPJ>` (já lido por `hdc_profile_org_counts`), capturar `inetcount` e consultar o RDAP/WHOIS LACNIC pelo titular/CNPJ; extrair blocos CIDR; para cada bloco (cap `hdc_inetnum_max_ips`, default baixo), fazer PTR sweep (`dig -x` em lote com `xargs -P`, reusando o padrão de `sources/ptr-sweep.sh`) e opcionalmente Shodan/FOFA `net:<cidr>` se houver chave; sinal `asn_own` (90, accepted) para domínio cujo PTR/nome valida marca/tenant e `ptr_own` (50) para o resto.
- Guardrails: nunca varrer bloco > cap; pular CDN/Cloudflare/Akamai; registrar evidência `cidr=...;ptr=...`; timeout curto.
- Aceite: teste com bloco sintético e fixture de PTR; `c6bank.com` mostra `inetcount` e blocos no summary; nenhum PTR de terceiro entra accepted sem validação de marca/owner.

### Fase 7 — provedores pagos/bases históricas

- Generalizar `hdc_provider_*`: chaves novas em `conf.d/apis-recon.conf(.example)` (`whoxy_api_key`, `whoisds_dataset_path`/`whoisds_api_key`, `domain_tools_api_key` etc., vazias por padrão), nunca hardcoded; cada adapter faz health-check → `status_<provider>` (`ok(q=N)`, `auth_error`, `credit_error`, `disabled`) e loga `source-error` em falha.
- **WhoisXMLAPI**: manter reverse whois `historic` paginado; adicionar WHOIS history por domínio quando o plano/credencial permitir (para revelar owner/email antigo de candidato gTLD) e reverse DNS por NS como pivô.
- **Whoxy/DomainTools/WhoisDS**: adapters de reverse whois por nome/email/CNPJ e importação de dump; termos vêm de `HDC_OWNERS`/`HDC_EMAILS`/`HDC_CNPJS`; resultados entram como `reverse_whois_holder`/`reverse_whois`.
- **Dataset `.br` com owner**: documentar no plano/manual o formato aceito por `hdc_zone_files` (`dominio<TAB>owner<TAB>cnpj`, `.txt`/`.gz`) e um script de normalização em `support/runtime/scripts/` (não versionar dados); com a lista completa + CNPJ, os 319 `.br` entram via `zone_owner`.

Aceite da Fase 7: com chave inválida/ausente nada muda (status explícito, sem falso “0 resultados”); com fixture de resposta sintética, paginação/parse/dedupe passam em teste; manual de uso e `docs/domain-correlation-*` atualizados com os novos adapters/chaves.

### Fase 8 — consolidação, dashboard e operação

- Expor novos sinais na página `/targets/<domain>/correlation` (já mostra `signals`/`evidence`; conferir filtros e cards) e no `llm-prompt.txt`/MCP (`get_correlated_domains` não muda de schema).
- Adicionar receita operacional em `docs/domain-correlation-*` e `README.md`: como ligar chaves opcionais, onde colocar `hdc_zone_files`, o que esperar de cada fonte (incluindo “não é possível listar os 319 no Registro.br”).
- Rodar o benchmark C6 após cada fase, registrar accepted/review e anexar evidências; manter `tests/` + shellcheck + CI verdes; bash 3.2 no host.

## 3. Fora de escopo / decisões mantidas

- **Sem flag nova** para hdc: continua autônomo em `sources/hdc.sh`, chamado por todo recon; pivôs novos são internos.
- **Sem tabela nova**: `correlated_domains` + `targets` + artefatos `domains_correlation_*` já carregam score/level/signals/evidence/first/last seen.
- **Sem brute force em massa** de `.br` via WHOIS/RDAP; o caminho para os 319 é dataset externo (path 2) ou reverse whois pago (path 1).
- **Sem dados de terceiros versionados** (zone files/keys ficam em `conf.d/apis-recon.conf` ou paths locais configurados; `.example` só com placeholders).
- **Sem bypass de login/paywall/captcha**; respeito a ToS/rate limit dos provedores.

## 4. Perguntas abertas

- Qual provedor pago destravar primeiro: Whoxy/WhoisDS (base .com histórica) ou uma lista `.br` com owner (path 2)? O primeiro fecha gTLD; o segundo fecha os 319 `.br`.
- PublicWWW/SpyOnWeb: usar chave existente do collector ou manter só scraping? Verificar ToS e limite de resultados por ID.
- App stores/GitHub: rodar sempre no recon ou apenas como revisão manual sob demanda? (custo/ruído x recall).
- Peso de `analytics_id`: começar em review (70) e promover a accepted quando houver 2º sinal (NS/owner/created/brand + outro pivô) — medir no C6 antes de fechar.
