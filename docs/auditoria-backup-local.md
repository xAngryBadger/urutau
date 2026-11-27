# Auditoria do mecanismo de BACKUP LOCAL — Urutau

**Data:** 2026-11-12  
**Âmbito:** `D:\projetos\urutau\urutau-app`  
**Modo:** auditoria read-only de `lib/`; prova comportamental com testes Dart temporários em `test/`, removidos depois.  
**Limitação de ambiente:** testes Dart/Flutter executados no host Windows, sem emulador Android e sem PocketBase. As conclusões Android abaixo distinguem o que foi provado por mock/unidade do que não foi provado no dispositivo.

## 1. Resumo executivo

**Veredicto: VERMELHO.** O backup local produz um ZIP WAL-safe e o round-trip textual/contagens passa, mas há **1 blocker** de escrita arbitrária durante o restore, **0 high**, **5 medium** (referências de fotos ficam presas ao caminho absoluto antigo; manifesto pode ficar incoerente com o snapshot durante escrita concorrente; aceitação de ZIP sem manifesto; `schemaVersion` textual deixa restore pendente apesar de a UI reportar erro; ausência de limite/rotação de cópias) e **1 low** (a ordem do boot não prova que o export ocorre antes de qualquer acesso/migração do Drift). O “backup automático antes de update” **está implementado e é automático no boot**.

| Mecanismo | Estado | Evidência |
|---|---|---|
| ZIP real com `urutau.sqlite`, `manifest.json`, `fotos/` | **VERDE** | `AUD-01`: ZIP de 20.722 bytes; entradas `[fotos/foto1.jpg, manifest.json, urutau.sqlite]` |
| Round-trip export → restore: propriedade + 3 plantas | **VERDE** | `AUD-01`: `Fazenda Aurora` e `Espécie 1..3` iguais antes/depois |
| Round-trip de bytes de foto | **VERDE com ressalva** | bytes idênticos, mas o caminho absoluto no DB aponta para o sandbox antigo (`AUD-01`) |
| Manifesto: `schemaVersion`, timestamp e contagens | **VERDE sem concorrência / AMARELO sob escrita** | `AUD-01`: v32, timestamp ISO, `photoCount=1`, `parcelaCount=73`, `plantaCount=3`; `AUD-07`: manifesto 60.074 vs snapshot 60.073 |
| Banco WAL-safe durante escrita | **VERDE** | `backup_wal_test.dart`: 4/4; `AUD-07`: `integrity=ok`, dump consistente |
| Restore de ZIP v31 genuíno → migração v32 | **VERDE** | `AUD-04`: banco v31 → v32; colunas `risco_reversao` e `fonte_fogo_historico` presentes |
| 0 / 1 / 12 fotos | **VERDE** | `AUD-02`: ZIP=manifesto=disco para 0, 1 e 12 |
| Foto órfã | **AMARELO** | `AUD-03`: órfã é incluída/restaurada; aumenta payload sem vínculo no DB |
| Foto danosa (linha DB, ficheiro ausente) | **VERDE quanto a não inventar/duplicar; AMARELO quanto a coerência** | `AUD-03`: linha preservada, ficheiro continua ausente |
| Espaço insuficiente / falha de escrita | **VERDE** | `AUD-05`: falha retorna `false`, versão não é marcada, próximo boot repete |
| Auto-backup antes de update | **VERDE / AMARELO** | automático no boot (`main.dart:43`) e testes passam; não há rotação, e a ordem do boot é analisada em L-01 |
| Rotação / limite de cópias | **VERMELHO** | `AUD-06`: 3 versões → 3 ZIPs; nenhuma cópia apagada |
| Segurança do restore de ZIP | **VERMELHO** | `AUD-08`: entrada `fotos/../urutau.sqlite` escreve `POWN` no banco vivo |

## 2. Contrato observado

### 2.1 Conteúdo e escrita do backup

- O banco exportado é uma cópia consistente criada com `VACUUM INTO`, não uma cópia byte a byte do ficheiro principal (`lib/services/backup_service.dart:154-216`).
- O ZIP contém:
  - `urutau.sqlite` — snapshot SQLite validado por `PRAGMA integrity_check`, contagem de objetos e `user_version` (`backup_service.dart:154-216`);
  - `manifest.json` — `schemaVersion`, `appVersion`, `timestamp` UTC, `photoCount`, `parcelaCount`, `plantaCount` (`backup_service.dart:252-276`);
  - `fotos/<ficheiro>` — todas as fotos existentes no diretório `fotos/` da aplicação (`backup_service.dart:230-249`).
