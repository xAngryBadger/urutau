// TEMPORÁRIO — auditoria de comportamento. Apagar após execução.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/image_service.dart';

class _TmpPathProvider extends PathProviderPlatform {
  _TmpPathProvider(this.dir);
  final String dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => dir;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Uint8List> _pngReal() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 2, 2),
    ui.Paint()..color = const ui.Color(0xFF2E7D32),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(2, 2);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('urutau_audit_tmp_');
    PathProviderPlatform.instance = _TmpPathProvider(tmp.path);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.customSelect('SELECT 1').get();
    await db.insertParcela(ParcelasCompanion.insert(
      uuid: 'parcela-audit',
      propriedade: const drift.Value('Propriedade Áudit'),
      propUt: 'UT-AUDIT',
      idParcela: 999001,
      userId: 'usuario-audit',
    ));
  });

  tearDown(() async {
    await db.close();
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('A/G/H — planta: round-trip exato, acentos/emoji/aspas e limites', () async {
    const nome = 'Árvore "Aurélia" 🌿 — 测试';
    await db.insertPlanta(PlantasCompanion.insert(
      uuid: 'planta-exata',
      parcelaUuid: 'parcela-audit',
      especie: nome,
      alturaCm: 123.45,
      dapCm: const drift.Value(12.34),
      categoria: 2,
    ));

    final lida = await db.getPlantaByUuid('planta-exata');
    expect(lida, isNotNull);
    print('AUDIT|A|nome_lida=${lida!.especie}');
    print('AUDIT|A|categoria=${lida.categoria} altura=${lida.alturaCm} dap=${lida.dapCm}');
    expect(lida.especie, nome);
    expect(lida.categoria, 2);
    expect(lida.alturaCm, 123.45);
    expect(lida.dapCm, 12.34);

    // Não existe coluna "quantidade" em Plantas. Medimos a quantidade de linhas.
    final antes = await db.select(db.plantas).get();
    for (var i = 0; i < 5; i++) {
      await db.insertPlanta(PlantasCompanion.insert(
        uuid: 'planta-qtd-$i',
        parcelaUuid: 'parcela-audit',
        especie: 'Lote $i',
        alturaCm: 1,
        categoria: 1,
      ));
    }
    final depois = await db.select(db.plantas).get();
    print('AUDIT|A|quantidade_linhas_antes=${antes.length} depois=${depois.length} delta=${depois.length - antes.length}');
    expect(depois.length - antes.length, 5);

    final limites = <String, ({double altura, double? dap, int categoria})>{
      'zero': (altura: 0, dap: 0, categoria: 0),
      'negativo': (altura: -10.5, dap: -2.25, categoria: -7),
      'decimal': (altura: 123.456, dap: 3.14159, categoria: 999),
      'enorme': (altura: 1e308, dap: 1e308, categoria: 2147483647),
    };
    for (final e in limites.entries) {
      await db.insertPlanta(PlantasCompanion.insert(
        uuid: 'planta-limite-${e.key}',
        parcelaUuid: 'parcela-audit',
        especie: e.key,
        alturaCm: e.value.altura,
        dapCm: drift.Value(e.value.dap),
        categoria: e.value.categoria,
      ));
      final r = await db.getPlantaByUuid('planta-limite-${e.key}');
      print('AUDIT|H|${e.key}|aceito altura=${r!.alturaCm} dap=${r.dapCm} categoria=${r.categoria}');
      expect(r.alturaCm, e.value.altura);
      expect(r.dapCm, e.value.dap);
      expect(r.categoria, e.value.categoria);
    }
  });

  test('B/C/D/F — PNG real, catálogo, hash, divergência e ficheiros inválidos', () async {
    final png = await _pngReal();
    final fonte = File(p.join(tmp.path, 'captura-real.png'));
    await fonte.writeAsBytes(png);

    // Prova de que é uma imagem PNG real, decodificável.
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    print('AUDIT|B|png_bytes=${png.length} dimensoes=${frame.image.width}x${frame.image.height}');
    frame.image.dispose();

    final salvo = await ImageService.savePhotoLocally(fonte.path);
    print('AUDIT|B|salvo_path=${salvo.caminho} extensao=${p.extension(salvo.caminho)}');
    final meta = await ImageService.metadadosDe(salvo.caminho);
    final bytesSalvos = await File(salvo.caminho).readAsBytes();
    final hashCatalogo = sha256.convert(png).toString();
    print('AUDIT|B|mime_metadados=${meta.mime} bytes=${meta.bytes} hash=${meta.hash}');
    print('AUDIT|B|bytes_identicos=${bytesSalvos.length == png.length} hash_independente_dart=${hashCatalogo}');
    expect(bytesSalvos, equals(png));
    expect(meta.hash, hashCatalogo);
    expect(meta.bytes, png.length);
    expect(p.extension(salvo.caminho), '.jpg');
    expect(meta.mime, 'image/jpeg');

    final fotoUuid = 'foto-catalogada';
    await db.insertFotoParcela(FotosParcelaCompanion.insert(
      uuid: fotoUuid,
      parcelaUuid: 'parcela-audit',
      filePath: salvo.caminho,
    ));
    await db.registrarHashDoAtivo(
      ativoUuid: 'legado-ativo-$fotoUuid',
      sha256: hashCatalogo,
      bytes: png.length,
      mime: meta.mime,
      papel: 'bruto',
    );

    final foto = (await db.getFotosByParcela('parcela-audit')).single;
    final ativo = (await db.select(db.ativosBrutos).get())
        .singleWhere((a) => a.uuid == 'legado-ativo-$fotoUuid');
    print('AUDIT|B|fotos_path=${foto.filePath}');
    print('AUDIT|B|catalogo_uuid=${ativo.uuid} tipo=${ativo.entidadeTipo} entidade=${ativo.entidadeUuid} papel=${ativo.papel} sha=${ativo.sha256}');
    print('AUDIT|B|hashDoAtivoDaFoto=${await db.hashDoAtivoDaFoto(fotoUuid)}');
    expect(foto.filePath, salvo.caminho);
    expect(ativo.caminhoOriginal, salvo.caminho);
    expect(ativo.sha256, hashCatalogo);
    expect(await ImageService.sha256De(foto.filePath), hashCatalogo);
    // FIX (2026-11-12, B-01 hash de foto): o accessor do sync TEM de encontrar
    // o hash do ativo bruto. Antes devolvia SEMPRE null (o filtro antigo era
    // `entidadeUuid = fotoUuid AND papel = 'derivado'`, mas a linha viva é
    // `uuid = 'legado-ativo-<fotoUuid>'` com `papel = 'bruto'`), pelo que o
    // guard de integridade do upload ficava permanentemente desligado.
    // A linha viva real está em ativos_brutos.uuid — é essa a chave.
    expect(await db.hashDoAtivoDaFoto(fotoUuid), hashCatalogo,
        reason: 'o accessor do sync tem de devolver o hash do ativo bruto — '
            'é o que religa o guard de integridade no upload (RC-04)');

    // C: alterar o conteúdo depois de registado.
    await File(foto.filePath).writeAsBytes([...png, 0x42, 0x43, 0x44]);
    final hashMutado = await ImageService.sha256De(foto.filePath);
    final recheck = await db.verificarIntegridadeAtivos();
    final incidentes = await db.select(db.incidentes).get();
    print('AUDIT|C|hash_original=$hashCatalogo hash_mutado=$hashMutado');
    print('AUDIT|C|verificados=${recheck.verificados} divergentes=${recheck.divergentes} ilegiveis=${recheck.ilegiveis} incidentes=${incidentes.length}');
    expect(hashMutado, isNot(hashCatalogo));
    expect(recheck.divergentes, 1);
    expect(incidentes.any((i) => i.tipo == 'integridade_divergente'), isTrue);

    // D: ferramenta independente do Windows.
    final cert = await Process.run('certutil.exe', ['-hashfile', foto.filePath, 'SHA256']);
    final certText = '${cert.stdout}\n${cert.stderr}';
    final certHash = RegExp(r'\b[0-9A-Fa-f]{64}\b').firstMatch(certText)?.group(0)?.toLowerCase();
    print('AUDIT|D|certutil_exit=${cert.exitCode} certutil_hash=$certHash');
    print('AUDIT|D|dart_hash=$hashMutado iguais=${certHash == hashMutado}');
    expect(cert.exitCode, 0);
    expect(certHash, hashMutado);

    // F: zero bytes e conteúdo corrompido — não há validação de imagem.
    final zero = File(p.join(tmp.path, 'zero.jpg'));
    await zero.writeAsBytes(const <int>[]);
    final zeroMeta = await ImageService.metadadosDe(zero.path);
    print('AUDIT|F|zero_bytes=${zeroMeta.bytes} zero_hash=${zeroMeta.hash} zero_mime=${zeroMeta.mime}');
    expect(zeroMeta.bytes, 0);
    expect(zeroMeta.hash, isNotNull);
    expect(zeroMeta.mime, 'image/jpeg');

    final corrompido = File(p.join(tmp.path, 'corrompido.jpg'));
    await corrompido.writeAsBytes(const [0x00, 0x01, 0x02, 0xFF, 0x00]);
    final corrMeta = await ImageService.metadadosDe(corrompido.path);
    print('AUDIT|F|corrompido_aceito=true hash=${corrMeta.hash} mime=${corrMeta.mime}');
    expect(corrMeta.hash, isNotNull);
    expect(corrMeta.bytes, 5);
  });

  test('E — ficheiro ausente: marca, retorno e aviso visual', () async {
    print('AUDIT|E|passo=inicio');
    final missing = File(p.join(tmp.path, 'nao-existe.jpg'));
    await db.insertFotoParcela(FotosParcelaCompanion.insert(
      uuid: 'foto-ausente',
      parcelaUuid: 'parcela-audit',
      filePath: missing.path,
    ));
    print('AUDIT|E|passo=inserido');

    final marcado = await db.checkAndFixOrphanedPhotos();
    print('AUDIT|E|passo=detetado');
    final foto = (await db.getFotosByParcela('parcela-audit')).single;
    final ausentes = await db.getFotosComArquivoAusente();
    final hash = await ImageService.sha256De(missing.path);
    print('AUDIT|E|marcados=${marcado.$1} arquivoAusente=${foto.arquivoAusente} ausentes=${ausentes.length} sha256Devolvido=$hash');
    expect(marcado.$1, greaterThanOrEqualTo(1));
    expect(foto.arquivoAusente, isTrue);
    expect(ausentes.length, 1);
    expect(hash, isNull);

    final widget = ImageService.buildImage(missing.path);
    print('AUDIT|E|widget_retornado=${widget.runtimeType} excecao_lancada=false');
    expect(widget.runtimeType.toString(), '_BrokenImagePlaceholder');
  });
}
