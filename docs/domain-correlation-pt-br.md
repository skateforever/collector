# Correlação horizontal de domínios (hdc): o que era, por que quebrou e o que funciona hoje

Documento de referência sobre **correlação horizontal de domínios** — descobrir outros domínios da mesma organização/alvo além do domínio raiz — cobrindo **todos os TLDs** (gTLDs como `.com`/`.bank` e ccTLDs como `.br`/`.com.br`). Registra o que o antigo `hdc()` do collector fazia, as evidências de por que ele parou de funcionar com o tempo, e a matriz de técnicas que ainda funcionam (com o que dá para verificar sem pagar). A proposta de reimplementação (`hdc v2`) é discutida à parte; aqui fica só o desenho geral (§6).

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

## 6. Rumo ao hdc v2 (resumo; discussão à parte)

- **Keyless primeiro:** RDAP/WHOIS mult-TLD (identidade onde existe, metadados onde não), CNPJ→razão social, cluster DNS/TXT (SPF/DMARC/DKIM/NS/MX/CAA), `crt.sh` (nomes/SAN), permutações + validação.
- **Enriquecimento opcional, só com chave válida:** antes de consultar, checar `account/usage`/`api-info`/`balance` e registrar "fonte quebrada" em vez de "nada encontrado"; adaptadores para WhoisXMLAPI reverse whois histórico/atual, Whoxy, SecurityTrails passive DNS, Censys/Shodan/FOFA/Netlas (cert org), BuiltWith relationships, urlscan.
- **Saída com proveniência:** `correlated_domains(domain, correlated_fqdn, signal, evidence, score, run_id)` + `correlation_runs`, e os candidatos aprovados indo para `domains_found.txt`/recon; módulo em `functions/` (uma invocação por domínio, cron-friendly), como os demais.

## 7. Referências

- Commit `ee60a54` — remoção do `hdc()` de `functions/domain_recon.sh` (histórico completo: `git show ee60a54^:functions/domain_recon.sh`).
- `conf.d/apis-recon.conf.example` — `whoisxmlapi_hdc_ns_url` e `whoisxmlapi_hdc_whois_url` (endpoints do hdc antigo).
- Ferramentas citadas: RDAP (`rdap.org`, `rdap.registro.br`, `rdap.verisign.com`), `crt.sh`, ViewDNS reverse whois, WhoisXMLAPI, Whoxy, DomainTools Iris, Farsight DNSDB, SecurityTrails, Shodan, Censys, FOFA, Netlas, ZoomEye, urlscan.io, BrasilAPI (CNPJ), dnstwist.
- Sondas de 25/12/2026 — comandos e respostas resumidas em §2 e §5 (re-testáveis a qualquer momento; providers mudam de comportamento com frequência).
