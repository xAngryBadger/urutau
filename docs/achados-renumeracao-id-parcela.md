# ACHADO P0 — `_renumerarParcelasLocal()` destrói o `id_parcela` do servidor

> Data: 2026-11-11 · Severidade: **P0 (corrupção de dados no servidor)** ·
> Descoberto por: prova ao vivo durante a validação final da matriz de sincronização.
> Componente: `urutau-app/lib/services/sync_service.dart`
> Classificação Aegis: *Bug / regressão de contrato de persistência* — dono canónico:
> **o servidor** (`parcelas.id_parcela`, constraint UNIQUE `(prop_ut, id_parcela)`).

---

## 1. Sintoma observável

Após um ciclo **pull → push** de uma única parcela, o número de campo da parcela
**no servidor** deixou de ser o que o técnico criou.

### 1.1 Servidor ANTES do push

```
GET /api/collections/parcelas/records?perPage=200
sk6mdrkvtqcs6tz | prop_ut=UT-90      | id_parcela=90
78mni24nr5os3mc | prop_ut=UT-77      | id_parcela=7
8zron835bf2h7ih | prop_ut=Hostil - UT-99 | id_parcela=99
f7sbq260x3vloj1 | prop_ut=DIMI0020   | id_parcela=4242
8u9shhzj8822igs | prop_ut=UT01       | id_parcela=25
8gledj4lszo1wij | prop_ut=UT01       | id_parcela=7777   <-- criado pelo wizard hoje
```

### 1.2 BD local APÓS o pull (antes do push)

```sql
-- adb shell su 0 sqlite3 '/data/data/com.urutau.app/app_flutter/urutau.sqlite'
SELECT uuid, propriedade, prop_ut, id_parcela, synced FROM parcelas
 WHERE uuid NOT LIKE 'seed-%';

pb-f7sbq260x3vloj1||DIMI0020|1|1
pb-78mni24nr5os3mc||UT-77|1|1
pb-sk6mdrkvtqcs6tz||UT-90|1|1
pb-8zron835bf2h7ih||UT-99|1|1
pb-8u9shhzj8822igs||UT01|25|1
pb-8gledj4lszo1wij||UT01|26|1     <-- 7777 virou 26; propriedade ficou VAZIA
```

Comparação local ↔ servidor: **todos** os números de campo foram reescritos
(`1↔90`, `1↔7`, `1↔99`, `1↔4242`, `26↔7777`).

### 1.3 UI (prova de que o número errado chegou ao utilizador)

```
android.view.View [16,160][304,276]  desc='UT01 — Parcela 26 | 1 plantas | 0 fotos | 11/11/2026 21:38'
```

### 1.4 Servidor DEPOIS do push — CORROMPIDO

```
GET /api/collections/parcelas/records?perPage=200
8gledj4lszo1wij | prop_ut=UT01 | id_parcela=26   <-- 7777 PERDIDO
```

Log do servidor (`--dev`, janela capturada **antes** de qualquer chamada própria):

```
INFO GET  /api/collections/parcelas/records?page=1&perPage=1&expand=ut,ut.propriedade&skipTotal=false
INFO GET  /api/collections/parcelas/records?page=1&perPage=200&skipTotal=false        <-- SEM expand
INFO GET  /api/collections/parcelas/records?page=1&perPage=11&filter=(prop_ut=+"UT01"+&&+id_parcela+=+26)
INFO GET  /api/collections/propriedades/records?...filter=(codigo+=+"Sem+propriedade"+||+nome+=+"Sem+propriedade")
INFO GET  /api/collections/uts/records?...filter=codigo+=+"UT01"+&&+propriedade+=+"drzga9cyoe1bj4a"
INFO POST /api/collections/uts/records                                                <-- UT DUPLICADA criada
INFO PATCH /api/collections/parcelas/records/8gledj4lszo1wij
INFO PATCH /api/collections/plantas/records/x32y78lwwpgo0c1

[0.00ms] SELECT `parcelas`.* FROM `parcelas`
 WHERE ('fdw8ib4v9xcltnk' IS NOT '') AND (((`parcelas`.`prop_ut` = 'UT01' AND `parcelas`.`id_parcela` = 26))) LIMIT 11
[0.00ms] UPDATE `parcelas` SET `aprovado_em`='', `aprovado_por`='', `area_m2`=1963.49..., `id`='8gledj4lszo1wij', `id_parcela`=26, ...
```

Estado do servidor após o push (UT `bkanb5h81yg10dc` = **UT01 duplicada** sob
"Sem propriedade", criada pelo push):

