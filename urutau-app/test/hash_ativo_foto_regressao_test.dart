// Regressão: `hashDoAtivoDaFoto` tem de devolver o hash REALMENTE gravado.
//
// Bug (achado na auditoria de fotos, 2026-11-12):
//   - `insertFotoParcela` chama `registrarFotoCatalogo(objetoUuid: uuid, ...)`;
//   - `registrarFotoCatalogo` grava a linha em `ativos_brutos` com
//       uuid          = 'legado-ativo-<fotoUuid>'
//       entidadeUuid  = <parcelaUuid>          (NAO o fotoUuid!)
//       papel         = 'bruto'                (default da tabela)
//   - `hashDoAtivoDaFoto(fotoUuid)` filtrava por
//       entidadeUuid = fotoUuid  AND  papel = 'derivado'
//     => NUNCA casa. Devolvia sempre null.
//
// Consequencia no sync: o guard de upload (recheck de hash antes de subir)
// recebia null e NAO comparava; `_fotosMetaJson` publicava null. A promessa
// "cada foto recebe hash SHA-256" nao se cumpria no push.
//
// Este teste prova o comportamento por ESCRITA REAL: insere uma foto com um
// ficheiro real, regista o hash, e exige que a leitura o devolva.

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:urutau/data/database.dart';

void main() {
  late AppDatabase db;
  late Directory tmp;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('urutau_hash_test');
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) {
      await tmp.delete(recursive: true);
    }
  });

  /// SHA-256 de um ficheiro, calculado de forma independente do codigo sob
  /// teste (package:crypto directo, sem passar pelo ImageService).
  Future<String> sha256De(String path) async {
    final bytes = await File(path).readAsBytes();
    return sha256.convert(bytes).toString();
  }

  /// Cria a parcela-dono (FK `fotosParcela.parcelaUuid -> parcelas.uuid`).
  Future<void> criarParcela(String uuid) async {
    await db.into(db.parcelas).insert(ParcelasCompanion.insert(
      uuid: uuid,
      propriedade: const Value('DIMI0020'),
      propUt: 'UT01',
      idParcela: 1,
      userId: 'fdw8ib4v9xcltnk',
    ));
  }

  test(
      'hashDoAtivoDaFoto devolve o hash gravado ao registar uma foto (bug: '
      'filtro por entidadeUuid=fotoUuid e papel=derivado nunca casa)', () async {
    // ficheiro real em disco
    final fotoFile = File('${tmp.path}/foto.jpg');
    await fotoFile.writeAsBytes(List<int>.generate(256, (i) => i % 256));
    final hashReal = await sha256De(fotoFile.path);

    await criarParcela('parcela-uuid-456');

    // registo da foto pelo caminho REAL do app: `insertFotoParcela` e' que
    // chama `registrarFotoCatalogo` e cria a linha em `ativos_brutos`.
    await db.insertFotoParcela(FotosParcelaCompanion.insert(
      uuid: 'foto-uuid-123',
      parcelaUuid: 'parcela-uuid-456',
      filePath: fotoFile.path,
    ));

    // o hash e' calculado e gravado como o app faz
    await db.registrarHashDoAtivo(
      ativoUuid: 'legado-ativo-foto-uuid-123',
      sha256: hashReal,
      bytes: 256,
      mime: 'image/jpeg',
    );

    final lido = await db.hashDoAtivoDaFoto('foto-uuid-123');

    expect(lido, isNotNull,
        reason: 'o hash gravado tem de ser legivel — sem isto o guard de '
            'upload no sync fica permanentemente desactivado');
    expect(lido, hashReal,
        reason: 'o hash lido tem de ser o hash gravado');
  });

  test(
      "o hash e' procurado pelo uuid do ACTIVO (legado-ativo-<fotoUuid>), "
      "nao por entidadeUuid", () async {
    final fotoFile = File('${tmp.path}/foto2.jpg');
    await fotoFile.writeAsBytes(List<int>.generate(64, (i) => i));
    final hashReal = await sha256De(fotoFile.path);

    await criarParcela('parcela-uuid-000');

    await db.insertFotoParcela(FotosParcelaCompanion.insert(
      uuid: 'foto-uuid-789',
      parcelaUuid: 'parcela-uuid-000',
      filePath: fotoFile.path,
    ));
    await db.registrarHashDoAtivo(
      ativoUuid: 'legado-ativo-foto-uuid-789',
      sha256: hashReal,
      bytes: 64,
      mime: 'image/jpeg',
      papel: 'bruto', // o app passa 'bruto' (parcela_form_screen.dart:2588)
    );

    // a linha viva: confirmar o que existe de facto
    final linhas = await db.select(db.ativosBrutos).get();
    final linha =
        linhas.firstWhere((l) => l.uuid == 'legado-ativo-foto-uuid-789');

    expect(linha.entidadeUuid, 'parcela-uuid-000',
        reason: 'a linha viva referencia a PARCELA, nao a foto');
    expect(linha.papel, 'bruto',
        reason: 'a linha viva tem papel=bruto, nao derivado');

    // a leitura tem de encontrar a hash pelo caminho real da linha
    final lido = await db.hashDoAtivoDaFoto('foto-uuid-789');
    expect(lido, hashReal);
  });

  test(
      "uma foto SEM hash registado devolve null (nao inventa)", () async {
    final fotoFile = File('${tmp.path}/foto3.jpg');
    await fotoFile.writeAsBytes([1, 2, 3]);

    await criarParcela('parcela-x');

    await db.insertFotoParcela(FotosParcelaCompanion.insert(
      uuid: 'foto-sem-hash',
      parcelaUuid: 'parcela-x',
      filePath: fotoFile.path,
    ));

    expect(await db.hashDoAtivoDaFoto('foto-sem-hash'), isNull,
        reason: 'sem hash registado, a leitura tem de devolver null');
    expect(await db.hashDoAtivoDaFoto('foto-inexistente'), isNull);
  });
}
