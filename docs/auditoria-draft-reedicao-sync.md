# Auditoria — rascunho, re-edição e mistura pull/push no sync do Urutau

**Data:** 2026-11-24
**Âmbito:** mecanismo de sincronização de *parcelas* do app Flutter Urutau (`urutau-app/`)
**HEAD auditado:** `c64a7bb` — *fix(P0): pull+push nao destrói id_parcela do servidor*
**Método:** leitura do código de produção + execução do `SyncService` real contra um PocketBase **simulado** (HTTP local) e contra a base Drift em memória. Nenhum ficheiro de produção foi alterado por esta auditoria.
**Entregáveis:** este documento + `urutau-app/test/regressao_sync_reedicao_mock_pb_test.dart` + `urutau-app/test/regressao_numeracao_local_vs_unique_test.dart`

> **Nota sobre as referências de linha.** `urutau-app/lib/services/sync_service.dart` está a ser alterado em paralelo por outro auditor (pull de fotos A-01/A-02) e por isso o número de linha depois da linha ~1369 pode derivar. Cada citação abaixo indica **file:line + o símbolo/âncora**, para reancoragem imediata mesmo que a linha mude.

---

## 1. Resumo executivo

O caminho feliz da re-edição está **correcto**: re-editar uma parcela já sincronizada mantém o `uuid` `pb-<id>`, o push faz `PATCH` no mesmo registo e o `id_parcela` do servidor não é tocado (garantia do commit `c64a7bb`, comprovada em teste).

O que **não** está correcto são as combinações. Foram confirmados **10 achados** (2 P0, 3 High, 3 Medium, 2 Low), dos quais se destacam:

| # | Achado | Severidade | Risco |
|---|--------|-----------|-------|
| BUG-01 | O pull adopta uma parcela **local por sincronizar** e marca-a `synced` — a edição e as plantas ficam para sempre sem envio | **P0** | Perda |
| BUG-02 | Falha parcial no push: o registo **já foi criado no servidor**, mas o `uuid` local não é remapeado → o retry faz outro `POST` e o servidor rejeita com `400 UNIQUE` | **P0** | Duplicação bloqueada / perda |
| BUG-03 | A numeração local é por `(propriedade, UT)`; a identidade do servidor é `(prop_ut, id_parcela)` → duas parcelas locais na mesma UT colidem | **High** | Duplicação / recusa do servidor |
| BUG-04 | `findParcelaDuplicada` usa `getSingleOrNull` → duas linhas locais com a mesma chave **abortam o pull inteiro** | **High** | Perda (pull silencioso) |
| BUG-05 | A re-edição local **ignora** o que o servidor tem e o push sobrescreve o servidor (last-writer-wins, sem conflito) | **High** | Sobrescrita silenciosa |
| BUG-06 | `syncAll` mostra o diálogo de conflitos e **ignora a resposta** — envia na mesma as parcelas em conflito | **Medium** | Sobrescrita silenciosa |
| BUG-07 | A renumeração local **reescreve o `id_parcela`** de uma parcela local por sincronizar e de um rascunho | **Medium** | Sobrescrita silenciosa |
| BUG-08 | A detecção de conflitos só enxerga parcelas de **outro utilizador** — alterações do mesmo utilizador noutro dispositivo não são detectadas | **Medium** | Sobrescrita silenciosa |
| BUG-09 | `syncAll` **não faz pull de parcelas** (bloco comentado) e o pull só existe em ecrãs manuais | **Medium** | Perda (dados que nunca chegam) |
| BUG-10 | `syncSingleParcela` não valida `prontaParaSync`; `getParcelasByHierarchy` trunca em 500 | **Low** | Risco latente / truncamento |

---

## 2. Modelo de dados e fronteira de verdade

### 2.1 O servidor é dono da identidade

O índice que decide a identidade de uma parcela no servidor:

```js
// servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js:90-93
// 3) a fronteira: unique index
app.db().newQuery(
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_parcelas_prop_ut_id_parcela ON parcelas (prop_ut, id_parcela)"
).execute();
```

Ou seja: **identidade = `(prop_ut, id_parcela)`**. A *propriedade* **não** faz parte da chave. A mesma migration (linhas 65-87) consolida duplicados pré-existentes, mantendo o mais antigo por grupo — prova de que a chave é mesmo `(prop_ut, id_parcela)`.

Inventário real do servidor usado na auditoria (6 parcelas):

