# Correlação horizontal de domínios (hdc): o que era, por que quebrou e o que funciona hoje

Documento de referência sobre **correlação horizontal de domínios** — descobrir outros domínios da mesma organização/alvo além do domínio raiz — cobrindo **todos os TLDs** (gTLDs como `.com`/`.bank` e ccTLDs como `.br`/`.com.br`). Registra o que o antigo `hdc()` do collector fazia, as evidências de por que ele parou de funcionar com o tempo, e a matriz de técnicas que ainda funcionam (com o que dá para verificar sem pagar). A reimplementação (`hdc v2`) foi implementada como fonte autônoma em `sources/hdc.sh` (roda em todo recon, sem flag) — o desenho e o contrato estão em §6.

## 1. O que era o `hdc()` do collector

O collector já teve uma função de correlação horizontal, removida no commit `ee60a54` (fev/2024) e movida para o repositório `pentest-scripts` (`recon/`). Ela vivia em `functions/domain_recon.sh` e fazia, para um domínio, esta sequência:

1. **WHOIS ao vivo (gTLD):** extraía emails de `Registrant Email` / `^e-mail` e o documento do dono (`^ownerid:` / `^Registry.Domain.ID:`).
2. **`.br` (Registro.br):** obtinha um token XSRF em `registro.br/v2/ajax/payment/policy/com.br` e chamava `registro.br/v2/ajax/whois/?qr=<ownerid>` para saber o `Entity.DomainCount` (quantos domínios o CNPJ tinha).
3. **ViewDNS:** `viewdns.info/reversewhois/?q=<email>` com scraping de HTML (via `html2text`) para reverse whois por email.
4. **APIs:**
   - BuiltWith `Relationships` e `redirect1` (domínios relacionados por tags/redirects);
   - SecurityTrails `POST /v1/domains/list` com filtros `whois_email`, `ns`, `whois_organization`;
   - WhoisXMLAPI `reverse-dns.whoisxmlapi.com` (por NS) e `reverse-whois.whoisxmlapi.com/api/v2` (`mode: purchase`, `basicSearchTerms.include:[empresa]`).
5. **Validação e saída:** `dig` A/AAAA em cada candidato → `report/domains_correlation_found.txt`, `domains_correlation_ipv4.txt`, `domains_correlation_ipv6.txt`.

Os endpoints do WhoisXMLAPI continuam até hoje em `conf.d/apis-recon.conf(.example)` (`whoisxmlapi_hdc_ns_url`, `whoisxmlapi_hdc_whois_url`) — resquício daquela função.

## 2. Por que quebrou (evidências de 25/12/2026)

Cada perna do `hdc` dependia de dados públicos que deixaram de existir ou viraram pagos:

