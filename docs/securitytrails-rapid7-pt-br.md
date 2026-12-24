# SecurityTrails, Rapid7 FDNS e collector — o que é cada um e o que usar no pentest

Documento de apoio para decidir entre o `collector` e as duas fontes de dados com que ele mais é confundido: a API da **SecurityTrails** e o dataset **FDNS (Forward DNS)** do **Rapid7 Project Sonar**. Cobre o que cada um é, o que seria necessário para construir um equivalente, o custo de armazenamento envolvido e — a pergunta prática — qual deles é o mais adequado para o trabalho diário de pentest.

## 1. Veredito resumido

Para pentest, o `collector` é o mais adequado — de longe. Ele é a única das três opções que faz recon **ativo e passivo** contra um alvo, com validação, diff entre execuções, relatório e base consultável local, sem custo por query e sem mandar dado do cliente para terceiros além das próprias APIs de OSINT que você escolher configurar.

A SecurityTrails é um **complemento pago**: serve como uma das 67 fontes do próprio `collector` (`sources/securitytrails.sh`), e tem um único diferencial que o `collector` não consegue reproduzir sozinho — histórico de DNS de antes de você começar a rodar o `collector` contra aquele domínio.

O Rapid7 FDNS **não serve para engajamento**: não tem consulta por domínio, exige conta e tem quota de download, e o arquivo é o mundo inteiro (≈ 241 GB comprimidos por snapshot). Para um alvo específico a cobertura dele é pior que a combinação das fontes do `collector` com brute-force ativo. Ele é material de pesquisa em massa ou de construção de um sensor passivo próprio, não de um teste.

## 2. O que cada um é

### 2.1 SecurityTrails (API comercial)

- **Modelo:** API REST paginada. Autenticação por `APIKEY` no header, rate limit e quota por plano.
- **Escopo:** consulta pontual por domínio ou IP — subdomínios (`/domain/{domain}/subdomains`, com `include_inactive=true`), histórico de DNS, registros DNS atuais, WHOIS e "IP neighbours".
- **Cobertura:** o que a empresa viu desde que começou a coletar. Traz histórico real e hosts que já morreram, mas não enxerga o alvo agora — não resolve nada contra o alvo nem contra os autoritativos dele.
- **Entrega:** JSON. Você integra no seu próprio fluxo.
- **Custo:** assinatura; paga-se pelo acesso e pelo volume de queries.

No `collector` ela já é uma fonte pronta: `sources/securitytrails.sh` chama `${securitytrails_api_url}/ping` para validar a chave e depois `/domain/${domain}/subdomains?children_only=false&include_inactive=true`. A chave vive em `conf.d/apis-recon.conf` (gitignored; o template é `conf.d/apis-recon.conf.example`). Sem chave, a fonte simplesmente não roda e o resto do pipeline segue.

### 2.2 Rapid7 Open Data / FDNS (Project Sonar)

- **Modelo:** dump em massa, não API de consulta. Arquivos `.json.gz` publicados por tipo de registro, com `SHA1`, tamanho e data.
- **Escopo:** respostas de forward DNS para todos os nomes conhecidos pelo Projeto Sonar — `ANY`, `A`, `AAAA`, `TXT`, `MX`, `CNAME`, `NS`, `CAA`.
- **Cobertura:** o mundo inteiro, porém forward DNS "cru": sem WHOIS, sem certificado, sem HTTP, sem contexto de empresa. É um retrato do momento da resolução.
- **Acesso:** acesso público fechado desde 10/02/2022 (motivo declarado: mudança regulatória, ligada a IP em massa). Hoje exige conta Sonar Data / Rapid7 Insight e a API só lista estudos e gera URL de download — com quota default de 30 URLs por 24 h.
- **Entrega:** arquivo bruto.
- **Custo:** grátis em dinheiro, caro em banda, disco e tempo de ETL.

### 2.3 collector (pipeline de recon)

