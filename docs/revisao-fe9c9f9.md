# Revisão adversarial — fixes `c64a7bb` (P0 `id_parcela`), B-01 (path traversal) e B-01 (hash da foto)

**Revisor:** `reviewer-fixes` (agregado ao capitão)
**Data:** 2026-11-27
**Estado exacto revisto:** HEAD `efbc2f2` (base do fix P0: `c64a7bb`), árvore de trabalho limpa em `lib/**` no momento da leitura (`git status` só acusa `docs/achados-verificacao-final.md`, do capitão).
**Método:** adversarial — cada fix foi attacked com um cenário que o parte; cada teste tem **falsificação** (guarda neutralizada → o teste tem de ficar RED).
**Servidor de ensaio:** PocketBase falso em `HttpServer` real (`urutau-app/test/regressao_fake_pb_server.dart`), com o contrato HTTP do PocketBase 0.23.3 (`expand` só com as relations pedidas e existentes, UNIQUE `(prop_ut, id_parcela)` → 400).

---

## 1. Veredicto por fix

| # | Fix | Ficheiros | Veredicto |
|---|-----|-----------|-----------|
| 1 | **P0** — pull/push não destrói o `id_parcela` do servidor (`c64a7bb`) | `lib/services/sync_service.dart` | **NEEDS_REVISION** — o bug principal está fechado e provado (8/8), mas sobram **1 achado ALTO** (UT nova criada + parcela re-apontada quando o servidor tem `ut` vazio — estado **vivo** no servidor actual) e **1 achado MÉDIO** (numeração local por propriedade vs UNIQUE do servidor por UT). |
| 2 | **B-01** — path traversal no restore de ZIP | `lib/services/backup_service.dart` | **PASS** — validação upfront, antes de qualquer escrita; cobertura de `..`, absolutos, separadores alternativos, control chars e efeito real sobre o banco vivo. Falsificação RED (4 testes). |
| 3 | **B-01** — `hashDoAtivoDaFoto` + guard RC-04 no upload | `lib/data/database.dart` + `lib/services/sync_service.dart:2713-2725` | **PASS** — a leitura do hash pela chave real (`uuid = 'legado-ativo-<fotoUuid>'`) está correcta e o guard RC-04 voltou a ter dentes. Falsificação RED (2 testes). **1 achado BAIXO, não bloqueante:** o guard é no-op quando o hash do catálogo é `NULL` (`status='pendente_hash'`). |

**Resumo executivo:** os três fixes fecham os três bugs que alegam fechar. O fix P0 fecha o `id_parcela` (o número de campo que o técnico escreve) e a hierarquia, mas **não** fecha o caso "parcela servida sem `ut`" — que é exactamente o registo `f7sbq260x3vloj1` (4242/DIMI0020) do servidor real. Esse é o D3 noutra forma.

---

## 2. O que está provado (fix 1 — P0 `id_parcela`)

Estado real do servidor (medido em 2026-11-11, `docs/achados-renumeracao-id-parcela.md`):

| uuid | `prop_ut` | `id_parcela` | `ut` |
|------|-----------|--------------|-----|
| `sk6mdrkvtqcs6tz` | UT-90 | 90 | UT-90/Sem propriedade |
| `78mni24nr5os3mc` | UT-77 | 7 | UT-77/Sem propriedade |
| `8zron835bf2h7ih` | Hostil - UT-99 | 99 | UT Hostil/Sem propriedade |
| `f7sbq260x3vloj1` | DIMI0020 | 4242 | **VAZIA** |
| `8u9shhzj8822igs` | UT01 | 25 | UT01/DIMI0020 |
| `8gledj4lszo1wij` | UT01 | 7777 | UT01/DIMI0020 |

Com o fix aplicado, **pull + push** contra este estado:

