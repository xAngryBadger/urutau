// ============================================================
// regressao_sync_reedicao_mock_pb_test.dart
//
// Auditoria de sync do Urutau: re-editar parcela já sincronizada,
// continuar parcela em rascunho e misturar pull/push.
//
// Este teste NÃO toca em código de produção: sobe um PocketBase SIMULADO
// (dart:io HttpServer) que fala o mesmo protocolo do PB 0.23 e deixa o
// SyncService REAL correr contra ele. Assim os caminhos exercitados são
// exactamente os de produção:
//
//   sync_service.dart:1197  pullDadosDoServidor()
//   sync_service.dart:2219  syncSingleParcela()
//   sync_service.dart:2287  _syncParcela()
//   sync_service.dart:735   syncAll()
//
// O simulado reproduz a fronteira de verdade do servidor:
//   UNIQUE(prop_ut, id_parcela)
//   (servidorbadger/pb_migrations/1779500000_unique_parcelas_prop_ut_id_parcela.js:92)
//
// Os testes que fixam um comportamento DEFECTUOSO estão marcados
// [COMPORTAMENTO ACTUAL = BUG] e são referenciados no documento
// docs/auditoria-draft-reedicao-sync.md.
// ============================================================

import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/sync_service.dart';

// ─────────────────────────────────────────────────────────────
// PocketBase simulado
// ─────────────────────────────────────────────────────────────

class _MockPb {
  _MockPb(this._server);

  final HttpServer _server;

  /// Coleções: nome -> registos.
  final Map<String, List<Map<String, dynamic>>> dados =
      <String, List<Map<String, dynamic>>>{};

  /// Log de chamadas (método + path) — prova o que foi ao servidor.
  final List<String> chamadas = <String>[];

  /// Quando true, o POST de plantas responde 400 (simula a falha parcial).
  bool falharCreatePlanta = false;

  int _seq = 0;