```
UTS:
3juq54zjf9sjky8 | codigo=UT01 | propriedade=bvemnfkmtgv7yku (DIMI0020)   <-- UT correcta
bkanb5h81yg10dc | codigo=UT01 | propriedade=drzga9cyoe1bj4a (Sem propriedade)  <-- DUPLICADA, criada pelo bug

PARCELAS:
8u9shhzj8822igs | prop_ut=UT01 | id_parcela=25 | ut=3juq54zjf9sjky8
8gledj4lszo1wij | prop_ut=UT01 | id_parcela=26 | ut=bkanb5h81yg10dc   <-- relation apontada para a UT errada
```

---

## 2. Causa-raiz

### D1 — `id_parcela` tem dois donos (P0)

`parcelas.id_parcela` é **identidade de negócio** no servidor:
- migration `1779500000` cria **UNIQUE(`prop_ut`, `id_parcela`)**;
- a reconciliação do push no app filtra exactamente por esse par
  (`sync_service.dart`: `filter=(prop_ut = "$utEsc" && id_parcela = ${parts[2]})`);
- é o **número de campo** que o técnico de campo escreve no terreno.

E o mesmo campo é o **dono local** de uma convenção de apresentação: a sequência
`1..N` dentro de cada UT.

O dono canónico foi violado em `sync_service.dart`, método `_renumerarParcelasLocal()`
(linha ~1430), chamado no fim de cada `pullDadosDoServidor()` (linha 1412):

```dart
Future<void> _renumerarParcelasLocal() async {
  final talhoes = await _db.getAllTalhoes();
  for (final ut in talhoes) {
    final parcelas = await _db.getParcelasByHierarchy(propUt: ut);
    for (int i = 0; i < parcelas.length; i++) {
      final expected = i + 1;
      final expectedText = '$ut-P$expected';
      if (parcelas[i].idParcela != expected ||
          parcelas[i].parcelaIdText != expectedText) {
        await _db.updateParcela(
          ParcelasCompanion(
            idParcela: Value(expected),            // <-- SOBRESCREVE a identidade do servidor
            parcelaIdText: Value(expectedText),
          ), parcelas[i].uuid);
      }
    }
  }
}
```

**Cadeia causal completa:**

1. Pull traz `id_parcela=7777` do servidor e grava-o localmente (`idParcela: idParcela`, linha 1385).
2. `_renumerarParcelasLocal()` reescreve para `26` (posição na UT).
3. O push envia `'id_parcela': parcela.idParcela` = **26** (linha 2139).
4. `existingServerId` é derivado do prefixo `pb-` do uuid (linha 2175-2176), logo o
   push faz **PATCH no registo certo** com o **valor errado** → o servidor passa a
   dizer 26. A reconciliação por `(prop_ut, id_parcela)` deixa de bater: o filtro
   procura `id_parcela = 26` e já não encontra o 7777 original.
5. Resultado: o número de campo foi **substituído no servidor**, e a partir de agora
   qualquer push posterior da mesma parcela já não volta a 7777 — a perda é sticky.

### D2 — a detecção de schema sonda UM registo (P1)

`pullDadosDoServidor()` decide `useExpand` a partir de **uma única** parcela
(`perPage: 1`, linha 1178-1187). Se essa parcela não tiver a relation `ut`
preenchida — e `f7sbq260x3vloj1` tem `ut=` vazio no servidor —, `_isNormalizedSchema()`
devolve `false` e **todo** o pull passa a correr em modo "flat".

Prova (mesma janela de log): a sonda de detecção pediu `&expand=ut,ut.propriedade`
mas o download real pediu `...&perPage=200&skipTotal=false` **sem `expand`**.
Consequência: `_parseParcelaHierarchy()` devolve `propriedade = ''` para todas as
parcelas (o `prop_ut` do servidor é `UT01`, sem o separador `' - '` que o modo flat
usa para inferir a propriedade).

### D2b — `_expandName()` nunca lia a propriedade: `expand` é uma LISTA (P0, achado durante a correcção)

**Este é o achado mais profundo do bug, e só apareceu ao auditar o SDK durante a
correcção.**

Em `pocketbase-0.23.3`, `RecordModel.expand` é declarado como:

```dart
// pocketbase-0.23.3/lib/src/dtos/record_model.dart:42
Map<String, List<RecordModel>> expand = {};
```