| Perna antiga | O que mudou | Estado verificado em 25/12/2026 |
|---|---|---|
| WHOIS gTLD com `Registrant Email`/`Organization` | **Temporary Specification da ICANN** (25/05/2018, GDPR) redigiu contato do registrante em `.com/.net/.org/...`; WHOIS virou RDAP | `whois c6bank.com` devolve só registrar (GoDaddy), datas, status e abuse; o RDAP da Verisign devolve só a entidade `registrar` (`146`). Os `grep` de email/org do `hdc` retornam vazio |
| `registro.br/v2/ajax/whois/?qr=<ownerid>` | Site do Registro.br remodelado; endpoint removido | **HTTP 404** para `qr=31872495000172` (CNPJ do C6). A contagem de domínios por ownerid não é mais acessível por ali |
| ViewDNS reverse whois por email | Página virou produto freemium: primeiros **250** resultados sem login, resto exige conta; indexação do WHOIS texto histórico | **Ainda responde** por nome de titular: `?q=BANCO C6` → `c6bank.com.br`, `c6consig.com.br`, `c6imobiliario.com.br` (titular "BANCO C6 S/A"). Por **CNPJ** → `0`; por email de gTLD (que não existe mais no WHOIS) → nada; termos genéricos geram ruído (ex.: `registro.br` → 1.210 resultados) |
| SecurityTrails `domains/list` (filtros whois/ns) | Endpoint da API antiga não faz mais parte do produto atual (foco em passive DNS/histórico); a chave em `conf.d/apis-recon.conf` também venceu | `GET /v1/account/usage` responde **401** "Please check user credentials"; `POST /v1/domains/list` → **401** |
| WhoisXMLAPI reverse-dns / reverse-whois | APIs existem, mas cobram créditos comprados (`mode:"purchase"`) | Chave atual: **401** "Access restricted. Check the credits balance or enter the correct API key" |
| BuiltWith `Relationships`/`redirect1` | Recursos de plano pago; a chave no conf está vazia | Não utilizável sem plano |
| Certificado `O` (Organization) e ASN por org | Alvos CDN-first (Cloudflare/Akamai) usam certificado **DV** (Let's Encrypt), sem `O`, e ASN do CDN — não há "organização" para pivotar | `crt.sh?q=BANCO C6` → vazio (o `q=` só busca nomes de certificado); Shodan `ssl.cert.subject.organization:"C6 Bank"` → **0**; `org:"C6 Bank"` → **0** (o C6 está em Cloudflare/Akamai, NS `*.ns.cloudflare.com`, MX Google Workspace) |

Resumo: das cinco pernas do `hdc`, quatro dependiam de **WHOIS atual** (redigido em gTLD desde 2018), de **endpoints raspados** (mortos/limitados) ou de **APIs pagas** (sem crédito). O que sobrou de perda é a perna `.br` por *nome do titular* + validação DNS — que só funciona quando o dado público de identidade existe (ccTLD) ou quando se paga por base histórica.

## 3. Técnicas que funcionam hoje (para qualquer TLD)

A meta — recuperar o portfólio do alvo inteiro (no caso citado, os 400+ domínios do C6, espalhados entre `.com`, `.com.br`, `.bank`, `.io` etc.) — não sai de uma consulta só. Sai de **sinais independentes somados e pontuados**. Nenhum sinal isolado (mesmo registrador, mesmo IP de CDN) é conclusão.

### 3.1 Identidade registral (WHOIS/RDAP)

- **`.br`:** `whois -h whois.registro.br <domínio>` e `https://rdap.registro.br/domain/<domínio>` ainda publicam o **titular** (`BANCO C6 S/A`), o **CNPJ completo** (`ownerid: 31.872.495/0001-72`); no RDAP é o handle da entidade, só dígitos) e o responsável. É o dado de identidade mais forte que existe de graça — mas só por domínio (nome não é pesquisável no Registro.br).
- **gTLD:** sobram registrar, datas (criação/expiração), status, NS, DNSSEC e abuse. Serve para *pontuar candidato* (mesma janela de criação + mesmo registrar), nunca como identidade.
- **Outros ccTLDs:** `.de`, `.cn`, `.jp`, `.pt`, `.it`, `.es`, `.uk` etc. publicam graus variados de titular em WHOIS/RDAP — sempre vale consultar (`rdap.org/domain/<d>` redireciona para o RDAP do TLD).
- **CNPJ → razão social:** `https://brasilapi.com.br/api/cnpj/v1/<cnpj-só-dígitos>` (ou OpenCNPJ/CNPJ.ws). A **raiz de 8 dígitos** (`31.872.495`) agrupa os estabelecimentos da mesma pessoa jurídica.
- **Registro histórico:** para gTLD, a identidade só existe em **bases históricas** de WHOIS (ver 3.2).

### 3.2 Reverse whois (base atual para ccTLD; histórica para gTLD)

- **Grátis / raspagem (TOS-sensível, limitado):** ViewDNS por **nome do titular** (`.br` funciona; 250 primeiros resultados; throttle).
- **Pagos:** WhoisXMLAPI Reverse Whois v2 (`searchType: current|historical`, `basicSearchTerms.include` com email/org), Whoxy (RRP), DomainIQ, DomainTools Iris, Whoisology. Para `.com/.net/.org` é a única via de descobrir por email/org — sobre o histórico, não sobre o WHOIS atual.
- **Validação:** cada candidato deve ser reconsultado em WHOIS/RDAP (mesmo `owner`/`ownerid` no ccTLD; janela/registrar coerentes no gTLD).

