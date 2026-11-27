# Achados: sync de fotos/plantas no pull + guard de hash

**Data:** 2026-11-23
**Âmbito:** `lib/services/sync_service.dart`, `lib/data/database.dart`
**Contexto:** follow-up dos fixes P0 (`c64a7bb`) e B-01 (path traversal + hash de foto)

---

## A-01 — O pull NÃO materializa as fotos da parcela (ALTO)

**Estado:** CONFIRMADO por leitura de código; teste de regressão em
`urutau-app/test/regressao_pull_materializa_fotos_test.dart`.

### Comportamento actual

`_aplicarFotosMetaDoServidor()` (sync_service.dart:2070-2093) recebe o
`fotos_meta` do servidor e, para cada item, chama:

```dart
await _db.updateFotoParcelaCampos(
  uuid,
  latitude: ..., longitude: ..., autorUuid: ...,
);
```

`updateFotoParcelaCampos` é um **UPDATE**. Não existe, no caminho do pull,
nenhuma inserção de linha em `fotosParcela` a partir do `fotos_meta` do
servidor, nem qualquer download do ficheiro da foto.

Consequência: numa base de dados **nova** (ou depois de um `pm clear`), o
pull importa a parcela e as plantas, mas as **fotos ficam ausentes** do
dispositivo. O `fotos_meta` do servidor é aplicado a fotos que não existem
localmente → o UPDATE não casa em nenhuma linha → não há efeito.

O mesmo para a foto de espécie da planta: `fotoEspeciePath` fica `null` na
planta importada.

### Impacto

- O utilizador que instale a app noutro dispositivo não recebe as fotos.
- O roundtrip push→pull→push **perde as fotos**: o re-push envia
  `fotos_meta: []` porque a BD puxada não tem linhas de foto locais.
- Fotos que o servidor tem e o dispositivo não — o servidor continua a ser a
  fonte, mas o dispositivo fica incompleto sem qualquer aviso ao utilizador.

### Comportamento esperado

O pull deve, para cada entrada de `fotos_meta`:
1. garantir a linha em `fotosParcela` (uuid, parcelaUuid, filePath local);
2. descarregar o ficheiro da foto para o directório de fotos local;
3. aplicar GPS/dono do servidor.

### Onde o fix tem de estar

Dono canónico: o **pull** (`pullDadosDoServidor` / o ponto onde o
`fotos_meta` é lido em sync_service.dart:1372). O `_aplicarFotosMetaDoServidor`
é o consumidor; a criação da linha e o download têm de acontecer **antes**
dele, no mesmo ponto. Não é um patch no `updateFotoParcelaCampos` — esse
continua a ser um UPDATE por design.

---

## A-02 — O guard de integridade do upload estava morto (BLOQUEADOR, CORRIGIDO)

**Estado:** CORRIGIDO em `lib/data/database.dart` (`hashDoAtivoDaFoto`).

### Comportamento anterior (bug)

`hashDoAtivoDaFoto(fotoUuid)` filtrava:

```sql
WHERE entidadeUuid = <fotoUuid> AND papel = 'derivado'
```

Mas a linha **viva** em `ativos_brutos` é criada por `registrarFotoCatalogo`
(database.dart:2205-2220) com:

| campo         | valor real                       |
|---------------|----------------------------------|
| `uuid`        | `legado-ativo-<fotoUuid>`        |
| `entidadeUuid`| `<parcelaUuid>` (a parcela!)     |
| `papel`       | `bruto`                          |

O filtro nunca casava → `hashDoAtivoDaFoto` devolvia **sempre `null`** → o
guard RC-04 em `sync_service.dart:2406` (`if (doCatalogo != null && ...)`)
nunca disparava. **A promessa "cada foto recebe SHA-256 e é conferida antes
de subir" não se cumpria no push.**

### Fix

O accessor passa a procurar primeiro pela chave real da linha
(`ativos_brutos.uuid = 'legado-ativo-<fotoUuid>'`), mantendo o fallback
legado. Com o accessor corrigido, o guard RC-04 fica efectivamente ligado:
um ficheiro alterado depois de catalogado é **bloqueado** no upload.

### Efeito colateral (que é o comportamento correcto)

Os testes de auditoria dos subagents afirmavam o bug:
- `expect(hashDoAtivoDaFoto(fotoUuid), isNull)` → agora devolve o hash.
- `expect(serverHashes, contains(hash2Mutado))` (conteúdo mutado aceite pelo
  push) → agora o push é **bloqueado**.

Ambos foram corrigidos para afirmar o comportamento correcto e promoted a
testes de regressão permanentes.

---

## A-03 — O `_withRetry` re-tenta excepções de integridade (MÉDIO)

**Estado:** DOCUMENTADO (não corrigido nesta entrega).

O guard RC-04 lança `Exception('Hash divergente no upload (RC-04): ...')`
dentro de `_withRetry`. A excepção é **determinística** — repetir o upload
vai dar a mesma divergência. O retry exponencial (3 tentativas com backoff)
gasta tempo e só atrasa o erro que o utilizador precisa de ver.

O mesmo se aplica ao erro de integridade do SQLite (`SqliteException`).

**Correcção sugerida:** a lista de excepções não-retentáveis em `_withRetry`
deve incluir o marcador `RC-04` e os `SqliteException`, para que a falha
atinja o utilizador no primeiro erro.

**Risco:** só atraso e ruído no log — não há perda de dados.

---

## Como verificar

```powershell
cd F:\_MIGRACAO_D\projetos\urutau\urutau-app
D:\urutau-devtools\flutter\bin\flutter.bat test test\regressao_pull_materializa_fotos_test.dart
D:\urutau-devtools\flutter\bin\flutter.bat test test\regressao_hash_ativo_foto_test.dart
D:\urutau-devtools\flutter\bin\flutter.bat test test\regressao_roundtrip_sync_pb_test.dart
```

Os três testes imprimem as contagens observadas (`pull_importados=`,
`fotos_locais=`, `hash_catalogo=`) para comparação directa com o esperado.