- Export manual: cria ZIP em memória e escreve um ficheiro temporário em `<ApplicationDocuments>/backup_urutau_<timestamp>.zip`, abre o share sheet e apaga o temporário depois (`backup_service.dart:287-315`). A UI está em `lib/screens/settings_screen.dart:299-343`.
- Auto-backup: `Downloads/Urutau/urutau_backup_auto_v<versionCode>.zip` via MediaStore; se o canal/fallback externo falhar, usa `<ApplicationDocuments>/backups/urutau_backup_auto_v<versionCode>.zip` (`auto_backup_service.dart:58-73,92-114`; Android em `android/app/src/main/kotlin/com/urutau/app/MainActivity.kt:36-64`).

### 2.2 Frequência e rotação

- Não há backup periódico por tempo/dados. O auto-backup ocorre **uma vez por mudança de `versionCode`**, no boot (`auto_backup_service.dart:35-80`; `main.dart:40-43`).
- A mesma versão ou downgrade não dispara (`auto_backup_service.dart:47-48`).
- Instalação nova, sem banco, apenas marca a versão e não cria backup (`auto_backup_service.dart:50-55`).
- **Não existe rotação nem limite de cópias** no serviço: o nome contém o `versionCode`, cada update cria outro ficheiro e nada apaga os anteriores. A limpeza de `backups/` só existe por ação manual do ecrã de armazenamento (`lib/services/storage_service.dart:121-127`).

### 2.3 WAL e concorrência

- O dump usa `VACUUM INTO` em modo read-write e valida integridade, pelo menos um objeto e igualdade do `user_version` (`backup_service.dart:154-216`). O teste existente prova que o caminho antigo perdia WAL e que o novo preserva dados e versão.
- Durante escrita concorrente, o **SQLite dentro do ZIP é íntegro e consistente**. Contudo, as contagens do manifesto são lidas da base de origem **depois** do dump (`backup_service.dart:252-272`), pelo que podem descrever estado posterior ao snapshot (`AUD-07`).

### 2.4 Caminho de restore

1. `prepareRestore` / `prepareRestoreFromBytes` extrai o ZIP para `<docs>/restore_pending.sqlite` e `<docs>/restore_pending_fotos/`, grava o caminho pendente em `SharedPreferences` (`backup_service.dart:317-461,508-510`).
2. O utilizador fecha completamente a app.
3. No próximo boot, `main.dart:38` chama `runPendingRestore`; este substitui `urutau.sqlite`, substitui o diretório `fotos/` e limpa a chave pendente (`backup_service.dart:69-124`).
4. Ao reabrir o Drift, o schema antigo é migrado para o schema atual (`backup_service.dart:75-87,463-473`).

## 3. Achados

### B-01 — Blocker: entrada de ZIP pode escrever por path traversal no banco vivo

- **Ficheiro:linha:** `lib/services/backup_service.dart:367-369,435-441`.
- **Problema:** o nome de uma foto é concatenado ao staging sem canonicalizar nem rejeitar `..`. Com a entrada `fotos/../urutau.sqlite`, o staging resolve para `<docs>/urutau.sqlite`, o ficheiro de base de dados vivo. Isto ocorre durante `prepareRestore`, antes do restart e antes da aplicação controlada do restore.
- **Reprodução:** `AUD-08`, ficheiro temporário `test/auditoria_backup_local_temp_test.dart`.
- **Comando:**
  ```powershell
  & 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\auditoria_backup_local_temp_test.dart --reporter expanded
  ```
- **Output real:**
  ```text
  AUD-08 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)." liveDbBytes=[80, 79, 87, 78] pendingDbBytes=[83, 81, 76, 105]
  ```
  `liveDbBytes=[80,79,87,78]` é `POWN`; o banco vivo foi substituído por conteúdo arbitrário. A UI ainda respondeu “Restauração marcada”.

### M-01 — Medium: fotos restauradas ficam com referências absolutas ao sandbox antigo

