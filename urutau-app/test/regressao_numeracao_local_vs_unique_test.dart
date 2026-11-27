// ============================================================
// regressao_numeracao_local_vs_unique_test.dart
//
// Auditoria de sync do Urutau: numeração LOCAL de parcelas vs a
// identidade REAL do servidor.
//
//   servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js:92
//     UNIQUE(prop_ut, id_parcela)
//
//   sync_service.dart:1532  _renumerarParcelasLocal()
//     numera por (propriedade, UT) — 1, 2, 3... dentro de cada chave
//
// Testes puros de base de dados (sem rede): fixam o comportamento ACTUAL
// do app. Os que fixam comportamento DEFECTUOSO estão marcados
// [COMPORTAMENTO ACTUAL = BUG] e são referenciados no documento
// docs/auditoria-draft-reedicao-sync.md.
// ============================================================

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/sync_service.dart';

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> inserir({
    required String uuid,
    required String propriedade,
    required String propUt,
    required int idParcela,
    String userId = 'usr-local-1',
    bool synced = false,
    bool prontaParaSync = true,
  }) async {
    await db.into(db.parcelas).insert(ParcelasCompanion.insert(
      uuid: uuid,
      propriedade: drift.Value(propriedade),
      propUt: propUt,
      idParcela: idParcela,
      userId: userId,
      synced: drift.Value(synced),
      prontaParaSync: drift.Value(prontaParaSync),
    ));
  }

  group('numeração local vs UNIQUE(prop_ut, id_parcela) do servidor', () {
    test('as parcelas SERVIDAS (pb-*) nunca são renumeradas — garantia do '
        'commit c64a7bb', () async {
      // as duas parcelas que partilham UT01 no servidor real
      await inserir(
        uuid: 'pb-srv25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: true,
      );
      await inserir(
        uuid: 'pb-srv7777',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
        synced: true,
      );

      await SyncService.renumerarParcelasLocalParaTest(db);

      final p25 = await db.getParcelaByUuid('pb-srv25');
      final p7777 = await db.getParcelaByUuid('pb-srv7777');
      expect(p25!.idParcela, 25,
          reason: 'sync_service.dart:1542-1550 — para uuid pb-* só é '
              'derivada a chave de apresentação, nunca o id_parcela');
      expect(p7777!.idParcela, 7777,
          reason: 'regressão do P0 de c64a7bb: 7777 nunca passa a 26');
      // a chave de apresentação é derivada (1, 2, 3... dentro da UT)
      expect(p25.parcelaIdText, isNotNull);
      expect(p7777.parcelaIdText, isNotNull);
    });

    test('[COMPORTAMENTO ACTUAL = BUG] a renumeração local REESCREVE o '
        'id_parcela de uma parcela local por sincronizar', () async {
      await inserir(
        uuid: 'pb-srv25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: true,
      );
      await inserir(
        uuid: 'pb-srv7777',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
        synced: true,
      );
      // parcela local (ainda por sincronizar) com o número de campo 5
      await inserir(
        uuid: 'local-5',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 5,
        synced: false,
      );

      await SyncService.renumerarParcelasLocalParaTest(db);

      final local = await db.getParcelaByUuid('local-5');
      expect(local!.idParcela, 2,
          reason: 'sync_service.dart:1590 — o número de campo escrito pelo '
              'técnico (5) é reescrito pela posição no grupo '
              '(DIMI0020|UT01); o push seguinte envia 2 e o servidor passa a '
              'ter outra identidade de negócio do que a registada no campo');
    });

    test('[COMPORTAMENTO ACTUAL = BUG] duas parcelas LOCAIS na mesma UT mas '
        'em propriedades diferentes ficam com o MESMO id_parcela', () async {
      // O catálogo estático (database.dart:733) dá idParcela=1 a TODA a
      // parcela semeada, e "Assumir" (parcela_form_screen.dart:405-412) não
      // altera esse número — só o dono e o estado de sync.
      // As duas seeds abaixo já existem na BD de teste (forTesting semeia o
      // catálogo): o técnico assume-as.
      final seeds = await (db.select(db.parcelas)
            ..where((t) => t.propUt.equals('UT01')))
          .get();
      expect(seeds.where((p) => p.idParcela == 1).length,
          greaterThanOrEqualTo(2),
          reason: 'várias seeds de UT01 partilham o número 1');

      final alvos = seeds.where((p) => p.idParcela == 1).take(2).toList();
      for (final s in alvos) {
        await db.updateParcela(
          ParcelasCompanion(
            userId: const drift.Value('usr-local-1'),
            synced: const drift.Value(false),
          ),
          s.uuid,
        );
      }

      await SyncService.renumerarParcelasLocalParaTest(db);

      final a = await db.getParcelaByUuid(alvos[0].uuid);
      final b = await db.getParcelaByUuid(alvos[1].uuid);
      expect(a!.idParcela, 1);
      expect(b!.idParcela, 1,
          reason: 'a renumeração é por (propriedade, UT) — cada uma fica '
              'sozinha no seu grupo e continua com 1; mas o servidor '
              'identifica por (UT, id_parcela): o 2.º create é rejeitado '
              'com 400 UNIQUE');
      expect(a.propUt, b.propUt);
      expect(a.idParcela, b.idParcela);
      expect(a.propriedade, isNot(b.propriedade),
          reason: 'as duas seeds são de propriedades diferentes — a '
              'numeração local não colide, a identidade do servidor colide');
    });

    test('[COMPORTAMENTO ACTUAL = BUG] findParcelaDuplicada LANÇA quando há '
        'duas linhas locais com a mesma (prop_ut, id_parcela, user) — o pull '
        'inteiro aborta', () async {
      await inserir(
        uuid: 'local-a',
        propriedade: 'PROP-A',
        propUt: 'UT01',
        idParcela: 1,
      );
      await inserir(
        uuid: 'local-b',
        propriedade: 'PROP-B',
        propUt: 'UT01',
        idParcela: 1,
      );

      await expectLater(
        db.findParcelaDuplicada('UT01', 1, 'usr-local-1'),
        throwsA(anything),
        reason: 'database.dart:967-976 — getSingleOrNull() lança quando '
            'devolve 2 linhas; a excepção sai do ciclo do pull e aborta a '
            'importação inteira (sync_service.dart:1504-1506 devolve 0)',
      );
    });

    test('a renumeração só toca no grupo (propriedade, UT) da própria '
        'parcela — parcelas de outra UT não são reindexadas', () async {
      await inserir(
        uuid: 'ut01-a',
        propriedade: 'PROP-A',
        propUt: 'UT01',
        idParcela: 3,
      );
      await inserir(
        uuid: 'ut01-b',
        propriedade: 'PROP-A',
        propUt: 'UT01',
        idParcela: 9,
      );
      await inserir(
        uuid: 'ut02-a',
        propriedade: 'PROP-A',
        propUt: 'UT02',
        idParcela: 7,
      );

      await SyncService.renumerarParcelasLocalParaTest(db);

      final a = await db.getParcelaByUuid('ut01-a');
      final b = await db.getParcelaByUuid('ut01-b');
      final c = await db.getParcelaByUuid('ut02-a');
      expect(a!.idParcela, 1, reason: 'primeiro da chave (PROP-A|UT01) → 1');
      expect(b!.idParcela, 2, reason: 'segundo da chave (PROP-A|UT01) → 2');
      expect(c!.idParcela, 1, reason: 'chave (PROP-A|UT02) independente → 1');
    });
  });
}