- **Modelo:** orquestrador local em Bash + Docker que roda um engajamento por vez. Não é fonte de dados: é quem consome fontes e executa trabalho contra o alvo.
- **Escopo:** 67 módulos em `sources/` (securitytrails, shodan, censys, fofa, netlas, fullhunt, crt.sh, certspotter, chaos, wayback, urlscan, commoncrawl, leakix, onyphe, intelx, virustotal, alienvault, rapiddns, hackertarget, dnsdumpster, whoisxmlapi, anubis, asn-sweep, ptr-sweep, ns-brute, zonetransfer, bruteforce, dns-mining, ...) e 9 scans em `scans/` (nmap, nuclei, takeover, graphql_introspection, s3_bucket_scan, mcp_exposure_scan, js_scans, shodan, acunetix).
- **O que nenhuma das duas fontes faz:** enumeração ativa de DNS, NS brute, transferência de zona, ASN sweep e PTR sweep por `/24` dos IPs de infraestrutura, vhost check/probe, enumeração de certificado/TLS, crawler e mineração de JS/segredos, recon de e-mail, e os scans acima. Ou seja: o que o FDNS entrega em massa, o `collector` descobre em escopo pequeno e de forma ativa — pega nome que nunca apareceu em feed nenhum, ao custo de gerar tráfego e pegada contra o alvo.
- **Saída:** artefatos consolidados e deduplicados por execução em `outputs/<dominio>/recon_YYYYMMDD/report/`, diff por artefato contra a execução anterior, linha de histórico em `${recon_dir}/report/${domain}_history.csv` (função `record_history`, em `functions/diff.sh`), ingestão idempotente em SQLite (`targets`, `recon_runs`, `findings`, `assets`, `search_index` FTS5), dashboard web e servidor MCP para consumo por LLM.
- **Custo:** grátis e self-hosted; as chaves de API são suas. O preço é tempo de execução e máquina.

## 3. Comparação direta

| Critério | collector | SecurityTrails | Rapid7 FDNS |
| --- | --- | --- | --- |
| Categoria | orquestrador/pipeline de recon | API de dados passivos | dataset em massa (dump) |
| Consulta por domínio | sim, como alvo de um run | sim, paginada | não (baixa tudo e filtra) |
| Histórico | só das suas execuções (`record_history` + diff) | desde antes de você existir | só se você guardar snapshots |
| Faz recon ativo contra o alvo | sim | não | não |
| Valida/confirma DNS | sim (pré-validação `.valid`/`.skipped` no `-dl`, resolução canônica) | não entrega resolução fresca | sim, o retrato do dia da coleta |
| Cobertura | um alvo por vez | global, sob demanda | global |
| Custo | grátis + suas chaves | assinatura por plano | grátis, pago em banda/disco/ETL |
| Dado do cliente | fica local (fora das APIs OSINT usadas) | vai para terceiro (a consulta) | não se aplica |
| Saída | relatório, artefatos, DB, dashboard, MCP | JSON | `.json.gz` bruto |
| Uso típico | engajamento de pentest/bug bounty | enriquecer/ver passado de um domínio | pesquisa, índice global próprio |

## 4. O que seria necessário para construir um "FDNS próprio" — e o custo de armazenamento

### 4.1 O que o Rapid7 publica hoje (snapshot de 19/12/2026)

| Arquivo | Tamanho (gzip) |
| --- | --- |
| `fdns_any.json.gz` | 92,5 GB |
| `fdns_a.json.gz` | 47,8 GB |
| `fdns_txt.json.gz` | 30,1 GB |
| `fdns_aaaa.json.gz` | 28,3 GB |
| `fdns_ns.json.gz` | 19,9 GB |
| `fdns_mx.json.gz` | 8,9 GB |
| `fdns_caa.json.gz` | 7,8 GB |
| `fdns_cname.json.gz` | 5,6 GB |
| **Total** | **≈ 241 GB** |

