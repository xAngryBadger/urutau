# INCIDENTE: disco D: desmontado — diagnóstico e recuperação

**Data:** 2026-11-12
**Estado:** RECUPERADO (D: remapeado para `F:\_MIGRACAO_D` via `subst`)

## 1. Sintoma

O `D:` desapareceu do sistema durante a sessão:
- `Test-Path D:\projetos\urutau\...` → `False`
- `Get-PSDrive` → só C, E, F, H, Temp, Z
- Todas as ferramentas de ficheiro falhavam com `UNKNOWN: unknown error, realpath`

## 2. Diagnóstico (comandos e outputs reais)

### 2.1 A partição existe mas o volume não monta
```
Get-Partition -DiskNumber 1
  PartitionNumber : 2
  DriveLetter     : D
  GB              : 150
  Type            : Basic
  AccessPaths     : {D:\, \\?\Volume{11ba48b8-a282-4330-a4e8-3e7dd928658b}\}
```
```
Win32_LogicalDisk
  DeviceID VolumeName Size  Status
  D:                  0,00        <-- 0 bytes: volume desmontado
```

### 2.2 O Windows não identifica o filesystem
```
fsutil fsinfo volumeinfo D:
  Erro 1005: O volume não contém um sistema de arquivos reconhecido.
```
```
Repair-Volume -DriveLetter D -Scan
  ERRO: Cannot determine the file system of the drive
```
```
mountvol D: "\\?\Volume{11ba48b8-a282-4330-a4e8-3e7dd928658b}\"
  A pasta não está vazia.
```

### 2.3 Erros de I/O do hardware (12/11 22:40)
```
Get-WinEvent -ProviderName disk
  12/11/2026 22:40:24  disk  Erro detectado no dispositivo \Device\Harddisk2\DR3 durante uma operação de paginação.  (x8)
```
O `Win32_PageFileSetting` apontava para `d:\pagefile.sys` (16 384 MB) — o pagefile
num volume morto explica a avalanche de erros de paginação.

SMART do disco (KINGSTON SNV3S1000G): `HealthStatus=Healthy`, temp 36 °C, wear 0.

### 2.4 Causa raíz: VBR NTFS ZERADO
Leitura crua da partição (offset GPT = 4297064448, lba 8392704..322965503):
```
  part 2: type=a2a0d0ebe5b9334487c068b6b72699c7 lba 8392704..322965503 offset=4297064448 (4098.0 MB) nome="Basic data partition"
    VBR: nao-zero=0 OEM='........' NTFSsig='........'          <-- ZERADO
  part 3: ... offset=165358338048 (157698.0 MB)
    VBR: nao-zero=404 OEM='NTFS    ' NTFSsig='.3.....|'         <-- NTFS intacto (H:)
  part 5: ... offset=902593249280 (860780.0 MB)
    VBR: nao-zero=404 OEM='NTFS    ' NTFSsig='.3.....|'         <-- NTFS intacto (C:)
```
Sector de boot principal (LBA 0): **512 bytes, todos a zero**.
Backup boot sector (LBA 1): **512 bytes, todos a zero**.
Clusters 4 e 8 do MFT: **todos a zero**.
Varrimento dos 150 GB: **0 VBRs NTFS válidos** (nenhum backup de boot sector).
Varrimento dos 150 GB: **105 registos MFT 'FILE' sobreviventes** (índice parcial).
Amostra de 200 pontos: **103/200 sectores ainda com dados**.

Diagnóstico: **o sector de boot NTFS e o inicio do MFT foram destruídos** (comportamento
de format, não de corrupção parcial). O resto dos ficheiros continua no disco mas
deixou de ser endereçável pelo filesystem.

### 2.5 O conteúdo real estava noutro sítio
Procura em todos os volumes montados:
```
F:\_MIGRACAO_D\projetos\urutau\.git  HEAD=ref: refs/heads/main  remote=git@github.com:xAngryBadger/urutau.git
```
O `D:` era uma montagem_point para `F:\_MIGRACAO_D` (nome `_MIGRACAO_D` = migração
do disco D). O conteúdo real do repo e do devtools nunca deixou o F:.

## 3. Recuperação aplicada

```
cmd /c "subst D: F:\_MIGRACAO_D"
```
Validação:
```
repo:      True   (D:\projetos\urutau\urutau-app\lib\services\sync_service.dart)
flutter:   True   (D:\urutau-devtools\flutter\bin\flutter.bat)
adb:       True   (D:\urutau-devtools\android-sdk\platform-tools\adb.exe)
ui.ps1:    True
server pb: True
docs:      True
backup bd: True
git HEAD:  c64a7bb fix(P0): pull+push nao destrói id_parcela do servidor
```
O working tree foi preservado integralmente:
```
 M urutau-app/lib/data/database.dart          (fix do hashDoAtivoDaFoto)
 M urutau-app/lib/services/backup_service.dart (fix do path traversal)
?? docs/auditoria-backup-local.md
?? urutau-app/test/backup_path_traversal_test.dart
?? urutau-app/test/hash_ativo_foto_regressao_test.dart
```

## 4. Impacto no trabalho

**Nenhum trabalho perdido.** O commit `c64a7bb` e os fixes não commitados estão intactos.
O que ficou indisponível durante o incidente:
- servidor PocketBase 8090 (processo caiu com o volume) → reiniciar
- emulador (o job de arranque foi terminado com o volume) → reiniciar
- `vds` (Virtual Disk Service) está `Disabled` → impede `diskpart`/`Repair-Volume`
  de operar em volumes com letra de unidade.

## 5. Acções preventivas

1. **Tirar o pagefile de `d:`** — `d:\pagefile.sys` (16 GB) num volume que pode
   falhar causa a cascata de erros de paginação. Mover para `C:\pagefile.sys`.
2. **Activar o serviço `vds`** (Disabled → Manual/Automatic) para que
   `Repair-Volume` e `diskpart` funcione quando um volume falhar.
3. **Backup do repo fora do disco de trabalho** — `git push` regular para
   `origin/main` (o `c64a7bb` ainda não estava no remoto).
4. **Nunca confiar em `subst`/montagens como fonte única** — o `_MIGRACAO_D`
   deixa isso explícito: o disco D: era uma montagem de um diretório noutro volume.

## 6. Scripts de diagnóstico criados (úteis para repetir)

- `C:\Users\Badger\gpt.js` — lê a GPT e identifica o filesystem de cada partição
- `C:\Users\Badger\fullscan.js` — varre a partição a procura de registos MFT
- `C:\Users\Badger\findvbr.js` — procura um VBR NTFS válido em toda a partição
- `C:\Users\Badger\findrepo.js` — procura o repo em todos os volumes montados
