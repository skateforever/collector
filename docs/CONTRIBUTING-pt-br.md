# Contribuindo com o collector

Este documento é o manual de colaboração do collector: como propor, revisar
e integrar uma mudança de forma que outra pessoa — outro contribuidor, ou
você mesmo numa sessão futura sem memória desta — consiga continuar de onde
você parou sem precisar re-derivar o contexto do zero.

Ele pressupõe que você já leu
[`docs/collector_how_works_pt-br.md`](collector_how_works_pt-br.md) (o que o
collector faz) e [`docs/SEQUENCE-DIAGRAM-pt-br.md`](SEQUENCE-DIAGRAM-pt-br.md)
(como ele está montado, arquivo por arquivo). Este guia não repete nenhum dos
dois — ele trata do *processo* em torno de uma mudança, não da arquitetura em
si.

As práticas abaixo adaptam ideias do artigo da Anthropic
["Harness design for long-running applications"](https://www.anthropic.com/research/harness-design-long-running-apps)
— escrito sobre harnesses de agentes de IA, mas os problemas de fundo (viés
de autoavaliação, perda de contexto entre sessões, perguntas vagas do tipo
"isso está bom?", complexidade crescente) se aplicam igualmente a uma base
pequena de contribuidores humanos trabalhando ao longo do tempo, ainda mais
numa que mistura sessões humanas e assistidas por IA.

## 1. Já existe um contrato — use-o, não o reinvente

Antes de escrever código, leia
[SEQUENCE-DIAGRAM §9 "Extension points overview"](SEQUENCE-DIAGRAM-pt-br.md#9-extension-points-overview).
A tabela dessa seção é a resposta já existente do collector para "como é uma
integração correta" — quatro pontos de extensão independentes, cada um com
um arquivo de entrada fixo e um conjunto fixo de lugares onde precisa se
registrar:

| # | Você está adicionando... | Precisa se integrar com |
|---|---|---|
| ① | Uma fonte de descoberta de subdomínio/host | `domains_sources.sh` (sourcing) + `files.sh::joining_subdomains()` (parsing) |
| ② | Um scanner | Loop de sourcing do `collector` + ponto de chamada em `domains_recon.sh`/`url_recon.sh` |
| ③ | Um novo artefato exposto a jusante | `llm_prompt.sh`/`llm_json.sh` + whitelist em `app.py`/`collector-mcp.py` |
| ④ | Uma seção de config, API key ou provedor de notificação | `conf.d/*.conf(.example)` + `check_binaries.sh` se precisar de um binário novo |

§11–§14 trazem o checklist de registro detalhado e o diagrama de sequência
para cada um. Não escreva uma explicação paralela de "como adicionar um
scanner" na descrição de um PR ou num doc novo — linke a seção. Se o que
você está construindo não se encaixa em nenhum dos quatro formatos, isso é
sinal para perguntar antes de codar, não para inventar unilateralmente um
quinto padrão.

**Um exemplo real desse contrato sendo violado e corrigido**: arquivos
`sources/*.sh` rodam dentro da subshell `( source "${f}" ) &` por fonte de
`subdomains_recon()` (ver
[SEQUENCE-DIAGRAM §10.3](SEQUENCE-DIAGRAM-pt-br.md#103-contrato-de-arquivo-intermediário-sourcessh--tmp_dir))
— qualquer função definida ali, pensada para ser chamada depois, do shell
principal, já com essa subshell encerrada, desaparece no instante em que a
subshell termina. `sources/github.sh` costumava definir
`github_repos_scan_and_wordlist`/`github_secrets_scan`/`github_wordlist_build`
junto do seu worker real (`github-src`), o que funcionava até
`subdomains_recon()` paralelizar suas fontes nesse padrão de subshell —
depois disso, toda chamada a `github_secrets_scan` (de `domains_recon.sh`,
logo depois que `subdomains_recon()` retorna) passou a falhar com "command
not found", confirmado num run real. O fix foi mover essas três funções pra
`functions/github_recon.sh` — um arquivo de `functions/` é sourced uma vez,
no início, no shell principal (tabela da §1, linhas ①/②), então funções
definidas ali sobrevivem pro resto do run. Regra prática: se um arquivo de
`sources/*.sh` precisa expor uma função chamável *depois* que
`subdomains_recon()` retorna, essa função não pertence a `sources/`, não
importa quão relacionada esteja aos dados daquela fonte.

## 2. Simplificação é o padrão, não um bônus

A própria introdução do `docs/TODO.md` declara a filosofia vigente do
projeto: nenhuma abstração nova é introduzida para implementar um item do
backlog — sem classes, sem framework de plugin, sem config DSL. O collector
é bash + um arquivo de padrão por integração + uma rota Flask por feature, e
toda extensão é "só mais uma instância desse mesmo molde." Trate isso como
vinculante para contribuições novas também, não só para itens de backlog já
escritos nesse molde.

Concretamente:

- **Não** adicione um loader dinâmico que faz glob em `sources/*.sh` ou
  `scans/*.sh` e registra automaticamente o que encontrar. Os arrays
  explícitos (`source_files` em `domains_sources.sh`, o loop `for scan in
  ...` em `collector`) **são** o mecanismo de extensão, por design — a
  fricção de ter que adicionar uma linha é o que torna "essa fonte está de
  fato cadastrada" uma resposta de um único grep, em vez de um mistério em
  tempo de execução (ver §10.3: "não há registro de plugin nem descoberta
  dinâmica").
- **Não** introduza uma hierarquia de classes ou um wrapper de objeto em
  torno de uma fonte/scanner "para deixar mais extensível." Os esqueletos de
  arquivo em §11.1/§12.1 já são o mecanismo de extensibilidade; uma camada de
  abstração por cima disso cria uma segunda coisa para manter sincronizada
  com o array/loop e uma segunda coisa para o próximo contribuidor aprender.
- **Reuse** o estado compartilhado já existente antes de criar estado novo:
  `curl_options`, `IPv4_regex`/`IPv6_regex`, `notify_options` (§10.1) existem
  justamente para que uma nova integração não invente sua própria política
  de timeout ou regex. Se você se pegar duplicando um desses, esse é o bug a
  corrigir, não motivo para adicionar um sexto array de flags de curl.

Se você genuinamente acredita que algum ponto precisa de mais estrutura do
que o molde atual oferece, diga isso explicitamente na descrição do
commit/PR, com a limitação concreta que você encontrou — não contorne a
convenção silenciosamente.

## 3. Decomponha ao longo dos pontos de extensão existentes, não por arquivo

Os quatro pontos de extensão em §9 são independentes entre si por
construção: uma fonte não sabe que scanners existem, um scanner não sabe da
whitelist de artefatos, mudanças de config não tocam em nenhum dos dois. Se
sua mudança toca em dois deles — por exemplo, um scanner novo (②) **e**
expor sua saída como artefato do dashboard (③) — trate isso como duas
unidades revisáveis:

- Dois commits (ou, no mínimo, dois trechos de diff/parágrafos claramente
  separados numa única mensagem de commit), cada um descritível contra seu
  próprio checklist de ponto de extensão.
- Revise cada metade contra sua própria seção (§12 para o scanner, §13 para
  a exposição do artefato) independentemente, em vez de passar o olho no
  diff inteiro como um bloco só. Um scanner corretamente registrado mas cujo
  artefato está faltando numa das duas cópias da whitelist (`app.py` **e**
  `collector-mcp.py` — ver §13.2, "não esqueça o outro arquivo") é um defeito
  na metade ③, não um vago "quase pronto."

Isso reflete o ponto do artigo sobre decomposição: uma revisão monolítica de
"toda a mudança do takeover-scan" tem mais chance de deixar passar que o
espelho da whitelist do MCP foi esquecido do que uma revisão que percorre
explicitamente o checklist de cada ponto de extensão.

## 4. Escreva a definição de pronto antes de começar, não depois

Antes de começar um item do `docs/TODO.md` (ou qualquer mudança de tamanho
comparável), escreva — na descrição do commit/PR, ou como comentário no
próprio item do backlog antes de tocar no código — duas coisas:

1. **O que "pronto" significa para este item específico.** Não "melhorar as
   fontes que usam API" (vago demais para verificar), mas a afirmação
   concreta e checável: por exemplo, "toda fonte com key em `sources/*.sh`
   imprime uma linha de log `Fail` quando sua chamada curl retorna resposta
   vazia/inválida, seguindo o formato de log padrão em §10.2."
2. **Como você vai verificar isso antes de chamar de pronto.** Nomeie a
   checagem real: qual script você vai rodar contra qual alvo, qual seção do
   doc você vai reler depois de editá-la, qual arquivo em disco você vai
   inspecionar (conteúdo de `tmp_dir`/`report_dir`, uma página do dashboard,
   a resposta de uma chamada de ferramenta MCP) — não "eu testei."

Isso é a versão do tamanho deste projeto do "contrato de sprint" do artigo: o
gerador (você, escrevendo a mudança) e o avaliador (você mesmo revisando
depois, ou outra pessoa) precisam de algo escrito para checar, em vez de
negociar "isso está bom?" depois do fato, sem um alvo compartilhado.

Quando o item estiver de fato pronto, marque-o no `docs/TODO.md` usando a
convenção já existente do próprio arquivo — `~~strikethrough~~ **done — <nota
curta>**` — não invente um esquema de status paralelo (lista de checkbox,
seção separada de "concluídos", marcador diferente). A nota curta deve
nomear o que foi verificado, não só o que foi escrito — por exemplo, "done —
ffuf runs in parallel with gobuster/dirsearch inside webapp_enum()" (um
exemplo já existente no arquivo) em vez de "done — implementado."

## 5. Transforme "isso está correto" num checklist, não numa sensação

"Isso parece certo?" não tem resposta objetiva, e todo mundo (inclusive você
mesmo, relendo seu próprio diff) tende a responder de forma generosa demais.
Substitua por perguntas com resposta sim/não, específicas para o que mudou:

**Código que toca um ponto de extensão** — use a tabela da §9 mais a seção
de checklist correspondente como lista de revisão literal:

- Fonte (①): `<name>.sh` está em `source_files` em `domains_sources.sh`?
  Existe um bloco correspondente `if [ -s "${tmp_dir}/<name>_output.<ext>" ]`
  em `joining_subdomains()`? A API key (se houver) existe **tanto** em
  `apis-recon.conf.example` quanto no `apis-recon.conf` real?
- Scanner (②): `<name>.sh` está no loop `for scan in ...` em `collector`?
  `<name>_scan` é de fato chamada a partir de `domains_recon.sh`/
  `url_recon.sh`? Se recebe um arquivo de URLs como argumento, ele é passado
  posicionalmente como todos os outros scanners (não fixado no código)?
- Exposição de artefato (③): a entrada em `ARTIFACT_KINDS`/`RAW_FILES` está
  presente **tanto** em `app.py` quanto em `collector-mcp.py`? Se ela se
  mescla aos findings, `parse_<name>()` existe nos dois arquivos também?
- Config/secret (④): uma nova dependência binária foi adicionada a
  `check_binaries.sh`? Um segredo novo foi colocado no `conf.d/apis-*.conf`
  correto (recon vs. email) e **não** em `functions.conf`/`operation.conf`?

**Mudanças de documentação** (baseadas na própria prática de acurácia deste
projeto, reformulada de forma que não pressuponha que você tem ferramental
pessoal de alguém):

- `grep -rn` o nome/valor antigo em todo o repositório — não só no arquivo
  que você editou — antes de considerar um rename ou mudança de valor
  default como "atualizado." Árvores ASCII espalhadas, exemplos de comando
  trabalhados e labels de diagrama ficam obsoletos silenciosamente senão.
- Se você tocou num par bilíngue (`*-en-us.md`/`*-pt-br.md`, ou seus
  espelhos HTML), compare as listas de headings dos dois arquivos
  (`grep -n "^#" file-en-us.md` vs. `file-pt-br.md`) e confirme que
  coincidem um a um, mesmos números de seção, mesma ordem. Uma renumeração
  em um idioma que não se propagou para o outro quebra toda referência
  cruzada no arquivo que ficou desatualizado.
- Se um diagrama de sequência/arquitetura retrata o pipeline que você
  mudou, atualize-o explicitamente — não assuma que o ajuste na prosa "já
  cobre isso." Diagramas são a parte mais provável de ficar sem atualização
  porque editá-los dá mais trabalho que editar uma frase.

Escreva critérios de revisão com esse nível de concretude para qualquer
mudança não trivial, mesmo que você seja o único revisor. Um checklist com
nomes reais de arquivo/função é muito mais difícil de passar por acidente do
que um "parece bom para mim."

## 6. Um bloqueador real reprova a revisão — ele não se dilui na média

Não classifique uma mudança como "90% pronta" ou "ok, com um detalhe menor"
quando um dos itens do checklist da §5 falha. Para este projeto, trate estes
como bloqueadores reais, não observações de estilo:

- Uma fonte/scanner/artefato novo que está faltando em **qualquer um** dos
  seus pontos de registro obrigatórios (tabela da §9) — isso não é "uma
  versão menor da feature," é algo invisível para o pipeline e vai produzir
  silenciosamente nada. A §10.3 é explícita sobre isso: uma fonte sem o
  bloco correspondente em `joining_subdomains()` executa sua chamada curl e
  nada a jusante nunca vê o resultado.
- Um artefato cadastrado em `app.py` mas não em `collector-mcp.py` (ou
  vice-versa) — o dashboard e o servidor MCP devem oferecer os mesmos dados;
  uma entrada de whitelist unilateral é uma regressão para quem quer que
  tenha sido deixado de fora, não um "TODO para depois."
- Uma edição de doc que quebra a paridade estrutural bilíngue (contagens/
  números de seção diferentes entre `-en-us` e `-pt-br`, ou entre o espelho
  Markdown e o HTML) — isso corrompe toda referência cruzada depois do ponto
  de divergência, não só o parágrafo que estava sendo atualizado.
- Um segredo novo fixado em `functions.conf`/`operation.conf` em vez de um
  arquivo `apis-*.conf` ignorado pelo git.

Coisas que são reais mas não são bloqueadoras — sinalize, não bloqueie o
merge só por elas: espaçamento inconsistente, uma mensagem de log com
redação levemente diferente do formato padrão da §10.2 (corrija, mas isso
não invalida o resto da mudança), uma oportunidade perdida de reusar um
regex existente quando um novo que também funciona foi escrito (vale uma
nota de follow-up, não um revert).

## 7. Revise seu próprio diff como se outra pessoa fosse revisar — contra o checklist, não contra sua memória de tê-lo escrito

O collector atualmente não tem mais do que um número pequeno de
contribuidores regulares, e boa parte das mudanças chega como commit de uma
única pessoa. Quando não há uma segunda pessoa disponível para revisar antes
do merge, a autorrevisão é o fallback — mas autorrevisão contra *sensação*
é praticamente inútil: pessoas (e sessões assistidas por IA) tendem
consistentemente a avaliar seu próprio trabalho recente de forma mais
generosa do que uma revisão independente faria. Dois ajustes fazem a
autorrevisão solo pegar coisas de fato:

- **Revise contra o checklist da §5, não contra "isso parece certo."** O
  checklist não sabe que você escreveu o código há cinco minutos e já
  acredita que funciona; uma pergunta sim/não como "o espelho de
  `parse_<name>()` está presente em `collector-mcp.py`" ou passa ou não
  passa.
- **Coloque um intervalo entre escrever e revisar.** Releia o diff depois de
  uma pausa — mesmo curta — em vez de imediatamente após escrevê-lo. A
  autorrevisão que pega um ponto de registro esquecido é aquela feita com
  distância suficiente para ler o diff como código desconhecido, não a
  feita enquanto ainda se tem em mente todo o modelo mental de "acabei de
  escrever isso e está certo."
- Se um segundo contribuidor **estiver** disponível, prefira que ele revise
  — mesmo uma passada rápida de alguém que não escreveu a mudança supera uma
  releitura solo cuidadosa, pelo mesmo motivo: essa pessoa não compartilha
  seus pontos cegos sobre o que você assumiu em vez de checar.

## 8. O checklist de revisão em si precisa ser revisitado, não só o código

Se uma revisão (sua ou de outra pessoa) continua deixando passar a mesma
categoria de problema — digamos, o espelho em `collector-mcp.py` continua
sendo esquecido, ou a paridade bilíngue continua escapando — isso é sinal
para adicionar essa checagem exata à lista da §5 explicitamente, não só
corrigir a instância e seguir adiante. O checklist deste documento é uma
ferramenta viva: quando você perceber que ele deixou passar algo real,
estenda-o no mesmo PR que corrige a falha, para que o próximo contribuidor
herde a versão mais afiada em vez de repetir a mesma lacuna.

## 9. Deixando um handoff limpo no meio de uma tarefa

O collector é majoritariamente trabalhado por uma ou poucas pessoas,
frequentemente ao longo de sessões diferentes — incluindo sessões assistidas
por IA que não carregam memória entre si. Parar no meio de uma tarefa com
apenas um modelo mental implícito de "onde eu parei" é a forma mais fácil de
perder o contexto de uma sessão. Antes de parar o trabalho em algo não
trivial, escreva (mensagem de commit, uma nota no item do `docs/TODO.md`, ou
uma nota de rascunho explícita se ainda não estiver pronto para commitar):

- **Qual item** você estava trabalhando (linke a linha/bullet exata do
  `docs/TODO.md`, não parafraseie de memória).
- **O que está de fato pronto** vs. o que está planejado mas não iniciado —
  seja específico sobre quais arquivos foram tocados, não "praticamente
  pronto."
- **O que você verificou** vs. **o que você está assumindo que ainda é
  verdade**. Ex.: "confirmei que a fonte nova parseia corretamente contra um
  domínio real; **não** chequei se o fallback de API key para `.example`
  ainda funciona com ela presente" — a próxima sessão (sua ou de outra
  pessoa) precisa saber quais afirmações são fatos checados e quais são
  suposições não testadas, ou vai perder tempo reverificando as partes já
  checadas e pular a lacuna real.
- Qualquer desvio do plano e por quê, para que a próxima sessão não tente de
  novo, silenciosamente, algo já tentado e rejeitado.

Isso é a ideia do contrato de sprint da §4 aplicada ao contrário: assim como
você escreve o que "pronto" significa antes de começar, escreva o que de
fato é verdade sobre o estado do trabalho antes de parar.

## 10. Este guia em si não é fixo

Estas práticas foram dimensionadas para o estado atual do collector: uma base
pequena de contribuidores, bash + Flask com o contrato de pontos de extensão
em SEQUENCE-DIAGRAM §9–§14 como a coisa mais próxima de uma especificação, e
checagem automatizada mínima — `tests/` (bash puro, bash 3.2/Linux:
`bash tests/run_tests.sh`) mais o CI (`.github/workflows/ci.yml`, que roda
`bash -n`, shellcheck e a suíte). Se algo disso mudar — a suíte crescer, CI
começar a rodar checagens estruturais, a base de contribuidores crescer —
revisite este documento em vez de assumir que ele
ainda é o processo certo. Uma etapa de revisão só merece seu lugar enquanto
pega problemas reais; se uma checagem automatizada futura tornar redundante
um dos itens manuais do checklist da §5, remova-o da lista manual em vez de
manter os dois para sempre.