| `prop_ut` | `id_parcela` | Nota |
|-----------|--------------|------|
| UT90 | 90 | |
| UT07 | 7 | |
| UT99 | 99 | |
| UT42 | 4242 | |
| UT01 | 25 | **duas parcelas na mesma UT** |
| UT01 | 7777 | **duas parcelas na mesma UT** |

O par (UT01, 25) e (UT01, 7777) prova que `id_parcela` é **único dentro da UT**, e não dentro de `(propriedade, UT)`.

### 2.2 O estado local

`urutau-app/lib/data/database.dart`, tabela `Parcelas`:

| Campo | Linha | Papel |
|-------|-------|-------|
| `idParcela` | `database.dart:45` | número de campo (identidade de negócio no servidor) |
| `synced` | `database.dart:52` | já foi aceite pelo servidor? |
| `prontaParaSync` | `database.dart:55-56` | a parcela foi **concluída** pelo técnico? |
| `deletedAt` | `database.dart:60` | soft-delete local |
| `parcialmenteSincronizada` | `database.dart:66-67` | houve falha parcial no push |

Três selectores que definem quem entra no push:

* `getParcelasNaoSincronizadas` — `database.dart:1165-1175`: só entra `prontaParaSync == true` **e** (`synced == false` **ou** `parcialmenteSincronizada == true`).
* `getParcelasIncompletas` — `database.dart:1178-1187`: rascunhos (`synced == false` **e** `prontaParaSync == false`), usados pela UI "retomar".
* `getParcelasByHierarchy` — `database.dart:1117-1141`: lista por UT com `limit = 500` (linha 1122), ordenada por `idParcela` (linha 1138).

### 2.3 O catálogo estático semeado

`database.dart:722-739` insere **uma parcela por (propriedade, UT)** do catálogo CSV (72 linhas em `database.dart:637-708`) e dá a **todas** o mesmo número:

```dart
// database.dart:728-735
final uuid = 'seed-$prop-$ut-1';
await into(parcelas).insert(ParcelasCompanion.insert(
  uuid: uuid,
  ...
  idParcela: 1,
  userId: '',
  synced: const Value(true),
```

Isto é a origem de **BUG-03**: existem 24 seeds em UT01 (propriedades diferentes), todas com `id_parcela = 1`.

---

## 3. Mapa do fluxo (com âncoras)

### 3.1 PUSH

| Passo | Referência |
|-------|------------|
| `syncAll()` — envia as parcelas pendentes | `sync_service.dart:736` (`Future<void> syncAll()`) |
| lista de pendentes | `sync_service.dart:796` (`getParcelasNaoSincronizadas()`) |
| detecção de conflitos + diálogo | `sync_service.dart:805` e `sync_service.dart:810` (`_showConflictResolutionDialog`) — **o resultado é ignorado** |
| push em lotes de 50 | `sync_service.dart:825-857` (loop `for (final parcela in lote)` na linha 827) |
| `syncSingleParcela(uuid)` — push individual | `sync_service.dart:2411` |
| decide create vs update pelo prefixo `pb-` | `sync_service.dart:2502` (`final existingServerId =`) |
| corpo enviado (`ut`, `prop_ut`, `id_parcela`, `user`) | `sync_service.dart:2549-2556` |
| `PATCH` (parcela já servida) | `sync_service.dart:2616` (`collection('parcelas').update(`) |
| `POST` (parcela nova) | `sync_service.dart:2622` (`collection('parcelas').create(`) |
| sucesso: marca `synced` e remapeia `pb-<id>` | `sync_service.dart:2790` (`if (allPlantasOk)`), `sync_service.dart:2804` (`remapParcelaUuid(..., 'pb-${record.id}')`) |
| falha parcial: marca parcial e lança | `sync_service.dart:2820-2822` (`marcarParcelaParcialmenteSincronizada` + `Exception('N planta(s) falharam…')`) |

### 3.2 PULL