- **Ficheiro:linha:** `lib/services/backup_service.dart:82-99,435-441`; a origem dos caminhos é `lib/services/image_service.dart:134-147`.
- **Problema:** o backup copia bytes para `fotos/`, mas o `file_path` guardado na BD continua a ser o caminho absoluto do dispositivo/sandbox de origem. Num restore noutro sandbox (reinstalação, novo dispositivo ou novo diretório de documentos), os bytes da foto ficam no novo `fotos/`, enquanto a BD aponta para o caminho absoluto antigo. O round-trip de conteúdo textual passa, mas a referência funcional da foto fica quebrada.
- **Reprodução:** `AUD-01`, que exporta de um diretório e restaura noutro.
- **Output real:**
  ```text
  AUD-01 CONTEUDO_ANTES propriedade=Fazenda Aurora especies=[Espécie 1, Espécie 2, Espécie 3] fotoBytesLen=2048 fotoBytesFirst8=[0, 1, 2, 3, 4, 5, 6, 7] fotoPath=C:\Users\Badger\AppData\Local\Temp\urutau_audit_roundtrip_ca6f5ee0\fotos\foto1.jpg
  AUD-01 CONTEUDO_DEPOIS propriedade=Fazenda Aurora especies=[Espécie 1, Espécie 2, Espécie 3] fotoBytesLen=2048 fotoBytesFirst8=[0, 1, 2, 3, 4, 5, 6, 7] fotoPath=C:\Users\Badger\AppData\Local\Temp\urutau_audit_roundtrip_ca6f5ee0\fotos\foto1.jpg
  ```
  O ficheiro restaurado existia em `C:\...\urutau_audit_destino_...\fotos\foto1.jpg`, mas o `fotoPath` continuava no diretório de origem.

### M-02 — Medium: manifesto pode contar estado diferente do snapshot SQLite

- **Ficheiro:linha:** `lib/services/backup_service.dart:230-272` (dump em 230; contagens da origem em 252-270).
- **Problema:** a base exportada é um snapshot; o manifesto lê `parcelas`/`plantas` na base viva depois do dump. Com escrita concorrente, as contagens podem incluir registos que não estão no `urutau.sqlite` do ZIP.
- **Reprodução:** `AUD-07` (60.000+ linhas, escrita concorrente durante o dump).
- **Output real:**
  ```text
  AUD-07 before=60073 after=60074 embeddedTotal=60073 embeddedConcurrent=0 manifestParcelas=60074 integrity=ok writeError=""
  ```
- **Interpretação:** o WAL-safe funciona: `integrity=ok` e o dump é consistente. O problema é a **incoerência entre manifesto e conteúdo**, não corrupção do banco.

### M-03 — Medium: restore aceita ZIP sem `manifest.json` e salta a validação de versão

- **Ficheiro:linha:** `lib/services/backup_service.dart:49-67,376-382`.
- **Problema:** o manifesto é validado apenas se existir. Um ZIP com `urutau.sqlite` e fotos, mas sem manifesto, é aceite sem qualquer `schemaVersion`.
- **Reprodução:** `AUD-11`.
- **Output real:**
  ```text
  AUD-11 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)." pendingRestore=true
  ```

### M-04 — Medium: `schemaVersion` textual passa a validação, mas a preparação termina em erro e deixa restore pendente

- **Ficheiro:linha:** `lib/services/backup_service.dart:49-67,449-456,508-511`.
- **Problema:** `_validateManifest` aceita string numérica (`int.tryParse`), mas a preparação usa `map['schemaVersion'] as int?`. A exceção ocorre **depois** de gravar o estado pendente. A UI reporta erro, mas o próximo boot aplica o restore.
- **Reprodução:** `AUD-09`.
- **Output real:**
  ```text
  AUD-09 msg="Erro ao preparar restauração: type 'String' is not a subtype of type 'int?' in type cast" pendingRestore=true pendingFile=true
  BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_manifest_destino_e791cc20\urutau.sqlite
  AUD-09 PROXIMO_BOOT_APLICOU propriedade=Fazenda Aurora
  ```

### M-05 — Medium: cópias automáticas não têm limite nem rotação

- **Ficheiro:linha:** `lib/services/auto_backup_service.dart:58-75`; destino sandbox em `auto_backup_service.dart:64-70`.
- **Problema:** cada `versionCode` novo cria `urutau_backup_auto_vN.zip`; não há contador, limite de idade/número ou remoção. Com fotos grandes, o consumo de `Downloads/Urutau` cresce sem limite.
- **Reprodução:** `AUD-06`.
- **Output real:**
  ```text
  AUD-06 copias=3 ficheiros=[urutau_backup_auto_v4.zip, urutau_backup_auto_v5.zip, urutau_backup_auto_v6.zip]
  ```