- ≈ 3–5 bilhões de registros por snapshot, cerca de 1 bilhão só de `A` (a 30–60 bytes gzip por registro).
- Descomprimido, JSON: ≈ 1,45–2,41 TB por dia; **≈ 530–880 TB por ano** se guardar cru. Inviável para um indivíduo.
- O disco não é o gargalo do problema; o desenho é. Sem normalizar, o dado explode.

### 4.2 Modelo de armazenamento que torna viável

Assumindo ≈ 3 bilhões de FQDNs com algum registro e ≈ 3 bilhões de pares nome→valor ativos:

| Componente | Modelo | Tamanho estimado |
| --- | --- | --- |
| Dicionário de FQDN | nomes únicos ordenados, front-coded/columnar (10–20 B por nome) | 30–60 GB |
| Estado atual | 1 linha por par nome→valor (8–16 B por par) | 24–48 GB |
| Histórico SCD2 | `valid_from`/`valid_to`; grava só a **mudança** | 0,26–1,31 TB/ano |
| *(comparação)* | snapshot normalizado inteiro, gravado todo dia | 13,1 TB/ano |

O churn diário é o que decide o histórico: 2% de mudança = 60 milhões de linhas/dia = 0,7 GB/dia = 0,26 TB/ano; 5% = 1,8 GB/dia = 0,66 TB/ano; 10% = 3,6 GB/dia = 1,31 TB/ano. Ou seja: **um ano inteiro de histórico versionado cabe em menos de 1 TB**, desde que o modelo seja dicionário + versão por intervalo, e não "um snapshot por dia".

Regras que fazem essa conta fechar:

- Deduplicar valor por id: IP em `UInt32`/`UInt128` (4/16 B), CNAME como `name_id`.
- Normalizar nome em A-label (punycode, minúsculo) antes de entrar no dicionário.
- Guardar o domínio registrável (eTLD+1 via Public Suffix List) junto do nome, para agrupar e para as consultas por sufixo.
- Índice de sufixo (nome invertido `com.exemplo.foo`) e reverso (IP → nomes) — são duas tabelas a mais, não um banco novo.

### 4.3 Ingestão e resolução

- **Ingestão:** 2 TB de JSON por dia = 22–28 MB/s sustentados 24/7. `gunzip` faz ~200–400 MB/s por núcleo e um parser real (Go/Rust/Python compilado) ~200 MB/s por núcleo. Um 16-core com NVMe e 1 Gbps dá conta. O que mata é `jq` em loop (dezenas de MB/s por núcleo) — use parser real ou DuckDB lendo o `.json.gz` direto.
- **Universo de nomes** (é o ativo de verdade; o dump só serve se você tiver o que resolver):
  - CT logs: grátis e ilimitados. O Let's Encrypt sozinho emite ~10 milhões de certificados em um dia (dado de 2025); somando os ~85 logs públicos, depois de dedupe sobram alguns milhões de nomes novos por dia — ~1–2 bilhões de nomes por ano. É o caminho mais barato e legítimo.
  - zone files (ICANN CZDS, por TLD) + crawl (Common Crawl) + listas de terceiros.
  - passivo próprio (log do seu resolver) e datasets licenciáveis (Farsight DNSDB, OpenINTEL, CIRCL pDNS, WhoisXMLAPI).
  - ativo: brute-force/NSEC walk por domínio — exatamente o que os módulos `ns-brute`, `dns-mining`, `bruteforce` e `zonetransfer` do `collector` já fazem por alvo.
- **Re-resolver diariamente:** 3 bilhões de nomes a 90 mil qps (ZDNS com resolver externo, valor medido; MassDNS promete até 350 mil qps) = 9,3 h (ou 2,4 h). Precisa de frota própria de Unbound consultando direto os autoritativos — não de resolver público, que bloqueia e cuja política de uso não permite esse volume.

### 4.4 O que é de fato difícil