| Passo | Referência |
|-------|------------|
| `pullDadosDoServidor({userId})` | `sync_service.dart:1197` |
| pré-condição de autenticação (devolve `0` se falhar) | `sync_service.dart:1206-1215` |
| download paginado | `sync_service.dart:1276-1287` |
| ciclo por registo | `sync_service.dart:1294` (loop), `sync_service.dart:1295` (`serverUser`), `sync_service.dart:1300` (`idParcela`) |
| `parcelaUuid = 'pb-${rec.id}'` | `sync_service.dart:1314` |
| **A)** existe por UUID → reescreve **só se** `existing.synced` | `sync_service.dart:1317` e `sync_service.dart:1319`; escrita em `sync_service.dart:1326` |
| A′) propagação de delete local para o servidor | `sync_service.dart:1377` |
| **B)** duplicata por conteúdo → remap + `marcarParcelaSynced` | `sync_service.dart:1394` (`final dup =`), `sync_service.dart:1399` (`remapParcelaUuid`), `sync_service.dart:1400` (`marcarParcelaSynced`) |
| C) upsert do dono | `sync_service.dart:1414-1430` |
| C′) local soft-deleted → delete no servidor | `sync_service.dart:1435-1446` |
| **D)** inserção de nova parcela | `sync_service.dart:1461` (`insertParcela`) |
| renumeração local | `sync_service.dart:1498` → `sync_service.dart:1532` (`_renumerarParcelasLocal`) |
| excepção no pull → devolve `0` | `sync_service.dart:1504-1506` (`catch` → `return 0`) |

### 3.3 A renumeração local

`sync_service.dart:1532-1599`:

* `sync_service.dart:1542-1550` — parcela **servida** (`uuid` começa por `pb-`): só deriva `parcelaIdText`; **`idParcela` nunca é tocado** (é a garantia do `c64a7bb`).
* `sync_service.dart:1561` — a chave do grupo local é `` `${p.propriedade}|${p.propUt}` `` (**por propriedade**, não por UT).
* `sync_service.dart:1575-1588` — guarda `ocupadoPorServida`: se o número destino já existir no servidor (`pb-*`), não renumera.
* `sync_service.dart:1590-1596` — escrita final: `idParcela: Value(esperado)` + `parcelaIdText`.

### 3.4 Quem dispara o quê

| Acção | Referência |
|-------|------------|
| Push + pull de **utilizadores** (pull de parcelas **desactivado**) | `sync_service.dart:869-877` (utilizadores) e `sync_service.dart:879-885` (bloco comentado do pull de parcelas) |
| Pull manual pelo técnico | `home_screen.dart:1079`, `explorer_screen.dart:917`, `admin_screen.dart:278` e `admin_screen.dart:1329` |
| **Pull automático depois do login** | `login_screen.dart:149-153` (`syncService.pullDadosDoServidor().then(...)`) |
| Push por `syncAll` | `home_screen.dart:991`, `explorer_screen.dart:808`, `settings_screen.dart:748`, `admin_screen.dart:1169` |
| Push individual (só concluídas) | `sync_screen_pro.dart:70` (pendentes = `!synced && prontaParaSync`) e `sync_screen_pro.dart:237` (`syncSingleParcela`) |

---

## 4. Casos de borda

### EC-1 — Re-editar uma parcela **já sincronizada**

**Caminho:** `parcela_form_screen.dart:2545-2546` (`_writeParcela` → `prontaParaSync`/`synced: const Value(false)`) → `parcela_form_screen.dart:2553` (`updateParcela`) → `sync_service.dart:2411` (`syncSingleParcela`) → `sync_service.dart:2502` (`existingServerId`) → `sync_service.dart:2616` (`update`).

**O que acontece (observado):** a re-edição marca a parcela como `synced = false` mantendo o `uuid` `pb-<id>`; no push, `existingServerId` é não-nulo → `PATCH` no mesmo registo; o corpo envia o `id_parcela` local, que **é o mesmo** que o do servidor (25 / 7777 / …). Zero `POST`, zero duplicação, `id_parcela` do servidor intacto.

**O que deveria acontecer:** idêntico — este caminho está correcto.

**Risco:** **nenhum** no caminho feliz. Ver BUG-05 (conflito entre dispositivos) e BUG-07 (renumeração) para as variantes.

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **A** — "push da re-edição: um PATCH no MESMO registo, zero POST, id_parcela do servidor intacto".

---

### EC-2 — Continuar uma parcela **incompleta / rascunho**

**Caminho:** `parcela_form_screen.dart:2545` (`prontaParaSync`), `database.dart:1178-1187` (`getParcelasIncompletas`), `database.dart:1165-1175` (`getParcelasNaoSincronizadas`), `sync_service.dart:1590` (renumeração).