### L-01 — Low: o backup “antes de update” corre depois de o `AppDatabase` ser criado

- **Ficheiro:linha:** `lib/main.dart:37-43`; `lib/services/auto_backup_service.dart:50-58`.
- **Problema:** o comentário diz que o export ocorre “antes de o drift abrir/migrar o banco”, mas `final db = AppDatabase();` já foi criado na linha 37 e `runPendingRestore()` já foi executado na 38. A construção do `AppDatabase` pode não abrir imediatamente a ligação, por isso **não foi reproduzida** migração antes do export; ainda assim, a ordem observável não prova a precondição documentada.
- **Reprodução/evidência:** inspeção do fluxo de boot e grep:
  ```powershell
  Select-String -Path lib\main.dart -Pattern 'AppDatabase\(|runPendingRestore\(|backupIfVersionChanged'
  ```
  Saída real da leitura:
  ```text
  37:    final db = AppDatabase();
  38:    await BackupService.runPendingRestore();
  43:    await AutoBackupService.backupIfVersionChanged();
  ```

## 4. Edge cases testados

| Caso | Resultado | Evidência real / interpretação |
|---|---|---|
| ZIP temporário real | **PASS** | `AUD-01 ZIP_REAL=...backup-auditoria.zip bytes=20722 entradas=[fotos/foto1.jpg, manifest.json, urutau.sqlite]` |
| `manifest.json` com `schemaVersion` | **PASS** | `schemaVersion: 32`, igual a `AppDatabase.schemaVersion` (`database.dart:234`) |
| Manifesto com metadados coerentes em repouso | **PASS** | `photoCount=1`, `parcelaCount=73`, `plantaCount=3`; counts conferidas com a BD e com as entradas do ZIP |
| Round-trip: propriedade + 3 plantas | **PASS** | `Fazenda Aurora`; espécies `Espécie 1, Espécie 2, Espécie 3` antes/depois |
| Round-trip: bytes reais da foto | **PASS parcial** | 2.048 bytes e primeiros 8 bytes iguais; ver M-01 para o path absoluto quebrado |
| 0 fotos | **PASS** | `AUD-02 n=0 zipCount=0 manifestPhotoCount=0 diskAfterRestore=0` |
| 1 foto | **PASS** | `AUD-02 n=1 zipCount=1 manifestPhotoCount=1 diskAfterRestore=1` |
| 12 fotos | **PASS** | `AUD-02 n=12 zipCount=12 manifestPhotoCount=12 diskAfterRestore=12` |
| Foto órfã no disco, ausente da BD | **PASS com observação** | `AUD-03`: `orfa.jpg` entrou no ZIP e foi restaurado com bytes `[9,8,7]`, apesar de não existir linha na BD; não duplica, mas conserva lixo no backup |
| Foto danosa: linha existe, ficheiro falta | **PASS com observação** | `AUD-03`: `dbRows=1`, ficheiro ausente antes e depois; o restore não inventa bytes nem duplica a linha |
| Backup com escrita paralela | **PASS para integridade / FAIL para coerência do manifesto** | `AUD-07`: `integrity=ok`, snapshot total 60.073, escrita concorrente não entrou no snapshot, manifesto contou 60.074 |
| Restore de ZIP v31 genuíno | **PASS** | `AUD-04`: `embeddedUserVersion=31`; após reabrir `userVersion=32`, ambas as colunas v32 presentes |
| Espaço insuficiente | **PASS (mock de falha de escrita)** | `AUD-05`: `falhou=false lastDepoisFalha=3 repetiu=true sucesso=true tentativas=2`; a versão só é marcada após sucesso |
| Auto-backup: quantas cópias / apaga antigas? | **FAIL** | `AUD-06`: 3 versões → 3 ficheiros; zero removidos |
| “Backup antes de update” automático? | **PASS com ressalva de ordem** | `main.dart:43` chama no boot; `auto_backup_test.dart` 5/5 passa; ver L-01 |
| ZIP sem manifesto | **FAIL** | `AUD-11`: aceite, `pendingRestore=true` |
| `schemaVersion` como string | **FAIL** | `AUD-09`: UI diz erro, mas restore aplica no boot seguinte |
| Path traversal em entrada de foto | **FAIL/BLOCKER** | `AUD-08`: banco vivo passa a `POWN` antes do restart |

