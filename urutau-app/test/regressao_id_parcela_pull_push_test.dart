// ===========================================================================
// REGRESSÃO ADVERSARIAL — fix P0 do `id_parcela` (commit c64a7bb + working tree)
//
// O que este ficheiro tenta QUEBRAR (e não confirmar):
//
//   1. Pull→push com os 6 registos `parcelas` do servidor real (2026-11-11):
//      90 (UT-90), 7 (UT-77), 99 (Hostil - UT-99), 4242 (DIMI0020, SEM
//      relation `ut`), 25 e 7777 (ambos UT01/DIMI0020). O objectivo é ver se
//      algum `id_parcela` é reescrito, se a relation `ut`/`propriedade` se
//      perde e se o `expand` é SEMPRE pedido (o bug medido: a sonda pedia
//      expand e o download real não).
//
//   2. Push de uma parcela JÁ SERVIDA (uuid `pb-*`): o fix diz que o servidor
//      é o dono da hierarquia e que o push NÃO pode recriar a UT. O teste
//      verifica o corpo real do PATCH e a ausência de POST /uts.
//
//   3. Os dois caminhos em que o fix NÃO fecha o D3:
//        (a) a relation `ut` está VAZIA no servidor (registo 4242);
//        (b) a LEITURA da `ut` do servidor falha (403/timeout) — o `_utIdDoServidor`
//            devolve null e o push cai no fallback que CRIA a UT.
//
//   4. A renumeração local passou a ser por (propriedade|UT) enquanto a
//      UNIQUE do servidor é (prop_ut, id_parcela) — só a UT. O teste prova
//      que o app pode ficar com DUAS parcelas locais com o mesmo
//      (prop_ut, id_parcela) e que o servidor rejeita a segunda.
//
// O servidor é um PocketBase FALSO (HttpServer real) em `regressao_fake_pb_server.dart`,
// que reproduz o contrato HTTP do PocketBase (incluindo o `expand` só com as
// relations pedidas e a UNIQUE (prop_ut, id_parcela)).
// ===========================================================================

import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/sync_service.dart';

import 'regressao_fake_pb_server.dart';