1. **Conseguir os dados.** O acesso público ao Project Sonar foi fechado em 2022 e hoje é conta + quota de 30 URLs de download por 24 h. A alternativa é virar você o coletor — o que traz o item 2.
2. **Qualidade.** Wildcard e parking dominam o FDNS: sem filtrar wildcard (resolver um label aleatório sob a zona e detectar o mesmo A/AAAA para tudo), fração grande do dataset é lixo repetido. Some IDN/punycode mal normalizado e domínios estacionados.
3. **Índices.** Consulta por sufixo, reverso por IP, `first_seen`/`last_seen` e diff "novos desde a data X". É trabalho de banco de séries/colunar, não de busca em arquivo texto.
4. **Legal.** "Todos os FQDNs do mundo" coloca você como controlador de dados de IP sob GDPR/LGPD — o motivo declarado do fechamento do Sonar. Exige controle de acesso, retenção definida e processo de remoção.

## 5. O que seria necessário para construir um "SecurityTrails próprio"

Em cima do acima, a SecurityTrails vende três coisas que o FDNS sozinho não entrega:

1. **Histórico de DNS** — é o SCD2 do item 4.2. O modelo é barato (~1 TB/ano), mas o valor vem de **anos** de re-resolução contínua; não existe atalho para cobertura histórica.
2. **WHOIS histórico** — RDAP hoje é grátis, mas o registro de `.com` é redigido desde 2018 (GDPR); o histórico real é justamente onde a SecurityTrails tem vantagem comercial. Snapshot diário de RDAP de ~350–370 milhões de domínios = ~4.200 req/s, inviável na letra; o que se faz é varredura semanal com diff por hash, gravando só a linha que mudou.
3. **API de query** — auth por chave, quota e rate limit por plano, paginação, cache. O padrão já existe no `collector` em escala de um alvo (SQLite + FTS5 + `collector-mcp.py`); para bilhões de linhas, o banco precisa ser colunar (ClickHouse; DuckDB/Parquet para batch; Postgres só até ~100–500 milhões de linhas; o SQLite do `collector` não serve nessa escala).

Vale o ponto econômico: para **um domínio específico**, não é preciso índice global — resolve-se na hora com brute-force + crt.sh + fontes passivas (o `collector` já faz isso). O índice global só compensa para perguntas do tipo "o que existia em 2019 e não existe hoje" ou "qualquer domínio que o cliente pedir".

## 6. Qual é o mais adequado para as suas atividades de pentester

### 6.1 collector — a base, para todo engajamento

- Cobre o ciclo inteiro: passivo (67 fontes) + ativo (bruteforce, zone transfer, NS brute, ASN/PTR sweep, vhost, TLS, crawler/JS, scans) + validação + diff entre execuções + relatório + DB + dashboard + MCP.
- Custo zero e nenhuma dependência de plano de terceiro; você só paga as chaves que decidir usar.
- O dado do cliente e os artefatos ficam na sua máquina — o que simplifica LGPD/contrato e mantém a pegada sob seu controle (o `collector` não é "stealth" por natureza; a escolha de quais fontes ativas rodar é sua).
- Ponto fraco: não tem histórico anterior ao primeiro run contra aquele domínio, e cada fonte individual é mais rasa que o produto dedicado.

### 6.2 SecurityTrails — complemento pago, apenas quando o engajamento justificar

- Use quando a pergunta for histórica: "quais subdomínios existiam nesse domínio em 2019?", "esse host já apontou para fora?", "quais inativos ainda têm CNAME pendente (takeover)?". O `include_inactive=true` da fonte responde boa parte disso.
- Como já é uma fonte do `collector`, o custo de adotar é só a chave em `conf.d/apis-recon.conf`; nada mais muda no fluxo.
- Não justifica assinatura para quem faz poucos engajamentos por mês e já usa crt.sh + wayback + commoncrawl + as 67 fontes: o incremental é o passado profundo, não a descoberta do presente.

### 6.3 Rapid7 FDNS — não usar em engajamento