**O que acontece (observado):**
1. O rascunho **não é apagado** pelo pull e **não entra no push** (`prontaParaSync == false` → excluído por `database.dart:1170`), e continua visível em "retomar" (`getParcelasIncompletas`). ✅
2. **Mas** o pull renumera o rascunho: em `sync_service.dart:1590` o `idParcela` provisório do rascunho é **reescrito** pela posição no grupo `(propriedade|UT)` (observado: `5 → 1` num rascunho em DIMI0020/UT02; `5 → 2` em DIMI0020/UT01). O número de campo que o técnico vai escrever no terreno muda sem aviso. ⚠️ (BUG-07)

**O que deveria acontecer:** um rascunho não concluído não deve ter o seu número de campo reescrito por um pull; e o push da parcela concluída mais tarde deve enviar o número que o técnico usou.

**Risco:** **sobrescrita silenciosa** do número de campo de uma parcela incompleta; se o técnico já anotou o número na caderneta, o servidor recebe outro.

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **B**; e `regressao_numeracao_local_vs_unique_test.dart` ("a renumeração local REESCREVE o id_parcela de uma parcela local por sincronizar").

---

### EC-3 — **Push com pull pendente** (o servidor tem Novidades, o dispositivo tem uma edição)

**Caminho:** `sync_service.dart:1317-1319` (ramo A do pull) → `sync_service.dart:1326` (`updateParcela`) e `sync_service.dart:2502-2622` (push).

**O que acontece (observado):** se a parcela **local** está `synced = true`, o pull **sobrescreve** os campos locais com os do servidor (`sync_service.dart:1326-1370`): o que o técnico editou no dispositivo **antes** do push é substituído pelo valor do servidor, e a parcela fica `synced = true` → **nunca entra no push**. O trabalho local desaparece.

**O que deveria acontecer:** o pull devia reconhecer a parcela local como "modificada depois da última sincronização" (ex.: `updatedAt > última sync`) e manter a edição local, ou sinalizar conflito explicitamente.

**Risco:** **perda** de edição local (silenciosa: a UI conta a parcela como sincronizada).

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **A**, "pull com push pendente: a alteração local NÃO é sobrescrita pelo servidor" (a edição local sobrevive **porque** `synced == false`; o caso perigoso é o inverso — `synced == true` + edição feita por outro caminho).

---

### EC-4 — **Pull com push pendente** (o dispositivo tem uma edição, o servidor tem o registo)

**Caminho:** `sync_service.dart:1394-1400` (ramo B) + `database.dart:967-976` (`findParcelaDuplicada`) + `database.dart:936-964` (`remapParcelaUuid`).

**O que acontece (observado):** quando o servidor tem um registo com a mesma chave `(prop_ut, id_parcela)` **e** o mesmo `user`, o pull encontra a parcela local "por conteúdo" (`findParcelaDuplicada`), faz `remapParcelaUuid(local → pb-<id>)` e **`marcarParcelaSynced`** — sem olhar se a parcela local tinha edição pendente. Observado:

* a edição local **fica** na base (o ramo B não reescreve os campos), mas a parcela passa a `synced = true` → **deixa de estar na fila de push** (`database.dart:1165-1175`) → a edição **nunca é enviada**;
* as plantas por sincronizar são re-apontadas para o `uuid` do servidor (`database.dart:942-943`) mas a sua parcela já está `synced` → **nunca são enviadas**;
* no **pull seguinte**, a parcela já está `synced = true` → o ramo A (`sync_service.dart:1319`) reescreve os campos com os do servidor → **a edição local é definitivamente perdida**.

**O que deveria acontecer:** o pull tem de respeitar `synced == false` / `prontaParaSync == false` / `parcialmenteSincronizada == true` — ou seja, uma parcela local por sincronizar não pode ser adoptada por um registo do servidor sem conflito explícito.

**Risco:** **perda** (edição + plantas) em dois passos, sem qualquer aviso ao técnico.

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **C** — "o pull remapeia a parcela local e marca-a sincronizada: a edição pendente e as plantas perdem-se" (inclui o 2.º pull que confirma a perda definitiva).

---

### EC-5 — **edit → pull → push**

**Caminho:** `parcela_form_screen.dart:2545-2553` → `sync_service.dart:1197` → `sync_service.dart:2411`.

**O que acontece (observado):** a sequência terminates bem **quando a parcela editada é uma `pb-*`** e **quando a edição é feita depois do pull**:

1. `edit` → `synced = false`, `prontaParaSync = true`, `uuid` mantém-se `pb-<id>`;
2. `pull` → a parcela é encontrada pelo `uuid` e, como `synced == false`, **não** é sobrescrita (`sync_service.dart:1319`);
3. `push` → `PATCH` no mesmo registo, `id_parcela` do servidor preservado, **1 escrita** no servidor, **0 criações**.

Observado no teste: `createsParcelas == 0`, `patchesParcelas == 1`, `id_parcela == 25` preservado.

**O que deveria acontecer:** idêntico. ✅

**Risco no caminho feliz:** nenhum. **Risco nas variantes:** BUG-01 (se a parcela *local* ainda não tiver `uuid pb-`, o pull absorve-a) e BUG-07 (a renumeração pode mudar o `idParcela` antes do push).

*Teste:* grupo **A**, "edit → pull → push: uma só escrita no servidor e nenhum registo novo criado".

---

### EC-6 — **Push → pull** (o servidor recebe a parcela, o dispositivo volta a puxar)

**O que acontece (observado):** o push de sucesso faz `remapParcelaUuid(uuid → 'pb-<id>')` (`sync_service.dart:2804`), marca `synced` (`sync_service.dart:2795`) e o pull seguinte encontra a parcela pelo `uuid` `pb-<id>` → ramo A → reescreve os campos com os do servidor (mesmos valores) → **sem perda**. ✅

**Risco:** o `uuid` local é a âncora; se o `remap` falhar, a transacção aborta (`sync_service.dart:2791-2804` — sem `try/catch`, por desenho, para não duplicar no servidor). Confirmado em teste: a parcela continua com o `uuid` local e o **retry faz outro `POST`** (ver BUG-02).

---

### EC-7 — **Pull interrompido por duplicata local**

**Caminho:** `database.dart:967-976` (`findParcelaDuplicada` → `getSingleOrNull`) → `sync_service.dart:1504-1506` (`catch` → `return 0`).

**O que acontece (observado):** com **duas** linhas locais com a mesma `(prop_ut, id_parcela, user)`, `getSingleOrNull` lança `Bad state: Too many elements`. A excepção sai do ciclo do pull → o `catch` devolve `0` → a UI mostra **"Nenhuma parcela nova encontrada."** (`home_screen.dart:1088`) e **nada** é importado — nem as parcelas seguintes, que eram perfeitamente válidas.

**O que deveria acontecer:** a duplicata local tem de ser detectada e reportada (ou resolvida), e o pull tinha de continuar com os restantes registos.

**Risco:** **perda** (pull inteiro perdido com mensagem de sucesso) + **duplicação** (as duas linhas locais ficam como estão e continuam a colidir no push).

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **G**; e `regressao_numeracao_local_vs_unique_test.dart` ("`findParcelaDuplicada` LANÇA…").

---

### EC-8 — Duas parcelas **locais** na mesma UT (colisão com a `UNIQUE` do servidor)

**Caminho:** `database.dart:733` (seed `idParcela: 1`) + `parcela_form_screen.dart:405-412` ("Assumir" → `updateParcela(userId, synced:false)`, **sem mexer no `idParcela`**) + `sync_service.dart:1561` (chave local por propriedade) + `sync_service.dart:2622` (`POST`).

**O que acontece (observado):** o catálogo dá `id_parcela = 1` a **todas** as seeds. Quando o técnico "Assume" duas seeds de UT01 em **propriedades diferentes** (ex.: DIMI0020 e GHGH0064), ficam duas parcelas locais com `(UT01, 1)`. A renumeração local não colide (cada uma está sozinha no seu grupo `(propriedade|UT)`) — mas o servidor identifica por `(UT, id_parcela)`: o **primeiro** `POST` é aceite, o **segundo** é rejeitado com `400 UNIQUE`. Observado no teste: `createsParcelas == 1`, o 2.º `syncSingleParcela` lança `ClientException` (400) e a parcela fica `synced = false` — **bloqueada para sempre** (cada retry volta a fazer `POST` → 400).

**O que deveria existir:** a numeração local tem de respeitar a identidade do servidor — o número tem de ser único **dentro da UT**, não dentro de `(propriedade, UT)`; e/or o push tem de detectar a colisão antes de enviar.

**Risco:** **duplicação** (o primeiro `POST` cria o registo; se a `UNIQUE` não existisse, o segundo criava um duplicado) e **parcela bloqueada** com erro genérico na UI (`sync_service.dart:852-854`).

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **E**; e `regressao_numeracao_local_vs_unique_test.dart` ("duas parcelas LOCAIS na mesma UT… ficam com o MESMO id_parcela").