- os 6 `id_parcela` sobrevivem ao pull (90/7/99/4242/25/7777) — `sync_service.dart:1337-1350` (auto-cura por UUID) + `:1553-1561` (as servidas não são renumeradas);
- a hierarquia sobrevive: 25 e 7777 → DIMI0020/UT01; 90 → Sem propriedade/UT-90; 99 → `Hostil - UT-99` **inteiro** (o UT não é partido em 'Hostil' + 'UT-99');
- o `expand=ut,ut.propriedade` é pedido **sempre** — sonda E download (`sync_service.dart:1236-1292`); o bug medido (sonda com expand, download sem) está fechado;
- o push de uma parcela já servida **não** recria a UT: zero `POST /api/collections/uts/records`, e o `PATCH` reenvia `ut=3juq54zjf9sjky8`, `id_parcela=7777`, `prop_ut=UT01`.

---

## 3. Achados

### F-01 — ALTA — parcela servida com `ut` vazio no servidor: o push cria uma UT nova e re-aponta a parcela

- **Onde:** `urutau-app/lib/services/sync_service.dart:2569-2582` (`_utIdDoServidor`) e `:2617-2620` (fallback que resolve/cria a UT).
- **Problema:** `_utIdDoServidor` devolve `null` em três situações **indistinguíveis**: (a) o registo não tem `ut`; (b) o registo não existe; (c) **a leitura falhou** (`catch` em `:2577-2581` engole o erro e devolve `null`). Em (a) e (c) o push cai no fallback de `:2617-2620`, que resolve/cria a propriedade e a UT **pela hierarquia local** e re-aponta a parcela para essa `ut`.
  O registo `f7sbq260x3vloj1` (4242 / DIMI0020) está em (a): `ut` vazia ⇒ sem `expand` ⇒ `_parseParcelaHierarchy` (`:1171-1196`) cai no ramo *flat* ⇒ localmente `propriedade=''`, `propUt='DIMI0020'` ⇒ o push usa `propName='Sem propriedade'` ⇒ **cria a UT 'DIMI0020' sob 'Sem propriedade'** e faz `PATCH parcelas.f7sbq260x3vloj1` com a `ut` nova.
  Isto é a classe exacta do bug D3 que o fix diz fechar (UT duplicada + parcela re-apontada), medida ao vivo em 2026-11-11 (UT `bkanb5h81yg10dc` criada, parcela `8gledj4lszo1wij` re-apontada) — agora noutro registo. **O estado é vivo no servidor actual.**
- **Correcção exigida:** o servidor tem de ser o dono **sem ambiguidade**. O push de uma parcela `pb-*` tem de distinguir os três casos:
  1. `ut` lida e não-vazia → usar essa `ut` (comportamento actual, correcto);
  2. `ut` lida e **vazia** → **não** criar UT: ou o servidor tem de ser corrigido (dados), ou o push tem de abortar com erro explícito ("parcela servida sem hierarquia — pedir apoio"), **nunca** inventar uma UT nova;
  3. leitura falhou → **abortar** o push (retry) em vez de cair no caminho de criação. `_utIdDoServidor` deve devolver um resultado tipado (`_UtServidor {ok, id, vazia}`) em vez de `String?`.
  Teste que expõe: `test/regressao_id_parcela_pull_push_test.dart` — caso "parcela SEM `ut` no servidor (4242/DIMI0020)".

### F-02 — MÉDIA — a numeração local é por (propriedade|UT) mas a UNIQUE do servidor é por (prop_ut, id_parcela)