### 3.3 DNS/TXT (keyless, faça antes de qualquer API)

```bash
dig +short NS     <d>        # NS próprios (ns1.<marca>.com.br) = cluster forte; excluir cloudflare/aws/azure/akamai/google
dig +short MX     <d>        # MX próprios (mail.<marca>.com.br)
dig +short TXT    <d>        # SPF include, tokens MS=ms..., google-site-verification
dig +short TXT    _dmarc.<d> # rua=/ruf= emails do grupo
dig +short CNAME  selector1._domainkey.<d>   # tenant do Microsoft 365 (*.onmicrosoft.com)
dig +short CAA    <d>
```

Sinais fortes: `include:` de SPF apontando para domínio que não é provedor; `rua=`/`ruf=` num domínio irmão; mesmo token de verificação (`MS=ms…`, `google-site-verification=…`) em vários domínios; mesmo tenant `*.onmicrosoft.com` em DKIM; NS/MX sob o próprio domínio. No c6bank.com.br: SPF só Google/Outlook (provedor, sem pista), DMARC `rua=mailto:csirt@c6bank.com`, DKIM `selector1` → `futureinvest.onmicrosoft.com` (nome do tenant do grupo — bom pivô e bom OSINT corporativo), `MS=ms67381282` (token reutilizável).

### 3.4 Certificate Transparency / TLS

- `crt.sh?q=%25.<d>&output=json` → subdomínios, wildcards e **SANs co-assinados** (um certificado com `*.marca.com.br` + `marca-pay.com.br` liga os dois). `crt.sh` **não** busca o campo `O` do subject (testado: `q=BANCO C6` → vazio).
- Certificado `O`/`OU` (OV/EV): usar índice com subject completo — Shodan `ssl.cert.subject.organization:"…"`, Censys `certificates.subject.organization`, FOFA `cert="…"`, Netlas, ZoomEye.
- **Limitação CDN/DV:** alvo Cloudflare/Akamai com certificado DV não tem `O` nem ASN próprio — essas consultas devolvem 0 legitimamente (C6 é o caso). Também vale a pena pivotar por certificado compartilhado (mesmo SPKI/serial/issuer) e checar typosquats via CT depois de gerar permutações.

### 3.5 ASN, netblock e passive DNS

- Org → netblocks: RDAP/RIPEstat/BGPView (ou `whois.cymru.com` em lote). Netblock → PTR sweep (`dig -x`) → hostnames → domínios.
- IP → domínios: passive DNS (Shodan `ip:`, Censys, SecurityTrails, Farsight DNSDB), shodan `hostname:`.
- Funciona quando o alvo tem infra própria (mail, VPN, staging, DC). Atrás de CDN não rende: no C6, NS é Cloudflare e MX é Google Workspace — não sobra netblock de marca.

### 3.6 Impressões digitais web

- **Favicon hash** (mmh3) → Shodan `http.favicon.hash:<n>`, FOFA `icon_hash=`; body hash (Shodan `http.html_hash`).
- **IDs de terceiros no HTML:** GA `UA-…`/`G-…`, GTM `GTM-…`, AdSense `pub-…`, Meta Pixel, Hotjar, OneTrust — mesmo ID em dois domínios = quase certeza do mesmo dono. Busca: FOFA `body="G-XXXX"`, Shodan `http.html:`, PublicWWW (pago), urlscan.io search API (`domain:`, `page.ip:`, `page.asn:`).
- **Tokens de verificação** (DNS ou meta): `google-site-verification`, `msvalidate.01`, `facebook-domain-verification` — valores raros funcionam como impressão digital.
- **Anúncios e apps:** Google Ads Transparency Center, Meta Ad Library, contas de desenvolvedor nas lojas, `/.well-known/apple-app-site-association` (AASA) e `/.well-known/assetlinks.json` listam domínios irmãos do mesmo app.

