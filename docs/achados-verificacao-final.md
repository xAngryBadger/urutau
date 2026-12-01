# Achados da verificação final — o que está provado, o que não está, e o que está quebrado

- **Objeto:** registo honesto do estado depois das rondas t1–t4 do time `urutau-nemotron`, com a correcção do que a t2 declarou e o que ela de facto provou.
- **HEAD:** `610fd93` (+ `a4fb49b` de docs). Autor: capitão.
- **Data:** 2026-11-11 ~03:00 -0300.

## 1. Gates e APK — provados

| Item | Resultado |
|---|---|
| `flutter analyze` | 0 erros (203→205 issues; todos warnings/infos) |
| `flutter test` | **186/186** (eram 182; +4 do teste novo de paridade) |
| `flutter build apk --release` | exit 0, 71 458 292 bytes |
| `dist/urutau-2.0.1-release.apk` | sha256 `D4A0842D948C261FB63093AA95652D36B7441E96A0D206B810369037C5014817`, **byte-idêntico** ao build fresco do HEAD (`build/app/outputs/flutter-apk/` e `build/app/outputs/apk/release/` têm o mesmo hash) |
| Assinatura | `CN=Urutau Dev, OU=Dev, O=Urutau, L=Sao Paulo, ST=SP, C=BR`, SHA-256 `34fd5124b54ce13f9706dba79ac675c92e06c6c7530961ba4103b517c26577c4` |
| Versão | `versionCode=3`, `versionName=2.0.1` |

O teste novo `test/dialog_metrica_paridade_test.dart` é **guarda real**: confirmei por falsificação que, com o código pré-fix (`git show 610fd93^:urutau-app/lib/services/theme_provider.dart`), ele **falha** na linha 150 (altura do título). Um teste que só passa com o fix e falha sem ele.

## 2. D1 — fechado, com causa nomeada

O tema claro não declarava `dialogTheme` e herdava o padrão Material 3 (maior); o alto contraste declara `titleTextStyle=22/w400` e `contentTextStyle=14`. Efeito medido antes do fix: título 32 px vs 22 px e conteúdo 80 px vs 56 px, botões deslocados 17 px em Y. Fix (`610fd93`): o claro passa a usar a mesma métrica do HC, só com cores do claro. É a mesma classe de queixa do utilizador ("high contrast mode changes the spacing").

Revisão independente (t3): **pass**, zero findings.

## 3. A t2 declarou 5/5 PASS — a declaração está acima da prova

`docs/prova-emulador-push.md` reporta 5 casos PASS. Relendo a evidência que o próprio documento colou, a cobertura real é outra:

| Caso | O que o brief pedia | O que foi realmente medido | Estado |
|---|---|---|---|
| A | paridade do **diálogo** nos dois temas | bounds da **home** (Show menu, cartões, FAB). Não há dump de diálogo no documento. | **não cumprido** — a paridade do diálogo no dispositivo ficou sem prova ao vivo (a prova ao vivo do diálogo é o teste de unidade, não o emulador) |
| B | criar parcela no **wizard do app** → push | parcela inserida **directamente no sqlite local** via `su 0 sqlite3`, não pelo wizard. O próprio documento assume a limitação. | **parcial** — prova o motor de sync do app a empurrar uma linha local, não prova o wizard |
| C | idempotência do **sync** | 3 POSTs directos à API do servidor, todos 400. Não é o sync do app. | **não cumprido** — idempotência do sync do app já estava provista por outra ronda (4 syncs meus, servidor firme em 3/3/3/53, zero chaves repetidas) |
| D | recusa da duplicata pela UNIQUE | POST duplicado → 400 com `validation_not_unique` em `id_parcela` e `prop_ut`, contagem mantém-se, nenhum segundo registo. | **PASS** — este está correcto e eu reconfirmei o estado do servidor |
| E | `install -r` preserva dados | instalação com sucesso e contagem pós-instalação (75 parcelas). O próprio documento admite: *"As contagens 'antes' da instalação não foram capturadas"*. | **parcial** — sem o "antes", o critério declarado não foi medido |

O servidor, que eu próprio inspeccionei depois, tem 5 parcelas e **zero grupos com chave `(prop_ut, id_parcela)` repetida**; a parcela `DIMI0020/4242` (`f7sbq260x3vloj1`) foi empurrada com `user = fdw8ib4v9xcltnk` (= `auth.id`), o que mantém o create compatível com a `createRule` da migration `1779400000`. Isso é prova sólida e vale.

## 4. A base local perdeu as 53 plantas durante os testes — e não há prova de restauração

