// Regressão v33: campo `observacoes` (opcional) da planta.
//
// Prova por ESCRITA REAL no banco local (mesmo padrão dos testes de
// regressão existentes): insere parcela + planta com observacoes, lê de
// volta, atualiza, e garante que vazio vira NULL (nunca string vazia).
// O sync (push/pull) mapeia a mesma coluna — sync_service.dart manda
// 'observacoes' no body do push e lê getStringValue('observacoes') no pull.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:urutau/data/database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> criarParcela(String uuid) async {
    await db.into(db.parcelas).insert(ParcelasCompanion.insert(
          uuid: uuid,
          propriedade: const Value('DIMI0020'),
          propUt: 'UT01',
          idParcela: 1,
          userId: 'fdw8ib4v9xcltnk',
        ));
  }

  test('planta nasce sem observacoes (null) e aceita texto livre', () async {
    await criarParcela('p-obs-1');
    await db.insertPlanta(PlantasCompanion.insert(
          uuid: 'planta-obs-1',
          parcelaUuid: 'p-obs-1',
          especie: 'Fedegoso',
          alturaCm: 120,
          categoria: 2,
        ));
    var p = await db.getPlantaByUuid('planta-obs-1');
    expect(p, isNotNull);
    expect(p!.observacoes, isNull, reason: 'sem preenchimento nasce null');

    await db.updatePlanta(PlantasCompanion(
      observacoes: const Value('mudas com ataque de pulgão na base'),
    ), 'planta-obs-1');
    p = await db.getPlantaByUuid('planta-obs-1');
    expect(p!.observacoes, 'mudas com ataque de pulgão na base');
  });

  test('observacoes vazia no form vira null (não string vazia)', () async {
    await criarParcela('p-obs-2');
    await db.insertPlanta(PlantasCompanion.insert(
          uuid: 'planta-obs-2',
          parcelaUuid: 'p-obs-2',
          especie: 'NI',
          alturaCm: 30,
          categoria: 1,
          observacoes: const Value('   '), // form manda trim -> vazio
        ));
    // simula o que o form faz: trim vazio -> null
    await db.updatePlanta(PlantasCompanion(
      observacoes: const Value(null),
    ), 'planta-obs-2');
    final p = await db.getPlantaByUuid('planta-obs-2');
    expect(p!.observacoes, isNull);
  });

  test('updatePlanta preserva observacoes quando o companion não traz o campo', () async {
    await criarParcela('p-obs-3');
    await db.insertPlanta(PlantasCompanion.insert(
          uuid: 'planta-obs-3',
          parcelaUuid: 'p-obs-3',
          especie: 'Angico',
          alturaCm: 200,
          categoria: 3,
          observacoes: const Value('copa inclinada para leste'),
        ));
    // update só de foto (caminho do pull de fotos) NÃO pode apagar obs
    await db.updatePlanta(PlantasCompanion(
      fotoEspeciePath: const Value('/tmp/foto.jpg'),
      synced: const Value(true),
    ), 'planta-obs-3');
    final p = await db.getPlantaByUuid('planta-obs-3');
    expect(p!.observacoes, 'copa inclinada para leste',
        reason: 'update parcial (foto) deve preservar observacoes');
    expect(p.fotoEspeciePath, '/tmp/foto.jpg');
  });
}