- **Onde:** `urutau-app/lib/services/sync_service.dart:1572` (`final localKey = '${p.propriedade}|${p.propUt}';`) e a verificação de ocupado em `:1586-1590` (só considera parcels com o **mesmo** `propUt`).
- **Problema:** duas parcelas **locais** em propriedades diferentes da **mesma** UT (ex.: PROP_A/UT01 e PROP_B/UT01) são numeradas 1..N **em separado** → ambas ficam com `idParcela=1`. O servidor tem UNIQUE `(prop_ut, id_parcela)` (`servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js`) e o push envia `prop_ut` **só com o código da UT** ('UT01') → a segunda é rejeitada com **400 UNIQUE**. O servidor falso reproduz a constraint: o `PATCH` da segunda devolve 400 e o `syncSingleParcela` propaga a exceção → a parcela fica por sincronizar, sem número no servidor.
- **Correcção exigida:** a chave de numeração local tem de ser a **mesma** do servidor — `prop_ut` (código da UT) — e não `propriedade|propUt`. Alternativa: manter a chave local por propriedade, mas escolher os números livres **contra o conjunto (prop_ut, id_parcela) já usado no servidor** (a reconciliação já consulta o servidor). O push tem de detectar o 400 UNIQUE e reportar "número já usado na UT X" em vez de falhar opaco.
- **Teste que expõe:** `test/regressao_id_parcela_pull_push_test.dart` — caso "duas parcelas locais de propriedades diferentes na mesma UT".

### F-03 — BAIXO (não bloqueante) — o guard RC-04 é no-op quando o hash do catálogo é NULL

- **Onde:** `urutau-app/lib/services/sync_service.dart:2717` (`if (doCatalogo != null && hashDoUpload != null && hashDoUpload != doCatalogo)`) e `urutau-app/lib/data/database.dart:2230-2243` (`_sincAtivosBrutos` insere a linha do catálogo **sem** `sha256` → NULL, `status='pendente_hash'`).
- **Problema:** o fix do hash melhorou muito (a linha viva agora é encontrada pela chave `legado-ativo-<fotoUuid>`), mas o guard só dispara quando **ambos** os hashes existem. Uma fotocujo catálogo ficou em `status='pendente_hash'` (hash NULL — por exemplo registos legados, ou linhas criadas por `registrarFotoCatalogo` sem `registrarHashDoAtivo` posterior) sobe **sem qualquer verificação de integridade**: o guard passa em silêncio.
  Nota: para as fotos puxadas do servidor o caminho está coberto — `garantirFotoParcela` regista o hash do servidor (`database.dart:1423-1430`) e o A-04 calcula o hash do conteúdo baixado (`sync_service.dart:2347-2364`), logo o guard tem dentes no round-trip. O buraco fica nas linhas de catálogo sem hash.
- **Correcção exigida (opcional, baixa):** no push, quando `doCatalogo == null` **e** o ficheiro existe localmente, calcular o hash do ficheiro e gravá-lo no catálogo (`registrarHashDoAtivo`) — ou então abortar com "hash em falta" em vez de subir às cegas. O `status='pendente_hash'` existe exactamente para marcar esse estado e ninguém o escala.
- **Teste que expõe:** `test/hash_ativo_foto_regressao_test.dart` (caso "uma foto SEM hash registado devolve null (nao inventa)") — cobre o comportamento actual, **não** a lacuna acima.

---

## 4. Verificações executadas (comandos + output real)

Todas as execuções foram feitas em `F:\_MIGRACAO_D\projetos\urutau\urutau-app` com o SDK `F:\_MIGRACAO_D\urutau-devtools\flutter\bin\flutter.bat` (o `D:` deixou de estar montado durante a revisão — ver §6).

### 4.1 Fix P0 — pull + push contra os 6 registos críticos do servidor

