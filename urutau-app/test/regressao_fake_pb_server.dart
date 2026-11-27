// Harness partilhado pelos testes de regressão adversarial do Urutau.
//
// Um PocketBase FALSO (HttpServer real em 127.0.0.1) que responde ao mesmo
// contrato HTTP do servidor de produção:
//
//   POST /api/collections/users/auth-with-password
//   GET  /api/collections/<col>/records[?page&perPage&filter&expand]
//   GET  /api/collections/<col>/records/<id>
//   POST /api/collections/<col>/records
//   PATCH /api/collections/<col>/records/<id>
//
// Fidelidades que importam para a revisão:
//   - o `expand` só é devolvido se o pedido o pedir (é o que o PocketBase
//     faz: `expand` só contém as relationsPedidas que existem);
//   - uma relation VAZIA não aparece no `expand` (é o caso do registo
//     4242/DIMI0020, que tem `ut=""` no servidor);
//   - todo o pedido é REGISTADO, para se poder afirmar "o servidor recebeu
//     um POST /uts" ou "o PATCH levou `ut=<id novo>`".
//
// Não faz parte do escopo dos fixes: é só o Areal de testes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';

/// Um pedido recebido pelo servidor falso.
class PedidoFake {
  PedidoFake({
    required this.method,
    required this.path,
    required this.query,
    required this.corpo,
    required this.ficheiros,
  });

  final String method;
  final String path;
  final Map<String, String> query;
  final Map<String, dynamic> corpo;
  final Map<String, int> ficheiros;

  bool get temFicheiros => ficheiros.isNotEmpty;

  bool get ePatch =>
      method == 'PATCH' || method == 'PUT';

  @override
  String toString() => '$method $path corpo=$corpo ficheiros=$ficheiros';
}

/// Servidor PocketBase falso, em memória.
class FakePb {
  FakePb._(this._server, this.port);

  final HttpServer _server;
  final int port;

  String get url => 'http://127.0.0.1:$port';

  /// Todos os pedidos recebidos, por ordem.
  final List<PedidoFake> pedidos = [];

  /// Coleções: nome -> lista de registos (Map JSON, como o PocketBase devolve).
  final Map<String, List<Map<String, dynamic>>> colecoes = {
    'parcelas': [],
    'propriedades': [],
    'uts': [],
    'plantas': [],
    'usuarios': [],
  };

  /// Registo criado por POST (para inspecionar o que o app tentou criar).
  final List<Map<String, dynamic>> criados = [];

  /// Quando != null, o GET /records/<id> responde com este HTTP status
  /// (simula: token expirado, 403, registo bloqueado, etc.).
  int? statusGetOne;