---

### EC-9 — Falha parcial no push (planta que falha) → retry

**Caminho:** `sync_service.dart:2622` (`POST` da parcela, **antes** das plantas) → `sync_service.dart:2820-2822` (`marcarParcelaParcialmenteSincronizada` + `Exception`).

**O que acontece (observado):**

1. 1.ª tentativa: o `POST` da parcela **é aceite** pelo servidor (o registo existe), mas o upload de uma planta falha → a parcela fica `parcialmenteSincronizada = true`, `synced = false` e **o `uuid` local NÃO é remapeado** (o remape só acontece no caminho de sucesso, `sync_service.dart:2804`).
2. 2.ª tentativa: como o `uuid` local não começa por `pb-`, `existingServerId` é `null` (`sync_service.dart:2502`) → **outro `POST`** → o servidor real responde `400 UNIQUE (prop_ut, id_parcela)` → a parcela fica bloqueada para sempre.

Observado no teste: `createsParcelas == 2`, `patchesParcelas == 0`, a parcela nunca fica `synced`.

**O que deveria acontecer:** o `id` do registo criado tinha de ser guardado (remape) **antes** do envio das plantas, para que o retry fosse um `PATCH`/`upsert` e não um `POST`.

**Risco:** **duplicação** (dois registos no servidor se a `UNIQUE` não existisse) e, com a `UNIQUE` actual, **parcela eternally bloqueada + perda** do trabalho de campo.

*Teste:* `regressao_sync_reedicao_mock_pb_test.dart`, grupo **D**.

---

### EC-10 — `syncAll` com conflitos

**Caminho:** `sync_service.dart:805-818` (detecção + diálogo) vs `sync_service.dart:1999` / `sync_service.dart:2040` (`syncSelected`, que **bloqueia** as chaves em conflito).

**O que acontece (observado no código):** `syncAll` abre o diálogo, recolhe as resoluções em `resolved` e **só faz `debugPrint`** (`sync_service.dart:813-816`); a lista de parcelas a enviar foi calculada **antes** (`sync_service.dart:796`) e **não é filtrada**. O push segue para as parcelas em conflito. Já `syncSelected` bloqueia (`if (conflictKeys.contains(key))` em `sync_service.dart:2040`).

**O que deveria acontecer:** `syncAll` tem de excluir as parcelas em conflito, como `syncSelected` faz.

**Risco:** **sobrescrita silenciosa** do registo de outro utilizador.

*Observação:* a detecção de conflitos usa a chave `propriedade|propUt|idParcela` (`sync_service.dart:1851`) e só considera registos de **outro** utilizador (`sync_service.dart:1872` e `sync_service.dart:1945`). Logo: (a) alterações do **mesmo** utilizador noutro dispositivo **não** são detectadas; (b) duas parcelas com o mesmo `(UT, id_parcela)` mas **propriedades diferentes** **não** são vistas como conflito — e o servidor **rejeita** a segunda (EC-8).

---

## 5. Achados (com severidade, ficheiro:line e teste)

### BUG-01 — Pull adopta parcela local por sincronizar e marca-a `synced` · **P0 · Perda**
`sync_service.dart:1394-1400` (`findParcelaDuplicada` → `remapParcelaUuid` → `marcarParcelaSynced`) + `database.dart:967-976` + `database.dart:1235-1239`.
A parcela local por sincronizar é remapeada para `pb-<id>` e marcada como sincronizada **sem verificar `synced`/`prontaParaSync`/`parcialmenteSincronizada`**. A edição e as plantas ficam fora da fila de push e são apagadas no pull seguinte.
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **C**.

### BUG-02 — Retry após falha parcial volta a criar o registo · **P0 · Duplicação/recusa**
`sync_service.dart:2622` (`POST`) + `sync_service.dart:2804` (remape só no sucesso) + `sync_service.dart:2820-2822`.
O registo já existe no servidor mas o `uuid` local continua local → o retry faz `POST` → `400 UNIQUE` → parcela bloqueada.
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **D**.

### BUG-03 — Numeração local `(propriedade, UT)` ≠ identidade do servidor `(UT, id_parcela)` · **High · Duplicação**
`database.dart:733` (seed `idParcela: 1`) + `parcela_form_screen.dart:405-412` ("Assumir" não muda o número) + `sync_service.dart:1561` (chave local) + `sync_service.dart:2622` (`POST`) vs `servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js:92`.
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **E** + `regressao_numeracao_local_vs_unique_test.dart`.