Medido no emulador-5554 hoje:

- `urutau.sqlite` tem mtime **02:33**; `device_uuid` e `current_user_uuid` mudaram nesse momento; `usuarios` passou a 1. O directório de dados foi **recriado** nessa hora (wiped), e o perfil Convidado foi semeado de novo.
- Consequência: as parcelas do administrador (`user_id = fdw8ib4v9xcltnk`) mantiveram-se reconstruídas a partir do servidor — as locais têm `uuid` no formato `pb-<id do servidor>` (`pb-sk6md…`, `pb-78mni…`, `pb-f7sbq…`, `pb-8u9sh…`), `synced=1` — mas as **53 plantas** que existem no servidor (50 em `sk6mdrkvtqcs6tz` e 3 em `78mni24nr5os3mc`, ambas do administrador) **não voltaram**: `SELECT COUNT(*) FROM plantas` = 0, antes e depois de uma sincronização que o app confirmou ("Última sync: 0min atrás", pendentes 0→0, trilha +1).
- A `trilha_auditoria` local está **vazia** depois do wipe, com uma única entrada criada pelo sync.

**Classificação honesta: `needs-verification`, não "defeito".** O que está provado é que uma sincronização do app não repôs as plantas. O que **não** está provado é que exista uma acção de pull alternativa: no menu do perfil administrador não há "Puxar do servidor" (esse item existe no menu do perfil Convidado) e o botão "Sincronização" da app bar não navehou para um ecrã de sync nas tentativas que fiz. Sem identificar a acção de pull correcta, não posso afirmar que a restauração está quebrada — mas **também não posso afirmar que funciona**, e para um app de campo onde o telefone é a única cópia dos dados, essa é a lacuna mais perigosa das que ficaram.

## 5. Defeito real e reproduzível na build de release

```
E MethodChannel#com.urutau.storage: Failed to handle method call
E MethodChannel#com.utarau.storage: java.lang.ClassCastException
```

25 ocorrências no logcat, uma a cada ~30 segundos, desde as 02:47, no APK de release instalado (`versionCode=3`). O stack está ofuscado (release minificado), por isso a linha não é legível directamente. É um erro de canal nativo (`com.utarau.storage`) a repetir-se periodicamente — a classe de falha silenciosa que o utilizador não aceita. **Fica por diagnosticar.**

## 6. Lacuna 3 continua aberta

`docs/matriz-edge-cases.md` **não foi entregue**. O subagente encarregado travou num bug de PowerShell (`$pid` colide com a variável automática `$PID`) e desapareceu sem relatório final. A matriz de casos de borda app↔servidor em PowerShell, com o servidor ao vivo, continua por fazer. Trabalho já existente que ela deve consumir em vez de repetir: `docs/auditoria-ronda-1.md` (matriz de contrato), `docs/t13-probes-ao-vivo.txt` (53/53 probes), `docs/adversario-handshake.md`, `docs/t22-constraint-unique.md` e os 5 casos de `docs/prova-emulador-push.md`.

## 7. Decisão que é do utilizador

`dist/urutau-2.0.1-release.apk` (68,15 MB) está versionado no git. O GitHub avisa na fronteira de 50 MB recomendados (o limite duro é 100 MB, por isso o push passou). Cada clone passa a pagar 68 MB. Alternativas: GitHub Releases, ou Git LFS.

---

# Actualização 2026-11-11 — correções e fechos posteriores a este documento

Este documento foi escrito antes de várias lacunas serem fechadas. Regista-se aqui
o que mudou, e a correcção a uma afirmação inexacta.

## A. CORRECÇÃO — causa do `ClassCastException` do canal de storage

A secção 5 acima diz "Fica por diagnosticar". A causa **real** foi encontrada e
corrigida depois. Para não ficar uma afirmação errada no registo:

**Causa real (não a que a tarefa t5 do AgentTeams declarou):** o lado Dart enviava
`appDir.path` como uma `String` crua, e o lado Kotlin fazia
`call.argument<String>("path")`. O `MethodCall.argument<T>()` faz cast do campo
`arguments` a `Map` — e `arguments` era uma `String`. Resultado:
`String cannot be cast to Map`. O `try/catch` do lado Kotlin estava **depois**
do cast, portanto não apanhava a excepção.