```
> flutter test --no-pub test\regressao_id_parcela_pull_push_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/urutau/urutau-app/test/regressao_id_parcela_pull_push_test.dart
00:00 +0: (setUpAll)
00:00 +0: P0 — o pull preserva a identidade do servidor os 6 id_parcela do servidor sobrevivem ao pull (90/7/99/4242/25/7777)
00:00 +1: P0 — o pull preserva a identidade do servidor a hierarquia (propriedade + UT) do servidor também sobrevive
00:00 +2: P0 — o pull preserva a identidade do servidor o download real pede `expand=ut,ut.propriedade` SEMPRE (sonda e download)
00:00 +3: P0 — o pull preserva a identidade do servidor não há duplicados locais de (propUt, idParcela) depois do pull
00:00 +4: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia parcela COM `ut` no servidor: nenhum POST /uts e o PATCH mantém a `ut`
00:00 +5: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia ACHADO (alta) — parcela SEM `ut` no servidor (4242/DIMI0020): o push CRIA uma UT nova e re-aponta a parcela
00:00 +6: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia VERIFICADO — se a LEITURA da `ut` do servidor falha (403 no GET), o push não quebra: a hierarquia local re-resolve a MESMA UT e o PATCH mantém-na (o "dono" não é descartado)
Aviso: não foi possível ler a UT do servidor para 8gledj4lszo1wij: ClientException: {url: http://127.0.0.1:49492/api/collections/parcelas/records/8gledj4lszo1wij, isAbort: false, statusCode: 403, response: {code: 403, message: harness: falha simulada na leitura do registo, data: {}}, originalError: null}
00:00 +7: P0 — a numeração local tem de respeitar a UNIQUE (prop_ut, id_parcela) ACHADO (média) — duas parcelas locais de propriedades diferentes na mesma UT acabam com o MESMO id_parcela e o servidor rejeita a 2ª
00:00 +8: (tearDownAll)
00:00 +8: All tests passed!
```

### 4.2 Suite já existente do P0 (8 testes, base `c64a7bb`)

```
> flutter test --no-pub test\renumeracao_id_parcela_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/urutau/urutau-app/test/renumeracao_id_parcela_test.dart
00:00 +0: P0 — _renumerarParcelasLocal não destrói id_parcela do servidor parcela servida (pb-*) mantém o id_parcela do servidor após renumeração
00:00 +1: P0 — _renumerarParcelasLocal não destrói id_parcela do servidor REPRODUÇÃO do bug P0: seeds locais na mesma UT não empurram a parcela servida de 7777 para 26
00:00 +2: P0 — _renumerarParcelasLocal não destrói id_parcela do servidor parcela servida mantém id_parcela mesmo quando a UT tem outras locais
00:00 +3: P0 — _renumerarParcelasLocal não destrói id_parcela do servidor a renumeração LOCAL está viva: parcelas locais da mesma (propriedade, UT) são renumeradas 1..N
00:00 +4: P0 — _renumerarParcelasLocal não destrói id_parcela do servidor parcelaIdText (apresentação) continua sequencial e independente do id_parcela
00:00 +5: P0 — pull repõe id_parcela a partir do servidor (auto-cura) parcela já existente e sincronizada tem o id_parcela reposto pelo servidor
00:00 +6: P0 — pull não perde a hierarquia propriedade/UT _parseParcelaHierarchy usa o caminho normalizado quando expand["ut"] existe mesmo que expand["ut.propriedade"] falte
00:00 +7: P0 — pull não perde a hierarquia propriedade/UT a detecção de schema não pode depender de UMA única parcela de amostragem
00:00 +8: All tests passed!
```

### 4.3 Fix B-01 — path traversal no restore

```
> flutter test --no-pub test\backup_path_traversal_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/urutau/urutau-app/test/backup_path_traversal_test.dart
00:00 +0: B-01 — path traversal no restore de ZIP rejeita `..` em qualquer segmento
00:00 +1: B-01 — path traversal no restore de ZIP rejeita caminhos absolutos
00:00 +2: B-01 — path traversal no restore de ZIP rejeita separadores alternativos que escapam do staging
00:00 +3: B-01 — path traversal no restore de ZIP rejeita string vazia
00:00 +4: B-01 — path traversal no restore de ZIP ACEITA caminhos legítimos
00:00 +5: B-01 — EFEITO: um ZIP malicioso não toca no banco vivo ZIP com `fotos/../urutau.sqlite` é rejeitado e o banco vivo fica intacto
00:00 +6: All tests passed!
```