- Não existe consulta por domínio: o fluxo é baixar 241 GB por snapshot (ou um subconjunto por tipo de registro, ainda dezenas de GB) e filtrar localmente — para descobrir, no fim, o que crt.sh + as fontes do `collector` já teriam dito em segundos.
- Exige conta e respeitar quota de download; o dado é o retrato de uma data, sem histórico entre snapshots.
- O uso legítimo é outro: pesquisa em massa (estatística de DNS, eTLD, medição de internet) ou construir um sensor/índice passivo próprio — e aí o custo é o do item 4, não uma tarefa de engajamento.

### 6.4 Decisão rápida

| Situação | Ferramenta |
| --- | --- |
| Recon de um alvo (cliente ou bug bounty) | `collector` |
| Confirmar/expandir superfície com validação e pegada controlada | `collector` (fontes ativas: bruteforce, ns-brute, asn/ptr-sweep, vhost, takeover) |
| "Como era esse domínio antes de eu testar?" | SecurityTrails (chave em `conf.d/apis-recon.conf`, já integrada) |
| "Quero todos os FQDNs do mundo de ontem" | Rapid7 FDNS — projeto de dados, não de pentest |
| "Quero o meu próprio índice histórico" | caminho do item 7 |

## 7. Se você quiser histórico sem pagar por query — caminho mínimo

1. Sensor passivo próprio: log do seu resolver + ingestão dos CT logs (streaming). É o que mais rende por menos.
2. Banco colunar com `names` (dicionário) + `observations` em SCD2 — os números do item 4.2 (menos de 1 TB/ano).
3. Re-resolução diária apenas do delta de CT + varredura completa semanal do seu universo.
4. Expor como fonte local read-only (`/subdomains?domain=`, `/history?domain=&from=`, `/ip?addr=`) e plugar no `collector` como mais um `sources/*.sh`, com rota no `collector-mcp.py`.
5. Escopo assumido desde o começo: "o histórico do **meu** universo", não "todos os FQDNs do mundo". Cobrir o mundo exige resolver dezenas de bilhões de nomes continuamente — é o negócio do Rapid7/SecurityTrails, não um side project; e é o que eles próprios tiveram que fechar ao público.

## 8. Observações legais e de escopo

- O Project Sonar fechou o acesso público em 10/02/2022 citando mudança regulatória ligada à presença de IP nos dados. Qualquer projeto que armazene "FQDNs do mundo" assume a mesma exposição (GDPR/LGPD): IP e hostname são dados pessoais em parte das jurisdições.
- Num engajamento, o `collector` usa chaves suas contra APIs de terceiros — a consulta em si já sai da sua infraestrutura. Vale respeitar o escopo autorizado no contrato e limitar as fontes ativas conforme o combinado.
- Dado de cliente (artefatos, DB, histórico CSV) deve seguir a política de retenção do seu contrato; o `collector` tem delete explícito de domínio (`-dd|--delete-domains` e a ação de delete do dashboard) para isso.

## 9. Números usados e de onde vêm

- Tamanhos dos arquivos FDNS e quota de download: `sonardata.rapid7.com/sonar.fdns_v2/` e `sonardata.rapid7.com/apihelp/` (snapshot de 19/12/2026).
- Fechamento do acesso público do Project Sonar e histórico de volumes: wiki do Archiveteam (`wiki.archiveteam.org/index.php/Project_Sonar`) e comunicado do Rapid7 de 10/02/2022.
- Volume de certificados: Let's Encrypt / ISRG, relatório de 2025 (~10 milhões de certificados em um dia).
- Throughput de resolução em massa: ZDNS (~90 mil lookups/s com resolver externo, paper de 2023) e comparação ZDNS vs MassDNS (MassDNS até 350 mil qps).
- Modelo de armazenamento, churn e tempos de resolução: contas deste documento a partir dos números acima (3 bilhões de nomes/pares, 10–20 B por nome, 8–16 B por par, 2–10% de churn diário).
