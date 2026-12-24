# TODO — pontos de atenção para revisitar

O backlog estruturado que viveu neste arquivo (Etapa 0 até Etapa 4, mais os
itens pontuais — 39 itens numerados no total) foi implementado por completo.
O histórico de cada item — arquivo tocado, decisão de design, teste feito —
não vive mais aqui; está no histórico de commits/PRs de `testing`/`main`.

Este arquivo passa a registrar só o que ficou deliberadamente aberto: uma
decisão que exige confirmação humana antes de qualquer esforço de
implementação, e exclusões de escopo que podem valer a pena revisitar se a
necessidade real aparecer — nenhuma delas é um item pronto pra implementar
direto, cada uma precisa de uma decisão ou de um gatilho concreto primeiro.

## Decisão de arquitetura pendente

**Servidor REST / `POST /trigger` no dashboard.** Expor um único endpoint
que dispara `collector` via subprocess a partir de `support/web-report/app.py`
seria a forma mais simples de dar ao dashboard uma "API própria" — mas isso
introduz execução remota de comando numa aplicação cujos caminhos de leitura
são read-only (`mode=ro` no SQLite, `app.py` nunca executa nada) — a única
escrita que o `app.py` faz hoje é o delete explícito de domínio
(`POST /targets/delete`, equivalente a `-dd|--delete-domains`), uma ação
pontual do operador, não uma superfície de disparo arbitrário. É mudança de
postura de segurança que merece decisão explícita antes de qualquer esforço
de implementação fazer sentido.

**Orquestração host-side (`collector-docker`) baseada em eventos + estado
persistido, em vez de polling + arrays bash.** Ver detalhamento abaixo —
não é um item pronto pra implementar, é uma direção de arquitetura que
só vale a pena avaliar se os sintomas do "porquê" abaixo continuarem
aparecendo.

## O que já está bem ordenado, confirmado em auditoria (2026-12-09, não revisitar)

`takeover_scan` roda antes de `vhost_check` de propósito (comentário
explícito em `domains_recon.sh` — vhost_check tira hosts confirmados de
`domains_without_resolution.txt`, escondendo-os do takeover se rodasse
depois); `infra_cloud_provider_label` roda logo após `infra_data` por ser
zero-scan-novo sobre dado já coletado; `build_llm_prompt` roda antes de
`record_history` de propósito, documentado; a cadeia de dependência entre
flags em `functions/check_execution.sh` está completa, sem aresta
faltando.

## Detalhamento: orquestração host-side baseada em eventos (2026-12-12)

### Por que isso é diferente do resto do projeto

O pipeline dentro do container (`collector`, `functions/*.sh`, `sources/*.sh`,
`scans/*.sh`) roda inteiro como **um processo bash só**, do início ao fim —
`functions/*.sh` são sourced uma vez no boot e ficam vivas pra sempre nesse
processo; `sources/*.sh` rodam em subshells paralelas só durante a etapa de
recon e morrem quando terminam. Toda a complexidade fica dentro da memória
de um processo (bash é bom nisso).

`collector-docker` (host-side, roda fora de qualquer container) é outra
categoria de problema: no modo `-dl`, ele orquestra **múltiplos containers
Docker independentes**, cada um um processo isolado gerenciado pelo daemon
do Docker, não pelo script. Isso introduz 3 dificuldades estruturais que
não existem no lado in-container:

1. **O estado real vive em outro lugar.** O script não sabe se um
   container ainda está rodando — pergunta ao daemon via `docker ps`/
   `docker inspect`, chamadas de IPC/rede pra um processo separado, que
   podem vir vazias/erradas sob carga (`docker ps -f status=running`
   retornando vazio com o container genuinamente ainda rodando — causa
   confirmada, em teste real, de um container `collector-dl-*` ficar
   órfão rodando sem rastreamento, enquanto o script já tinha contado
   "sucesso" pra ele; mitigado em 2026-12-12 com `docker inspect
   .State.Status` como fonte única + contador de 3 tentativas antes de
   desistir, em `_collector_dl_run()`).
2. **Containers não morrem com o script que os lançou** — ao contrário de
   uma subshell interna, que morre com o processo pai. Ótimo pra "deixar
   rodando em background" depois de um Ctrl-C, mas significa que todo
   controle de ciclo de vida (parar, saber o que é seu, limpar) precisa
   ser reconstruído manualmente, sem nada "de fábrica".
3. **"É meu ou é de outro engajamento?"** só é respondível com convenção
   de nome ou metadado explícito, nunca escopo de memória de processo. Um
   filtro de nome mal pensado (`collector-dl-*` batendo em qualquer
   coisa, no `--shutdown` de antes de 2026-12-12) já causou um incidente
   real: matou 11 domínios de um engajamento ativo que não tinham nada a
   ver com o comando disparado.

### 3 direções concretas, não mutuamente exclusivas

- **`docker events` em vez de polling a cada 2s.** O Docker já emite um
  stream de eventos (start/die/...) — consumir isso diretamente
  eliminaria a classe de race do item 1 acima na raiz (nunca pergunta
  "ainda tá rodando?", só reage a "acabou de morrer"), em vez de só
  mitigar com retry como o fix de 2026-12-12 fez.
- **Estado persistido em arquivo, reconciliado contra `docker ps` no
  início.** Hoje, se `collector-docker` morrer (terminal fechado, Ctrl-C
  sem o --shutdown duplo), a memória de "o que eu lancei" desaparece com
  o processo — só sobra a label/nome do container pra reconstruir depois.
  Um arquivo de estado simples (json ou linha-a-linha, um por invocação
  de `-dl`) tornaria isso recuperável: uma nova invocação poderia
  perguntar "o que EU já tinha lançado antes?" em vez de só "o que existe
  no host agora com essa label?".
- **Mover a orquestração pra uma ferramenta dedicada (não bash).** bash
  não tem fila, não tem struct, não tem concorrência real além de job
  control — e ainda fica restrito a bash 3.2 no host (macOS), sem array
  associativo. Um script pequeno em Python/Go só pra essa parte ganharia
  estrutura de dados de verdade sem essas limitações. Não precisa
  substituir `collector-docker` inteiro — só a parte de orquestração de
  múltiplos containers (`_collector_dl_run()`).

### Quando revisitar

Não é urgente — o pipeline de recon em si não tem esse problema (é um
processo só). Só faz sentido investir nisso se os sintomas continuarem
aparecendo com frequência real: containers órfãos mesmo depois do fix de
2026-12-12, operadores perdendo rastro do que lançaram depois de fechar o
terminal, ou o próprio `-dl` crescendo pra orquestrar volumes grandes o
suficiente pra polling a cada 2s virar custo real de CPU/rede no host.