Uma relation expandida é **sempre uma LISTA** (mesmo com um único elemento) —
`RecordModel.fromJson` (linhas 49-74) normaliza para `List<RecordModel>`.

O código do app fazia:

```dart
// sync_service.dart (antes)
final propRec = rec.expand!['ut.propriedade'];   // -> List<RecordModel>
final utRec   = rec.expand!['ut'];                // -> List<RecordModel>
outProp.add(_expandName(propRec));                // -> '' (lista não é RecordModel nem Map)
outUt.add(_expandName(utRec));                    // -> ''
```

E `_expandName()` só sabia tratar `RecordModel` e `Map` — para uma `List` devolvia
`''`. **Logo, mesmo com o `expand` activo, a propriedade e a UT lidas do servidor
eram sempre strings vazias.** Isto torna D2 irrelevante por si só: o `expand`
teria funcionado se a amostragem não o tivesse desligado, mas o valor lido
seria vazio na mesma.

Isto explica por que a propriedade local ficou `''` para **todas** as parcelas
(6/6) e não apenas para a parcela amostrada.

### D2c — o mecanismo exacto da renumeração (reproduzido em teste)

A renumeração local não é "por UT" como o nome sugere: os **seeds** do app
numzam por **PROPRIEDADE** dentro da UT. Medido na BD:

```
TOTAL: 72 parcelas | UT01: 24 parcelas, TODAS com id_parcela=1
  seed-DIMI0020-UT01-1 | id=1 | prop=DIMI0020
  seed-GHGH0064-UT01-1 | id=1 | prop=GHGH0064
  ...
```

Quando o pull insere as parcelas servidas (25 e 7777) em UT01, a renumeração por
índice `i+1` (que corria sobre a lista **ordenada por `id_parcela`**) atribuiu
`i+1 = 25` e `i+1 = 26` às servidas → **7777 → 26**. O mesmo mecanismo em
menor escala reproduz-se no teste: as servidas viram **3**.

### D3 — o push recria a hierarquia a partir de uma propriedade vazia (consequência de D2/D2b)

Com `propriedade == ''`, `_syncParcela()` faz:

```dart
final propName = parcela.propriedade.trim().isEmpty ? 'Sem propriedade' : ...;
final propId  = await _getOrCreatePropriedadeId(propName);
final utId    = propId != null ? await _getOrCreateUtId(propId, propUtValido) : null;
```

`_getOrCreateUtId()` filtra por `codigo = "UT01" && propriedade = "<id>"`. Como a
propriedade local estava vazia, o filtro não encontrou a UT correcta
(`3juq54zjf9sjky8`, UT01/DIMI0020) e **criou** `bkanb5h81yg10dc` (UT01/"Sem
propriedade"). O PATCH passou a apontar a parcela para a UT errada.

---

## 3. Limites de correcção (owner-level)

| # | Ficheiro | Mudança | Dono |
|---|----------|---------|------|
| A | `sync_service.dart` `_renumerarParcelasLocal()` | Deixar de escrever `idParcela` em parcelas servidas pelo servidor (`uuid` começa por `pb-`). Manter a derivação de `parcelaIdText` (chave de apresentação) separada da identidade. A renumeração local passa a ser por (propriedade, UT) e nunca por cima de um `id_parcela` que já existe no servidor. | servidor |
| B | `sync_service.dart` pull, ramo "já existe por UUID" | Repor `idParcela` a partir do servidor quando a parcela local está `synced` — auto-cura do estado já corrompido. | servidor |
| C | `sync_service.dart` download do pull | Pedir `expand: 'ut,ut.propriedade'` **sempre**; decidir normalizado/flat **por registo**, não por sondagem de uma amostra. | contrato do pull |
| D | `sync_service.dart` `_parseParcelaHierarchy()` | Usar o caminho normalizado quando `expand['ut']` existe, mesmo que `expand['ut.propriedade']` falte. | contrato do pull |
| E | `sync_service.dart` `_expandName()` | Aceitar `List<RecordModel>` (o tipo real de `RecordModel.expand`) — sem isto, a propriedade/UT lidas do servidor são sempre vazias (D2b). | contrato do pull |
| F | `sync_service.dart` `_syncParcela()` | Numa parcela **já servida**, reusar a relation `ut` que o servidor já tem em vez de resolver/criar 'Sem propriedade' + uma UT duplicada. | servidor |

**Não decidido aqui (fora do âmbito deste achado):** política de `dist/` em git,
formato de grátis/renumeração para parcelas *novas* locais (hoje o próximo número
livre local), e a consolidação das UTs duplicadas já existentes no servidor de
teste.

---

## 4. Reparação de dados no servidor (teste, 2026-11-11) — **CONCLUÍDA**

Estado a reparar em `http://127.0.0.1:8090` (admin `admin@urutau.local`/`teste123`):

| Registo | Valor corrompido | Valor correcto | Origem do valor correcto |
|---------|-------------------|----------------|--------------------------|
| `parcelas/8gledj4lszo1wij.id_parcela` | `26` | `7777` | id criado pelo wizard (capturado no log do push anterior) |
| `parcelas/8gledj4lszo1wij.ut` | `bkanb5h81yg10dc` | `3juq54zjf9sjky8` | UT01/DIMI0020 |
| `uts/bkanb5h81yg10dc` | existe | **apagada** | criada pelo bug (nenhuma parcela deve ficar órfã) |

### 4.1 Execução (comandos e outputs reais)

**Passo 2 — PATCH da parcela:**

```powershell
$t = (Invoke-RestMethod -Uri "http://127.0.0.1:8090/api/collections/users/auth-with-password" -Method Post `
     -ContentType "application/json" -Body '{"identity":"admin@urutau.local","password":"teste123"}').token