  static Future<_MockPb> iniciar() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final mock = _MockPb(server);
    mock._loop();
    return mock;
  }

  String get url => 'http://127.0.0.1:${_server.port}';

  List<Map<String, dynamic>> get parcelas =>
      dados.putIfAbsent('parcelas', () => <Map<String, dynamic>>[]);

  /// Nº de escritas (POST) na coleção parcelas — duplicação no servidor.
  int get createsParcelas => chamadas
      .where((c) => c == 'POST /api/collections/parcelas/records')
      .length;

  /// Nº de actualizações (PATCH) na coleção parcelas.
  int get patchesParcelas => chamadas
      .where((c) => c.startsWith('PATCH /api/collections/parcelas/records/'))
      .length;

  Future<void> _loop() async {
    await for (final req in _server) {
      try {
        await _handle(req);
      } catch (_) {
        // nunca deixa a request pendurada
      } finally {
        try {
          await req.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    chamadas.add('${req.method} $path');

    final raw = await utf8.decoder.bind(req).join();
    final body = <String, dynamic>{};
    if (raw.isNotEmpty) {
      try {
        if (req.headers.contentType?.mimeType == 'multipart/form-data') {
          final m = RegExp(r'name="@jsonPayload"\r\n\r\n([\s\S]*?)\r\n--')
              .firstMatch(raw);
          if (m != null) {
            final decoded = jsonDecode(m.group(1)!);
            if (decoded is Map) {
              body.addAll(decoded.cast<String, dynamic>());
            }
          }
        } else {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            body.addAll(decoded.cast<String, dynamic>());
          }
        }
      } catch (_) {}
    }

    final resp = req.response;
    resp.headers.contentType = ContentType.json;
    resp.headers.date = DateTime.now().toUtc();

    if (path == '/api/health') {
      resp.statusCode = 200;
      resp.write(jsonEncode({'code': 200, 'message': 'OK'}));
      return;
    }

    if (path.endsWith('/auth-with-password')) {
      resp.statusCode = 200;
      resp.write(jsonEncode({
        'token': _token(),
        'record': {
          'id': 'usr-local-1',
          'collectionId': 'pbc_users',
          'collectionName': 'users',
          'email': 'tecnico@urutau.local',
          'name': 'Tecnico',
          'created': '2026-01-01T00:00:00.000Z',
          'updated': '2026-01-01T00:00:00.000Z',
        },
        'meta': <String, dynamic>{},
      }));
      return;
    }

    final m = RegExp(r'^/api/collections/([^/]+)/records(?:/([^/]+))?$')
        .firstMatch(path);
    if (m == null) {
      resp.statusCode = 404;
      resp.write(jsonEncode({'code': 404, 'message': 'not found', 'data': {}}));
      return;
    }

    final nome = m.group(1)!;
    final id = m.group(2);
    final lista =
        dados.putIfAbsent(nome, () => <Map<String, dynamic>>[]);

    if (req.method == 'GET') {
      if (id != null) {
        final achados = lista.where((r) => r['id'] == id).toList();
        if (achados.isEmpty) {
          resp.statusCode = 404;
          resp.write(
              jsonEncode({'code': 404, 'message': 'not found', 'data': {}}));
          return;
        }
        resp.statusCode = 200;
        resp.write(jsonEncode(achados.first));
        return;
      }
      final perPage =
          int.tryParse(req.uri.queryParameters['perPage'] ?? '30') ?? 30;
      final page =
          int.tryParse(req.uri.queryParameters['page'] ?? '1') ?? 1;
      final items =
          page <= 1 ? lista.take(perPage).toList() : <Map<String, dynamic>>[];
      resp.statusCode = 200;
      resp.write(jsonEncode({
        'page': page,
        'perPage': perPage,
        'totalItems': lista.length,
        'totalPages': 1,
        'items': items,
      }));
      return;
    }

    if (req.method == 'POST') {
      if (nome == 'plantas' && falharCreatePlanta) {
        resp.statusCode = 400;
        resp.write(jsonEncode({
          'code': 400,
          'message': 'Falha simulada no envio da planta',
          'data': <String, dynamic>{},
        }));
        return;
      }
      if (nome == 'parcelas' && _violatesUnique(body, null)) {
        resp.statusCode = 400;
        resp.write(jsonEncode({
          'code': 400,
          'message':
              'UNIQUE constraint failed: idx_parcelas_prop_ut_id_parcela',
          'data': <String, dynamic>{},
        }));
        return;
      }
      _seq++;
      final rec = <String, dynamic>{
        'id': 'srv${_seq.toString().padLeft(12, '0')}',
        'collectionId': 'pbc_$nome',
        'collectionName': nome,
        'created': '2026-11-11T12:00:00.000Z',
        'updated': '2026-11-11T12:00:00.000Z',
        ...body,
      };
      lista.add(rec);
      resp.statusCode = 200;
      resp.write(jsonEncode(rec));
      return;
    }

    if (req.method == 'PATCH') {
      final idx = lista.indexWhere((r) => r['id'] == id);
      if (idx < 0) {
        resp.statusCode = 404;
        resp.write(
            jsonEncode({'code': 404, 'message': 'not found', 'data': {}}));
        return;
      }
      final merged = Map<String, dynamic>.from(lista[idx])..addAll(body);
      if (nome == 'parcelas' && _violatesUnique(merged, id)) {
        resp.statusCode = 400;
        resp.write(jsonEncode({
          'code': 400,
          'message':
              'UNIQUE constraint failed: idx_parcelas_prop_ut_id_parcela',
          'data': <String, dynamic>{},
        }));
        return;
      }
      lista[idx] = merged;
      resp.statusCode = 200;
      resp.write(jsonEncode(merged));
      return;
    }

    if (req.method == 'DELETE') {
      lista.removeWhere((r) => r['id'] == id);
      resp.statusCode = 204;
      return;
    }

    resp.statusCode = 405;
    resp.write(jsonEncode({'code': 405, 'message': 'method not allowed'}));
  }

  /// Reproduz o índice UNIQUE(prop_ut, id_parcela) do servidor real.
  bool _violatesUnique(Map<String, dynamic> rec, String? ignoreId) {
    final ut = rec['prop_ut'];
    final idp = rec['id_parcela'];
    if (ut == null || idp == null) return false;
    for (final r in parcelas) {
      if (r['id'] == ignoreId) continue;
      if (r['prop_ut'] == ut && r['id_parcela'] == idp) return true;
    }
    return false;
  }

  String _token() {
    final payload = base64Url.encode(utf8.encode(jsonEncode({
      'id': 'usr-local-1',
      'exp': DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
          1000,
    })));
    return 'eyJhbGciOiJIUzI1NiJ9.$payload.sig';
  }

  /// Registo de parcela tal como o servidor o devolve.
  static Map<String, dynamic> recParcela({
    required String id,
    required String propUt,
    required int idParcela,
    required String user,
    String propriedade = 'DIMI0020',
    String utRelation = 'utrel0000000001',
    String observacoes = '',
  }) {
    const ts = '2026-11-11T12:00:00.000Z';
    return <String, dynamic>{
      'id': id,
      'collectionId': 'pbc_parcelas',
      'collectionName': 'parcelas',
      'created': ts,
      'updated': ts,
      'prop_ut': propUt,
      'id_parcela': idParcela,
      'user': user,
      'ut': utRelation,
      'observacoes': observacoes,
      'expand': <String, dynamic>{
        'ut': <String, dynamic>{
          'id': utRelation,
          'collectionId': 'pbc_uts',
          'collectionName': 'uts',
          'codigo': propUt,
          'created': ts,
          'updated': ts,
        },
        'ut.propriedade': <String, dynamic>{
          'id': 'prel0000000001',
          'collectionId': 'pbc_propriedades',
          'collectionName': 'propriedades',
          'codigo': propriedade,
          'created': ts,
          'updated': ts,
        },
      },
    };
  }

  Future<void> parar() async {
    await _server.close(force: true);
  }
}

class _OnlineConnectivity extends ConnectivityPlatform {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      Stream.value(const [ConnectivityResult.wifi]);
}

// ─────────────────────────────────────────────────────────────
// Testes
// ─────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _MockPb pb;
  late SyncService svc;

  final secure = <String, String>{};

  setUpAll(() async {
    // O `flutter_test` instala um HttpOverrides que devolve 400 a TODOS os
    // pedidos HTTP (rede bloqueada em testes). O PocketBase simulado é local
    // (127.0.0.1) — por isso o override tem de sair.
    HttpOverrides.global = null;
    ConnectivityPlatform.instance = _OnlineConnectivity();
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments;
      final map = args is Map ? args : const <Object?, Object?>{};
      final key = map['key']?.toString();
      switch (call.method) {
        case 'write':
          secure[key!] = map['value']?.toString() ?? '';
          return null;
        case 'read':
          return secure[key];
        case 'containsKey':
          return secure.containsKey(key);
        case 'readAll':
          return Map<String, String>.from(secure);
        case 'delete':
          secure.remove(key);
          return null;
        case 'deleteAll':
          secure.clear();
          return null;
        default:
          return null;
      }
    });
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secure.clear();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    pb = await _MockPb.iniciar();
    svc = SyncService(db);

    // utilizador local (o dono das parcelas locais)
    await db.into(db.usuarios).insert(UsuariosCompanion.insert(
      uuid: 'usr-local-1',
      nome: 'Tecnico',
      email: 'tecnico@urutau.local',
      senha: 'x',
    ));

    await svc.setServerUrl(pb.url);
    await svc.setCurrentUser(
      (await db.getUsuarioByUuid('usr-local-1'))!,
      password: 'senha',
    );
  });

  tearDown(() async {
    await db.close();
    await pb.parar();
  });

  Future<void> inserirLocal({
    required String uuid,
    required String propriedade,
    required String propUt,
    required int idParcela,
    String userId = 'usr-local-1',
    bool synced = false,
    bool prontaParaSync = true,
    String? observacoes,
  }) async {
    await db.into(db.parcelas).insert(ParcelasCompanion.insert(
      uuid: uuid,
      propriedade: drift.Value(propriedade),
      propUt: propUt,
      idParcela: idParcela,
      userId: userId,
      synced: drift.Value(synced),
      prontaParaSync: drift.Value(prontaParaSync),
      observacoes: drift.Value(observacoes),
    ));
  }

  // ─────────────────────────────────────────────────────────
  group('A — re-editar parcela JÁ sincronizada', () {
    test('pull com push pendente: a alteração local NÃO é sobrescrita '
        'pelo servidor', () async {
      // servidor tem a parcela 25 em UT01 com o valor antigo
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv25',
        propUt: 'UT01',
        idParcela: 25,
        user: 'usr-local-1',
        observacoes: 'valor no servidor',
      ));

      // local: mesma parcela, já sincronizada
      await inserirLocal(
        uuid: 'pb-srv25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: true,
        observacoes: 'valor no servidor',
      );

      // o técnico re-edita: o form marca synced=false (parcela_form_screen.dart:2546)
      await db.updateParcela(
        ParcelasCompanion(
          observacoes: const drift.Value('edicao local do tecnico'),
          synced: const drift.Value(false),
          prontaParaSync: const drift.Value(true),
        ),
        'pb-srv25',
      );

      final importadas = await svc.pullDadosDoServidor();

      final local = await db.getParcelaByUuid('pb-srv25');
      expect(local, isNotNull);
      expect(local!.observacoes, 'edicao local do tecnico',
          reason: 'sync_service.dart:1319 — o pull só reescreve parcelas '
              'locais que já estão synced; uma edição por sincronizar tem de '
              'sobreviver ao pull');
      expect(local.synced, isFalse,
          reason: 'a parcela continua pendente de push depois do pull');
      expect(importadas, 0,
          reason: 'a parcela já existia localmente — nada foi importado');
    });

    test('push da re-edição: um PATCH no MESMO registo, zero POST, '
        'id_parcela do servidor intacto', () async {
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv25',
        propUt: 'UT01',
        idParcela: 25,
        user: 'usr-local-1',
        observacoes: 'valor no servidor',
      ));
      await inserirLocal(
        uuid: 'pb-srv25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: true,
        observacoes: 'valor no servidor',
      );
      await db.updateParcela(
        ParcelasCompanion(
          observacoes: const drift.Value('edicao local do tecnico'),
          synced: const drift.Value(false),
          prontaParaSync: const drift.Value(true),
        ),
        'pb-srv25',
      );

      await svc.syncSingleParcela('pb-srv25');

      expect(pb.createsParcelas, 0,
          reason: 're-editar uma parcela servida NÃO pode criar registo novo');
      expect(pb.patchesParcelas, 1,
          reason: 'o push tem de ser um PATCH no registo existente');

      final registo = pb.parcelas.firstWhere((r) => r['id'] == 'srv25');
      expect(registo['id_parcela'], 25,
          reason: 'o id_parcela do servidor é identidade de negócio e não '
              'pode ser reescrito pelo push');
      expect(registo['observacoes'], contains('edicao local do tecnico'));

      final local = await db.getParcelaByUuid('pb-srv25');
      expect(local!.synced, isTrue);
      expect(local.uuid, 'pb-srv25',
          reason: 'o uuid local continua ancorado ao registo do servidor');
    });

    test('edit → pull → push: uma só escrita no servidor e nenhum registo '
        'novo criado', () async {
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv25',
        propUt: 'UT01',
        idParcela: 25,
        user: 'usr-local-1',
        observacoes: 'valor no servidor',
      ));
      await inserirLocal(
        uuid: 'pb-srv25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: true,
        observacoes: 'valor no servidor',
      );
      // edit
      await db.updateParcela(
        ParcelasCompanion(
          observacoes: const drift.Value('edit'),
          synced: const drift.Value(false),
          prontaParaSync: const drift.Value(true),
        ),
        'pb-srv25',
      );
      // pull
      await svc.pullDadosDoServidor();
      // push
      await svc.syncSingleParcela('pb-srv25');

      expect(pb.createsParcelas, 0);
      expect(pb.patchesParcelas, 1);
      expect(pb.parcelas.length, 1,
          reason: 'o servidor continua com um único registo para a parcela');
      final registo = pb.parcelas.first;
      expect(registo['id_parcela'], 25);
      expect(registo['observacoes'], contains('edit'));
    });
  });

  // ─────────────────────────────────────────────────────────
  group('B — continuar parcela em rascunho/incompleta', () {
    test('o rascunho não é tocada pelo pull e não entra no push', () async {
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv99',
        propUt: 'UT99',
        idParcela: 99,
        user: 'usr-local-1',
      ));

      await inserirLocal(
        uuid: 'rasc-unica',
        propriedade: 'DIMI0020',
        propUt: 'UT02',
        idParcela: 5,
        synced: false,
        prontaParaSync: false,
        observacoes: 'rascunho do tecnico',
      );
      await db.into(db.plantas).insert(PlantasCompanion.insert(
        uuid: 'pl-rasc',
        parcelaUuid: 'rasc-unica',
        especie: 'Eucalyptus urophylla',
        alturaCm: 120,
        categoria: 2,
      ));

      await svc.pullDadosDoServidor();

      final local = await db.getParcelaByUuid('rasc-unica');
      expect(local, isNotNull, reason: 'o pull nunca apaga dados locais');
      expect(local!.observacoes, 'rascunho do tecnico');
      expect(local.idParcela, 1,
          reason: '[COMPORTAMENTO ACTUAL = BUG] sync_service.dart:1590 — o '
              'pull renumera a parcela INCOMPLETA (5 → 1): o número de campo '
              'provisório do rascunho muda sem aviso');
      expect(local.prontaParaSync, isFalse);
      expect(local.synced, isFalse);

      final incompletas = await db.getParcelasIncompletas('usr-local-1');
      expect(incompletas.map((p) => p.uuid), contains('rasc-unica'),
          reason: 'a parcela incompleta tem de continuar visível como '
              '"retomar"');

      final pendentes = await db.getParcelasNaoSincronizadas(
          userId: 'usr-local-1');
      expect(pendentes.map((p) => p.uuid), isNot(contains('rasc-unica')),
          reason: 'database.dart:1165 — só as parcelas CONCLUÍDAS '
              '(prontaParaSync=true) entram no push');

      expect(pb.createsParcelas, 0);
      expect(pb.patchesParcelas, 0);
    });
  });

  // ─────────────────────────────────────────────────────────
  group('C — pull que absorve uma parcela local [COMPORTAMENTO ACTUAL = BUG]',
      () {
    test('o pull remapeia a parcela local e marca-a sincronizada: a edição '
        'pendente e as plantas perdem-se', () async {
      // servidor tem (UT01, 25) do MESMO utilizador
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv25',
        propUt: 'UT01',
        idParcela: 25,
        user: 'usr-local-1',
        observacoes: 'valor no servidor',
      ));

      // local: parcela com a MESMA chave mas por sincronizar, com edição
      await inserirLocal(
        uuid: 'local-25',
        propriedade: 'DIMI0020',
        propUt: 'UT01',
        idParcela: 25,
        synced: false,
        prontaParaSync: true,
        observacoes: 'edicao local que nunca chega ao servidor',
      );
      await db.into(db.plantas).insert(PlantasCompanion.insert(
        uuid: 'pl-local-25',
        parcelaUuid: 'local-25',
        especie: 'Eucalyptus urophylla',
        alturaCm: 150,
        categoria: 3,
      ));

      await svc.pullDadosDoServidor();

      // sync_service.dart:1393-1404: dup por conteúdo → remap + marcar synced
      final remapeada = await db.getParcelaByUuid('pb-srv25');
      expect(remapeada, isNotNull,
          reason: 'a parcela local foi adoptada pelo registo do servidor');
      expect(remapeada!.synced, isTrue,
          reason: 'sync_service.dart:1400 — marcarParcelaSynced() sem '
              'verificar se havia edição por sincronizar');
      expect(remapeada.observacoes, 'edicao local que nunca chega ao servidor',
          reason: 'o 1.º pull não reescreve os campos (ramo B), mas marca a '
              'parcela como sincronizada: a edição fica "escondida" e nunca '
              'é enviada');

      final pendentes = await db.getParcelasNaoSincronizadas(
          userId: 'usr-local-1');
      expect(pendentes.map((p) => p.uuid), isNot(contains('pb-srv25')),
          reason: 'a edição pendente deixou de estar na fila de push: '
              'perde-se em silêncio');

      final planta = await db.getPlantaByUuid('pl-local-25');
      expect(planta, isNotNull);
      expect(planta!.parcelaUuid, 'pb-srv25',
          reason: 'a planta foi re-apontada para o registo do servidor');
      expect(planta.synced, isFalse,
          reason: 'a planta continua por sincronizar mas a sua parcela já '
              'está marcada como sincronizada: nunca é enviada');

      // 2.º pull: agora a parcela é encontrada pelo UUID (ramo A) e já está
      // marcada como synced → o valor do servidor SOBRESCREVE a edição local.
      await svc.pullDadosDoServidor();
      final depoisDoSegundoPull = await db.getParcelaByUuid('pb-srv25');
      expect(depoisDoSegundoPull!.observacoes, 'valor no servidor',
          reason: 'sync_service.dart:1319-1369 — no 2.º pull a parcela já '
              'está synced=true e os campos do servidor substituem a edição '
              'local: a alteração é definitivamente PERDIDA');
    });
  });

  // ─────────────────────────────────────────────────────────
  group('D — retry depois de falha parcial [COMPORTAMENTO ACTUAL = BUG]', () {
    test('o 2.º push volta a CRIAR a parcela (POST) em vez de a actualizar: '
        'duplicação bloqueada pelo UNIQUE do servidor', () async {
      await inserirLocal(
        uuid: 'local-x',
        propriedade: 'DIMI0020',
        propUt: 'UT03',
        idParcela: 7,
        synced: false,
        prontaParaSync: true,
      );
      await db.into(db.plantas).insert(PlantasCompanion.insert(
        uuid: 'pl-x',
        parcelaUuid: 'local-x',
        especie: 'Eucalyptus urophylla',
        alturaCm: 130,
        categoria: 2,
      ));

      // 1.ª tentativa: a parcela é criada, a planta falha
      pb.falharCreatePlanta = true;
      await expectLater(
        svc.syncSingleParcela('local-x'),
        throwsA(anything),
        reason: 'a falha de planta aborta o sync da parcela',
      );

      expect(pb.createsParcelas, 1,
          reason: 'a parcela foi criada no servidor na 1.ª tentativa');
      expect(pb.parcelas.length, 1);

      final localAposFalha = await db.getParcelaByUuid('local-x');
      expect(localAposFalha, isNotNull,
          reason: 'sync_service.dart:2597 — o uuid local NÃO é remapeado '
              'quando há falha parcial: o servidor já tem o registo mas o '
              'dispositivo não sabe o id');
      expect(localAposFalha!.parcialmenteSincronizada, isTrue);
      expect(localAposFalha.synced, isFalse);

      // 2.ª tentativa: a planta já passa, mas a parcela é criada de novo
      pb.falharCreatePlanta = false;
      await expectLater(
        svc.syncSingleParcela('local-x'),
        throwsA(anything),
        reason: 'o servidor real rejeita o 2.º create com 400 UNIQUE '
            '(prop_ut, id_parcela) — a parcela fica bloqueada para sempre',
      );

      expect(pb.createsParcelas, 2,
          reason: 'o 2.º push fez POST (create) em vez de PATCH: o servidor '
              'real rejeita com 400 UNIQUE e a parcela nunca mais sincroniza');
      expect(pb.patchesParcelas, 0,
          reason: 'o retry nunca actualiza o registo já criado');

      final localFinal = await db.getParcelaByUuid('local-x');
      expect(localFinal!.synced, isFalse,
          reason: 'a parcela continua pendente: nenhum sync a consegue enviar');
    });
  });

  // ─────────────────────────────────────────────────────────
  group('E — numeração local vs UNIQUE(prop_ut, id_parcela) do servidor', () {
    test('duas parcelas LOCAIS na mesma UT mas em propriedades diferentes '
        'ficam com o mesmo id_parcela: o 2.º push é rejeitado com 400',
        () async {
      // servidor: as duas parcelas que partilham UT01 (25 e 7777)
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv25',
        propUt: 'UT01',
        idParcela: 25,
        user: 'usr-local-1',
      ));
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv7777',
        propUt: 'UT01',
        idParcela: 7777,
        user: 'usr-local-1',
      ));

      // duas parcelas locais em UT01, propriedades diferentes, mesmo número
      await inserirLocal(
        uuid: 'local-a',
        propriedade: 'PROP-A',
        propUt: 'UT01',
        idParcela: 1,
      );
      await inserirLocal(
        uuid: 'local-b',
        propriedade: 'PROP-B',
        propUt: 'UT01',
        idParcela: 1,
      );

      await svc.pullDadosDoServidor();

      final a = await db.getParcelaByUuid('local-a');
      final b = await db.getParcelaByUuid('local-b');
      expect(a!.idParcela, 1);
      expect(b!.idParcela, 1,
          reason: 'a renumeração local é por (propriedade, UT) — mas a '
              'identidade no servidor é (UT, id_parcela)');

      // 1.ª push: cria (UT01, 1)
      await svc.syncSingleParcela('local-a');
      expect(pb.createsParcelas, 1);

      // 2.ª push: colide com (UT01, 1) → 400 UNIQUE no servidor real
      await expectLater(
        svc.syncSingleParcela('local-b'),
        throwsA(isA<ClientException>()),
        reason: 'o servidor rejeita o 2.º create com 400 UNIQUE',
      );
      final bFinal = await db.getParcelaByUuid('local-b');
      expect(bFinal!.synced, isFalse,
          reason: 'a parcela fica bloqueada: o número de campo colide com a '
              'identidade do servidor');
    });
  });

  // ─────────────────────────────────────────────────────────
  group('F — inventário real do servidor (6 parcelas; 25 e 7777 em UT01)',
      () {
    test('as 6 parcelas são importadas sem duplicar e sem renumerar',
        () async {
      pb.parcelas.addAll([
        _MockPb.recParcela(
            id: 'srv90', propUt: 'UT90', idParcela: 90, user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv7', propUt: 'UT07', idParcela: 7, user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv99', propUt: 'UT99', idParcela: 99, user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv4242',
            propUt: 'UT42',
            idParcela: 4242,
            user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv25', propUt: 'UT01', idParcela: 25, user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv7777',
            propUt: 'UT01',
            idParcela: 7777,
            user: 'usr-local-1'),
      ]);

      final importadas = await svc.pullDadosDoServidor();
      expect(importadas, 6);

      // a BD local já traz o catálogo estático (72 seeds): filtramos as
      // parcelas que vieram do servidor.
      final todas = await db.select(db.parcelas).get();
      final servidas =
          todas.where((p) => p.uuid.startsWith('pb-')).toList();
      expect(servidas.length, 6, reason: 'nada foi duplicado localmente');

      final porUuid = <String, Parcela>{for (final p in servidas) p.uuid: p};
      expect(porUuid['pb-srv25']!.idParcela, 25);
      expect(porUuid['pb-srv7777']!.idParcela, 7777);
      expect(porUuid['pb-srv90']!.idParcela, 90);
      expect(porUuid['pb-srv7']!.idParcela, 7);
      expect(porUuid['pb-srv99']!.idParcela, 99);
      expect(porUuid['pb-srv4242']!.idParcela, 4242);

      final ut01 = servidas.where((p) => p.propUt == 'UT01').toList();
      expect(ut01.length, 2);
      expect(ut01.map((p) => p.idParcela).toSet(), {25, 7777});

      // o número de campo nunca é substituído pelo índice de apresentação
      expect(servidas.any((p) => p.idParcela == 26), isFalse,
          reason: 'regressão do bug P0 de c64a7bb: 7777 nunca vira 26');
    });

    test('syncAll (push) NÃO importa as parcelas do servidor: o pull é '
        'manual', () async {
      pb.parcelas.add(_MockPb.recParcela(
        id: 'srv99',
        propUt: 'UT99',
        idParcela: 99,
        user: 'usr-local-1',
      ));

      await svc.syncAll();

      final local = await db.getParcelaByUuid('pb-srv99');
      expect(local, isNull,
          reason: 'sync_service.dart:880 — o pull de parcelas está '
              'desactivado dentro do syncAll; o utilizador tem de puxar '
              'explicitamente');
    });
  });

  // ─────────────────────────────────────────────────────────
  group('G — pull interrompido por duplicata local '
      '[COMPORTAMENTO ACTUAL = BUG]', () {
    test('duas linhas locais com a mesma (prop_ut, id_parcela, user) abortam '
        'o pull INTEIRO: nada é importado', () async {
      pb.parcelas.addAll([
        _MockPb.recParcela(
            id: 'srv90', propUt: 'UT90', idParcela: 90, user: 'usr-local-1'),
        _MockPb.recParcela(
            id: 'srv7', propUt: 'UT07', idParcela: 7, user: 'usr-local-1'),
      ]);

      // duas linhas locais com a MESMA chave de negócio (duplicação local)
      await inserirLocal(
        uuid: 'local-a',
        propriedade: 'PROP-A',
        propUt: 'UT90',
        idParcela: 90,
      );
      await inserirLocal(
        uuid: 'local-b',
        propriedade: 'PROP-B',
        propUt: 'UT90',
        idParcela: 90,
      );

      final importadas = await svc.pullDadosDoServidor();

      expect(importadas, 0,
          reason: 'database.dart:967-976 — getSingleOrNull() lança com 2 '
              'linhas; a excepção sai do ciclo do pull e sync_service.dart:'
              '1504-1506 devolve 0 como se não houvesse nada novo');
      final srv7 = await db.getParcelaByUuid('pb-srv7');
      expect(srv7, isNull,
          reason: 'o pull aborta no primeiro registo problemático: as '
              'parcelas seguintes também não são importadas');
    });
  });
}