### 3.7 OSINT corporativo

CNPJ raiz → demais empresas do grupo (dados abertos da Receita, CVM/Banco Central, SEC/EDGAR, release e imprensa, M&A); org do GitHub e **emails de commit** (`git log` costuma revelar domínios internos); npm/PyPI/Docker Hub; vagas de emprego; PDFs e manuais; certificados de seguros/telefones. No C6, o tenant "futureinvest" e o `csirt@c6bank.com` são os fios concretos.

### 3.8 Permutações + validação

Alvos de grande porte registram centenas de variações defensivas: marcas com sufixos (`c6bankpay`, `c6bankconsig`), a marca em dezenas de TLDs (o seed de 45 domínios `c6bank.*` já foi obtido assim em execuções anteriores do collector), typos e homoglifos. Gerar com dnstwist/wordlist própria, resolver A/AAAA, consultar RDAP em cada um e aplicar os sinais acima — os registros defensivos costumam ser o maior pedaço dos "400+".

## 4. Como pontuar e validar

| Força | Sinais |
|---|---|
| **Forte** | mesmo `ownerid`/CNPJ (ccTLD), mesmo tenant `onmicrosoft.com`, mesmo NS/MX próprio, mesmo token de verificação, mesmo GA/GTM/AdSense/Pixel, mesmo favicon, SAN co-assinado |
| **Média** | mesmo nome de titular em ccTLD, `include:` de SPF / `rua=` de DMARC apontando para o irmão |
| **Fraca (só fila de candidatos)** | mesmo registrar, mesma janela de criação, mesmo ASN/CDN/hospedagem |

Toda correlação precisa guardar a **proveniência** (qual sinal ligou o domínio ao alvo) para revisão humana; e o destino final é o pipeline normal de recon (`domains_found.txt`), como o `hdc` antigo já fazia na saída.

## 5. O caso c6bank (o que as sondas de 25/12/2026 entregaram)

- **RDAP/WHOIS `.br`:** `owner: BANCO C6 S/A`, `ownerid: 31.872.495/0001-72`, `responsible: RENE MARCELO GONCALVES`; RDAP entities `31872495000172`, `FUITI`; NS `damon/joan.ns.cloudflare.com`; DNSSEC ativo.
- **CNPJ → razão social:** BrasilAPI devolve `BANCO C6 S.A.` (São Paulo/SP).
- **Reverse whois grátis:** ViewDNS `q=BANCO C6` → `c6bank.com.br`, `c6consig.com.br`, `c6imobiliario.com.br`; `q=31.872.495/0001-72` → 0 (CNPJ não indexado).
- **DNS/TXT:** NS Cloudflare; MX Google Workspace; SPF só Google/Outlook; DMARC `p=reject; rua=mailto:csirt@c6bank.com; sp=none`; DKIM `selector1` → `futureinvest.onmicrosoft.com`; TXT `MS=ms67381282` + outros tokens aleatórios; CAA vazio.
- **CT/TLS/ASN:** `crt.sh?q=BANCO C6` vazio; Shodan `ssl.cert.subject.organization:"C6 Bank"` = 0 e `org:"C6 Bank"` = 0 (CDN/DV).
- **APIs:** SecurityTrails 401 (chave vencida), WhoisXMLAPI 401 (sem créditos), BuiltWith/FOFA sem chave; Shodan ok (plano dev, 89 créditos); urlscan `domain:c6bank.com` → 0 (sem crawl).
- **Linkagem de terceiro:** outro domínio (ex.: `c7bank.com`) com CNAME para `c6bank.edgekey.net` **não** é domínio do C6 — isso é CNAME de terceiro apontando para a CDN deles; não entra no conjunto.