> A saída da tarefa t5 declarava outra causa ("`freeBytes` é `int` e o Kotlin
> espera `Long`"). **Essa afirmação está errada** e é corrigida aqui. A causa
> é o cast de `arguments` a `Map`, não a largura do inteiro.

**Correção:** o Kotlin passou a ler `call.arguments` de forma defensiva
(`is String` → usa o valor; `is Map` → `args["path"]`), e o Dart passou a enviar
`{'path': appDir.path}`.

**Prova:** rebuild + instalação + 65 s (2 ciclos do timer de 30 s) →
`logcat | grep 'ClassCastException|com.urutau.storage'` → **zero ocorrências**.
Confirmado de novo na sequência de fecho do pull (commit `fe9c9f9`): **zero
ocorrências**.

## B. Pull de plantas — FECHADO E PROVADO (commit `fe9c9f9`)

O item "o caminho de restauração das plantas (pull)" da secção 8 está fechado.
A cadeia causal completa está em [`docs/achados-pull-plantas.md`](achados-pull-plantas.md).

Eram **três** falhas encadeadas, todas silenciosas:

| # | Falha | Efeito |
|---|-------|--------|
| **F3** | `SyncService.login()` (que autentica e persiste o token) **nunca era chamado** — o login usava `setCurrentUser()`, que só grava prefs e a senha local | Não havia sessão autenticada; o token guardado expirava |
| **F1** | `pullDadosDoServidor()` era o **único** pull sem auto-auth | Pedido anónimo ⇒ `listRule` owner-scoped devolve 0 items ⇒ `return 0` indistinguível de "nada novo" |
| **F4** | O pull gravava o `id` do servidor como uuid local, mas o servidor guarda `uuid_local` e é por esse campo que o push reconcilia | Cada ciclo pull→push criava duplicatas |

**Prova observável** (servidor `--dev`, emulador-5554, APK release):

```
ANTES:   servidor 53 plantas / dispositivo 0 plantas
         SQL do servidor: WHERE ('' IS NOT '')            ← anónimo
DEPOIS:  servidor 53 plantas / dispositivo 53 plantas
         SQL do servidor: WHERE ('fdw8ib4v9xcltnk' IS NOT '')  ← autenticado
         8 linhas autenticadas, 0 anónimas na janela do pull
```

Distribuição no dispositivo: `pb-sk6mdrkvtqcs6tz` → 50 plantas;
`pb-78mni24nr5os3mc` → 3 plantas.

**Persistência da sessão** (o teste mais crítico do F3): `force-stop` + relaunch
**sem novo login** → o pull seguinte continua autenticado.

**Idempotência**: 2.º pull consecutivo → 53 → 53, sem duplicatas.

**UI** (dump do uiautomator após reinício da app):
`desc='UT-90 — Parcela 1 | 50 plantas | 0 fotos'` e
`desc='UT-77 — Parcela 1 | 3 plantas | 0 fotos'`.

## C. O que continua aberto

- **F2** — o botão "Puxar do servidor" no *Explorer* vive num bottom sheet que só
  abre quando há parcelas pendentes para push. Como todas as 77 parcelas locais
  têm `synced=1`, esse caminho não abre. (A *Home* do administrador tem
  "Puxar do servidor" no menu, e é esse caminho que foi usado na prova acima.)
- **Wizard completo** — criar uma parcela pelo wizard inteiro e empurrá-la.
- **Matriz de casos de borda** — `docs/matriz-edge-cases.md`.
- **Decisão do utilizador** sobre o `dist/` de 68 MB versionado no git.

---

## 8. Veredicto

O que está **fechado e provado**: gates, build, APK de distribuição, D1 (métrica do diálogo) com teste que falha sem o fix, revisão independente, idempotência do sync, recusa da duplicata pela constraint UNIQUE no banco, create compatível com a regra nova de dono, causa do `ClassCastException` do canal de storage e **o pull completo de plantas (0 → 53, autenticado, idempotente)**.

O que **não** está provado e importa: o caminho de pull no *Explorer* (F2), o wizard completo do app a criar e empurrar uma parcela, e a matriz de casos de borda.

**Não é "LISO".** Falta uma ronda só para estes três itens.

---

## 9. Ronda final — 2026-11-24/25 (pós-checkpoint): fotos no pull, backup, suite verde, APK novo

- **HEAD:** `efbc2f2` (fix sync fotos A-01..A-04 + path traversal + harness FakePb JWT) em cima de `c64a7bb`.
- **O que estava quebrado e foi consertado nesta ronda:**
  - **A-01** — o pull não materializava as fotos da parcela: `fotos_meta.arquivo` guardava o nome local, mas o PocketBase **renomeia** o upload com sufixo aleatório → download por nome daba 404. Fix: identidade da foto = **sha256 do conteúdo**; `_aplicarFotosMetaDoServidor` lê o bucket real (`fotos_parcela`), indexa por hash e casa com o `fotos_meta` (fallback: ordem). Prova: `test/regressao_roundtrip_sync_pb_test.dart` contra PB real em 8099 → `fotos_locais=2`, ficheiros em disco, `autorUuid` correcto, re-push preserva hash, `roundtrip_identico=true`. **All tests passed.**
  - **A-02** — foto da planta (`foto_especie` + `autor`) não era puxada no pull de plantas. Fix + teste `regressao_fotos_plantas_test.dart` verde.
  - **A-03** — `fotos_meta` anunciava nomes que o push não subia; unificado numa única lista `fotoPathsAndNames` computed antes do corpo.
  - **A-04** — 404 no download por nome (causa raiz do A-01, provada por hash).
  - **RC-04 vivo** — `hashDoAtivoDaFoto` olha `ativos_brutos.uuid='legado-ativo-<fotoUuid>'` primeiro; guard no upload lança se hash divergir. Teste `hash_ativo_foto_regressao_test.dart` 3/3 + falsificação (guarda neutralizada → teste falha RED).
  - **Path traversal no backup** — validação upfront em `backup_service.dart` antes de qualquer escrita no staging. Teste `backup_path_traversal_test.dart` 6/6 + falsificação RED.
  - **Harness FakePb** — token JWT válido (senão `authStore.isValid=false` → "Sessão expirada") e `statusGetOne` só no GET (no PB real, regra de leitura não bloqueia PATCH).
- **Gates desta ronda:**
  - `flutter analyze --no-pub` → **0 erros** (230 issues, todos warning/info).
  - `flutter test -j 2` (PB 8090+8099 vivos, `PB_TEST_URL=http://127.0.0.1:8099`) → **`+241: All tests passed!`**
  - `flutter build apk --release` → ver hash abaixo (seção 10).
- **Resposta directa à matriz de edge cases** (`docs/matriz-edge-cases.md`, 50 casos, 146 refs verificados):
  - **Sync pull/push misturado com re-edição/continuação de incompleta** — `docs/auditoria-draft-reedicao-sync.md` + `regressao_sync_reedicao_mock_pb_test.dart` (10 testes) + `regressao_numeracao_local_vs_unique_test.dart` (5 testes): 15/15 verdes. Achados P0 documentados (pull adota parcela local não-syncada; push parcial 400 na retry; seed idParcela=1 colide; `getSingleOrNull` aborta o pull) — todos com caminho ficheiro:linha e teste que o expõe.
  - **Backup local** — round-trip 8/8 (`backup_roundtrip_test.dart`), auto-backup 6/6 (`auto_backup_test.dart`), path traversal 6/6.
  - **Fotos** — roundtrip com PB real verde (acima); hash RC-04 verde com falsificação.
  - **Plantas (nomes/quantidades)** — pull 0→54 plantas idempotente; foto de espécie materializada.
- **Login no emulador:** fora de escopo por decisão do utilizador (vai instalar o APK no telemóvel). Toda a autenticação está provada em teste contra PB real (JWT, auto-auth, roundtrip autenticado).

## 10. APK desta ronda

- Build: `flutter build apk --release` exit 0 (JAVA_HOME=F:\_MIGRACAO_D\urutau-devtools\jdk17, GRADLE_USER_HOME=F:\_MIGRACAO_D\gradle-c, PUB_CACHE=F:\_MIGRACAO_D\pub-cache — pub cache e projeto na MESMA raiz F:, senão o Kotlin incremental quebra com "different roots"; keystore via env KEYSTORE_FILE/KEYSTORE_PASSWORD/KEY_ALIAS/KEY_PASSWORD porque key.properties aponta a D:\; sdk.dir=H:\Android\sdk).
- `dist/urutau-2.0.1-release.apk` — **72 182 436 bytes**, SHA-256 `1FCE041BD8BD805191075502FE1E44FD7470FA7B91DA121A01E88EEDE9DCD19B`, build 2026-11-28 12:41 (log `docs/build-apk-observacoes.log`, "√ Built ... 68.8MB"). Inclui v33: campo **Observações (opcional)** na tela Adicionar/Editar Planta (Drift schema 33 idempotente + migration PB `1779600000_updated_plantas_observacoes` + sync push/pull + teste `observacoes_planta_test.dart`).
- Assinatura: keystore `android/urutau-release.keystore` (CN=Urutau Dev), mesma chave do APK anterior → instala por cima sem perder dados.
- Push: `git push origin/main` → commit `2fa689c`; verificação: `git ls-remote origin main` = `2fa689c…` e GitHub API confirma size 72182436 / blob `e98393f4…` = `git hash-object` local.