$h = @{ Authorization = $t }
$body = @{ id_parcela = 7777; ut = "3juq54zjf9sjky8" } | ConvertTo-Json
Invoke-RestMethod -Uri "http://127.0.0.1:8090/api/collections/parcelas/records/8gledj4lszo1wij" `
  -Method Patch -Headers $h -ContentType "application/json" -Body $body
```

```
OK: id_parcela=7777 ut=3juq54zjf9sjky8
```

**Passo 3 — verificação de órfãos ANTES de apagar a UT duplicada:**

```powershell
Invoke-RestMethod -Uri 'http://127.0.0.1:8090/api/collections/parcelas/records?filter=(ut="bkanb5h81yg10dc")&perPage=200' -Headers $h
```

```
parcelas com ut=bkanb5h81yg10dc => 0
```

```
DELETE OK
```

**Passo 4 — estado final:**

```
=== PARCELAS ===
sk6mdrkvtqcs6tz | prop_ut=UT-90          | id_parcela=90   | ut=qjjomv3ql8o5j8c
78mni24nr5os3mc | prop_ut=UT-77          | id_parcela=7    | ut=kq8n4qug2y365rq
8zron835bf2h7ih | prop_ut=Hostil - UT-99 | id_parcela=99   | ut=5jj75gafeqelwhi
f7sbq260x3vloj1 | prop_ut=DIMI0020       | id_parcela=4242 | ut=
8u9shhzj8822igs | prop_ut=UT01           | id_parcela=25   | ut=3juq54zjf9sjky8
8gledj4lszo1wij | prop_ut=UT01           | id_parcela=7777 | ut=3juq54zjf9sjky8

=== UTS (4) ===
qjjomv3ql8o5j8c | codigo=UT-90          | propriedade=43ayu4r4wfvcljy
kq8n4qug2y365rq | codigo=UT-77          | propriedade=u2ihbqlerefmjkq
5jj75gafeqelwhi | codigo=Hostil - UT-99 | propriedade=drzga9cyoe1bj4a
3juq54zjf9sjky8 | codigo=UT01           | propriedade=bvemnfkmtgv7yku

plantas=54
```

### 4.2 Critérios verificados

| Critério | Veredicto |
|----------|-----------|
| `8gledj4lszo1wij.id_parcela = 7777` | ✅ PASS |
| `8gledj4lszo1wij.ut = 3juq54zjf9sjky8` (UT01/DIMI0020) | ✅ PASS |
| UT duplicada `bkanb5h81yg10dc` apagada | ✅ PASS |
| UTs = 4 (5 → 4) | ✅ PASS |
| parcelas = 6, plantas = 54 | ✅ PASS |
| Pares `(prop_ut, id_parcela)` todos distintos | ✅ PASS |
| Propriedade `drzga9cyoe1bj4a` ("Sem propriedade") **mantida** — é referenciada pela UT `5jj75gafeqelwhi` ("Hostil - UT-99"), que é pré-existente e não faz parte deste bug | ✅ PASS |
| Servidor em 8097 **não tocado** | ✅ PASS |

Os registos `sk6mdrkvtqcs6tz(90)`, `78mni24nr5os3mc(7)`, `8zron835bf2h7ih(99)`,
`f7sbq260x3vloj1(4242)`, `8u9shhzj8822igs(25)` **não** foram tocados pelo push.