### 4.4 Fix B-01 — hash do activo da foto (RC-04)

```
> flutter test --no-pub test\hash_ativo_foto_regressao_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/urutau/urutau-app/test/hash_ativo_foto_regressao_test.dart
00:00 +0: hashDoAtivoDaFoto devolve o hash gravado ao registar uma foto (bug: filtro por entidadeUuid=fotoUuid e papel=derivado nunca casa)
00:00 +1: o hash e' procurado pelo uuid do ACTIVO (legado-ativo-<fotoUuid>), nao por entidadeUuid
00:00 +2: uma foto SEM hash registado devolve null (nao inventa)
00:00 +3: All tests passed!
```

### 4.5 Analise estática dos ficheiros de teste

```
> flutter analyze --no-pub test\regressao_fake_pb_server.dart
Analyzing regressao_fake_pb_server.dart...
No issues found! (ran in 2.2s)
```

---

## 5. Falsificação (a prova de que os testes mordem)

Metodologia: o `urutau-app` foi **copiado** para `F:\_MIGRACAO_D\projetos\_falsificacao_urutau` (fora do repositório — `lib/**` do repo **não** foi tocado em nenhum momento), com `flutter pub get --offline`, e cada guarda foi neutralizada **na cópia**. A cópia foi apagada no fim. Resultado exigido: **RED**.

### 5.1 Guarda do path traversal OFF → 4 testes RED

Neutralização (cópia): `backup_service.dart:501-503` → `return true;` no topo de `_caminhoSeguroDentroDoStaging`.

```
> flutter test --no-pub test\backup_path_traversal_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/backup_path_traversal_test.dart
00:00 +0: B-01 — path traversal no restore de ZIP rejeita `..` em qualquer segmento
00:00 +0 -1: B-01 — path traversal no restore de ZIP rejeita `..` em qualquer segmento [E]
  Expected: false
    Actual: <true>
  esta é a entrada que escrevia no banco vivo

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\backup_path_traversal_test.dart 37:7           main.<fn>.<fn>

00:00 +0 -1: B-01 — path traversal no restore de ZIP rejeita caminhos absolutos
00:00 +0 -2: B-01 — path traversal no restore de ZIP rejeita caminhos absolutos [E]
  Expected: false
    Actual: <true>

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\backup_path_traversal_test.dart 47:7           main.<fn>.<fn>

00:00 +0 -2: B-01 — path traversal no restore de ZIP rejeita separadores alternativos que escapam do staging
00:00 +0 -3: B-01 — path traversal no restore de ZIP rejeita separadores alternativos que escapam do staging [E]
  Expected: false
    Actual: <true>
  o Windows trata `\` como separador

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\backup_path_traversal_test.dart 55:7           main.<fn>.<fn>

00:00 +0 -3: B-01 — path traversal no restore de ZIP rejeita string vazia
00:00 +1 -3: B-01 — path traversal no restore de ZIP ACEITA caminhos legítimos
00:00 +2 -3: B-01 — EFEITO: um ZIP malicioso não toca no banco vivo ZIP com `fotos/../urutau.sqlite` é rejeitado e o banco vivo fica intacto
00:00 +2 -4: B-01 — EFEITO: um ZIP malicioso não toca no banco vivo ZIP com `fotos/../urutau.sqlite` é rejeitado e o banco vivo fica intacto [E]
  Expected: contains 'inseguro'
    Actual: 'restauração marcada. feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup).'
     Which: does not contain 'inseguro'
  o restore tem de reportar a rejeição, msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\backup_path_traversal_test.dart 150:7          main.<fn>.<fn>

00:00 +2 -4: Some tests failed.

Failing tests:
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/backup_path_traversal_test.dart: B-01 — EFEITO: um ZIP malicioso não toca no banco vivo ZIP com `fotos/../urutau.sqlite` é rejeitado e o banco vivo fica intacto
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/backup_path_traversal_test.dart: B-01 — path traversal no restore de ZIP rejeita `..` em qualquer segmento
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/backup_path_traversal_test.dart: B-01 — path traversal no restore de ZIP rejeita caminhos absolutos
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/backup_path_traversal_test.dart: B-01 — path traversal no restore de ZIP rejeita separadores alternativos que escapam do staging
```

