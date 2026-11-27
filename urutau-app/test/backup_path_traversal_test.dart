// Regressão B-01 (BLOCKER): o restore de um ZIP não pode escrever FORA do
// directório de staging.
//
// Bug (achado na auditoria de backup local, 2026-11-12):
//   - staging de fotos = `<docs>/restore_pending_fotos/`
//   - banco de dados VIVO = `<docs>/urutau.sqlite`
//   - `backup_service.dart` fazia
//       final relativePath = photoFile.name.substring('fotos/'.length);
//       final destPath = p.join(pendingFotosPath, relativePath);
//   - a entrada ZIP `fotos/../urutau.sqlite` resolvia para `<docs>/urutau.sqlite`
//     e escrevia lá o conteúdo do ZIP.
//
// Reproduzido pelo subagent: o banco vivo passou a conter `POWN` (bytes
// [80,79,87,78]) e a UI respondeu "Restauração marcada".
//
// Este teste tem DOIS níveis:
//   1. a REGRA — `caminhoSeguroDentroDoStaging` rejeita traversal;
//   2. o EFEITO — um ZIP malicioso real NÃO altera o banco vivo.
//
// O nível 2 é o que fecha o blocker: um teste só da função auxiliar passaria
// mesmo que ninguém a chamasse (falsificacao provou exactamente isso).

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:urutau/services/backup_service.dart';