## 5. O que NÃO foi provado

1. **Dispositivo Android real / MediaStore:** não foi executado emulador nem aparelho. O destino `Downloads/Urutau` foi provado apenas pelo mock `saveExternal` e pelo código nativo; criação real via MediaStore, política Android de versions duplicadas e visibility não foram observadas.
2. **Disco realmente cheio:** o caso foi simulado com `FileSystemException` no sink. Não foi possível impor um limite real ao volume. Não foi provado se ficheiros parciais são limpos após escrita interrompida.
3. **Crash real durante o dump/escrita do ZIP:** o dump concorrente foi testado sem crash de processo. Não foi provado o estado de ficheiros temporários após power loss.
4. **Reinstalação Android com mudança real do diretório de documentos:** M-01 foi provado entre dois sandboxes Dart, que reproduzem a mudança de path absoluto. O comportamento exato do path no Android após uninstall/reinstall não foi medido.
5. **Fotos de plantas:** `plantas.foto_especie_path` não foi exercitado no round-trip; o backup percorre a pasta `fotos/` e a BD preserva os paths, mas não foi feito um caso dedicado planta→foto.
6. **Conflito de nomes/duplicação de fotos:** não se testou um ZIP com duas entradas com o mesmo nome nem uma tabela `fotos_parcela` com o mesmo `file_path`.
7. **Migração a partir de schemas muito antigos:** foi provado v31→v32 genuíno. v1..v30 não foram reconstruídos.
8. **Backup manual pelo share sheet Android:** foi provada a criação do ZIP real; a partilha do ficheiro pela UI Android não foi executada.
9. **Processos/serviços:** PocketBase não foi reiniciado; o emulador não foi tocado; não houve commit.

## 6. Comandos exatos usados

### 6.1 Testes existentes

```powershell
Set-Location 'D:\projetos\urutau\urutau-app'
& 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\auto_backup_test.dart
```

Output real (resumido apenas nas linhas de teste; ficheiros temporários remove-se no fim):

```text
00:00 +0: loading D:/projetos/urutau/urutau-app/test/auto_backup_test.dart
00:00 +0: t19 fase 2: backup automático no versionCode novo A. versionCode 3->4 dispara backup e o ZIP restaura tudo
AutoBackupService: backup v4 gravado em /Download/Urutau/urutau_backup_auto_v4.zip
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_ab_53f974ea\urutau.sqlite
00:00 +1: t19 fase 2: backup automático no versionCode novo B. mesma versão (4->4) não dispara
00:00 +2: t19 fase 2: backup automático no versionCode novo C. update de versão pré-feature (sem lastVersionCode, com banco) dispara
00:00 +3: t19 fase 2: backup automático no versionCode novo D. instalação nova (sem banco, sem lastVersionCode) só marca, sem backup
00:01 +4: t19 fase 2: backup automático no versionCode novo E. sink externo falha => fallback no sandbox (backups/) e marca versão
AutoBackupService: fallback para sandbox em C:\Users\Badger\AppData\Local\Temp\urutau_ab_d40e0f4d\backups/urutau_backup_auto_v4.zip
00:01 +5: All tests passed!
```

```powershell
& 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\backup_roundtrip_test.dart
```

```text
00:00 +0: loading D:/projetos/urutau/urutau-app/test/backup_roundtrip_test.dart
00:00 +0: buraco 3: round-trip do backup 1. export -> wipe -> restore: COUNT(*) bate e as fotos voltam
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_rt_2952f6d2\urutau.sqlite
00:00 +1: buraco 3: round-trip do backup 2. ZIP corrompido (truncado a meio) falha limpo e não toca no banco
00:00 +2: buraco 3: round-trip do backup 3. F-3b corrigido (t19): raw que não é ZIP nem SQLite é rejeitado limpo
00:00 +3: buraco 3: round-trip do backup 3b. F-3b: SQLite válido mas corrompido (integrity falha) também é rejeitado
00:01 +4: buraco 3: round-trip do backup 4. manifesto com schemaVersion futuro (99) é rejeitado limpo
00:01 +5: buraco 3: round-trip do backup 5. schema antigo restaura e o drift migra no reabrir (manifest v24, banco v31)
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_rt_c420f5ab\urutau.sqlite
00:01 +6: buraco 3: round-trip do backup 6. F-3a corrigido (t19): manifesto v31 (<= schema real) é ACEITE
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_rt_dff31227\urutau.sqlite
00:01 +7: buraco 3: round-trip do backup 7. restaurar com o app ABERTO: prepare com conexão viva não corrompe; aplica só no boot
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_rt_62fc0ba1\urutau.sqlite
00:02 +8: buraco 3: round-trip do backup 8. trava F-3a: constante do manifesto == schemaVersion real do AppDatabase
00:02 +9: All tests passed!
```