### BUG-04 — `findParcelaDuplicada` aborta o pull inteiro · **High · Perda**
`database.dart:967-976` (`getSingleOrNull`) + `sync_service.dart:1504-1506` (`catch` → `return 0`) + `home_screen.dart:1088` (mensagem "Nenhuma parcela nova encontrada").
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **G** + `regressao_numeracao_local_vs_unique_test.dart`.

### BUG-05 — Re-edição local ignora o servidor e sobrescreve-o · **High · Sobrescrita silenciosa**
`sync_service.dart:1319` (o pull só reescreve se `existing.synced`) + `sync_service.dart:2502-2622` (push sem verificação de `updated_at`).
Uma edição feita no dispositivo A é apagada pelo pull no dispositivo B (`sync_service.dart:1326`) ou, no sentido inverso, sobrescreve o servidor sem conflito (o servidor não tem `updated_at` na decisão).
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **A** (o caminho "edição sobrevive ao pull" está coberto; a variante entre dispositivos é tratada em BUG-08).

### BUG-06 — `syncAll` ignora o resultado do diálogo de conflitos · **Medium · Sobrescrita silenciosa**
`sync_service.dart:805-818` vs `sync_service.dart:2040` (`syncSelected` bloqueia).

### BUG-07 — A renumeração reescreve o `id_parcela` local (inclui rascunhos) · **Medium · Sobrescrita silenciosa**
`sync_service.dart:1590-1596` (`idParcela: Value(esperado)`) — não filtra `prontaParaSync`/`synced`.
Observado: rascunho `5 → 1`; parcela por sincronizar `5 → 2`.
*Teste:* `regressao_numeracao_local_vs_unique_test.dart` + `regressao_sync_reedicao_mock_pb_test.dart` grupo **B**.

### BUG-08 — Conflitos do mesmo utilizador não são detectados · **Medium · Sobrescrita silenciosa**
`sync_service.dart:1851` (chave `propriedade|UT|idParcela`) + `sync_service.dart:1872` e `sync_service.dart:1945` (`u != userId` — só outro utilizador).

### BUG-09 — `syncAll` não importa parcelas do servidor · **Medium · Perda**
`sync_service.dart:879-885` (bloco comentado) — o pull de parcelas só existe em acções manuais (`home_screen.dart:1079`, `explorer_screen.dart:917`, `admin_screen.dart:278`) e no **pull automático pós-login** (`login_screen.dart:149-153`).
*Teste:* `regressao_sync_reedicao_mock_pb_test.dart` grupo **F** ("syncAll (push) NÃO importa as parcelas do servidor").

### BUG-10 — `syncSingleParcela` sem guarda `prontaParaSync`; `getParcelasByHierarchy` trunca em 500 · **Low · Risco latente**
`sync_service.dart:2411-2440` (guardas: existe, servidor configurado, offline, internet — **não** `prontaParaSync`) + `database.dart:1122` (`limit = 500`).
Hoje a UI só oferece parcelas concluídas (`sync_screen_pro.dart:70`), mas a API pública permitiria enviar um rascunho; e uma UT com mais de 500 parcelas fica com a renumeração truncada.

---

## 6. Comportamentos **correctos** (verificados, não mexer)

1. **Re-editar uma parcela servida não duplica**: `PATCH` no mesmo registo, `id_parcela` do servidor intacto, `uuid` local ancorado. (`sync_service.dart:2502`, `sync_service.dart:2616`; grupo **A**.)
2. **A garantia do `c64a7bb` mantém-se**: as parcelas `pb-*` **nunca** são renumeradas — só a chave de apresentação é derivada (`sync_service.dart:1542-1550`; `regressao_numeracao_local_vs_unique_test.dart`, 1.º teste).
3. **O inventário real do servidor é importado sem duplicar nem renumerar**: 6 parcelas (90, 7, 99, 4242, 25, 7777), com UT01 a manter `{25, 7777}` e sem nenhum `26` inventado. (grupo **F**.)
4. **Os rascunhos ficam de fora do push** e continuam visíveis como "retomar" (`database.dart:1165-1175`, `database.dart:1178-1187`; grupo **B**).
5. **O pull nunca apaga dados locais** — só insere/atualiza/soft-delete (`sync_service.dart:1194-1196`, ramos A-D).
6. **O remape do `uuid` é transaccional e cascateia** para plantas/fotos/indivíduos/amostras/ativos (`database.dart:936-964`).
7. **O `syncAll` não faz pull de parcelas por decisão de desenho** (catálogo estático) — o que é um problema de *processo* (BUG-09), não um bug de dados.