const _userId = 'fdw8ib4v9xcltnk';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // O binding de widgets instala um `HttpClient` que devolve 400 para TUDO.
  // O PocketBase falso é HTTP a sério em 127.0.0.1 → restaura o cliente real.
  HttpOverrides.global = null;

  setUpAll(() {
    // `hasInternet()` usa o connectivity_plus — sem isto o pull aborta.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => <String>['wifi'],
    );
    // O `login()` escreve no flutter_secure_storage — sem mock rebenta com
    // MissingPluginException e o login devolve false.
    final secureStorage = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = call.arguments as Map<Object?, Object?>? ?? {};
        final key = args['key']?.toString();
        switch (call.method) {
          case 'write':
            secureStorage[key!] = args['value']?.toString() ?? '';
            return null;
          case 'read':
            return secureStorage[key];
          case 'delete':
            secureStorage.remove(key);
            return null;
          case 'deleteAll':
            secureStorage.clear();
            return null;
          case 'containsKey':
            return secureStorage.containsKey(key);
          case 'readAll':
            return Map<String, String>.from(secureStorage);
          default:
            return null;
        }
      },
    );
  });

  late AppDatabase db;
  late FakePb pb;
  late SyncService svc;

  Future<void> montarCenario({
    List<Map<String, dynamic>>? parcelas,
    Map<String, dynamic>? sementeExtra,
  }) async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    pb = await FakePb.start();

    for (final p in parcelas ?? parcelasCriticasDoServidor()) {
      pb.addParcela(p);
    }
    // Hierarquia real do servidor (2026-11-11).
    pb.addPropriedade(
        {'id': 'bvemnfkmtgv7yku', 'codigo': 'DIMI0020', 'nome': 'DIMI0020'});
    pb.addPropriedade({
      'id': 'drzga9cyoe1bj4a',
      'codigo': 'Sem propriedade',
      'nome': 'Sem propriedade'
    });
    pb.addUt(
        {'id': '3juq54zjf9sjky8', 'codigo': 'UT01', 'propriedade': 'bvemnfkmtgv7yku'});
    pb.addUt(
        {'id': 'qjjomv3ql8o5j8c', 'codigo': 'UT-90', 'propriedade': 'drzga9cyoe1bj4a'});
    pb.addUt(
        {'id': 'kq8n4qug2y365rq', 'codigo': 'UT-77', 'propriedade': 'drzga9cyoe1bj4a'});
    pb.addUt({
      'id': '5jj75gafeqelwhi',
      'codigo': 'Hostil - UT-99',
      'propriedade': 'drzga9cyoe1bj4a'
    });

    if (sementeExtra != null) {
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: sementeExtra['uuid'] as String,
        propriedade: Value(sementeExtra['propriedade'] as String),
        propUt: sementeExtra['propUt'] as String,
        idParcela: sementeExtra['idParcela'] as int,
        userId: (sementeExtra['userId'] as String?) ?? _userId,
        synced: Value((sementeExtra['synced'] as bool?) ?? false),
        prontaParaSync: Value((sementeExtra['prontaParaSync'] as bool?) ?? true),
        createdAt: Value(DateTime(2026, 11, 20)),
        updatedAt: Value(DateTime(2026, 11, 20)),
      ));
    }

    SharedPreferences.setMockInitialValues({'server_url': pb.url});
    svc = SyncService(db);
    // O `init()` rebota no flutter_secure_storage (MissingPluginException em
    // teste unitário) DEPOIS de criar o cliente PocketBase — o que interessa.
    try {
      await svc.init();
    } catch (_) {}
    // O `login()` autentica no servidor falso; a escrita no secure storage
    // rebota e é apanhada pelo próprio `login()` (devolve false), mas o
    // `authStore` do PocketBase JÁ ficou válido.
    await svc.login('fake@urutau.local', 'senha-falsa');
    // O `pullDadosDoServidor` exige `_currentUser != null` (o `_tryAutoAuth`
    // verifica). Sem isto o pull devolve 0 e "Sessão expirada".
    final user = await db.getUsuarioByUuid(_userId);
    if (user != null) {
      await svc.setCurrentUser(user, password: 'senha-falsa');
    }
  }

  tearDown(() async {
    await db.close();
    await pb.close();
  });

  group('P0 — o pull preserva a identidade do servidor', () {
    test('os 6 id_parcela do servidor sobrevivem ao pull (90/7/99/4242/25/7777)',
        () async {
      await montarCenario();

      final importados = await svc.pullDadosDoServidor(userId: _userId);
      expect(importados, 6,
          reason:
              'as 6 parcelas do servidor têm de ser importadas (lastError=${svc.lastError})');

      final esperado = {
        'pb-sk6mdrkvtqcs6tz': 90,
        'pb-78mni24nr5os3mc': 7,
        'pb-8zron835bf2h7ih': 99,
        'pb-f7sbq260x3vloj1': 4242,
        'pb-8u9shhzj8822igs': 25,
        'pb-8gledj4lszo1wij': 7777,
      };
      for (final entrada in esperado.entries) {
        final p = await db.getParcelaByUuid(entrada.key);
        expect(p, isNotNull, reason: '${entrada.key} tem de existir localmente');
        expect(p!.idParcela, entrada.value,
            reason:
                '${entrada.key}: id_parcela do servidor não pode ser reescrito');
      }
    });

    test('a hierarquia (propriedade + UT) do servidor também sobrevive',
        () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);

      final p25 = await db.getParcelaByUuid('pb-8u9shhzj8822igs');
      expect(p25!.propriedade, 'DIMI0020');
      expect(p25.propUt, 'UT01');

      final p7777 = await db.getParcelaByUuid('pb-8gledj4lszo1wij');
      expect(p7777!.propriedade, 'DIMI0020');
      expect(p7777.propUt, 'UT01');

      final p90 = await db.getParcelaByUuid('pb-sk6mdrkvtqcs6tz');
      expect(p90!.propriedade, 'Sem propriedade');
      expect(p90.propUt, 'UT-90');

      // O UT 'Hostil - UT-99' tem de chegar INTEIRO (não partido em
      // 'Hostil' + 'UT-99').
      final p99 = await db.getParcelaByUuid('pb-8zron835bf2h7ih');
      expect(p99!.propUt, 'Hostil - UT-99');
    });

    test('o download real pede `expand=ut,ut.propriedade` SEMPRE (sonda e download)',
        () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);

      final pedidosParcelas = pb.pedidos
          .where((p) => p.path == '/api/collections/parcelas/records')
          .toList();
      expect(pedidosParcelas.length, greaterThanOrEqualTo(2),
          reason: 'há a sondagem (perPage=1) e o download (perPage=200)');
      for (final p in pedidosParcelas) {
        expect(p.query['expand'], 'ut,ut.propriedade',
            reason: 'qualquer pedido de parcelas tem de pedir o expand');
      }
    });

    test('não há duplicados locais de (propUt, idParcela) depois do pull',
        () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);

      final todas = await db.select(db.parcelas).get();
      final vistas = <String>{};
      final duplicados = <String>[];
      for (final p in todas) {
        final chave = '${p.propUt}|${p.idParcela}';
        if (!vistas.add(chave)) duplicados.add(chave);
      }
      // As seeds do catálogo (1 por propriedade) JÁ colidem entre si: é o
      // estado herdado do catálogo estático. O que não pode acontecer é uma
      // colisão com os números do SERVIDOR (25/7777/4242/90/7/99).
      for (final d in duplicados) {
        expect(d, isNot('UT01|25'));
        expect(d, isNot('UT01|7777'));
        expect(d, isNot('DIMI0020|4242'));
        expect(d, isNot('UT-90|90'));
        expect(d, isNot('UT-77|7'));
        expect(d, isNot('Hostil - UT-99|99'));
      }
    });
  });

  group('P0/D3 — o push de uma parcela já servida não pode recriar a hierarquia',
      () {
    test('parcela COM `ut` no servidor: nenhum POST /uts e o PATCH mantém a `ut`',
        () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);
      pb.pedidos.clear();

      await svc.syncSingleParcela('pb-8gledj4lszo1wij');

      expect(pb.pedidosDe('POST', '/api/collections/uts/records'), isEmpty,
          reason: 'a UT do servidor é a dona — não pode ser recriada');
      expect(pb.pedidosDe('POST', '/api/collections/propriedades/records'),
          isEmpty);

      final patch = pb.pedidosDe('PATCH', '/api/collections/parcelas/records');
      expect(patch.length, 1);
      expect(patch.first.corpo['ut'], '3juq54zjf9sjky8',
          reason: 'o PATCH tem de reenviar a relation `ut` do servidor');
      expect(patch.first.corpo['id_parcela'], 7777,
          reason: 'o PATCH tem de reenviar o id_parcela do servidor (campo número)');
      expect(patch.first.corpo['prop_ut'], 'UT01');
    });

    test(
        'ACHADO (alta) — parcela SEM `ut` no servidor (4242/DIMI0020): o push '
        'CRIA uma UT nova e re-aponta a parcela', () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);
      pb.pedidos.clear();

      await svc.syncSingleParcela('pb-f7sbq260x3vloj1');

      final postsUt = pb.pedidosDe('POST', '/api/collections/uts/records');
      expect(postsUt, isNotEmpty,
          reason: 'ACHADO: o fix cria uma UT onde o servidor não tinha nenhuma');
      expect(postsUt.first.corpo['codigo'], 'DIMI0020');

      final patch = pb.pedidosDe('PATCH', '/api/collections/parcelas/records');
      expect(patch.length, 1);
      final utEnviada = patch.first.corpo['ut'];
      expect(utEnviada, isNotEmpty,
          reason: 'ACHADO: a parcela passa a apontar para a UT inventada');
      expect(utEnviada, isNot('3juq54zjf9sjky8'));
    });

    test(
        'VERIFICADO — se a LEITURA da `ut` do servidor falha (403 no GET), o '
        'push não quebra: a hierarquia local re-resolve a MESMA UT e o PATCH '
        'mantém-na (o "dono" não é descartado)', () async {
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);
      pb.pedidos.clear();
      // Simula: o GET /records/<id> é recusado (403). O `_utIdDoServidor`
      // engole o erro e devolve null — o push cai na resolução local, que
      // encontra a mesma UT (UT01/DIMI0020) e não recria nada.
      pb.statusGetOne = 403;

      await svc.syncSingleParcela('pb-8gledj4lszo1wij');

      expect(pb.pedidosDe('POST', '/api/collections/uts/records'), isEmpty,
          reason: 'a UT já existe (resolvida por listagem local) — não recriar');
      final patch = pb.pedidosDe('PATCH', '/api/collections/parcelas/records');
      expect(patch.length, 1);
      expect(patch.first.corpo['ut'], '3juq54zjf9sjky8',
          reason: 'o PATCH mantém a relation `ut` correcta (dono preservado)');
    });
  });

  group('P0 — a numeração local tem de respeitar a UNIQUE (prop_ut, id_parcela)',
      () {
    test(
        'ACHADO (média) — duas parcelas locais de propriedades diferentes na '
        'mesma UT acabam com o MESMO id_parcela e o servidor rejeita a 2ª',
        () async {
      // O servidor já tem (UT01, 7777) e (UT01, 25).
      await montarCenario();
      await svc.pullDadosDoServidor(userId: _userId);

      // Duas parcelas LOCAIS (o utilizador está a trabalhar em duas
      // propriedades diferentes da MESMA UT).
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: 'local-propA-ut01',
        propriedade: const Value('PROP_A'),
        propUt: 'UT01',
        idParcela: 1,
        userId: _userId,
        synced: const Value(false),
        prontaParaSync: const Value(true),
        createdAt: Value(DateTime(2026, 11, 20)),
        updatedAt: Value(DateTime(2026, 11, 20)),
      ));
      await db.into(db.parcelas).insert(ParcelasCompanion.insert(
        uuid: 'local-propB-ut01',
        propriedade: const Value('PROP_B'),
        propUt: 'UT01',
        idParcela: 1,
        userId: _userId,
        synced: const Value(false),
        prontaParaSync: const Value(true),
        createdAt: Value(DateTime(2026, 11, 20)),
        updatedAt: Value(DateTime(2026, 11, 20)),
      ));

      await SyncService.renumerarParcelasLocalParaTest(db);

      final a = await db.getParcelaByUuid('local-propA-ut01');
      final b = await db.getParcelaByUuid('local-propB-ut01');
      expect(a!.idParcela, b!.idParcela,
          reason:
              'ACHADO: a renumeração é por (propriedade|UT) e a UNIQUE do '
              'servidor é por (prop_ut,id_parcela) — o mesmo id em duas '
              'propriedades da mesma UT colide no servidor');

      // Consequência no servidor: a segunda é rejeitada com 400 UNIQUE.
      pb.pedidos.clear();
      await svc.syncSingleParcela('local-propA-ut01');
      await expectLater(
        svc.syncSingleParcela('local-propB-ut01'),
        throwsA(anything),
        reason: 'o servidor rejeita a segunda: UNIQUE(prop_ut,id_parcela)',
      );
    });
  });
}