```powershell
& 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\backup_wal_test.dart
```

```text
00:00 +0: loading D:/projetos/urutau/urutau-app/test/backup_wal_test.dart
00:00 +0: backup WAL-safe (P0) PARTE 0: o WAL existe e retém escrita fora do principal
00:00 +1: backup WAL-safe (P0) PARTE 1: caminho ANTIGO (read-only + checkpoint engolido) PERDE dado
PARTE 1: tabelas=32 user_version=0 integrity=ok
00:01 +2: backup WAL-safe (P0) PARTE 2: dumpWalsafe restaura TUDO (dados + versão + integridade)
00:02 +3: backup WAL-safe (P0) PARTE 3: dumpWalsafe é idempotente e limpa o temporário
00:02 +4: All tests passed!
```

### 6.2 Verificação final conjunta dos três ficheiros

```powershell
& 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\auto_backup_test.dart test\backup_roundtrip_test.dart test\backup_wal_test.dart
```

```text
00:00 +0: loading D:/projetos/urutau/urutau-app/test/auto_backup_test.dart
...
00:03 +18: All tests passed!
```

### 6.3 Teste temporário de auditoria

Foi criado apenas `test/auditoria_backup_local_temp_test.dart` (11 casos `AUD-01..AUD-11`), executado e removido no fim.

```powershell
& 'D:\urutau-devtools\flutter\bin\flutter.bat' test test\auditoria_backup_local_temp_test.dart --reporter expanded
```

Output real final:

```text
00:00 +0: loading D:/projetos/urutau/urutau-app/test/auditoria_backup_local_temp_test.dart
00:00 +0: AUD-01 ZIP real + manifesto + round-trip entre sandboxes (fotos reais)
AUD-01 ZIP_REAL=C:\Users\Badger\AppData\Local\Temp\urutau_audit_zip_ba0f1b9\backup-auditoria.zip bytes=20722 entradas=[fotos/foto1.jpg, manifest.json, urutau.sqlite]
AUD-01 MANIFESTO={schemaVersion: 32, appVersion: 2.0.1, timestamp: 2026-11-12T02:21:52.055559Z, photoCount: 1, parcelaCount: 73, plantaCount: 3}
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_destino_dc738fd9\urutau.sqlite
AUD-01 CONTEUDO_ANTES propriedade=Fazenda Aurora especies=[Espécie 1, Espécie 2, Espécie 3] fotoBytesLen=2048 fotoBytesFirst8=[0, 1, 2, 3, 4, 5, 6, 7] fotoPath=C:\Users\Badger\AppData\Local\Temp\urutau_audit_roundtrip_ca6f5ee0\fotos\foto1.jpg
AUD-01 CONTEUDO_DEPOIS propriedade=Fazenda Aurora especies=[Espécie 1, Espécie 2, Espécie 3] fotoBytesLen=2048 fotoBytesFirst8=[0, 1, 2, 3, 4, 5, 6, 7] fotoPath=C:\Users\Badger\AppData\Local\Temp\urutau_audit_roundtrip_ca6f5ee0\fotos\foto1.jpg
00:00 +1: AUD-02 backup/restore com 0, 1 e 12 fotos
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_fotos0_fa445fd5\urutau.sqlite
AUD-02 n=0 zipCount=0 manifestPhotoCount=0 diskAfterRestore=0 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_fotos1_96b6f831\urutau.sqlite
AUD-02 n=1 zipCount=1 manifestPhotoCount=1 diskAfterRestore=1 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_fotos12_cabedd49\urutau.sqlite
AUD-02 n=12 zipCount=12 manifestPhotoCount=12 diskAfterRestore=12 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."
00:01 +2: AUD-03 foto órfã e foto danosa
AUD-03ANTES dbRows=1 fileDanosaExists=false orfaExists=true
AUD-03 ZIP=[urutau.sqlite, fotos/orfa.jpg, manifest.json] manifesto={schemaVersion: 32, appVersion: 2.0.1, timestamp: 2026-11-12T02:21:53.132589Z, photoCount: 1, parcelaCount: 73, plantaCount: 3}
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_coerencia_destino_c27823ee\urutau.sqlite
AUD-03 DEPOIS dbRows=1 fileDanosaOrigemExists=false orfaRestored=true orfaBytes=[9, 8, 7]
00:01 +3: AUD-04 restore de schema antigo genuíno v31 e migração para v32
AUD-04 ZIP manifestSchema=31 embeddedUserVersion=31 objetos=97
AUD-04 MSG="Backup com schema v31 (atual: v32). Migrações serão aplicadas ao reabrir. Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_schema_destino_cde3adcb\urutau.sqlite
AUD-04 DEPOIS userVersion=32 possuiRisco=true possuiFonte=true msg="Backup com schema v31 (atual: v32). Migrações serão aplicadas ao reabrir. Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)."
00:01 +4: AUD-05 falha de escrita não marca versão e próxima tentativa repete
AutoBackupService: falha no backup automático (boot segue): FileSystemException: simulação: espaço insuficiente, path = ''
AutoBackupService: backup v4 gravado em /tmp/urutau_backup_auto_v4.zip
AUD-05 falhou=false lastDepoisFalha=3 repetiu=true sucesso=true tentativas=2
00:02 +5: AUD-06 auto-backup guarda uma cópia por versão, sem rotação
AutoBackupService: backup v4 gravado em C:\Users\Badger\AppData\Local\Temp\urutau_audit_sink_67fc0fbb\urutau_backup_auto_v4.zip
AutoBackupService: backup v5 gravado em C:\Users\Badger\AppData\Local\Temp\urutau_audit_sink_67fc0fbb\urutau_backup_auto_v5.zip
AutoBackupService: backup v6 gravado em C:\Users\Badger\AppData\Local\Temp\urutau_audit_sink_67fc0fbb\urutau_backup_auto_v6.zip
AUD-06 copias=3 ficheiros=[urutau_backup_auto_v4.zip, urutau_backup_auto_v5.zip, urutau_backup_auto_v6.zip]
00:02 +6: AUD-07 escrita concorrente durante dump: snapshot íntegro, metadados incoerentes
AUD-07 before=60073 after=60074 embeddedTotal=60073 embeddedConcurrent=0 manifestParcelas=60074 integrity=ok writeError=""
00:05 +7: AUD-08 ZIP malicioso com traversal em fotos/ escreve fora do staging
AUD-08 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)." liveDbBytes=[80, 79, 87, 78] pendingDbBytes=[83, 81, 76, 105]
00:05 +8: AUD-09 schemaVersion string é validada mas deixa restore pendente apesar do erro
AUD-09 msg="Erro ao preparar restauração: type 'String' is not a subtype of type 'int?' in type cast" pendingRestore=true pendingFile=true
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_manifest_destino_e791cc20\urutau.sqlite
AUD-09 PROXIMO_BOOT_APLICOU propriedade=Fazenda Aurora
00:06 +9: AUD-10 restore sobre banco existente no host Windows falha e perde o ponteiro pendente
BackupService: restauração aplicada a C:\Users\Badger\AppData\Local\Temp\urutau_audit_copy_existente_d68ae965\urutau.sqlite
AUD-10 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)." erro="" pendingPathDepois=null pendingFileExiste=false
00:06 +10: AUD-11 ZIP sem manifest é aceite, saltando a validação de schemaVersion
AUD-11 msg="Restauração marcada. Feche o app completamente e reabra para aplicar (os dados atuais serão substituídos pelo backup)." pendingRestore=true
00:06 +11: All tests passed!
```

> Nota: o rótulo do caso `AUD-10` foi escrita inicialmente como hipótese de falha de `File.copy` no Windows. A execução final **não reproduziu** essa falha (`erro=""`): o restore sobre banco existente passou neste host. O caso `AUD-10` não é contado como achado.

## 7. Contagem final de achados

- **Blocker:** 1
- **High:** 0
- **Medium:** 5
- **Low:** 1
- **Total:** 7