  static Future<FakePb> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakePb._(server, server.port);
    unawaited(fake._loop());
    return fake;
  }

  void addParcela(Map<String, dynamic> rec) {
    colecoes['parcelas']!.add(rec);
  }

  void addPropriedade(Map<String, dynamic> rec) {
    colecoes['propriedades']!.add(rec);
  }

  void addUt(Map<String, dynamic> rec) {
    colecoes['uts']!.add(rec);
  }

  /// Pedidos que casam com [metodo] e [caminho] (ex.: 'POST', '/uts').
  List<PedidoFake> pedidosDe(String metodo, String caminho) => pedidos
      .where((p) => p.method == metodo && p.path.contains(caminho))
      .toList(growable: false);

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _loop() async {
    await for (final req in _server) {
      try {
        await _handle(req);
      } catch (e) {
        // nunca deixa o servidor morrer — um handler falhado é um bug do
        // teste, não do harness; responde 500 e segue.
        try {
          req.response.statusCode = 500;
          req.response.write(jsonEncode({'message': 'harness: $e'}));
          await req.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final bodyBytes = await _readBody(req);
    final raw = latin1.decode(bodyBytes, allowInvalid: true);
    final contentType = req.headers.contentType;
    final isMultipart = contentType?.mimeType == 'multipart/form-data';

    Map<String, dynamic> corpo = {};
    Map<String, int> ficheiros = {};
    if (isMultipart) {
      final boundary = contentType!.parameters['boundary'] ?? '';
      final parsed = _parseMultipart(raw, boundary);
      corpo = parsed.corpo;
      ficheiros = parsed.ficheiros;
    } else if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) corpo = decoded;
      } catch (_) {}
    }

    final pedido = PedidoFake(
      method: req.method,
      path: req.uri.path,
      query: req.uri.queryParameters,
      corpo: corpo,
      ficheiros: ficheiros,
    );
    pedidos.add(pedido);

    final segmentos = req.uri.pathSegments;

    // POST /api/collections/users/auth-with-password
    if (req.method == 'POST' &&
        segmentos.length == 4 &&
        segmentos[0] == 'api' &&
        segmentos[1] == 'collections' &&
        segmentos[3] == 'auth-with-password') {
      final user = colecoes['usuarios']!.isEmpty
          ? {'id': 'fdw8ib4v9xcltnk', 'email': 'fake@urutau.local', 'name': 'Fake'}
          : colecoes['usuarios']!.first;
      // Token em formato JWT (header.payload.signature) com `exp` no futuro:
      // o SDK PocketBase calcula `authStore.isValid` a partir do claim `exp`
      // do JWT — um token opaco faz o pull cair no _tryAutoAuth e falhar com
      // "Sessão expirada".
      final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
      final exp = DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000;
      final payload = base64Url.encode(utf8.encode(
          '{"id":"${user['id']}","type":"auth-record","collectionId":"usuarios","exp":$exp}'));
      final token = '$header.$payload.fake-signature';
      return _json(req, 200, {
        'token': token,
        'record': user,
      });
    }

    if (segmentos.length >= 4 &&
        segmentos[0] == 'api' &&
        segmentos[1] == 'collections') {
      final col = segmentos[2];
      final acao = segmentos[3];

      if (acao == 'records') {
        final lista = colecoes[col] ?? <Map<String, dynamic>>[];

        // GET /records/<id>
        if (segmentos.length == 5) {
          final id = segmentos[4];
          // A falha simulada só atinge LEITURAS — no PocketBase real uma
          // regra de leitura (403 no GET) não bloqueia o PATCH/DELETE.
          if (statusGetOne != null && req.method == 'GET') {
            return _json(req, statusGetOne!, {
              'code': statusGetOne,
              'message': 'harness: falha simulada na leitura do registo',
              'data': <String, dynamic>{},
            });
          }
          final rec = lista.where((r) => r['id'] == id).toList();
          if (rec.isEmpty) {
            return _json(req, 404, {
              'code': 404,
              'message': "The requested resource wasn't found.",
              'data': <String, dynamic>{},
            });
          }
          return _json(req, 200, _comExpand(rec.first, req.uri.queryParameters['expand']));
        }

        // GET /records (lista)
        if (req.method == 'GET') {
          final filtro = req.uri.queryParameters['filter'];
          final expand = req.uri.queryParameters['expand'];
          final itens = lista
              .where((r) => _casa(r, filtro))
              .map((r) => _comExpand(r, expand))
              .toList();
          return _json(req, 200, {
            'page': 1,
            'perPage': 200,
            'totalItems': itens.length,
            'totalPages': 1,
            'items': itens,
          });
        }

        // PATCH /records/<id>
        if ((req.method == 'PATCH' || req.method == 'PUT') &&
            segmentos.length == 5) {
          final id = segmentos[4];
          final idx = lista.indexWhere((r) => r['id'] == id);
          if (idx < 0) {
            return _json(req, 404, {
              'code': 404,
              'message': "The requested resource wasn't found.",
              'data': <String, dynamic>{},
            });
          }
          final atualizado = Map<String, dynamic>.from(lista[idx]);
          final novoPropUt =
              '${corpo['prop_ut'] ?? atualizado['prop_ut'] ?? ''}';
          final novoId =
              _intDe(corpo['id_parcela'] ?? atualizado['id_parcela']);
          if (col == 'parcelas') {
            final conflito = lista.any((r) =>
                r['id'] != id &&
                '${r['prop_ut'] ?? ''}' == novoPropUt &&
                _intDe(r['id_parcela']) == novoId);
            if (conflito) {
              return _json(req, 400, {
                'code': 400,
                'message':
                    'UNIQUE constraint failed: parcelas.prop_ut, parcelas.id_parcela',
                'data': <String, dynamic>{
                  'prop_ut': {'code': 'validation_invalid_constraint',
                      'message': 'The record has been rejected because it '
                          'violates unique constraint validation.'},
                },
              });
            }
          }
          atualizado.addAll(corpo);
          lista[idx] = atualizado;
          return _json(req, 200, atualizado);
        }

        // POST /records (criar)
        if (req.method == 'POST') {
          final novo = <String, dynamic>{
            'id': 'novo${criados.length + 1}00000000',
            'collectionName': col,
            'created': '2026-11-12T00:00:00.000Z',
            'updated': '2026-11-12T00:00:00.000Z',
            ...corpo,
          };
          if (col == 'parcelas') {
            final propUt = '${novo['prop_ut'] ?? ''}';
            final idParcela = _intDe(novo['id_parcela']);
            final conflito = lista.any((r) =>
                '${r['prop_ut'] ?? ''}' == propUt &&
                _intDe(r['id_parcela']) == idParcela);
            if (conflito) {
              return _json(req, 400, {
                'code': 400,
                'message':
                    'UNIQUE constraint failed: parcelas.prop_ut, parcelas.id_parcela',
                'data': <String, dynamic>{},
              });
            }
          }
          criados.add(novo);
          (colecoes[col] ??= []).add(novo);
          return _json(req, 200, novo);
        }
      }
    }

    return _json(req, 404, {
      'code': 404,
      'message': 'harness: rota não implementada ${req.method} ${req.uri.path}',
      'data': <String, dynamic>{},
    });
  }

  /// Devolve o registo com `expand` APENAS das relations pedidas (e que
  /// existam) — exactamente como o PocketBase.
  Map<String, dynamic> _comExpand(Map<String, dynamic> rec, String? expand) {
    final out = Map<String, dynamic>.from(rec);
    final base = rec['expand'];
    out.remove('expand');
    if (expand == null || expand.isEmpty || base is! Map) return out;
    final pedidos = expand.split(',').map((e) => e.trim()).toSet();
    final escolhido = <String, dynamic>{};
    base.forEach((k, v) {
      if (pedidos.contains(k)) escolhido[k] = v;
    });
    if (escolhido.isNotEmpty) out['expand'] = escolhido;
    return out;
  }

  /// Converte um valor (num, string, null) em int.
  static int? _intDe(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  /// Avaliador de filtro minimalista: `campo = "valor"` / `campo = numero`,
  /// alternativas com `||` e condições com `&&`.
  bool _casa(Map<String, dynamic> rec, String? filtro) {
    if (filtro == null || filtro.trim().isEmpty) return true;
    for (final alternativa in _splitTop(filtro, '||')) {
      if (_casaTodas(rec, alternativa)) return true;
    }
    return false;
  }

  bool _casaTodas(Map<String, dynamic> rec, String expr) {
    final re = RegExp(r'([A-Za-z_][A-Za-z0-9_]*)\s*=\s*("([^"]*)"|[0-9]+)');
    final matches = re.allMatches(expr).toList();
    if (matches.isEmpty) return true;
    for (final m in matches) {
      final campo = m.group(1)!;
      final bruto = m.group(3) ?? m.group(2)!;
      final actual = rec[campo];
      if (actual is num) {
        if (actual.toString() != bruto.trim()) return false;
      } else {
        if ('$actual' != bruto) return false;
      }
    }
    return true;
  }

  List<String> _splitTop(String expr, String separador) {
    final partes = <String>[];
    int profundidade = 0;
    int inicio = 0;
    for (int i = 0; i < expr.length; i++) {
      final c = expr[i];
      if (c == '(') profundidade++;
      if (c == ')') profundidade--;
      if (profundidade == 0 && expr.startsWith(separador, i)) {
        partes.add(expr.substring(inicio, i));
        i += separador.length - 1;
        inicio = i + 1;
      }
    }
    partes.add(expr.substring(inicio));
    return partes;
  }

  Future<List<int>> _readBody(HttpRequest req) async {
    final out = <int>[];
    await for (final chunk in req) {
      out.addAll(chunk);
    }
    return out;
  }

  Future<void> _json(HttpRequest req, int status, Map<String, dynamic> body) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    await req.response.close();
  }

  ({Map<String, dynamic> corpo, Map<String, int> ficheiros}) _parseMultipart(
      String raw, String boundary) {
    final corpo = <String, dynamic>{};
    final ficheiros = <String, int>{};
    if (boundary.isEmpty) return (corpo: corpo, ficheiros: ficheiros);
    for (final parte in raw.split('--$boundary')) {
      if (parte.trim().isEmpty || parte.startsWith('--')) continue;
      final sep = parte.indexOf('\r\n\r\n');
      if (sep < 0) continue;
      final headers = parte.substring(0, sep);
      var conteudo = parte.substring(sep + 4);
      if (conteudo.endsWith('\r\n')) {
        conteudo = conteudo.substring(0, conteudo.length - 2);
      }
      final nome = RegExp(r'name="([^"]*)"').firstMatch(headers);
      if (nome == null) continue;
      if (headers.contains('filename=')) {
        ficheiros[nome.group(1)!] = conteudo.length;
      } else {
        corpo[nome.group(1)!] = conteudo;
      }
    }
    return (corpo: corpo, ficheiros: ficheiros);
  }
}