void main() {
  group('B-01 — path traversal no restore de ZIP', () {
    test('rejeita `..` em qualquer segmento', () {
      expect(BackupService.caminhoSeguroDentroDoStaging('../urutau.sqlite'),
          isFalse,
          reason: 'esta é a entrada que escrevia no banco vivo');
      expect(BackupService.caminhoSeguroDentroDoStaging('a/../../urutau.sqlite'),
          isFalse);
      expect(BackupService.caminhoSeguroDentroDoStaging('..'), isFalse);
      expect(BackupService.caminhoSeguroDentroDoStaging('a/../b'), isFalse);
    });

    test('rejeita caminhos absolutos', () {
      expect(BackupService.caminhoSeguroDentroDoStaging('/etc/passwd'), isFalse);
      expect(BackupService.caminhoSeguroDentroDoStaging('\\windows\\system32'),
          isFalse);
      expect(BackupService.caminhoSeguroDentroDoStaging('C:\\Windows\\x.db'),
          isFalse);
    });

    test('rejeita separadores alternativos que escapam do staging', () {
      expect(BackupService.caminhoSeguroDentroDoStaging('..\\urutau.sqlite'),
          isFalse,
          reason: 'o Windows trata `\\` como separador');
      expect(
          BackupService.caminhoSeguroDentroDoStaging('sub\\..\\..\\x.db'), isFalse);
    });

    test('rejeita string vazia', () {
      expect(BackupService.caminhoSeguroDentroDoStaging(''), isFalse);
    });

    test('ACEITA caminhos legítimos', () {
      expect(BackupService.caminhoSeguroDentroDoStaging('foto1.jpg'), isTrue);
      expect(BackupService.caminhoSeguroDentroDoStaging('sub/foto2.jpg'), isTrue);
      expect(
          BackupService.caminhoSeguroDentroDoStaging('2026/11/foto com espaco.jpg'),
          isTrue);
      expect(BackupService.caminhoSeguroDentroDoStaging('a..b.jpg'), isTrue,
          reason: '`..` só é perigoso como segmento inteiro');
      expect(BackupService.caminhoSeguroDentroDoStaging('foto..jpg'), isTrue);
    });
  });

  group('B-01 — EFEITO: um ZIP malicioso não toca no banco vivo', () {
    late Directory fakeDocs;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      fakeDocs = await Directory.systemTemp.createTemp('b01_docs');
      // o `path_provider` é um MethodChannel: apontamos o "documents dir"
      // para uma pasta temporária, para o teste não tocar no sandbox real.
      PathProviderPlatform.instance =
          _FakePathProvider(fakeDocs.path);
      // o `shared_preferences` também é um MethodChannel: mock em memoria.
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    tearDown(() async {
      if (fakeDocs.existsSync()) {
        await fakeDocs.delete(recursive: true);
      }
    });

    test(
        'ZIP com `fotos/../urutau.sqlite` é rejeitado e o banco vivo fica '
        'intacto', () async {
      // ── montagem do ZIP malicioso ──────────────────────────────────────
      // `urutau.sqlite` tem de ser um SQLite VÁLIDO (o restore valida
      // integrity_check) e a entrada maliciosa tenta escrever por cima do
      // banco vivo.
      final dbTmp = File(p.join(Directory.systemTemp.path,
          'b01_${DateTime.now().microsecondsSinceEpoch}.sqlite'));
      final db = sqlite3.open(dbTmp.path);
      db.execute('CREATE TABLE marcador (txt TEXT);');
      db.execute("INSERT INTO marcador VALUES ('ORIGINAL');");
      db.dispose();

      final dbBytes = dbTmp.readAsBytesSync();
      dbTmp.deleteSync();

      const payload = 'POWN'; // marcador do atacante
      final archive = Archive();
      archive.addFile(ArchiveFile('urutau.sqlite', dbBytes.length, dbBytes));
      archive.addFile(ArchiveFile(
          'manifest.json',
          jsonEncode({'schemaVersion': 32}).length,
          utf8.encode(jsonEncode({'schemaVersion': 32}))));
      // >>> A ENTRADA MALICIOSA
      final evil = ArchiveFile('fotos/../urutau.sqlite', payload.length, payload);
      archive.addFile(evil);

      final zipBytes = ZipEncoder().encode(archive)!;

      // ── estado do banco vivo ANTES ─────────────────────────────────────
      final dbPath = await BackupService.dbFilePath;
      final liveDb = File(dbPath);

      // cria um "banco vivo" com conteúdo reconhecível
      final live = sqlite3.open(dbPath);
      live.execute('CREATE TABLE marcador (txt TEXT);');
      live.execute("INSERT INTO marcador VALUES ('BANCO-VIVO-ORIGINAL');");
      live.dispose();

      final existsBefore = await liveDb.exists();
      final bytesBefore = existsBefore ? await liveDb.readAsBytes() : <int>[];
      final mtimeBefore = existsBefore ? await liveDb.lastModified() : null;

      // ── restore ───────────────────────────────────────────────────────
      final msg = await BackupService.prepareRestoreFromBytes(zipBytes);

      // ── estado do banco vivo DEPOIS ───────────────────────────────────
      final existsAfter = await liveDb.exists();
      final bytesAfter = existsAfter ? await liveDb.readAsBytes() : <int>[];

      // a mensagem tem de REPORTAR a rejeição
      expect(msg.toLowerCase(), contains('inseguro'),
          reason: 'o restore tem de reportar a rejeição, msg="$msg"');

      // >>> o banco vivo NÃO pode ter sido substituído por `POWN`
      expect(bytesAfter, isNot(equals(utf8.encode(payload))),
          reason: 'o banco vivo foi substituído pelo payload do atacante');
      if (existsBefore) {
        expect(bytesAfter.length, bytesBefore.length,
            reason: 'o tamanho do banco vivo mudou');
        expect(
            utf8.decode(bytesAfter.take(8).toList(), allowMalformed: true),
            'SQLite f',
            reason: 'o cabeçalho do banco vivo deixou de ser SQLite');
        expect(mtimeBefore, await liveDb.lastModified(),
            reason: 'o banco vivo foi reescrito');
      }
    });
  });
}

/// `path_provider` fake: aponta o "documents dir" para uma pasta temporária.
class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationCachePath() async => root;

  @override
  Future<String?> getLibraryPath() async => root;

  @override
  Future<String?> getDownloadsPath() async => root;
}