### 5.2 Leitura do hash pelo filtro antigo OFF → 2 testes RED

Neutralização (cópia): `database.dart:1581-1599` → `hashDoAtivoDaFoto` volta ao filtro antigo `entidadeUuid = fotoUuid AND papel = 'derivado'` (que nunca casava).

```
> flutter test --no-pub test\hash_ativo_foto_regressao_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/hash_ativo_foto_regressao_test.dart
00:00 +0: hashDoAtivoDaFoto devolve o hash gravado ao registar uma foto (bug: filtro por entidadeUuid=fotoUuid e papel=derivado nunca casa)
00:00 +0 -1: hashDoAtivoDaFoto devolve o hash gravado ao registar uma foto (bug: filtro por entidadeUuid=fotoUuid e papel=derivado nunca casa) [E]
  Expected: not null
    Actual: <null>
  o hash gravado tem de ser legivel — sem isto o guard de upload no sync fica permanentemente desactivado

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\hash_ativo_foto_regressao_test.dart 90:5       main.<fn>

00:00 +0 -1: o hash e' procurado pelo uuid do ACTIVO (legado-ativo-<fotoUuid>), nao por entidadeUuid
00:00 +0 -2: o hash e' procurado pelo uuid do ACTIVO (legado-ativo-<fotoUuid>), nao por entidadeUuid [E]
  Expected: 'fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108'
    Actual: <null>
     Which: not an <Instance of 'String'>

  package:matcher                                     expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\hash_ativo_foto_regressao_test.dart 131:5      main.<fn>

00:00 +0 -2: uma foto SEM hash registado devolve null (nao inventa)
00:00 +1 -2: Some tests failed.

Failing tests:
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/hash_ativo_foto_regressao_test.dart: hashDoAtivoDaFoto devolve o hash gravado ao registar uma foto (bug: filtro por entidadeUuid=fotoUuid e papel=derivado nunca casa)
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/hash_ativo_foto_regressao_test.dart: o hash e' procurado pelo uuid do ACTIVO (legado-ativo-<fotoUuid>), nao por entidadeUuid
```

### 5.3 Guarda `pb-*` da renumeração OFF → 2 testes RED (com o valor do servidor a ser destruído)

Neutralização (cópia): `sync_service.dart:1553` → `if (false && p.uuid.startsWith('pb-'))`.