Conclusão para este alvo: sem OV/EV e sem infra própria, a enumeração dos 400+ tem que combinar reverse whois `.br` por nome + históricos pagos (WhoisXMLAPI histórico/Whoxy) + CT/SAN + cluster de DNS/token/tenant + OSINT corporativo/apps + permutações validadas por RDAP/DNS. Nenhum desses passos "adivinha": cada domínio entra com o sinal que o liga ao grupo, e os registros defensivos em gTLD sem identidade pública só podem ser atribuídos por sinais secundários (DNS, página, tenant) ou ficam como candidatos de confiança menor.

## 6. hdc v2 implementado (`sources/hdc.sh`)

- **Fonte autônoma, sem flag:** é um módulo de `sources/` chamado por `subdomains_recon()` em todo recon (`-r`), junto das demais fontes (sem `-hc`/`--hdc`). Os aceitos vão para `domains_correlation_found.txt` e são mesclados em `domains_found.txt` via `${tmp_dir}/hdc_output.tmp`; runs sem `-r` (ex.: `-we`) não são afetados.
- **Motor keyless:** RDAP direto no endpoint do registro via bootstrap da IANA (`data.iana.org/rdap/dns.json`, com `flock` + espaçamento entre requisições; `rdap.org` começa a responder 429/Cloudflare 1015 em fan-out e fazia candidatos perderem owner/registrar/data), extraindo `fn`/`org`, emails, handles CNPJ de 14 dígitos, registrar, datas de criação/alteração, NS, eventos; entidades `registrar`/`abuse`/`reseller`/`billing` e placeholders de privacidade são descartadas como owner. CNPJ→razão social via BrasilAPI, cluster DNS/TXT (SPF `include:`, DMARC `rua:`/`ruf:`, DKIM `selector1/2` → tenant `*.onmicrosoft.com`, tokens de verificação em TXT e `<meta>` — `MS=`, `google-site-verification=`, `msvalidate.01`, etc., NS/MX próprios, MX tenant M365 apontando para domínio conhecido), `crt.sh` (SANs viram domínios irmãos), fingerprint web (GA/GTM/AdSense/AW/pixel, tokens de meta, favicon `mmh3` via `support/runtime/scripts/favicon_mmh3.py`, URL efetiva de redirect).
- **Sinais de cluster (defensivos/redigidos):** `brand_variant` (marca, typos e token curto da marca — `c6bank`→`c6` — com sufixos/TLDs, ex. `c6consig.com.br`, `c6imobiliario.com.br`), `ns_pair_own`/`ns_cluster` (par de nameservers Cloudflare compartilhado — o par é por conta no Cloudflare, então domínios defensivos do mesmo dono caem no mesmo par; pares genéricos/parking como `domaincontrol.com`, `afternic.com`, `sedo.com`, `googledomains.com`, `*.awsdns-*` são ignorados), `registrar_shared` (mesmo registrador do alvo/aceitos), `created_cluster` (data de criação a até `hdc_cluster_create_days=180` dias de um domínio conhecido, ou lote do mesmo dia com ≥3 variantes no mesmo registrador), `mx_tenant`, `redirect_own` e `favicon` (hash igual ao do alvo). Isso recupera os defensivos com RDAP redigido (ex.: `c6bank.capital/cash/credit/digital/investments/org/dev`, `6cbank.com` atrás dos pares Cloudflare `damon/joan` e `troy/imani`, e os GoDaddy de lote como `c6bank.biz/site/store` + `c6consig.online`).
- **Permutações default-on:** `support/runtime/scripts/hdc_permute.py` combina marca do alvo + tokens derivados do tenant/owner + sufixos/prefixos + TLDs + typos, com orçamento por tier (marca → tokens extras → typos, para o cap `hdc_max_candidates` não cortar os candidatos de maior valor); só os que resolvem A entram no check profundo e são pontuados como qualquer outro candidato.
- **Adaptadores (scrape + pagos):** ViewDNS reverse whois por scraping (grátis, throttle 1s, `hdc_viewdns_max_queries`, default 4). Pagos usam as chaves/endpoints já existentes em `conf.d/apis-recon.conf`: Shodan (`ssl.cert.subject.organization:"<owner>"`, `http.favicon.hash:<h>`, `http.html:"<id>"`), Censys platform (convert + query de `certificates.subject.organization`), FOFA (`cert="<owner>"`, `icon_hash="<h>"`), WhoisXMLAPI reverse whois (`whoisxmlapi_hdc_whois_url`, `searchType=current`), BuiltWith relationships (`rv2/api.json`), SecurityTrails (só health check `/ping`; a API atual não tem pivot reverse-org). Todos fazem health-check antes: chave vazia → `disabled`; 401/sem crédito → `auth_error` + `log_source_error`, nunca "nada encontrado" silencioso.
- **Scoring, proveniência e saída:** pesos por sinal em `conf.d/functions.conf` (`hdc_w_ownerid=100`, `hdc_w_owner_name=90`, `hdc_w_dkim_tenant=90`, `hdc_w_verif_token=90`, `hdc_w_ns_own=85`, `hdc_w_cert_org=85`, `hdc_w_favicon=80`, `hdc_w_html_tag=80`, `hdc_w_mx_own=80`, `hdc_w_san=70`, `hdc_w_reverse_whois=60`, `hdc_w_spf_include=45`, `hdc_w_dmarc_rua=45`), thresholds `hdc_accept_score=80` / `hdc_review_score=40`, caps `hdc_max_deep=300` / `hdc_max_html=60`, blocklist `hdc_provider_domains`. Saída: `domains_correlation_found.txt` (accepted), `domains_correlation_review.txt`, `domains_correlation_candidates.txt` (fracos), `domains_correlation_evidence.tsv` (`fqdn<TAB>score<TAB>signals<TAB>evidence<TAB>level`), `domains_correlation_ipv4.txt` e `domains_correlation_summary.txt` (perfil: owners/CNPJ/emails/tokens/tenant/favicon/analytics + status de cada adaptador + contadores).
- **Banco e visualização:** tabela `correlated_domains(domain, fqdn, score, level, signals, evidence, first_seen_run_id, last_seen_run_id, first_seen_at, last_seen_at)` (PK `(domain,fqdn)`, `level` = `accepted`|`review`, SCD2 por `run_id=recon_YYYYMMDD`; fracos não entram no DB), limpa por `-dd`/`db_delete_domains`; página `/targets/<domain>/correlation` no dashboard (cards accepted/review/total, abas accepted/review/all, filtro por domínio/sinal/evidência, paginação); artefatos `correlation_found`/`correlation_review`/`correlation_candidates`/`correlation_evidence`/`correlation_summary` na whitelist `ARTIFACT_KINDS`; `llm-prompt.txt` inclui os arquivos de correlação; tool MCP `get_correlated_domains(domain, level?, q?, min_score?, page?, per_page?)`.
- **Expansão de recall (o que ainda faltava para chegar perto do portfólio real):** `link_pivot` extrai os domínios irmãos linkados na home do alvo (traz `c6beneficios.com.br`, `c6globalinvest.com`, `premioc6.com.br`, `c6consig.com.br`, `c6imobiliario.com.br` e o label de cada um vira token de família) e `brand_variant` passa a cobrir marca + labels de família + token curto (`c6`) + concatenações do owner RDAP (`BANCO C6` → `bancoc6`). As permutações agora usam `hdc_max_candidates` (6000 por padrão), ~80 TLDs/categorias .br e tier orçado (tokens exatos → `c6+sufixo` → typos → `c6bank+sufixo` → prefixos) e a resolução em massa é feita com `massdns` (fallback `dig_safe`), com o deep check priorizando resolvidos `brand_variant`/sinais fortes. NS cluster agora considera só pares Cloudflare (conta); pares genéricos de parking/hospedagem (`spaceship`, `dns-parking`, `afternic`, `domaincontrol`, `registrar-servers`, etc.) nunca clusterizam. `hdc_profile_org_counts` consulta `whois -h whois.registro.br <CNPJ>` e grava o `domaincount` do titular no summary (ex.: `31.872.495/0001-72` = 319 domínios .br; é o teto mensurável de um CNPJ, mas o Registro.br não lista os domínios e proíbe coleta em massa). Identidade é enriquecida também pelos RDAP dos domínios-irmãos (`C6 Holding S.A.` aparece como contato administrativo/técnico de `c6consig`/`c6imobiliario`), e o ViewDNS passa a consultar nomes jurídicos + emails; acerto por nome de titular vira `reverse_whois_holder` (80). **Caminho 2 (dataset/zone local):** `hdc_zone_files` (arquivos `.txt`/`.gz`, uma linha por registro, colunas opcionais de owner/CNPJ) filtra por tokens de marca/família, owner e CNPJ (`zone_owner`=100; `zone_match`=40). **Caminho 3 (probe de registro):** `hdc_probe_unresolved` consulta o WHOIS dos candidatos exatos sem registro A (`whois_owner`=100 quando o `ownerid`/CNPJ do `.br` bate; `whois_registered` nos demais TLDs para o passe de RDAP/cluster). O adapter WhoisXMLAPI reverse whois usa `searchType=historic` com paginação via `nextPageSearchAfter`.
- **Benchmark C6 (25/12/2026):** do seed `c6bank.com.br` o resultado base é `c6consig.com.br` (owner CNPJ + reverse whois + SPF/DMARC/GTM), `c6imobiliario.com.br` (owner CNPJ + reverse whois) e `c6bank.com` (DMARC/DKIM tenant/GTM); do seed `c6bank.com`, com os sinais de cluster, saem 26 aceitos e 8 em review (execução anterior à expansão de link/permutações; com `link_pivot` + tokens de família + ~80 TLDs + `massdns` o run bruto chegou a 70, 65 após remover 5 falsos positivos de NS de parking; no run de 27/12/2026, com enriquecimento de identidade + ViewDNS por titular/email + probe de registro: **71 aceitos + 8 em review = 79**, somando `c6clubedebeneficios.com`, `c6kickpay.com`, `c6taggy-cartaodedebitodocarro.com`, `c6taggycartaodedebitodocarro.com`, `clubedebeneficiosc6.com`, `conexaoc6.com`, `kickc6pay.com`, `cartaodedebitodocarro.com`, `c6bank.net.br`, `c6bank.online`, `kickc6.com/.com.br`) — todos os 13 defensivos citados (`6cbank.com`, `c6bank.biz/capital/cash/credit/dev/digital/investments/org/store`, `cbank.biz`, `cbank.cash`) mais `c6bank.com.br`, `c6consig.com.br`, `c6consig.com/online`, `c6consignado.com`, `c6imobiliario.com/…br`, `c6pay.com.br`, `c6seg.com/…br`, `c6bank.co/finance/info/money/site`, `c6.finance`; em review ficam os de evidência mais fraca (marca + GoDaddy): `cbank.biz`, `cbank.cash`, `c6.co`, `c6.digital`, `c6bank.io`, `c6consig.info`, `c6invest.com`, `c6investimentos.com`. WhoisXMLAPI e SecurityTrails registrados como `auth_error` (401), FOFA/Censys/BuiltWith `disabled` (sem chave).

## 7. Referências

- Commit `ee60a54` — remoção do `hdc()` de `functions/domain_recon.sh` (histórico completo: `git show ee60a54^:functions/domain_recon.sh`).
- `conf.d/apis-recon.conf.example` — `whoisxmlapi_hdc_ns_url` e `whoisxmlapi_hdc_whois_url` (endpoints do hdc antigo).
- Ferramentas citadas: RDAP (`rdap.org`, `rdap.registro.br`, `rdap.verisign.com`), `crt.sh`, ViewDNS reverse whois, WhoisXMLAPI, Whoxy, DomainTools Iris, Farsight DNSDB, SecurityTrails, Shodan, Censys, FOFA, Netlas, ZoomEye, urlscan.io, BrasilAPI (CNPJ), dnstwist.
- Sondas de 25/12/2026 — comandos e respostas resumidas em §2 e §5 (re-testáveis a qualquer momento; providers mudam de comportamento com frequência).