> **Nota:** a reparação do servidor **não fecha** o P0. Sem a correcção de código
> (§3), o próximo pull→push volta a escrever `id_parcela` renumerado. É por isso
> que a task t11 é bloqueante.

---

## 5. Prova de correcção — código (2026-11-11)

Ficheiro de regressão: `urutau-app/test/renumeracao_id_parcela_test.dart` (8 testes).

### 5.1 RED → GREEN

O teste foi escrito **antes** da correcção. No estado inicial, a API de teste
ainda não existia — o build falhava (é o RED estrutural):

```
error - The function 'Value' isn't defined.                    test\renumeracao_id_parcela_test.dart:41:20
error - 1 positional argument expected by 'forTesting'          lib\services\sync_service.dart:1175:52
```

Depois da correcção:

```
00:00 +8: All tests passed!
```

### 5.2 Falsificação (a correcção é mesmo a causa do GREEN)

Duas falsificações independentes, cada uma neutralizando **uma** parte da
correcção:

**A) Neutralizar a guarda `pb-`** (a protecção do `id_parcela` do servidor):

```
=== FALSIFICACAO A: guarda pb- neutralizada ===
  Expected: <25>
    Actual: <2>
  Expected: <7777>
    Actual: <3>
  Expected: contains all of [25, 7777]
    Actual: Set:[2, 3]
00:00 +4 -4: Some tests failed.
```

**B) Neutralizar a renumeração local** (repor a interpolação quebrada):

```
=== FALSIFICACAO B: interpolacao quebrada ===
  Expected: <1>
    Actual: <7>
00:00 +7 -1: Some tests failed.
```

> A falsificação B só é detectável porque existe um teste dedicado
> ("a renumeração LOCAL está viva"). Sem ele, a guarda `pb-` mascarava a
> regressão e os 8 testes passavam com a renumeração local **morta**.

### 5.3 Bug de interpolação DART encontrado pela própria falsificação

Ao instrumentar a falsificação B, o trace mostrou `mesmaChave=[]` — o filtro
nunca casava **nem com a própria linha**:

```
TRACE uuid=seed-DIMI0020-UT01-1 prop=DIMI0020 ut=UT01 localKey=DIMI0020|UT01 mesmaChave=[] idx=-1
```

Causa: em Dart, `'$x.propUt'` interpola `$x` (o **objecto inteiro**) e deixa
`.propUt` como texto literal. A comparação correcta exige chaves:
`'${x.propriedade}|${x.propUt}'`. Corrigido e verificado.

Auditoria do mesmo padrão no resto do codebase (`grep '\$[a-zA-Z_]\w*\.\w'`):
só havia o caso corrigido — os restantes são `${...}` ou identificadores simples.

### 5.4 Gates

```
flutter analyze --no-pub   ->  216 issues, 0 errors (warnings/infos pré-existentes)
flutter test                ->  00:12 +205: All tests passed!   (baseline 197 + 8)
```

### 5.5 Critérios verificados (código)

| Critério | Veredicto |
|----------|-----------|
| Parcelas servidas (`pb-*`) mantêm o `id_parcela` do servidor após renumeração | ✅ PASS |
| Reprodução do bug (seeds locais na mesma UT): 7777 não vira 26/3 | ✅ PASS |
| Renumeração local continua viva (7,9 → 1,2) | ✅ PASS |
| `parcelaIdText` (apresentação) continua derivado, separado da identidade | ✅ PASS |
| Pull repõe `id_parcela` corrompido a partir do servidor (auto-cura) | ✅ PASS |
| `_parseParcelaHierarchy` usa o caminho normalizado com `expand['ut']` sem `expand['ut.propriedade']` | ✅ PASS |
| Detecção de schema não depende de UMA parcela de amostragem | ✅ PASS |
| `_expandName` lê `List<RecordModel>` (D2b) | ✅ PASS |
| Push reusa a relation `ut` do servidor em parcelas já servidas (D3/F) | ✅ PASS |

## 6. Prova de correcção — comportamento observável (a preencher)

- [ ] Pull → push ao vivo: `id_parcela` do servidor **inalterado** (7777).
- [ ] `parcelas` continua 6 e `plantas` 54; zero duplicados `(prop_ut, id_parcela)`.
- [ ] Nenhuma UT/propriedade nova criada no servidor durante o pull→push.
- [ ] `parcelaIdText` continua sequencial para apresentação.
- [ ] A propriedade lida no pull é a real (`DIMI0020`), não `''`.
