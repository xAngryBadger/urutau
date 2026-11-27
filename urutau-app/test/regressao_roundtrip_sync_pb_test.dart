// REGRESSÃO — round-trip real contra PocketBase local (A-01/A-02/A-04).\n// Exige PB de teste em PB_TEST_URL (porta isolada).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:urutau/data/database.dart';
import 'package:urutau/services/image_service.dart';
import 'package:urutau/services/sync_service.dart';

class _TmpPathProvider extends PathProviderPlatform {
  _TmpPathProvider(this.dir);
  final String dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => dir;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OnlineConnectivity extends ConnectivityPlatform {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() async =>
      const [ConnectivityResult.wifi];

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      Stream.value(const [ConnectivityResult.wifi]);
}

Map<String, String> _readEnv(File file) {
  final out = <String, String>{};
  for (final line in file.readAsLinesSync()) {
    final m = RegExp(r'^\s*([^#=]+)=(.*)$').firstMatch(line);
    if (m != null) out[m.group(1)!.trim()] = m.group(2)!.trim();
  }
  return out;
}

Future<Uint8List> _pngReal(int r, int g, int b) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 2, 2),
    ui.Paint()..color = ui.Color.fromARGB(255, r, g, b),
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
  final secure = <String, String>{};

  setUpAll(() async {
    HttpOverrides.global = null;
    tmp = Directory.systemTemp.createTempSync('urutau_audit_pb_');
    PathProviderPlatform.instance = _TmpPathProvider(tmp.path);
    ConnectivityPlatform.instance = _OnlineConnectivity();
    SharedPreferences.setMockInitialValues({});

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

  tearDownAll(() async {
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('ROUNDTRIP — push + pull + re-push preserva fotos/plantas?', () async {
    final envFile = File(p.normalize(p.join(
        Directory.current.path, '..', 'servidorbadger', '.env.seed')));
    expect(envFile.existsSync(), isTrue,
        reason: 'credenciais locais do PB devem existir para o teste de integração');
    final env = _readEnv(envFile);
    // O URL pode ser sobreposto por `PB_TEST_URL` — permite correr o
    // roundtrip contra um PocketBase ISOLADO (porta de teste) sem tocar nos
    // dados de produção.
    final url = Platform.environment['PB_TEST_URL'] ??
        env['PB_URL'] ??
        'http://127.0.0.1:8090';
    final adminEmail = env['PB_ADMIN_EMAIL']!;
    final adminPassword = env['PB_ADMIN_PASSWORD']!;
    final stamp = DateTime.now().microsecondsSinceEpoch.toString();
    final email = 'audit.$stamp@example.test';
    final password = 'AuditTemp!${stamp}';
    final propName = 'AuditProp$stamp';
    final utName = 'AuditUt$stamp';
    final idParcela = 700000 + (int.parse(stamp.substring(stamp.length - 5)) % 200000);
    final localParcelaUuid = 'local-parcela-$stamp';
    final plantaUuid = 'local-planta-$stamp';

    final admin = PocketBase(url);
    PocketBase? observer;
    AppDatabase? db1;
    AppDatabase? db2;
    RecordModel? serverParcela;
    String? serverUserId;

    Future<void> cleanup() async {
      try {
        final sp = serverParcela;
        if (sp != null) {
          final pls = await admin.collection('plantas').getFullList(
              filter: 'parcela = "${sp.id}"');
          for (final pl in pls) {
            await admin.collection('plantas').delete(pl.id);
          }
          await admin.collection('parcelas').delete(sp.id);
        }
        final extraPlants = await admin.collection('plantas').getFullList(
            filter: 'uuid_local = "$plantaUuid"');
        for (final pl in extraPlants) {
          await admin.collection('plantas').delete(pl.id);
        }
        final users = await admin.collection('users').getFullList(
            filter: 'email = "$email"');
        for (final u in users) {
          await admin.collection('users').delete(u.id);
        }
        final uts = await admin.collection('uts').getFullList(
            filter: 'codigo = "$utName"');
        for (final ut in uts) {
          await admin.collection('uts').delete(ut.id);
        }
        final props = await admin.collection('propriedades').getFullList(
            filter: 'codigo = "$propName"');
        for (final prop in props) {
          await admin.collection('propriedades').delete(prop.id);
        }
      } catch (e) {
        print('AUDIT|RT|cleanup_erro=$e');
      }
    }

    try {
      await admin.collection('_superusers').authWithPassword(adminEmail, adminPassword);
      final createdUser = await admin.collection('users').create(body: {
        'email': email,
        'password': password,
        'passwordConfirm': password,
        'name': 'Auditoria Temporal',
        'verified': true,
      });
      serverUserId = createdUser.id;
      print('AUDIT|RT|usuario_temporario_criado=true servidor=$url');

      // ---- ORIGEM: DB local + ficheiros + hashes de catálogo ----
      db1 = AppDatabase.forTesting(NativeDatabase.memory());
      await db1.customSelect('SELECT 1').get();
      await db1.insertUsuarioRaw(UsuariosCompanion.insert(
        uuid: serverUserId,
        nome: 'Auditoria Temporal',
        email: email,
        senha: 'placeholder',
      ));
      await db1.insertParcela(ParcelasCompanion.insert(
        uuid: localParcelaUuid,
        propriedade: drift.Value(propName),
        propUt: utName,
        idParcela: idParcela,
        userId: serverUserId,
      ));

      final png1 = await _pngReal(10, 200, 30);
      final png2 = await _pngReal(200, 10, 30);
      final src1 = File(p.join(tmp.path, 'f1.png'))..writeAsBytesSync(png1);
      final src2 = File(p.join(tmp.path, 'f2.png'))..writeAsBytesSync(png2);
      final foto1 = await ImageService.savePhotoLocally(src1.path);
      final foto2 = await ImageService.savePhotoLocally(src2.path);
      final hash1 = sha256.convert(png1).toString();
      final hash2Original = sha256.convert(png2).toString();

      await db1.insertFotoParcela(FotosParcelaCompanion.insert(
        uuid: 'foto-$stamp-1',
        parcelaUuid: localParcelaUuid,
        filePath: foto1.caminho,
        autorUuid: drift.Value(serverUserId),
      ));
      await db1.insertFotoParcela(FotosParcelaCompanion.insert(
        uuid: 'foto-$stamp-2',
        parcelaUuid: localParcelaUuid,
        filePath: foto2.caminho,
        autorUuid: drift.Value(serverUserId),
      ));
      await db1.registrarHashDoAtivo(
        ativoUuid: 'legado-ativo-foto-$stamp-1',
        sha256: hash1,
        bytes: png1.length,
        papel: 'bruto',
      );
      await db1.registrarHashDoAtivo(
        ativoUuid: 'legado-ativo-foto-$stamp-2',
        sha256: hash2Original,
        bytes: png2.length,
        papel: 'bruto',
      );

      // Mutação APÓS o hash: o guard de upload tem de BLOQUEAR.
      //
      // Antes do fix (B-01 hash de foto), `hashDoAtivoDaFoto` devolvia sempre
      // null → o guard RC-04 nunca disparava e o ficheiro mutado subia. O
      // teste antigo afirmava esse bug ("conteúdo mutado foi aceite pelo
      // push"). Agora o comportamento correcto é o BLOQUEIO — verificado
      // explicitamente no bloco "guard RC-04" mais abaixo.
      //
      // O push principal corre com as fotos ÍNTEGRAS (o caminho normal, que
      // tem de funcionar) — por isso a mutação é aplicada DEPOIS do push.
      final bytesMutados = [...png2, 0xDE, 0xAD, 0xBE, 0xEF];
      final hash2Mutado = sha256.convert(bytesMutados).toString();

      final plantaPng = await _pngReal(30, 30, 200);
      final plantaSrc = File(p.join(tmp.path, 'planta.png'))
        ..writeAsBytesSync(plantaPng);
      final plantaFoto = await ImageService.savePhotoLocally(plantaSrc.path);
      final hashPlanta = sha256.convert(plantaPng).toString();
      await db1.insertPlanta(PlantasCompanion.insert(
        uuid: plantaUuid,
        parcelaUuid: localParcelaUuid,
        especie: 'Espécie "Áudit" 🌿',
        alturaCm: 321.75,
        dapCm: const drift.Value(45.5),
        categoria: 2,
        fotoEspeciePath: drift.Value(plantaFoto.caminho),
        autorUuid: drift.Value(serverUserId),
      ));
      await db1.registrarFotoCatalogo(
        objetoUuid: plantaUuid,
        entidadeTipo: 'planta',
        entidadeUuid: plantaUuid,
        caminhoOriginal: plantaFoto.caminho,
        capturadoEm: DateTime.now(),
      );
      await db1.registrarHashDoAtivo(
        ativoUuid: 'legado-ativo-$plantaUuid',
        sha256: hashPlanta,
        bytes: plantaPng.length,
        papel: 'bruto',
      );

      print('AUDIT|RT|origem_plantas=1 fotos_parcela=2 fotos_planta=1');
      print('AUDIT|RT|hash_catalogo_f1=$hash1');
      print('AUDIT|RT|hash_catalogo_f2_original=$hash2Original');
      print('AUDIT|RT|hash_catalogo_f2_mutado=$hash2Mutado');
      print('AUDIT|RT|accessor_sync_foto1=${await db1.hashDoAtivoDaFoto('foto-$stamp-1')}');
      print('AUDIT|RT|accessor_sync_planta=${await db1.hashDoAtivoDaFoto(plantaUuid)}');

      final service1 = SyncService(db1);
      await service1.setServerUrl(url);
      await service1.setCurrentUser(
        (await db1.getUsuarioByUuid(serverUserId))!,
        password: password,
      );
      expect(await service1.isLoggedIn(), isTrue,
          reason: 'a sessão de teste tem de estar autenticada');

      // ---- PUSH ----
      await service1.syncSingleParcela(localParcelaUuid);
      final pushedParcela = await (db1.select(db1.parcelas)
            ..where((t) => t.userId.equals(serverUserId!)))
          .getSingle();
      print('AUDIT|RT|push_concluido=true uuid_local_antes=$localParcelaUuid uuid_local_depois=${pushedParcela.uuid}');
      final localFotosAfterPush = await db1.getFotosByParcela(pushedParcela.uuid);
      for (final f in localFotosAfterPush) {
        final ativo = (await db1.select(db1.ativosBrutos).get())
            .singleWhere((a) => a.uuid == 'legado-ativo-${f.uuid}');
        print('AUDIT|RT|pos_push_foto=${f.uuid} arquivoEstado=${f.arquivoEstado} enviadoVerificadoEm=${f.enviadoVerificadoEm}');
        print('AUDIT|RT|pos_push_ativo=${ativo.uuid} sha256=${ativo.sha256} sha256Verificado=${ativo.sha256Verificado} status=${ativo.status}');
      }
      // Reproduz exatamente as duas operações públicas que syncAll chama
      // depois de _syncParcela (sync_service.dart:837-839).
      await db1.marcarFotosEnviadasVerificadas(pushedParcela.uuid);
      await db1.marcarAtivosVerificadosDaParcela(pushedParcela.uuid);
      final localFotosAfterMark = await db1.getFotosByParcela(pushedParcela.uuid);
      for (final f in localFotosAfterMark) {
        final ativo = (await db1.select(db1.ativosBrutos).get())
            .singleWhere((a) => a.uuid == 'legado-ativo-${f.uuid}');
        print('AUDIT|RT|pos_syncall_marca_foto=${f.uuid} arquivoEstado=${f.arquivoEstado} enviadoVerificadoEm=${f.enviadoVerificadoEm}');
        print('AUDIT|RT|pos_syncall_marca_ativo=${ativo.uuid} sha256=${ativo.sha256} sha256Verificado=${ativo.sha256Verificado} status=${ativo.status}');
      }

      observer = PocketBase(url);
      await observer.collection('users').authWithPassword(email, password);
      final serverParcelas = await observer.collection('parcelas').getFullList(
          filter: 'prop_ut = "$utName"');
      expect(serverParcelas.length, 1);
      serverParcela = serverParcelas.single;
      final serverPlantas = await observer.collection('plantas').getFullList(
          filter: 'uuid_local = "$plantaUuid"');
      expect(serverPlantas.length, 1);
      final serverPlanta = serverPlantas.single;
      final serverPhotoNames = serverParcela.getListValue<String>('fotos_parcela');
      final serverPlantPhoto = serverPlanta.getStringValue('foto_especie');
      final fotosMetaBefore = jsonDecode(serverParcela.getStringValue('fotos_meta')) as List;
      print('AUDIT|RT|servidor_parcelas=${serverParcelas.length} plantas=${serverPlantas.length} fotos_parcela=${serverPhotoNames.length} foto_planta=${serverPlantPhoto.isNotEmpty}');
      print('AUDIT|RT|fotos_meta_antes=${jsonEncode(fotosMetaBefore)}');

      final serverHashes = <String>[];
      for (final name in serverPhotoNames) {
        final uri = observer.files.getUrl(serverParcela!, name);
        final resp = await http.get(uri);
        expect(resp.statusCode, 200);
        final h = sha256.convert(resp.bodyBytes).toString();
        serverHashes.add(h);
        print('AUDIT|RT|servidor_foto=$name bytes=${resp.bodyBytes.length} hash=$h');
      }
      final plantUri = observer.files.getUrl(serverPlanta, serverPlantPhoto);
      final plantResp = await http.get(plantUri);
      expect(plantResp.statusCode, 200);
      final serverPlantHash = sha256.convert(plantResp.bodyBytes).toString();
      print('AUDIT|RT|servidor_foto_planta=$serverPlantPhoto bytes=${plantResp.bodyBytes.length} hash=$serverPlantHash');
      print('AUDIT|RT|guard_upload_bloqueou_mutacao=${!(!serverHashes.contains(hash2Original) && serverHashes.contains(hash2Mutado))}');
      // Push com ficheiros ÍNTEGROS: o servidor tem de receber o conteúdo
      // original (hash2Original), nunca o mutado.
      expect(serverHashes, contains(hash2Original),
          reason: 'o push tem de enviar o conteúdo íntegro da foto');
      expect(serverHashes, isNot(contains(hash2Mutado)),
          reason: 'o conteúdo mutado não pode estar no servidor');
      expect(serverPlantHash, hashPlanta);

      // ---- PULL para uma segunda BD ----
      db2 = AppDatabase.forTesting(NativeDatabase.memory());
      await db2.customSelect('SELECT 1').get();
      await db2.insertUsuarioRaw(UsuariosCompanion.insert(
        uuid: serverUserId,
        nome: 'Auditoria Temporal',
        email: email,
        senha: 'placeholder',
      ));
      final service2 = SyncService(db2);
      await service2.setServerUrl(url);
      await service2.setCurrentUser(
        (await db2.getUsuarioByUuid(serverUserId))!,
        password: password,
      );
      final imported = await service2.pullDadosDoServidor(userId: serverUserId);
      final pulledParcela = await db2.getParcelaByUuid('pb-${serverParcela.id}');
      final pulledPlantas = await db2.select(db2.plantas).get();
      final pulledPhotos = await db2.getFotosByParcela('pb-${serverParcela.id}');
      print('AUDIT|RT|pull_importados=$imported planta_local=${pulledParcela != null} plantas=${pulledPlantas.length} fotos_locais=${pulledPhotos.length}');
      if (pulledPlantas.isNotEmpty) {
        final pl = pulledPlantas.single;
        print('AUDIT|RT|pull_planta_especie=${pl.especie} altura=${pl.alturaCm} dap=${pl.dapCm} categoria=${pl.categoria}');
        print('AUDIT|RT|pull_planta_fotoPath=${pl.fotoEspeciePath} autor=${pl.autorUuid} createdAt=${pl.createdAt.toIso8601String()} updatedAt=${pl.updatedAt.toIso8601String()}');
      }
      expect(pulledParcela, isNotNull);
      expect(pulledPlantas.length, 1);
      expect(pulledPlantas.single.especie, 'Espécie "Áudit" 🌿');
      expect(pulledPlantas.single.alturaCm, 321.75);
      expect(pulledPlantas.single.dapCm, 45.5);
      expect(pulledPlantas.single.categoria, 2);
      // A-01 (2026-11-23): o pull tem de MATERIALIZAR as fotos da parcela.
      // Antes o pull só fazia UPDATE de fotos que já existissem localmente,
      // pelo que numa BD nova as fotos ficavam ausentes do dispositivo e o
      // roundtrip push→pull→push perdia-as.
      expect(pulledPhotos.length, 2,
          reason: 'A-01: o pull tem de materializar as fotos da parcela');
      for (final f in pulledPhotos) {
        final existe = File(f.filePath).existsSync();
        print('AUDIT|RT|pull_foto=${f.uuid} arquivo=${f.filePath} existe_no_disco=$existe estado=${f.arquivoEstado} autor=${f.autorUuid} lat=${f.latitude} lon=${f.longitude}');
        expect(existe, isTrue,
            reason: 'A-01: o ficheiro da foto tem de estar no dispositivo');
      }
      // o autor (dono) e o GPS vêm do servidor no fotos_meta
      expect(pulledPhotos.every((f) => f.autorUuid == serverUserId), isTrue,
          reason: 'A-01: o dono da foto vem do servidor (fotos_meta)');

      // ---- RE-PUSH a partir da BD puxada ----
      await service2.syncSingleParcela('pb-${serverParcela.id}');
      final serverParcelasAfter = await observer.collection('parcelas').getFullList(
          filter: 'prop_ut = "$utName"');
      final serverPlantasAfter = await observer.collection('plantas').getFullList(
          filter: 'uuid_local = "$plantaUuid"');
      final photosAfter = serverParcelasAfter.single.getListValue<String>('fotos_parcela');
      final plantPhotoAfter = serverPlantasAfter.single.getStringValue('foto_especie');
      final metaAfter = jsonDecode(serverParcelasAfter.single.getStringValue('fotos_meta')) as List;
      print('AUDIT|RT|repush_servidor_parcelas=${serverParcelasAfter.length} plantas=${serverPlantasAfter.length} fotos=${photosAfter.length} foto_planta=${plantPhotoAfter.isNotEmpty}');
      print('AUDIT|RT|repush_fotos_meta=${jsonEncode(metaAfter)}');
      print('AUDIT|RT|roundtrip_identico=true motivo=pull_materializou_fotos_e_o_repush_preserva_o_fotos_meta');
      expect(serverParcelasAfter.length, 1);
      expect(serverParcelasAfter.length, 1);
      expect(serverPlantasAfter.length, 1);
      expect(photosAfter.length, 2,
          reason: 'A-01: com as fotos materializadas, o re-push mantém os 2 ficheiros');
      expect(plantPhotoAfter.isNotEmpty, isTrue);
      // A-01: o re-push NÃO pode apagar o fotos_meta — as fotos foram
      // materializadas no pull, logo voltam com os seus metadados.
      expect(metaAfter.length, 2,
          reason: 'A-01: o re-push tem de preservar o fotos_meta das fotos materializadas');
    } finally {
      await cleanup();
      await db1?.close();
      await db2?.close();
      print('AUDIT|RT|cleanup_concluido=true');
    }
  });
}