```
> flutter test --no-pub test\regressao_id_parcela_pull_push_test.dart
00:00 +0: loading F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/regressao_id_parcela_pull_push_test.dart
00:00 +0: (setUpAll)
00:00 +0: P0 — o pull preserva a identidade do servidor os 6 id_parcela do servidor sobrevivem ao pull (90/7/99/4242/25/7777)
00:00 +0 -1: P0 — o pull preserva a identidade do servidor os 6 id_parcela do servidor sobrevivem ao pull (90/7/99/4242/25/7777) [E]
  Expected: <90>
    Actual: <1>
  pb-sk6mdrkvtqcs6tz: id_parcela do servidor não pode ser reescrito

  package:matcher                                      expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\regressao_id_parcela_pull_push_test.dart 185:9  main.<fn>.<fn>

00:00 +0 -1: P0 — o pull preserva a identidade do servidor a hierarquia (propriedade + UT) do servidor também sobrevive
00:00 +1 -1: P0 — o pull preserva a identidade do servidor o download real pede `expand=ut,ut.propriedade` SEMPRE (sonda e download)
00:00 +2 -1: P0 — o pull preserva a identidade do servidor não há duplicados locais de (propUt, idParcela) depois do pull
00:00 +3 -1: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia parcela COM `ut` no servidor: nenhum POST /uts e o PATCH mantém a `ut`
00:00 +3 -2: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia parcela COM `ut` no servidor: nenhum POST /uts e o PATCH mantém a `ut` [E]
  Expected: <7777>
    Actual: <3>
  o PATCH tem de reenviar o id_parcela do servidor (campo número)

  package:matcher                                      expect
  package:flutter_test/src/widget_tester.dart 473:18  expect
  test\regressao_id_parcela_pull_push_test.dart 275:7  main.<fn>.<fn>

00:00 +3 -2: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia ACHADO (alta) — parcela SEM `ut` no servidor (4242/DIMI0020): o push CRIA uma UT nova e re-aponta a parcela
00:00 +4 -2: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia VERIFICADO — se a LEITURA da `ut` do servidor falha (403 no GET), o push não quebra: a hierarquia local re-resolve a MESMA UT e o PATCH mantém-na (o "dono" não é descartado)
00:00 +5 -2: P0 — a numeração local tem de respeitar a UNIQUE (prop_ut, id_parcela) ACHADO (média) — duas parcelas locais de propriedades diferentes na mesma UT acabam com o MESMO id_parcela e o servidor rejeita a 2ª
00:01 +6 -2: (tearDownAll)
00:01 +6 -2: Some tests failed.

Failing tests:
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/regressao_id_parcela_pull_push_test.dart: P0 — o pull preserva a identidade do servidor os 6 id_parcela do servidor sobrevivem ao pull (90/7/99/4242/25/7777)
  F:/_MIGRACAO_D/projetos/_falsificacao_urutau/test/regressao_id_parcela_pull_push_test.dart: P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia parcela COM `ut` no servidor: nenhum POST /uts e o PATCH mantém a `ut`
```

### 5.4 Limpeza da cópia

```
> $dst = (Resolve-Path 'F:\_MIGRACAO_D\projetos\_falsificacao_urutau').Path
> Remove-Item -Recurse -Force $dst
REMOVIDO: F:\_MIGRACAO_D\projetos\_falsificacao_urutau
> Test-Path F:\_MIGRACAO_D\projetos\_falsificacao_urutau
False
```

---

## 6. Notas, limitações e reprodutibilidade

- **Nenhum ficheiro de produção foi tocado.** `git status` no fim: apenas `docs/achados-verificacao-final.md` (do capitão). Todas as neutralizações foram feitas numa cópia fora do repositório, já apagada.
- **O `D:` ficou desmontado a meio da revisão** (o `D:\urutau-devtools\flutter\bin\flutter.bat` deixou de responder). Usei `F:\_MIGRACAO_D\urutau-devtools\flutter\bin\flutter.bat`, que é a mesma instalação via subst. Sem este desvio, os comandos acima não correm.
- **O harness falso não substitui o servidor real.** Reproduz o contrato HTTP (expand selectivo, UNIQUE 400, multipart), mas o veredicto final do fix P0 deve ser confirmado contra o PocketBase real (8090/8099) com o registo `f7sbq260x3vloj1` — o cenário F-01 é o cenário vivo.
- **Ficheiros escritos por esta revisão:**
  - `urutau-app/test/regressao_id_parcela_pull_push_test.dart` (8 testes — pull/push end-to-end com os 6 registos críticos)
  - `urutau-app/test/regressao_fake_pb_server.dart` (harness PocketBase falso; **JWT válido** e `statusGetOne` só no GET, corrigido pelo capitão em `efbc2f2`)
  - `docs/revisao-fe9c9f9.md` (este documento)
- **Não alterados por ordem explícita:** `lib/**`, `docs/matriz-edge-cases.md`, `docs/auditoria-draft-reedicao-sync.md`.
