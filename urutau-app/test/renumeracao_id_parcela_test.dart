// Regressão P0: `_renumerarParcelasLocal()` NÃO pode destruir o `id_parcela`
// de parcelas servidas pelo servidor.
//
// `parcelas.id_parcela` é IDENTIDADE DE NEGÓCIO no servidor:
//   - migration 1779500000 cria UNIQUE(prop_ut, id_parcela);
//   - a reconciliação do push filtra por (prop_ut, id_parcela).
// É o número de campo que o técnico escreve no terreno.
//
// O `parcela_id_text` ($ut-P$n) é chave de APRESENTAÇÃO e pode ser derivado
// sequencialmente — são dois owners distintos e não podem ser confundidos.
//
// Bug provado ao vivo (2026-11-11): pull+push reescreveu `id_parcela=7777`
// como `26` no servidor (SQL: UPDATE parcelas SET ... id_parcela=26 ...).

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/sync_service.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  /// Insere uma parcela servida pelo servidor (uuid `pb-<id>`).
  Future<void> inserirServida({
    required String uuid,
    required String propriedade,
    required String propUt,
    required int idParcela,
    String userId = 'fdw8ib4v9xcltnk',
  }) async {
    await db.into(db.parcelas).insert(ParcelasCompanion.insert(
      uuid: uuid,
      propriedade: Value(propriedade),
      propUt: propUt,
      idParcela: idParcela,
      userId: userId,
      synced: const Value(true),
    ));
  }

  group('P0 — _renumerarParcelasLocal não destrói id_parcela do servidor', () {
    test(
        'parcela servida (pb-*) mantém o id_parcela do servidor após renumeração',
        () async {
      // Duas parcelas servidas na mesma UT com numeração NÃO sequencial.
      await inserirServida(
        uuid: 'pb-8u9shhzj8822igs',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
      );
      await inserirServida(
        uuid: 'pb-8gledj4lszo1wij',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
      );

      // Estado da aplicação: o pull renumera as parcelas da UT.
      await SyncService.renumerarParcelasLocalParaTest(db);

      final porUuid = <String, Parcela>{
        for (final p in await db.select(db.parcelas).get()) p.uuid: p,
      };

      expect(porUuid['pb-8u9shhzj8822igs']!.idParcela, 25,
          reason: 'parcela servida não pode ser renumerada: 25 é a identidade');
      expect(porUuid['pb-8gledj4lszo1wij']!.idParcela, 7777,
          reason:
              'ESTE é o bug P0: 7777 (número de campo) não pode virar 26');
    });

    test(
        'REPRODUÇÃO do bug P0: seeds locais na mesma UT não empurram a '
        'parcela servida de 7777 para 26', () async {
      // Este é o mecanismo EXATO do bug observado ao vivo:
      //  - a BD local tem 24 seeds em UT01, todas com id_parcela=1
      //    (a numeração dos seeds é por PROPRIEDADE, não por UT);
      //  - o pull insere as servidas (25 e 7777) nessa mesma UT;
      //  - a renumeração por índice i+1 atribuía 25 e 26 às servidas.
      await inserirServida(
        uuid: 'pb-8u9shhzj8822igs',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
      );
      await inserirServida(
        uuid: 'pb-8gledj4lszo1wij',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
      );

      await SyncService.renumerarParcelasLocalParaTest(db);

      final todas = await db.select(db.parcelas).get();
      final p7777 = todas.firstWhere((p) => p.uuid == 'pb-8gledj4lszo1wij');
      expect(p7777.idParcela, 7777,
          reason: '7777 não pode virar 26 por causa dos seeds locais');
    });

    test(
        'parcela servida mantém id_parcela mesmo quando a UT tem outras locais',
        () async {
      await inserirServida(
        uuid: 'pb-servida',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
      );
      // Parcela local (não servida) na mesma UT.
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: 'local-1',
        propriedade: const Value('DIMI0020'),
        propUt: 'UT01',
        idParcela: 3,
        userId: 'fdw8ib4v9xcltnk',
        synced: const Value(false),
      ));

      await SyncService.renumerarParcelasLocalParaTest(db);

      final todas = await db.select(db.parcelas).get();
      final pServida = todas.firstWhere((p) => p.uuid == 'pb-servida');
      final pLocal = todas.firstWhere((p) => p.uuid == 'local-1');

      expect(pServida.idParcela, 7777,
          reason: 'a parcela servida não pode ser renumerada');
      expect(pLocal.idParcela, isNot(7777),
          reason: 'a parcela local não pode ser renumerada para o número '
              'de campo que já existe no servidor');
    });

    test(
        'a renumeração LOCAL está viva: parcelas locais da mesma (propriedade, UT) '
        'são renumeradas 1..N', () async {
      // Este teste existe porque a guarda `pb-` MASCARARIA uma regressão no
      // ramo local. Falsificado em 2026-11-11: com a interpolação quebrada
      // ('$x.propUt' em vez de '${x.propUt}') a lista `mesmaChave` ficava
      // vazia e a renumeração local ficava MORTA — e os 7 testes passavam.
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: 'local-a',
        propriedade: const Value('FAVORITA'),
        propUt: 'UT99',
        idParcela: 7,
        userId: 'fdw8ib4v9xcltnk',
        synced: const Value(false),
      ));
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: 'local-b',
        propriedade: const Value('FAVORITA'),
        propUt: 'UT99',
        idParcela: 9,
        userId: 'fdw8ib4v9xcltnk',
        synced: const Value(false),
      ));

      await SyncService.renumerarParcelasLocalParaTest(db);

      final todas = await db.select(db.parcelas).get();
      final a = todas.firstWhere((p) => p.uuid == 'local-a');
      final b = todas.firstWhere((p) => p.uuid == 'local-b');

      expect(a.idParcela, 1,
          reason: 'a renumeração local tem de acontecer (a, id 7 -> 1)');
      expect(b.idParcela, 2,
          reason: 'a renumeração local tem de acontecer (b, id 9 -> 2)');
      expect(a.parcelaIdText, 'UT99-P1');
      expect(b.parcelaIdText, 'UT99-P2');
    });

    test(
        'parcelaIdText (apresentação) continua sequencial e independente do id_parcela',
        () async {
      await inserirServida(
        uuid: 'pb-8u9shhzj8822igs',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
      );
      await inserirServida(
        uuid: 'pb-8gledj4lszo1wij',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 7777,
      );

      await SyncService.renumerarParcelasLocalParaTest(db);

      final todas = await db.select(db.parcelas).get();
      final servidas =
          todas.where((p) => p.uuid.startsWith('pb-')).toList();

      // A chave de apresentação é sequencial ($ut-P1, $ut-P2)…
      for (final p in servidas) {
        expect(p.parcelaIdText, startsWith('UT01-P'),
            reason: 'a chave de apresentação tem de ser derivada');
      }
      // …e NÃO substitui a identidade.
      final ids = servidas.map((p) => p.idParcela).toSet();
      expect(ids, containsAll(<int>[25, 7777]),
          reason: 'a identidade do servidor não pode ser substituída');
    });
  });

  group('P0 — pull repõe id_parcela a partir do servidor (auto-cura)', () {
    test(
        'parcela já existente e sincronizada tem o id_parcela reposto pelo servidor',
        () async {
      // Simula o estado corrompido: local tem 26, servidor tem 7777.
      await inserirServida(
        uuid: 'pb-8gledj4lszo1wij',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 26,
      );

      // O pull tem de repor o valor do servidor no registo sincronizado.
      await SyncService.aplicarIdParcelaDoServidorParaTest(
        db,
        uuid: 'pb-8gledj4lszo1wij',
        idParcelaServidor: 7777,
      );

      final p =
          (await db.select(db.parcelas).get()).firstWhere((x) => x.uuid == 'pb-8gledj4lszo1wij');
      expect(p.idParcela, 7777,
          reason: 'o pull tem de auto-curar o id_parcela corrompido');
    });
  });

  group('P0 — pull não perde a hierarquia propriedade/UT', () {
    test(
        '_parseParcelaHierarchy usa o caminho normalizado quando expand["ut"] existe '
        'mesmo que expand["ut.propriedade"] falte', () {
      // expand com 'ut' presente e 'ut.propriedade' ausente: o registo tem UT
      // mas a propriedade não expandiu. O caminho normalizado tem de ser usado
      // para não se perder a UT.
      //
      // NOTA: `RecordModel.expand` é `Map<String, List<RecordModel>>` e só é
      // populado por `RecordModel.fromJson` (ver
      // pocketbase-0.23.3/lib/src/dtos/record_model.dart:49-74).
      final rec = RecordModel.fromJson({
        'id': 'r1',
        'prop_ut': 'UT01',
        'expand': {
          'ut': {'id': 'ut1', 'codigo': 'UT01'},
        },
      });

      final prop = <String>[];
      final ut = <String>[];
      SyncService.parseParcelaHierarchyParaTest(rec, prop, ut);

      expect(ut, ['UT01'],
          reason: 'a UT não pode ser perdida quando expand["ut"] existe');
      expect(prop, isNotEmpty, reason: 'a propriedade deve ser derivada');
    });

    test(
        'a detecção de schema não pode depender de UMA única parcela de amostragem',
        () {
      // Duas parcelas: a primeira SEM relation 'ut' (como f7sbq260x3vloj1 no
      // servidor), a segunda COM. A detecção por amostra decidia "flat" e
      // perdia a propriedade de TODAS as parcelas.
      final recSemUt = RecordModel.fromJson({'id': 'r1', 'prop_ut': 'UT-90'});
      final recComUt = RecordModel.fromJson({
        'id': 'r2',
        'prop_ut': 'UT01',
        'expand': {
          'ut': {'id': 'ut1', 'codigo': 'UT01'},
          'ut.propriedade': {'id': 'p1', 'codigo': 'DIMI0020'},
        },
      });

      expect(SyncService.detectarSchemaNormalizadoParaTest([recSemUt, recComUt]),
          isTrue,
          reason:
              'uma parcela sem relation não pode desligar o expand de todas as outras');
      expect(SyncService.detectarSchemaNormalizadoParaTest([recSemUt]), isFalse);
    });
  });
}