/// Os 6 registos de parcela do servidor de teste (medidos em 2026-11-11),
/// com o MESMO payload que o PocketBase devolve.
List<Map<String, dynamic>> parcelasCriticasDoServidor() {
  Map<String, dynamic> ut(String id, String codigo, String propId) => {
        'id': id,
        'collectionName': 'uts',
        'codigo': codigo,
        'propriedade': propId,
        'created': '2026-11-01T00:00:00.000Z',
        'updated': '2026-11-01T00:00:00.000Z',
      };

  Map<String, dynamic> prop(String id, String codigo) => {
        'id': id,
        'collectionName': 'propriedades',
        'codigo': codigo,
        'nome': codigo,
        'created': '2026-11-01T00:00:00.000Z',
        'updated': '2026-11-01T00:00:00.000Z',
      };

  final dimi = prop('bvemnfkmtgv7yku', 'DIMI0020');
  final semProp = prop('drzga9cyoe1bj4a', 'Sem propriedade');
  final ut01 = ut('3juq54zjf9sjky8', 'UT01', 'bvemnfkmtgv7yku');
  final ut90 = ut('qjjomv3ql8o5j8c', 'UT-90', 'drzga9cyoe1bj4a');
  final ut77 = ut('kq8n4qug2y365rq', 'UT-77', 'drzga9cyoe1bj4a');
  final ut99 = ut('5jj75gafeqelwhi', 'Hostil - UT-99', 'drzga9cyoe1bj4a');

  return [
    {
      'id': 'sk6mdrkvtqcs6tz',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'UT-90',
      'id_parcela': 90,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': 'qjjomv3ql8o5j8c',
      'expand': {
        'ut': [ut90],
        'ut.propriedade': [semProp],
      },
    },
    {
      'id': '78mni24nr5os3mc',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'UT-77',
      'id_parcela': 7,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': 'kq8n4qug2y365rq',
      'expand': {
        'ut': [ut77],
        'ut.propriedade': [semProp],
      },
    },
    {
      'id': '8zron835bf2h7ih',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'Hostil - UT-99',
      'id_parcela': 99,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': '5jj75gafeqelwhi',
      'expand': {
        'ut': [ut99],
        'ut.propriedade': [semProp],
      },
    },
    {
      // CASO CRÍTICO: relation `ut` VAZIA no servidor. O `expand` não traz
      // 'ut' (o PocketBase só expande relations que existem).
      'id': 'f7sbq260x3vloj1',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'DIMI0020',
      'id_parcela': 4242,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': '',
      'expand': <String, dynamic>{},
    },
    {
      'id': '8u9shhzj8822igs',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'UT01',
      'id_parcela': 25,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': '3juq54zjf9sjky8',
      'expand': {
        'ut': [ut01],
        'ut.propriedade': [dimi],
      },
    },
    {
      'id': '8gledj4lszo1wij',
      'collectionName': 'parcelas',
      'created': '2026-11-01T00:00:00.000Z',
      'updated': '2026-11-01T00:00:00.000Z',
      'prop_ut': 'UT01',
      'id_parcela': 7777,
      'observacoes': '',
      'user': 'fdw8ib4v9xcltnk',
      'ut': '3juq54zjf9sjky8',
      'expand': {
        'ut': [ut01],
        'ut.propriedade': [dimi],
      },
    },
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // O binding de widgets instala um `HttpClient` que devolve 400 para TUDO —
  // o servidor falso é HTTP a sério em 127.0.0.1.
  HttpOverrides.global = null;

  test('harness: o servidor falso responde ao contrato do PocketBase', () async {
    final pb = await FakePb.start();
    try {
      pb.addParcela(parcelasCriticasDoServidor().first);
      final client = HttpClient();
      final req = await client
          .getUrl(Uri.parse('${pb.url}/api/collections/parcelas/records?page=1&perPage=200'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      expect(resp.statusCode, 200);
      expect(body, contains('sk6mdrkvtqcs6tz'));
      expect(pb.pedidos.length, 1);
    } finally {
      await pb.close();
    }
  });
}