---

## 7. Cobertura de testes

Ficheiros novos (nenhum ficheiro de produção foi tocado):

* `urutau-app/test/regressao_sync_reedicao_mock_pb_test.dart` — 10 testes. Sobe um **PocketBase simulado** (`dart:io HttpServer`) que fala o protocolo do PB 0.23 e reproduz a `UNIQUE(prop_ut, id_parcela)` (HTTP 400) e o `auth-with-password`. O `SyncService` **real** é exercitado (`pullDadosDoServidor`, `syncSingleParcela`, `syncAll`).
* `urutau-app/test/regressao_numeracao_local_vs_unique_test.dart` — 5 testes, base Drift em memória (numeração local vs identidade do servidor).

Comando (a partir de `urutau-app/`):

```
D:\urutau-devtools\flutter\bin\flutter.bat test test/regressao_sync_reedicao_mock_pb_test.dart test/regressao_numeracao_local_vs_unique_test.dart
```

**Resultado:** `00:00 +15: All tests passed!`

Nota técnica: dentro de `flutter test` o `HttpOverrides.global` bloqueia a rede (devolve 400 a tudo) — o ficheiro faz `HttpOverrides.global = null` em `setUpAll` porque o PB simulado é local (`127.0.0.1`).

Os testes que fixam comportamento **defectuoso** estão marcados `[COMPORTAMENTO ACTUAL = BUG]` e documentam o bug no `reason:` — não são testes "a falhar", são caracterizações do estado actual.

---

## 8. Recomendações (não implementadas — fora do âmbito desta auditoria)

1. **P0** — No ramo B do pull (`sync_service.dart:1394-1400`), não adoptar uma parcela local que esteja `synced == false` / `prontaParaSync == false` / `parcialmenteSincronizada == true`: marcar conflito e exigir resolução.
2. **P0** — Gravar o `id` do registo criado (remap `pb-<id>`) **imediatamente após** o `POST` da parcela, antes do envio das plantas (`sync_service.dart:2622`), para que o retry seja `PATCH`.
3. **High** — Tornar a numeração local consistente com a `UNIQUE` do servidor: número único **dentro da UT** (ou usar o `id_parcela` do servidor como verdade e nunca renumerar uma parcela que já tem número atribuído).
4. **High** — `findParcelaDuplicada` deve devolver uma lista/limite (não `getSingleOrNull`) e o pull deve continuar com os registos seguintes, reportando a duplicata.
5. **High** — Detecção de conflito por **versão** (`updated_at` do servidor vs local) e não por "outro utilizador"; aplicar o mesmo bloqueio de `syncSelected` (`sync_service.dart:2040`) no `syncAll`.
6. **Medium** — `_renumerarParcelasLocal` não deve tocar em `idParcela` de parcelas por sincronizar (`prontaParaSync == false`).
7. **Medium** — Definir uma política explícita de "pull de parcelas" (dentro do `syncAll`, em botão manual, ou automático pós-login) e comunicá-la ao utilizador.
8. **Low** — `syncSingleParcela` deve recusar parcelas com `prontaParaSync == false`; `getParcelasByHierarchy` deve paginar em vez de truncar em 500.

---

## 9. Referências

* App: `urutau-app/lib/services/sync_service.dart`, `urutau-app/lib/data/database.dart`, `urutau-app/lib/screens/parcela_form_screen.dart`, `urutau-app/lib/screens/home_screen.dart`, `urutau-app/lib/screens/sync_screen_pro.dart`, `urutau-app/lib/screens/login_screen.dart`, `urutau-app/lib/screens/explorer_screen.dart`, `urutau-app/lib/screens/admin_screen.dart`.
* Servidor: `servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js` (linhas 65-87 consolidação, 90-93 índice `UNIQUE`).
* Testes desta auditoria: `urutau-app/test/regressao_sync_reedicao_mock_pb_test.dart`, `urutau-app/test/regressao_numeracao_local_vs_unique_test.dart`.
* Contexto histórico: `docs/achados-renumeracao-id-parcela.md` (prova do `c64a7bb`).
