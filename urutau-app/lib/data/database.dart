import 'dart:convert';
import 'dart:io' as io;
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../services/backup_service.dart';
import '../services/clock_service.dart';
import '../services/password_service.dart';
import '../services/image_service.dart';
// >>> t14 S3: inicio
import 'package:crypto/crypto.dart';
// <<< t14 S3: fim
// >>> t9 patch: inicio (imports ANTES do part — Dart exige essa ordem)
import 'migrations/mrv_tables.dart';
import 'migrations/mrv_migration.dart';
// <<< t9 patch: fim

part 'database.g.dart';

// ============================================================
// TABELAS DO DRIFT (SQLite LOCAL)
// ============================================================

class Usuarios extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  TextColumn get nome => text()();
  TextColumn get email => text().unique()();
  TextColumn get senha => text()(); // SHA-256 com salt (formato: "salt:hash")
  BoolColumn get isAdmin => boolean().withDefault(const Constant(false))();
  BoolColumn get ativo => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// Parcelas: hierarquia é Propriedade > UT/Talhão > Parcela.
/// - propriedade: nome da Propriedade (nível 1; não confundir com UT).
/// - propUt: nome do UT/Talhão (nível 2). No PocketBase o campo é prop_ut.
class Parcelas extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  TextColumn get propriedade => text().withDefault(const Constant(''))();
  TextColumn get propUt => text()();
  IntColumn get idParcela => integer()();
  TextColumn get observacoes => text().nullable()();
  // Reservado para uso futuro com GPS — atualmente sem uso (GPS desativado)
  RealColumn get latitude => real().nullable()();
  RealColumn get longitude => real().nullable()();
  TextColumn get userId => text()();
  RealColumn get areaHa => real().nullable()();
  BoolColumn get synced => boolean().withDefault(const Constant(false))();

  /// true = utilizador marcou "concluída" → pode sincronizar; false = rascunho/incompleta
  BoolColumn get prontaParaSync =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  // Soft-delete
  DateTimeColumn get deletedAt => dateTime().nullable()();
  TextColumn get deletedBy => text().nullable()();

  /// Quem criou esta parcela (uuid do user ou '' para seed/sistema). Usado para filtrar catálogo por usuário.
  TextColumn get createdBy => text().withDefault(const Constant(''))();

  BoolColumn get parcialmenteSincronizada =>
      boolean().withDefault(const Constant(false))();

  // >>> t9 patch: inicio — MRV (v20)
  // >>> t16: inicio — estado do arquivo local (D-1)
  /// Estado do arquivo local desta foto: capturado | enviado_verificado |
  /// comprimido_local | limpo. Transição para 'limpo' NUNCA é automática.
  TextColumn get arquivoEstado =>
      text().nullable().withDefault(const Constant('capturado'))();
  /// Quando o upload foi confirmado (hash conferido). Base do estado.
  DateTimeColumn get enviadoVerificadoEm => dateTime().nullable()();
  // <<< t16: fim
  // projeto/modalidade (D-02)
  TextColumn get projetoId => text().nullable()();
  // chave de negócio legível da parcela (RS-02). NAO é UNIQUE: o app permite
  // parcela duplicada entre coletores e SINALIZA o conflito
  // (findParcelaDuplicada). Índice único quebraria essa feature (Compat-UNIQUE).
  TextColumn get parcelaIdText => text().nullable()();
  // geo obrigatória (RC-10): {"tipo","coordenadas","crs","acuracia_m",
  //                          "n_satelites","fix_em","fonte"}
  TextColumn get geoJson => text().nullable()();
  // unidade amostral (RS-01)
  RealColumn get areaM2 => real().nullable()();
  TextColumn get unidadeForma => text().nullable()(); // retangular|circular|quadrada
  RealColumn get raioM => real().nullable()();
  TextColumn get statusParcela =>
      text().nullable().withDefault(const Constant('ativa'))();
  TextColumn get marcador => text().nullable()(); // estaca/plaqueta (RS-02)
  TextColumn get protocoloVersao => text().nullable()(); // SOP aplicado (RC-11)
  TextColumn get substitutaDe => text().nullable()(); // rastreio de substituição (RS-06)
  // v30 — RT-01: vínculo da parcela ao projeto MRV e ao período de monitoramento
  TextColumn get projetoUuid => text().nullable()();
  TextColumn get periodoUuid => text().nullable()();
  // <<< t9 patch: fim
}

class Plantas extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  TextColumn get parcelaUuid => text().references(Parcelas, #uuid)();
  TextColumn get especie => text()();
  RealColumn get alturaCm => real()();
  RealColumn get dapCm => real().nullable()();
  IntColumn get categoria => integer()(); // 1, 2 ou 3
  TextColumn get fotoEspeciePath => text().nullable()();
  BoolColumn get synced => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  // Soft-delete
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// (Q2) true = fotoEspeciePath aponta para arquivo ausente no disco.
  /// O PATH permanece (evidência do original); a marcação informa a UI.
  BoolColumn get fotoAusente =>
      boolean().withDefault(const Constant(false))();

  /// (Q3 motor Fase 1) id do registro desta planta no servidor PocketBase —
  /// ponte local→servidor para o upsert versionado (fim do delete+recreate).
  /// NULL = ainda não sincronizada. Preenchido/atualizado no push.
  TextColumn get serverPlantaId => text().nullable()();

  /// (v28, MRV — pitch: "cada medição tem GPS, timestamp e dono"):
  /// quem registrou a medição. GPS da planta vem do fix da parcela (geoJson);
  /// timestamp é createdAt. autorUuid fecha a tríade prometida ao cliente.
  TextColumn get autorUuid => text().nullable()();

  // >>> t14: inicio — v26 parcelaServerId
  /// (v26) id do registro parcela NO SERVIDOR (cópia local do campo texto do
  /// PB, que passa a relation `parcela_rel` na migração 1778250001).
  ///
  /// Derivado de parcelaUuid: 'pb-<serverId>' -> '<serverId>'.
  /// NULL = não sincronizado ainda ou não mapeável — NUNCA inventado.
  TextColumn get parcelaServerId => text().nullable()();
  // <<< t14: fim

  // >>> t16: inicio — estado do arquivo local (D-1)
  /// Mesma máquina de estados de FotosParcela.arquivoEstado.
  TextColumn get arquivoEstado =>
      text().nullable().withDefault(const Constant('capturado'))();
  DateTimeColumn get enviadoVerificadoEm => dateTime().nullable()();
  // <<< t16: fim

  /// (v33) Observações livres da planta (campo opcional do formulário).
  TextColumn get observacoes => text().nullable()();
}

class FotosParcela extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  TextColumn get parcelaUuid => text().references(Parcelas, #uuid)();
  TextColumn get filePath => text()();
  BoolColumn get synced => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// (Q2) true = arquivo não encontrado no disco. A LINHA permanece como
  /// evidência de que a foto existiu — nunca deletar (auditoria).
  BoolColumn get arquivoAusente =>
      boolean().withDefault(const Constant(false))();

  // >>> t16: inicio — estado do arquivo local (D-1)
  /// Estado do arquivo local desta foto: capturado | enviado_verificado |
  /// comprimido_local | limpo. Transição para 'limpo' NUNCA é automática.
  TextColumn get arquivoEstado =>
      text().nullable().withDefault(const Constant('capturado'))();
  /// Quando o upload foi confirmado (hash conferido). Base do estado.
  DateTimeColumn get enviadoVerificadoEm => dateTime().nullable()();
  // <<< t16: fim

  // >>> v28: inicio — MRV: cada foto tem GPS + dono (promessa do pitch)
  /// Fix GPS no momento da captura (câmera). Galeria/EXIF: NULL e herda
  /// o fix da parcela no sync (fonte registrada em fotos_meta).
  RealColumn get latitude => real().nullable()();
  RealColumn get longitude => real().nullable()();
  /// Quem tirou/registrou a foto.
  TextColumn get autorUuid => text().nullable()();
  // <<< v28: fim
}

/// Tabela de auditoria — registra operações críticas no sistema.
class AuditLog extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get action =>
      text()(); // ex: 'delete_parcela', 'login', 'sync_push'
  TextColumn get entityType =>
      text().nullable()(); // 'parcela', 'planta', 'usuario'
  TextColumn get entityUuid => text().nullable()();
  TextColumn get userId => text().nullable()(); // quem fez a ação
  TextColumn get details => text().nullable()(); // JSON com detalhes extras
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  TextColumn get oldValue => text().nullable()();
  TextColumn get newValue => text().nullable()();
}

// ============================================================
// DATABASE
// ============================================================

@DriftDatabase(tables: [
  Usuarios, Parcelas, Plantas, FotosParcela, AuditLog,
  // >>> t9 patch: inicio — MRV v20..v23
  ProjetosMrv, PeriodosMonitoramento, Campanhas, DesenhoAmostral,
  ProtocolosMedicao, AmostrasParcela,
  Individuos, MedicoesIndividuo, PlantacaoUts, MedicoesPlantacao,
  RestauracaoProjetos, RestauracaoUts, MedicoesRestauracao, CoberturasAmostra,
  AtivosBrutos, Dispositivos, TrilhaAuditoria,
  EspeciesCatalogo, EquacoesAlometricas, CalculosMrv, ResultadosAmostra,
  Papeis, UsuarioPapeis, Incidentes, VerificacoesInternas, Competencias,
  // <<< t9 patch: fim
])
class AppDatabase extends _$AppDatabase {
  AppDatabase._internal(super.e);

  /// Construtor para testes: injeta um QueryExecutor (ex.: NativeDatabase.memory()).
  AppDatabase.forTesting(QueryExecutor e) : super(e);

  static AppDatabase? _instance;

  factory AppDatabase() {
    _instance ??= AppDatabase._internal(
      driftDatabase(
        name: 'urutau',
        web: DriftWebOptions(
            sqlite3Wasm: Uri.parse('sqlite3.wasm'),
            driftWorker: Uri.parse('drift_worker.js')),
      ),
    );
    return _instance!;
  }

  @override
  int get schemaVersion => 33; // v32 + v33: plantas.observacoes (campo opcional do form)

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _createIndexes(m);
        // >>> t9: base MRV também em banco NOVO (índices + scaffold + SOP-MRV).
        // DEPOIS de _createIndexes: o SQL cria índice, a tabela já precisa existir.
        await MrvMigration.aplicarBase((sql) => m.database.customStatement(sql));
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await m.createTable(usuarios);
        }
  if (from < 3) {
      await m.addColumn(parcelas, parcelas.latitude);
      await m.addColumn(parcelas, parcelas.longitude);
    }
        if (from < 5) {
          await _limparDadosOrfaos();
        }
        if (from < 6) {
          // Novas colunas de soft-delete
          await m.addColumn(parcelas, parcelas.deletedAt);
          await m.addColumn(parcelas, parcelas.deletedBy);
          await m.addColumn(plantas, plantas.deletedAt);
          // Tabela de auditoria
          await m.createTable(auditLog);
          // Migra senhas plaintext para hash
          await _migrarSenhasParaHash();
        }
        if (from < 7) {
          // Nova coluna: propriedade (hierarquia)
          await m.addColumn(parcelas, parcelas.propriedade);
          // Migrar dados existentes: tentar extrair propriedade do propUt
          await _migrarPropriedadeDeProput();
        }
        if (from < 8) {
          // Nova coluna: área em hectares
          await m.addColumn(parcelas, parcelas.areaHa);
        }
        if (from < 9) {
          await m.addColumn(parcelas, parcelas.prontaParaSync);
        }
        if (from < 10) {
          await m.addColumn(parcelas, parcelas.createdBy);
        }
        if (from < 11) {
          // Re-seed: apaga seed antigo (múltiplas parcelas/UT) para re-inserir 1/UT
          await (delete(plantas)..where((t) => t.parcelaUuid.like('seed-%')))
              .go();
          await (delete(fotosParcela)
                ..where((t) => t.parcelaUuid.like('seed-%')))
              .go();
          await (delete(parcelas)..where((t) => t.uuid.like('seed-%'))).go();
        }
        if (from < 12) {
          // Corrigir parcelas synced do servidor que ficaram com prontaParaSync=false
          await (update(parcelas)
                ..where((t) =>
                    t.synced.equals(true) & t.prontaParaSync.equals(false)))
              .write(const ParcelasCompanion(prontaParaSync: Value(true)));
        }
        if (from < 13) {
          await m.addColumn(fotosParcela, fotosParcela.deletedAt);
        }
        if (from < 14) {
          await _createIndexes(m);
        }
        if (from < 15) {
          // v15: Adicionar índices para sincronização
          await _createIndexes(m);
        }
        if (from < 16) {
          await customStatement(
              'ALTER TABLE fotos_parcela DROP COLUMN compressed_path');
        }
      if (from < 17) {
        await m.addColumn(parcelas, parcelas.parcialmenteSincronizada);
        await m.addColumn(auditLog, auditLog.oldValue);
        await m.addColumn(auditLog, auditLog.newValue);
      }
      if (from < 18) {
      await m.addColumn(plantas, plantas.updatedAt);
      await customStatement(
          'UPDATE plantas SET updated_at = created_at WHERE updated_at IS NULL');
    }
      if (from < 19) {
        // Q2: marcar ausência de arquivo sem apagar evidência
        await m.addColumn(fotosParcela, fotosParcela.arquivoAusente);
        await m.addColumn(plantas, plantas.fotoAusente);
      }
      if (from < 25) {
        // Q3 motor Fase 1: ponte local→servidor para o upsert de plantas
        await m.addColumn(plantas, plantas.serverPlantaId);
      }
      // >>> t14: inicio — v26
      if (from < 26) {
        await m.addColumn(plantas, plantas.parcelaServerId);
        // Backfill a partir do que já existe localmente. 'pb-<id>' -> '<id>'.
        // uuid local (planta não sincronizada) fica NULL de propósito.
        await m.database.customStatement(
          'UPDATE plantas SET parcela_server_id = '
          "  CASE WHEN parcela_uuid LIKE 'pb-%' "
          '    THEN substr(parcela_uuid, 4) ELSE NULL END '
          'WHERE parcela_server_id IS NULL');
      }
      // <<< t14: fim
      // >>> t16: inicio — v27 (D-1: estado do arquivo local)
      if (from < 27) {
        await m.addColumn(plantas, plantas.arquivoEstado);
        await m.addColumn(plantas, plantas.enviadoVerificadoEm);
        await m.addColumn(fotosParcela, fotosParcela.arquivoEstado);
        await m.addColumn(fotosParcela, fotosParcela.enviadoVerificadoEm);
        // Só o que JÁ estava sincronizado nasce enviado_verificado; o resto
        // fica 'capturado' (default). Nunca afirmar verificação sem hash.
        await m.database.customStatement(
          "UPDATE plantas SET arquivo_estado = 'enviado_verificado' "
          'WHERE synced = 1 AND arquivo_estado = \'capturado\'');
        await m.database.customStatement(
          'UPDATE fotos_parcela SET arquivo_estado = \'enviado_verificado\' '
          "WHERE synced = 1 AND arquivo_estado = 'capturado'");
      }
      // <<< t16: fim
      // >>> v28: inicio — MRV: foto/planta com GPS + dono (promessa do pitch)
      if (from < 28) {
        await m.addColumn(fotosParcela, fotosParcela.latitude);
        await m.addColumn(fotosParcela, fotosParcela.longitude);
        await m.addColumn(fotosParcela, fotosParcela.autorUuid);
        await m.addColumn(plantas, plantas.autorUuid);
        // Backfill: fotos/planta já existentes ganham o dono da parcela
        // (quem registrou a parcela é o dono das evidências dela).
        await m.database.customStatement(
          'UPDATE fotos_parcela SET autor_uuid = '
          '  (SELECT user_id FROM parcelas WHERE parcelas.uuid = fotos_parcela.parcela_uuid) '
          'WHERE autor_uuid IS NULL');
        await m.database.customStatement(
          'UPDATE plantas SET autor_uuid = '
          '  (SELECT user_id FROM parcelas WHERE parcelas.uuid = plantas.parcela_uuid) '
          'WHERE autor_uuid IS NULL');
      }
      // <<< v28: fim
      // >>> t9 patch: inicio — migracao MRV v20..v24
      if (from < 20) {
        await _mrvV20Ddl(m);
        // dev-codigo: o hunk original chamava so v20. O backfill das colunas
        // de parcela + indices + semente do protocolo SOP-MRV vive em
        // MrvMigration.v19() (o patch a marcou "nunca chamar", mas o proprio
        // teste mrv_migration_test.dart exige parcela_id_text/area_m2/geo_json
        // e o SOP-MRV semeado). Roda DEPOIS do DDL (as colunas passam a
        // existir) e ANTES de v20 (scaffold LEGADO depende das colunas).
        await MrvMigration.v19(m);
        await MrvMigration.v20(m);
      }
      if (from < 21) { await _mrvV21Ddl(m); await MrvMigration.v21(m); }
      if (from < 22) { await _mrvV22Ddl(m); await MrvMigration.v22(m); }
      if (from < 23) { await _mrvV23Ddl(m); await MrvMigration.v23(m); }
      // v24 nao tem DDL: e o marco de depreciacao controlada. Nada e dropado.
      if (from < 24) { await MrvMigration.v24(m); }
      // v29 DEPOIS dos DDLs MRV (trilha_auditoria é criada no DDL v20+)
      if (from < 29) {
        // RC-05: offset do relógio medido no servidor entra na trilha (hash).
        // Em instalacao nova o DDL ja traz a coluna; so adiciona se faltar.
        final cols = await m.database
            .customSelect('PRAGMA table_info(trilha_auditoria)')
            .get();
        final tem = cols.any((r) => r.data['name'] == 'offset_relogio_ms');
        if (!tem) {
          await m.addColumn(trilhaAuditoria, trilhaAuditoria.offsetRelogioMs);
        }
      }
      // v30 — RT-01: projeto/período na parcela. Em instalacao nova o DDL
      // ja traz as colunas; so adiciona se faltar.
      if (from < 30) {
        final colsP = await m.database
            .customSelect('PRAGMA table_info(parcelas)')
            .get();
        final temProj =
            colsP.any((r) => r.data['name'] == 'projeto_uuid');
        if (!temProj) {
          await m.addColumn(parcelas, parcelas.projetoUuid);
          await m.addColumn(parcelas, parcelas.periodoUuid);
        }
      }
      // v31 — fix: seeds da v20+ gravaram CURRENT_TIMESTAMP (texto
      // "YYYY-MM-DD HH:MM:SS") em colunas DateTime, que o drift le como
      // inteiro (epoch s). Banco novo ja nasce correto (strftime('%s')),
      // banco existente precisa normalizar texto -> epoch.
      if (from < 31) {
        const datetimeCols = <String, List<String>>{
          // só colunas DateTime do drift (leem epoch int). Colunas TEXT de
          // data ISO (vigencia_inicio, retencao_ate, data_inicio...) NAO entram.
          'protocolos_medicao': ['created_at', 'updated_at', 'deleted_at'],
          'equacoes_alometricas': ['created_at', 'updated_at', 'deleted_at'],
          'projetos_mrv': ['created_at', 'updated_at', 'deleted_at'],
          'periodos_monitoramento': ['plano_aprovado_em', 'created_at', 'updated_at', 'deleted_at'],
          'campanhas': ['created_at', 'updated_at', 'deleted_at'],
          'amostras_parcela': ['medido_em_servidor', 'relogio_dispositivo', 'revisado_em', 'created_at', 'updated_at', 'deleted_at'],
          'individuos': ['created_at', 'updated_at', 'deleted_at'],
          'medicoes_individuo': ['created_at', 'updated_at', 'deleted_at'],
          'coberturas_amostra': ['created_at', 'updated_at', 'deleted_at'],
          'ativos_brutos': ['capturado_em', 'ingerido_em', 'created_at', 'updated_at', 'deleted_at'],
          'verificacoes_internas': ['verificado_em', 'created_at', 'updated_at', 'deleted_at'],
          'calculos_mrv': ['executado_em', 'created_at', 'updated_at', 'deleted_at'],
          'dispositivos': ['created_at', 'updated_at', 'deleted_at'],
          'incidentes': ['detectado_em', 'resolvido_em', 'created_at', 'updated_at'],
          'competencias': ['created_at', 'updated_at', 'deleted_at'],
          'papeis': ['created_at'],
          'usuario_papeis': ['atribuido_em', 'created_at'],
        };
        for (final entry in datetimeCols.entries) {
          final cols = await m.database
              .customSelect('PRAGMA table_info(${entry.key})')
              .get();
          final nomes = cols.map((r) => r.data['name'] as String).toSet();
          for (final col in entry.value) {
            if (!nomes.contains(col)) continue;
            // so normaliza valores em texto; inteiros (epoch) ficam intactos
            await m.database.customStatement(
              "UPDATE ${entry.key} SET $col = CAST(strftime('%s', $col) AS INTEGER) "
              "WHERE typeof($col) = 'text'",
            );
          }
        }
      }
      // v32 — RT-03: risco de reversão + fonte do histórico de fogo no projeto
      if (from < 32) {
        final colsP = await m.database
            .customSelect('PRAGMA table_info(projetos_mrv)')
            .get();
        final nomes = colsP.map((r) => r.data['name'] as String).toSet();
        if (!nomes.contains('risco_reversao')) {
          await m.addColumn(projetosMrv, projetosMrv.riscoReversao);
        }
        if (!nomes.contains('fonte_fogo_historico')) {
          await m.addColumn(projetosMrv, projetosMrv.fonteFogoHistorico);
        }
      }
      // v33 — campo Observações (opcional) na planta. Em instalacao nova a
      // coluna ja nasce no DDL; so adiciona se faltar (idempotente).
      if (from < 33) {
        final colsPl = await m.database
            .customSelect('PRAGMA table_info(plantas)')
            .get();
        final nomesPl = colsPl.map((r) => r.data['name'] as String).toSet();
        if (!nomesPl.contains('observacoes')) {
          await m.addColumn(plantas, plantas.observacoes);
        }
      }
      // <<< t9 patch: fim
  },
      beforeOpen: (details) async {
        await customStatement('PRAGMA journal_mode = WAL');
        await customStatement('PRAGMA foreign_keys = ON');
        await customStatement('PRAGMA synchronous = NORMAL');
        await _garantirAdminSeNecessario();
        await _seedCatalogoEstatico();
        // >>> t9: reparo idempotente — cobre as parcelas do seed (face 1).
        // DEPOIS do seed: se viesse antes, as parcelas nasceriam depois do
        // backfill e ficariam sem projeto_id/parcela_id_text.
        await MrvMigration.aplicarBase(customStatement);
        await purgarAuditLog();
      },
    );
  }

  Future<void> _createIndexes(Migrator m) async {
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_plantas_parcela_uuid ON plantas(parcela_uuid)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_fotos_parcela_uuid ON fotos_parcela(parcela_uuid)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_user_id ON parcelas(user_id)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_deleted_at ON parcelas(deleted_at)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_created_by ON parcelas(created_by)');
    // Índices para sincronização (usados em getParcelasNaoSincronizadas)
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_synced ON parcelas(synced)');
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_prontaParaSync ON parcelas(pronta_para_sync)');
    // Índice composto para busca eficiente de parcelas não sincronizadas
    await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_parcelas_sync_status ON parcelas(synced, pronta_para_sync, deleted_at)');
  }

  // >>> t9 patch: inicio — DDL do modelo MRV (v20..v23)
  // createTable/addColumn precisam das instancias geradas pelo build_runner,
  // que so existem como campos desta classe. Por isso o DDL fica aqui, e o SQL
  // puro (indices + backfill) fica em migrations/mrv_migration.dart.
  // Nenhuma coluna nova NOT NULL sem default; nenhum drop.

  Future<void> _mrvV20Ddl(Migrator m) async {
    // 10 colunas de parcela — vieram para a v20 porque a v19 committed
    // (43a165e) é so do Q2.
    await m.addColumn(parcelas, parcelas.projetoId);
    await m.addColumn(parcelas, parcelas.parcelaIdText);
    await m.addColumn(parcelas, parcelas.geoJson);
    await m.addColumn(parcelas, parcelas.areaM2);
    await m.addColumn(parcelas, parcelas.unidadeForma);
    await m.addColumn(parcelas, parcelas.raioM);
    await m.addColumn(parcelas, parcelas.statusParcela);
    await m.addColumn(parcelas, parcelas.marcador);
    await m.addColumn(parcelas, parcelas.protocoloVersao);
    await m.addColumn(parcelas, parcelas.substitutaDe);
    await m.createTable(projetosMrv);
    await m.createTable(periodosMonitoramento);
    await m.createTable(campanhas);
    await m.createTable(desenhoAmostral);
    await m.createTable(protocolosMedicao);
    await m.createTable(amostrasParcela);
    await m.createTable(individuos);
    await m.createTable(medicoesIndividuo);
    await m.createTable(plantacaoUts);
    await m.createTable(restauracaoProjetos);
    await m.createTable(restauracaoUts);
    await m.createTable(medicoesRestauracao);
    await m.createTable(medicoesPlantacao);
    await m.createTable(coberturasAmostra);
  }

  Future<void> _mrvV21Ddl(Migrator m) async {
    await m.createTable(ativosBrutos);
    await m.createTable(dispositivos);
    await m.createTable(trilhaAuditoria);
  }

  Future<void> _mrvV22Ddl(Migrator m) async {
    await m.createTable(especiesCatalogo);
    await m.createTable(equacoesAlometricas);
    await m.createTable(calculosMrv);
    await m.createTable(resultadosAmostra);
  }

  Future<void> _mrvV23Ddl(Migrator m) async {
    await m.createTable(papeis);
    await m.createTable(usuarioPapeis);
    await m.createTable(incidentes);
    await m.createTable(verificacoesInternas);
    await m.createTable(competencias);
  }
  // <<< t9 patch: fim

  /// Migra senhas armazenadas em plaintext para formato hash (SHA-256 + salt).
  /// Mantém compatibilidade: se já estiver no formato hash, não faz nada.
  Future<void> _migrarSenhasParaHash() async {
    await transaction(() async {
      try {
        final todosUsuarios = await (select(usuarios)).get();
        for (final user in todosUsuarios) {
          if (!PasswordService.isHashed(user.senha)) {
            final String hashed;
            if (user.senha == 'servidor' || user.senha == 'importado') {
              hashed = PasswordService.generateServerPlaceholder();
            } else {
              hashed = PasswordService.hashPassword(user.senha);
            }
            await (update(usuarios)..where((t) => t.uuid.equals(user.uuid)))
                .write(UsuariosCompanion(senha: Value(hashed)));
          }
        }
      } catch (e) {
        print('[DB] Password migration failed: $e');
      }
    });
  }

  /// Migra dados existentes: tenta extrair propriedade do campo propUt.
  /// Se propUt contém " - " (ex: "Fazenda São João - UT 01"), separa.
  Future<void> _migrarPropriedadeDeProput() async {
    await transaction(() async {
      final todasParcelas = await (select(parcelas)).get();
      for (final p in todasParcelas) {
        if (p.propriedade.isEmpty && p.propUt.contains(' - ')) {
          final parts = p.propUt.split(' - ');
          final prop = parts.first.trim();
          final ut = parts.sublist(1).join(' - ').trim();
          await (update(parcelas)..where((t) => t.uuid.equals(p.uuid)))
              .write(ParcelasCompanion(
            propriedade: Value(prop),
            propUt: Value(ut.isEmpty ? p.propUt : ut),
          ));
        }
      }
    });
  }

  /// Garante que existe pelo menos 1 admin no sistema.
  /// Se não houver nenhum, marca o primeiro usuário como admin.
  /// NÃO injeta credenciais hardcoded.
  Future<void> _garantirAdminSeNecessario() async {
    final admins = await (select(usuarios)
          ..where((t) => t.isAdmin.equals(true) & t.ativo.equals(true)))
        .get();
    if (admins.isNotEmpty) return; // Já existe admin

    // Se não há admin, e há usuários, o primeiro cadastrado vira admin
    final todosUsers = await (select(usuarios)
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();
    if (todosUsers.isNotEmpty) {
      await (update(usuarios)
            ..where((t) => t.uuid.equals(todosUsers.first.uuid)))
          .write(const UsuariosCompanion(isAdmin: Value(true)));
    }
    // Se não há nenhum usuário, o primeiro a se cadastrar vira admin
    // (tratado na lógica de registro)
  }

  // ─── Catálogo estático de parcelas (1 parcela por UT, 72 UTs únicas) ───
  // Usuários adicionam mais parcelas pelo app conforme necessário.
  static const String _catalogoCsv = '''DIMI0020;UT01;0.0;1
DIMI0020;UT05;0.0;1
DIMI0021;UT03;0.0;1
GHGH0058;UT06;0.0;1
GHGH0059;UT03;0.0;1
GHGH0064;UT01;0.0;1
GHGH0070;UT05;0.0;1
GHGH0070;UT06;0.0;1
GHGH0084;UT04;0.0;1
GHGH0107;UT01;0.0;1
GHGH0110;UT01;0.0;1
GHGH0111;UT02;0.0;1
GHGH0112;UT01;0.0;1
GHGH0115;UT01;0.0;1
GHGH0128;UT01;0.0;1
GHGH0147;UT01;0.0;1
GHGH0147;UT02;0.0;1
GHGH0150;UT01;0.0;1
GHGH0152;UT01;0.0;1
GHGH0154;UT01;0.0;1
GHGH0170;UT01;0.0;1
GHGH0180;UT02;0.0;1
GHGH0180;UT03;0.0;1
GHGH0185;UT02;0.0;1
GHGH0185;UT03;0.0;1
GHGH0185;UT04;0.0;1
GHGH0186;UT01;0.0;1
GHGH0190;UT01;0.0;1
GHGH0194;UT02;0.0;1
GHGH0194;UT03;0.0;1
GHGH0194;UT08;0.0;1
GHGH0194;UT10;0.0;1
GHGH0194;UT11;0.0;1
GHGH0195;UT01;0.0;1
GHGH0195;UT02;0.0;1
GHGH0195;UT03;0.0;1
GHGH0195;UT04;0.0;1
GHGH0195;UT05;0.0;1
GHGH0195;UT06;0.0;1
GHGH0201;UT01;0.0;1
GHGH0201;UT02;0.0;1
GHGH0201;UT03;0.0;1
GHGH0206;UT02;0.0;1
GHGH0206;UT03;0.0;1
GHGH0206;UT04;0.0;1
SESE0007;UT08;0.0;1
SESE0012;UT01;0.0;1
SESE0012;UT02;0.0;1
SESE0013;UT01;0.0;1
SESE0014;UT01;0.0;1
SESE0019;UT02;0.0;1
SESE0022;UT01;0.0;1
SESE0022;UT02;0.0;1
SESE0026;UT01;0.0;1
SESE0027;UT01;0.0;1
SESE0027;UT02;0.0;1
SESE0027;UT03;0.0;1
SESE0027;UT04;0.0;1
SESE0027;UT05;0.0;1
VGVG0063;UT03;0.0;1
VGVG0063;UT04;0.0;1
VGVG0063;UT05;0.0;1
VGVG0063;UT06;0.0;1
VGVG0064;UT01;0.0;1
VGVG0068;UT02;0.0;1
VGVG0068;UT03;0.0;1
VGVG0068;UT04;0.0;1
VGVG0068;UT05;0.0;1
VGVG0069;UT01;0.0;1
VGVG0069;UT02;0.0;1
VGVG0069;UT03;0.0;1
VGVG0069;UT04;0.0;1''';

  /// Popula o banco com o catálogo estático: 1 parcela por UT.
  /// Idempotente: só roda se não existir nenhuma parcela com UUID 'seed-'.
  /// NÃO apaga parcelas vindas do servidor (pb-); dados do servidor e seed coexistem.
  Future<void> _seedCatalogoEstatico() async {
    await transaction(() async {
      final probe = await (select(parcelas)
            ..where((t) => t.uuid.like('seed-%'))
            ..limit(1))
          .get();
      if (probe.isNotEmpty) return;

      final now = DateTime.now();
      for (final line in _catalogoCsv.split('\n')) {
        if (line.trim().isEmpty) continue;
        final parts = line.split(';');
        if (parts.length < 4) continue;
        final prop = parts[0].trim();
        final ut = parts[1].trim();
        final uuid = 'seed-$prop-$ut-1';
        await into(parcelas).insert(ParcelasCompanion.insert(
          uuid: uuid,
          propriedade: Value(prop),
          propUt: ut,
          idParcela: 1,
          userId: '',
          synced: const Value(true),
          prontaParaSync: const Value(true),
          createdAt: Value(now),
          updatedAt: Value(now),
        ));
      }
    });
  }

  /// Remove parcelas/plantas/fotos de usuários que não existem mais
  Future<void> _limparDadosOrfaos() async {
    final todosUsuarios = await (select(usuarios)).get();
    final uuidsValidos = todosUsuarios.map((u) => u.uuid).toSet();

    final todasParcelas = await (select(parcelas)).get();
    final orphanPaths = <String>[];
    for (final parcela in todasParcelas) {
      if (!uuidsValidos.contains(parcela.userId)) {
        final fotos = await getFotosByParcela(parcela.uuid);
        orphanPaths.addAll(fotos.map((f) => f.filePath));
        final plantas = await getPlantasByParcela(parcela.uuid);
        for (final planta in plantas) {
          if (planta.fotoEspeciePath != null)
            orphanPaths.add(planta.fotoEspeciePath!);
        }
      }
    }

    await transaction(() async {
      for (final parcela in todasParcelas) {
        if (!uuidsValidos.contains(parcela.userId)) {
          await deleteAllPlantasByParcela(parcela.uuid);
          await deleteAllFotosByParcela(parcela.uuid);
          await deleteParcela(parcela.uuid);
        }
      }
    });

    await ImageService.deletePhotos(orphanPaths);
  }

  /// Apaga um usuário e TODOS os seus dados (parcelas, plantas, fotos)
  Future<void> deleteUsuarioComDados(String uuid) async {
    final parcelasUser =
        await (select(parcelas)..where((t) => t.userId.equals(uuid))).get();
    final photoPaths = <String>[];
    for (final parcela in parcelasUser) {
      final fotos = await (select(fotosParcela)
            ..where((t) => t.parcelaUuid.equals(parcela.uuid)))
          .get();
      photoPaths.addAll(fotos.map((f) => f.filePath));
      final plantasList = await (select(plantas)
            ..where((t) => t.parcelaUuid.equals(parcela.uuid)))
          .get();
      for (final planta in plantasList) {
        if (planta.fotoEspeciePath != null)
          photoPaths.add(planta.fotoEspeciePath!);
      }
    }

  await ImageService.deletePhotos(photoPaths);
  await transaction(() async {
    for (final parcela in parcelasUser) {
      await deleteAllPlantasByParcela(parcela.uuid);
      await deleteAllFotosByParcela(parcela.uuid);
      await deleteParcela(parcela.uuid);
    }
    await deleteUsuario(uuid);
  });
  }

  Future<void> deleteAllSyncedParcelas() async {
    final synced = await (select(parcelas)
          ..where((t) => t.synced.equals(true) & t.deletedAt.isNull()))
        .get();
    final photoPaths = <String>[];
    for (final p in synced) {
      final fotos = await getFotosByParcela(p.uuid);
      photoPaths.addAll(fotos.map((f) => f.filePath));
    }
    await transaction(() async {
      for (final p in synced) {
        await (delete(plantas)..where((t) => t.parcelaUuid.equals(p.uuid)))
            .go();
        await (delete(fotosParcela)..where((t) => t.parcelaUuid.equals(p.uuid)))
            .go();
        await (delete(parcelas)..where((t) => t.uuid.equals(p.uuid))).go();
      }
    });
    await ImageService.deletePhotos(photoPaths);
  }

  Future<void> limparTodosDadosExcetoAdmin() async {
    try {
      await BackupService.exportBackup();
    } catch (_) {}
    final allFotos = await (select(fotosParcela)).get();
    final allPlantas = await (select(plantas)
          ..where((t) => t.fotoEspeciePath.isNotNull()))
        .get();
    final photoPaths = <String>[
      ...allFotos.map((f) => f.filePath),
      ...allPlantas.map((p) => p.fotoEspeciePath!),
    ];
    
    // Delete photo files directly
    for (final path in photoPaths) {
      final file = io.File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
    
    // Delete photos directory
    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = io.Directory(p.join(appDir.path, 'fotos'));
    if (await photosDir.exists()) {
      await photosDir.delete(recursive: true);
    }

    await transaction(() async {
      await delete(fotosParcela).go();
      await delete(plantas).go();
      await delete(parcelas).go();
      await (delete(usuarios)..where((t) => t.isAdmin.equals(false))).go();
    });
  }

  // ========== USUARIOS ==========

  Future<List<Usuario>> getAllUsuarios() => (select(usuarios)
        ..where((t) => t.ativo.equals(true))
        ..orderBy([(t) => OrderingTerm.asc(t.nome)]))
      .get();

  Future<Usuario?> getUsuarioByEmail(String email) =>
      (select(usuarios)..where((t) => t.email.equals(email))).getSingleOrNull();

  Future<Usuario?> getUsuarioByUuid(String uuid) =>
      (select(usuarios)..where((t) => t.uuid.equals(uuid))).getSingleOrNull();

  Future<Usuario?> autenticarUsuario(String email, String senha) async {
    final user = await (select(usuarios)
          ..where((t) => t.email.equals(email) & t.ativo.equals(true)))
        .getSingleOrNull();
    if (user == null) return null;
    if (PasswordService.isServerPlaceholder(user.senha)) return null;
    if (PasswordService.verifyPassword(senha, user.senha)) {
      return user;
    }
    return null;
  }

  Future<int> insertUsuario(UsuariosCompanion usuario) {
    // Hash a senha se está em plaintext
    if (usuario.senha.present &&
        !PasswordService.isHashed(usuario.senha.value)) {
      final hashed = PasswordService.hashPassword(usuario.senha.value);
      usuario = usuario.copyWith(senha: Value(hashed));
    }
    return into(usuarios).insert(usuario);
  }

  /// Insere usuário SEM hashear a senha (para importações do servidor onde
  /// a senha é um placeholder como 'servidor' ou 'importado').
  Future<int> insertUsuarioRaw(UsuariosCompanion usuario) =>
      into(usuarios).insert(usuario);

  Future<int> updateUsuario(UsuariosCompanion usuario, String uuid) =>
      (update(usuarios)..where((t) => t.uuid.equals(uuid))).write(usuario);

  /// Atualiza o UUID de um usuário e cascata para todas as parcelas referenciadas.
  /// Usado para reconciliar UUID local com o ID do PocketBase.
  Future<void> remapUsuarioUuid(String oldUuid, String newUuid) async {
    if (oldUuid == newUuid) return;
    await transaction(() async {
      await (update(parcelas)..where((t) => t.userId.equals(oldUuid)))
          .write(ParcelasCompanion(userId: Value(newUuid)));
      await (update(parcelas)..where((t) => t.createdBy.equals(oldUuid)))
          .write(ParcelasCompanion(createdBy: Value(newUuid)));
      await (update(usuarios)..where((t) => t.uuid.equals(oldUuid)))
          .write(UsuariosCompanion(uuid: Value(newUuid)));
    });
  }

  /// Atualiza o UUID de uma parcela e cascata para plantas e fotos.
  /// Usado para mapear UUID local → PocketBase record ID após push.
  ///
  /// BUG CORRIGIDO (regressão provada em test/remap_uuid_fk_test.dart): com
  /// `PRAGMA foreign_keys = ON` (ver beforeOpen), o SQLite valida a chave
  /// estrangeira a cada statement. Como `plantas.parcela_uuid` referencia
  /// `parcelas.uuid`, NENHUMA ordem de updates passa:
  ///   - filhos primeiro → o pai ainda não tem o UUID novo (recusa);
  ///   - pai primeiro → os filhos ficam órfãos (recusa).
  /// O sintoma em produção era silencioso: a parcela era marcada como
  /// sincronizada mas mantinha o UUID local, e o sync seguinte criava um
  /// registo DUPLICADO no servidor.
  ///
  /// `PRAGMA defer_foreign_keys = ON` adia a verificação para o COMMIT, e
  /// dentro da transacção todos os apontadores ficam consistentes antes dele.
  /// (O pragma `foreign_keys = OFF` NÃO serve: é no-op dentro de transacção.)
  Future<void> remapParcelaUuid(String oldUuid, String newUuid) async {
    if (oldUuid == newUuid) return;
    await transaction(() async {
      // Adia a checagem de FK até ao commit desta transacção.
      await customStatement('PRAGMA defer_foreign_keys = ON');

      await (update(plantas)..where((t) => t.parcelaUuid.equals(oldUuid)))
          .write(PlantasCompanion(parcelaUuid: Value(newUuid)));
      await (update(fotosParcela)..where((t) => t.parcelaUuid.equals(oldUuid)))
          .write(FotosParcelaCompanion(parcelaUuid: Value(newUuid)));
      // >>> t9 patch: inicio — cascade MRV (RS-02)
      // Linhas MRV apontam para parcelas.uuid por texto; sem este cascade o
      // remap (sync_service _syncParcela) as deixaria orfas de identidade.
      await (update(individuos)..where((t) => t.parcelaUuid.equals(oldUuid)))
          .write(IndividuosCompanion(parcelaUuid: Value(newUuid)));
      await (update(amostrasParcela)..where((t) => t.parcelaUuid.equals(oldUuid)))
          .write(AmostrasParcelaCompanion(parcelaUuid: Value(newUuid)));
      // ativos_brutos: so os de escopo parcela (vinculo polimorfico)
      await (update(ativosBrutos)
            ..where((t) =>
                t.entidadeTipo.equals('parcela') &
                t.entidadeUuid.equals(oldUuid)))
          .write(AtivosBrutosCompanion(entidadeUuid: Value(newUuid)));
      // <<< t9 patch: fim
      // Pai por último: ao commit, filhos e pai já concordam no UUID novo.
      await (update(parcelas)..where((t) => t.uuid.equals(oldUuid)))
          .write(ParcelasCompanion(uuid: Value(newUuid)));
    });
  }

  /// Verifica se já existe parcela com mesmos (propUt, idParcela, userId).
  Future<Parcela?> findParcelaDuplicada(
          String propUt, int idParcela, String userId) =>
      (select(parcelas)
            ..where((t) =>
                t.propUt.equals(propUt) &
                t.idParcela.equals(idParcela) &
                t.userId.equals(userId) &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  /// (Q3 item 6) Parcela local SOFT-DELETADA com a mesma chave natural
  /// (propriedade, propUt, idParcela). Usado no pull para NÃO ressuscitar:
  /// se existir, o delete é propagado ao servidor em vez de reinserir.
  Future<Parcela?> findParcelaDeletadaPorChave(
          String propriedade, String propUt, int idParcela) =>
      (select(parcelas)
            ..where((t) =>
                t.propriedade.equals(propriedade) &
                t.propUt.equals(propUt) &
                t.idParcela.equals(idParcela) &
                t.deletedAt.isNotNull()))
          .getSingleOrNull();

  /// Parcela disponível (userId vazio) com mesmo (propriedade, propUt, idParcela).
  /// Evita duplicação ao criar nova parcela após limpar.
  Future<Parcela?> findParcelaDisponivel(
          String propriedade, String propUt, int idParcela) =>
      (select(parcelas)
            ..where((t) =>
                t.propriedade.equals(propriedade) &
                t.propUt.equals(propUt) &
                t.idParcela.equals(idParcela) &
                t.userId.equals('') &
                t.deletedAt.isNull()))
          .getSingleOrNull();

  /// Verifica se já existe outra parcela (excluindo [excludeUuid]) com mesmo (propriedade, propUt, idParcela).
  /// Usado ao renomear para evitar duplicados.
  Future<Parcela?> findOutraParcelaComMesmoId({
    required String propriedade,
    required String propUt,
    required int idParcela,
    required String excludeUuid,
  }) async {
    final list = await (select(parcelas)
          ..where((t) =>
              t.propriedade.equals(propriedade) &
              t.propUt.equals(propUt) &
              t.idParcela.equals(idParcela) &
              t.deletedAt.isNull()))
        .get();
    for (final p in list) {
      if (p.uuid != excludeUuid) return p;
    }
    return null;
  }

  Future<int> deleteUsuario(String uuid) =>
      (delete(usuarios)..where((t) => t.uuid.equals(uuid))).go();

  // ========== PARCELAS ==========

  Future<List<Parcela>> getAllParcelas({String? userId, bool isAdmin = false}) {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return query.get();
  }

  /// Busca parcelas com filtros opcionais: userId, propriedade, talhão e intervalo de datas.
  Future<List<Parcela>> searchParcelas({
    String? userId,
    bool isAdmin = false,
    String? propriedade,
    String? propUt,
    DateTime? dataInicio,
    DateTime? dataFim,
  }) {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    if (propriedade != null && propriedade.isNotEmpty) {
      query.where((t) => t.propriedade.equals(propriedade));
    }
    if (propUt != null && propUt.isNotEmpty) {
      query.where((t) => t.propUt.equals(propUt));
    }
    if (dataInicio != null) {
      query.where((t) => t.createdAt.isBiggerOrEqualValue(dataInicio));
    }
    if (dataFim != null) {
      final nextDay = DateTime(dataFim.year, dataFim.month, dataFim.day + 1);
      query.where((t) => t.createdAt.isSmallerThanValue(nextDay));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return query.get();
  }

  /// Retorna lista de propriedades únicas.
  /// Se não admin: só parcelas que o user criou (createdBy), que são seed (createdBy=''), ou que está trabalhando (userId).
  Future<List<String>> getAllPropriedades(
      {String? userId, bool isAdmin = false}) async {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    final rows = await query.get();
    final Set<String> unicos = {};
    for (final p in rows) {
      if (p.propriedade.isNotEmpty) unicos.add(p.propriedade);
    }
    final list = unicos.toList()..sort();
    return list;
  }

  /// Retorna lista de talhões/UTs únicos (propUt), opcionalmente filtrado por propriedade.
  Future<List<String>> getAllTalhoes(
      {String? userId, bool isAdmin = false, String? propriedade}) async {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    if (propriedade != null && propriedade.isNotEmpty) {
      query.where((t) => t.propriedade.equals(propriedade));
    }
    final rows = await query.get();
    final Set<String> unicos = {};
    for (final p in rows) {
      if (p.propUt.isNotEmpty) unicos.add(p.propUt);
    }
    final list = unicos.toList()..sort();
    return list;
  }

  /// Retorna parcelas filtradas por propriedade e/ou talhão.
  Future<List<Parcela>> getParcelasByHierarchy({
    String? userId,
    bool isAdmin = false,
    String? propriedade,
    String? propUt,
    int limit = 500,
    int offset = 0,
  }) {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    if (propriedade != null && propriedade.isNotEmpty) {
      query.where((t) => t.propriedade.equals(propriedade));
    }
    if (propUt != null && propUt.isNotEmpty) {
      query.where((t) => t.propUt.equals(propUt));
    }
    query.orderBy([(t) => OrderingTerm.asc(t.idParcela)]);
    query.limit(limit, offset: offset);
    return query.get();
  }

  /// Retorna a última parcela criada (para sugerir a próxima).
  Future<Parcela?> getLastParcela(
      {String? userId,
      bool isAdmin = false,
      String? propriedade,
      String? propUt}) async {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    if (propriedade != null)
      query.where((t) => t.propriedade.equals(propriedade));
    if (propUt != null) query.where((t) => t.propUt.equals(propUt));
    query.orderBy([(t) => OrderingTerm.desc(t.idParcela)]);
    query.limit(1);
    return query.getSingleOrNull();
  }

  /// Parcelas a enviar no push: apenas as marcadas como concluídas (prontaParaSync=true).
  Future<List<Parcela>> getParcelasNaoSincronizadas({String? userId}) {
    final query = select(parcelas)
      ..where((t) =>
          (t.synced.equals(false) | t.parcialmenteSincronizada.equals(true)) &
          t.deletedAt.isNull() &
          t.prontaParaSync.equals(true));
    if (userId != null) {
      query.where((t) => t.userId.equals(userId));
    }
    return query.get();
  }

  /// Minhas parcelas incompletas (rascunho): não prontas para sync, para retomar depois.
  Future<List<Parcela>> getParcelasIncompletas(String userId) {
    return (select(parcelas)
          ..where((t) =>
              t.userId.equals(userId) &
              t.synced.equals(false) &
              t.prontaParaSync.equals(false) &
              t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .get();
  }

  Future<Parcela?> getParcelaByUuid(String uuid,
          {bool includeDeleted = false}) =>
      (select(parcelas)
            ..where((t) =>
                t.uuid.equals(uuid) &
                (includeDeleted ? const Constant(true) : t.deletedAt.isNull())))
          .getSingleOrNull();

  Future<int> insertParcela(ParcelasCompanion parcela) =>
      into(parcelas).insert(parcela);

  /// Garante que a parcela existe na BD antes de uma linha que a referencia
  /// (plantas, fotos, observações) ser inserida.
  ///
  /// A tabela `plantas` tem FK `parcela_uuid -> parcelas.uuid`. Numa parcela
  /// NOVA, o wizard atribui o uuid no `_initAsync` mas só grava a linha em
  /// `parcelas` no passo final ("Concluir"). Como a Etapa 3 (Plantas) insere
  /// as plantas ANTES disso, o insert rebentava com
  /// `SqliteException(787): FOREIGN KEY constraint failed` — impossibilitando
  /// criar uma parcela nova com qualquer planta.
  ///
  /// Aqui a linha é criada como "rascunho" (ainda sem o dono e sem
  /// `prontaParaSync`), para que as plantas gravem. O `_writeParcela` final
  /// completa a mesma linha com todos os campos — é um UPDATE, não um INSERT
  /// duplicado, porque o uuid é o mesmo.
  Future<void> ensureParcelaExists(String uuid) async {
    final existente = await getParcelaByUuid(uuid, includeDeleted: true);
    if (existente != null) return;
    await into(parcelas).insert(ParcelasCompanion(
      uuid: Value(uuid),
      propriedade: const Value(''),
      propUt: const Value(''),
      idParcela: const Value(0),
      userId: const Value(''),
      synced: const Value(false),
      prontaParaSync: const Value(false),
      updatedAt: Value(DateTime.now()),
    ));
  }

  Future<int> updateParcela(ParcelasCompanion parcela, String uuid) =>
      (update(parcelas)..where((t) => t.uuid.equals(uuid))).write(parcela);

  Future<int> deleteParcela(String uuid) =>
      (delete(parcelas)..where((t) => t.uuid.equals(uuid))).go();

  Future<void> marcarParcelaSynced(String uuid) =>
      (update(parcelas)..where((t) => t.uuid.equals(uuid)))
          .write(const ParcelasCompanion(
              synced: Value(true), parcialmenteSincronizada: Value(false)));

  Future<void> marcarParcelaParcialmenteSincronizada(String uuid) =>
      (update(parcelas)..where((t) => t.uuid.equals(uuid)))
          .write(const ParcelasCompanion(parcialmenteSincronizada: Value(true)));

  Stream<List<Parcela>> watchAllParcelas(
      {String? userId, bool isAdmin = false}) {
    final query = select(parcelas)..where((t) => t.deletedAt.isNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    return query.watch();
  }

  /// Conta parcelas minhas concluídas mas ainda não sincronizadas (badge pendente).
  Future<int> countParcelasNaoSincronizadas({String? userId}) async {
    final count = parcelas.id.count();
    final query = selectOnly(parcelas)
      ..addColumns([count])
      ..where(parcelas.synced.equals(false) |
          parcelas.parcialmenteSincronizada.equals(true))
      ..where(parcelas.deletedAt.isNull())
      ..where(parcelas.prontaParaSync.equals(true));
    if (userId != null) {
      query.where(parcelas.userId.equals(userId));
    }
    final result = await query.getSingle();
    return result.read(count) ?? 0;
  }

  // ========== PLANTAS ==========

  Future<List<Planta>> getPlantasByParcela(String parcelaUuid) =>
      (select(plantas)
            ..where(
                (t) => t.parcelaUuid.equals(parcelaUuid) & t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .get();

  Future<int> insertPlanta(PlantasCompanion planta) =>
      into(plantas).insert(planta);

  Future<int> updatePlanta(PlantasCompanion planta, String uuid) =>
      (update(plantas)..where((t) => t.uuid.equals(uuid)))
          .write(planta.copyWith(updatedAt: Value(DateTime.now())));

  Future<int> deletePlanta(String uuid) =>
      (delete(plantas)..where((t) => t.uuid.equals(uuid))).go();

  Future<int> deleteAllPlantasByParcela(String parcelaUuid) =>
      (delete(plantas)..where((t) => t.parcelaUuid.equals(parcelaUuid))).go();

  Future<Planta?> getPlantaByUuid(String uuid) =>
      (select(plantas)..where((t) => t.uuid.equals(uuid) & t.deletedAt.isNull()))
          .getSingleOrNull();

  Future<void> marcarPlantaSynced(String uuid) =>
      (update(plantas)..where((t) => t.uuid.equals(uuid)))
          .write(PlantasCompanion(
              synced: Value(true), updatedAt: Value(DateTime.now())));

  Stream<List<Planta>> watchPlantasByParcela(String parcelaUuid) =>
      (select(plantas)
            ..where(
                (t) => t.parcelaUuid.equals(parcelaUuid) & t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .watch();

  // ========== FOTOS PARCELA ==========

  Future<List<FotosParcelaData>> getFotosByParcela(String parcelaUuid) =>
      (select(fotosParcela)
            ..where((t) =>
                t.parcelaUuid.equals(parcelaUuid) & t.deletedAt.isNull()))
          .get();

  // >>> t9 S1: inicio — leitura das marcacoes do Q2 (43a165e)
  /// Plantas cuja foto de espécie tem arquivo ausente no disco.
  /// A LINHA permanece (evidência do caminho original); esta query é o que
  /// torna a marcação visível. Antes não havia nenhum leitor de fotoAusente.
  Future<List<Planta>> getPlantasComFotoAusente() =>
      (select(plantas)
            ..where((t) => t.fotoAusente.equals(true) & t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .get();

  /// Fotos de parcela cujo arquivo não está mais no disco.
  Future<List<FotosParcelaData>> getFotosComArquivoAusente() =>
      (select(fotosParcela)
            ..where((t) =>
                t.arquivoAusente.equals(true) & t.deletedAt.isNull())
            ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
          .get();

  /// Contagem para badge/contador — não carrega as linhas.
  Future<int> countFotosComArquivoAusente() async {
    final c = fotosParcela.arquivoAusente.count();
    final q = selectOnly(fotosParcela)
      ..addColumns([c])
      ..where(fotosParcela.arquivoAusente.equals(true) &
          fotosParcela.deletedAt.isNull());
    final r = await q.getSingle();
    return r.read(c) ?? 0;
  }
  // <<< t9 S1: fim

  Stream<List<FotosParcelaData>> watchFotosByParcela(String parcelaUuid) =>
      (select(fotosParcela)
            ..where((t) =>
                t.parcelaUuid.equals(parcelaUuid) & t.deletedAt.isNull()))
          .watch();

  /// v28 MRV: atualiza campos de rastreabilidade de uma foto vindos do
  /// servidor (fotos_meta), sem tocar em hash/arquivo.
  Future<void> updateFotoParcelaCampos(
    String fotoUuid, {
    double? latitude,
    double? longitude,
    String? autorUuid,
  }) async {
    await (update(fotosParcela)..where((t) => t.uuid.equals(fotoUuid))).write(
      FotosParcelaCompanion(
        latitude: latitude != null ? Value(latitude) : const Value.absent(),
        longitude: longitude != null ? Value(longitude) : const Value.absent(),
        autorUuid: autorUuid != null ? Value(autorUuid) : const Value.absent(),
      ),
    );
  }

  /// (A-01, 2026-11-23) Garante que existe uma LINHA em `fotosParcela` para
  /// a foto `fotoUuid` da parcela `parcelaUuid`.
  ///
  /// Dono: o pull. Antes, o pull só fazia UPDATE das fotos que já existissem
  /// localmente (`updateFotoParcelaCampos`) — numa BD nova as fotos do
  /// servidor nunca eram materializadas e o roundtrip push→pull→push perdia
  /// as fotos (enviava `fotos_meta: []`).
  ///
  /// Idempotente: se a linha já existe, devolve false e não toca nela.
  /// Se não existe, insere e regista a foto no catálogo de evidência
  /// (`ativos_brutos`), para que o hash, a viagem e a auditoria funcionem.
  Future<bool> garantirFotoParcela({
    required String fotoUuid,
    required String parcelaUuid,
    required String filePath,
    double? latitude,
    double? longitude,
    String? autorUuid,
    DateTime? capturedAt,
    String? sha256Servidor,
  }) async {
    final existente = await (select(fotosParcela)
          ..where((t) => t.uuid.equals(fotoUuid)))
        .getSingleOrNull();
    if (existente != null) return false;

    await into(fotosParcela).insert(FotosParcelaCompanion.insert(
      uuid: fotoUuid,
      parcelaUuid: parcelaUuid,
      filePath: filePath,
      latitude: latitude == null ? const Value.absent() : Value(latitude),
      longitude: longitude == null ? const Value.absent() : Value(longitude),
      autorUuid: autorUuid == null ? const Value.absent() : Value(autorUuid),
      // a foto veio do servidor: já está lá, não está "capturado" localmente.
      arquivoEstado: const Value('enviado_verificado'),
      enviadoVerificadoEm: Value(DateTime.now()),
      createdAt: capturedAt == null
          ? const Value.absent()
          : Value(capturedAt),
    ));
    // a foto entra no catálogo de evidência com o MESMO caminho/hash do
    // servidor — é o que permite ao guard RC-04 do push revalidar.
    await registrarFotoCatalogo(
      objetoUuid: fotoUuid,
      entidadeTipo: 'parcela',
      entidadeUuid: parcelaUuid,
      caminhoOriginal: filePath,
      capturadoEm: capturedAt ?? DateTime.now(),
    );
    // A-04 (2026-11-24): se o servidor anunciou o hash, grava-o no catálogo
    // — sem isto o re-push mandaria `sha256: null` no fotos_meta.
    if (sha256Servidor != null && sha256Servidor.isNotEmpty) {
      await registrarHashDoAtivo(
        ativoUuid: 'legado-ativo-$fotoUuid',
        sha256: sha256Servidor,
        bytes: 0,
        papel: 'bruto',
      );
    }
    return true;
  }

  Future<int> insertFotoParcela(FotosParcelaCompanion foto) async {
    final id = await into(fotosParcela).insert(foto);
    // >>> t9 S2 (H4): foto nova nasce no catálogo de evidência
    final uuid = foto.uuid.value;
    final path = foto.filePath.value;
    if (uuid != null && path != null) {
      await registrarFotoCatalogo(
        objetoUuid: uuid,
        entidadeTipo: 'parcela',
        entidadeUuid: foto.parcelaUuid.value ?? '',
        caminhoOriginal: path,
        // createdAt tem DEFAULT (currentDateAndTime): no companion pode estar
        // ausente e .value lançaria — agora() é o mesmo instante do default.
        capturadoEm: DateTime.now(),
      );
    }
    return id;
  }

  /// (Q3 motor Fase 2) Guarda a ponte local→servidor da planta após o upsert.
  Future<int> atualizarServerPlantaId(String uuid, String serverId) =>
      (update(plantas)..where((t) => t.uuid.equals(uuid)))
          .write(PlantasCompanion(serverPlantaId: Value(serverId)));

  // >>> t16 D-1: inicio — máquina de estados do arquivo local
  /// (D-1 H3) Marca fotos/plantas como ENVIADO_VERIFICADO — o sync MARCA,
  /// não apaga. Idempotente: quem já está marcado não volta atrás.
  Future<void> marcarFotosEnviadasVerificadas(String parcelaUuid) async {
    final agora = DateTime.now();
    await (update(fotosParcela)
          ..where((t) =>
              t.parcelaUuid.equals(parcelaUuid) &
              t.arquivoEstado.equals('capturado')))
        .write(FotosParcelaCompanion(
      arquivoEstado: const Value('enviado_verificado'),
      enviadoVerificadoEm: Value(agora),
    ));
    await (update(plantas)
          ..where((t) =>
              t.parcelaUuid.equals(parcelaUuid) &
              t.arquivoEstado.equals('capturado')))
        .write(PlantasCompanion(
      arquivoEstado: const Value('enviado_verificado'),
      enviadoVerificadoEm: Value(agora),
    ));
  }

  /// RC-04 pós-upload: o sync confere o hash ANTES de enviar
  /// (sync_service recheck); depois do sucesso marca `sha256_verificado=true`
  /// nos ativos da parcela (fotos da parcela + fotos das plantas dela).
  /// Idempotente.
  Future<void> marcarAtivosVerificadosDaParcela(String parcelaUuid) async {
    final plantasUuids = await (select(plantas)
          ..where((t) => t.parcelaUuid.equals(parcelaUuid)))
        .map((p) => p.uuid)
        .get();
    await (update(ativosBrutos)
          ..where((t) =>
              t.sha256.isNotNull() &
              ((t.entidadeTipo.equals('parcela') &
                      t.entidadeUuid.equals(parcelaUuid)) |
                  (t.entidadeTipo.equals('planta') &
                      t.entidadeUuid.isIn(plantasUuids)) |
                  (t.entidadeTipo.equals('foto') &
                      t.entidadeUuid.equals(parcelaUuid)))))
        .write(const AtivosBrutosCompanion(
      sha256Verificado: Value(true),
      status: Value('presente'),
    ));
  }

  /// (D-1 H4) Estado do arquivo local de uma foto (para o guard da UI).
  Future<String?> estadoArquivoFoto(String fotoUuid) async {
    final f = await (select(fotosParcela)
          ..where((t) => t.uuid.equals(fotoUuid)))
        .getSingleOrNull();
    return f?.arquivoEstado;
  }
  // <<< t16 D-1: fim

  // >>> t14 S3: inicio — catálogo de evidência (hash)
  /// UUID local para incidentes (mesmo formato das demais tabelas).
  String _novoUuid() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(16) +
      '-local';

  /// (S3 H5) Grava hash+bytes no catálogo. NUNCA sobrescreve sha256
  /// existente: divergência abre incidente, o valor original permanece
  /// como evidência (contrato do patch-s3-hash).
  Future<void> registrarHashDoAtivo({
    required String ativoUuid,
    required String sha256,
    int? bytes,
    String? mime,
    String papel = 'derivado',
  }) async {
    final existente = await (select(ativosBrutos)
          ..where((t) => t.uuid.equals(ativoUuid)))
        .getSingleOrNull();
    if (existente == null) return; // sem linha não inventa

    if (existente.sha256 != null && existente.sha256 != sha256) {
      // divergência → incidente BLOQUEADOR de crédito (RG-06; nunca overwrite)
      await into(incidentes).insert(IncidentesCompanion.insert(
        uuid: _novoUuid(),
        tipo: 'hash_divergente',
        entidadeTipo: const Value('ativo'),
        entidadeUuid: Value(ativoUuid),
        severidade: 'bloqueadora',
        bloqueiaUsoParaCredito: const Value(true),
        descricao: Value(
            'hash divergente: catalogo=${existente.sha256} novo=$sha256'),
      ));
      return;
    }

    await (update(ativosBrutos)..where((t) => t.uuid.equals(ativoUuid)))
        .write(AtivosBrutosCompanion(
      sha256: Value(sha256),
      bytes: Value(bytes),
      mime: Value(mime),
      papel: Value(papel),
      status: const Value('presente'),
      updatedAt: Value(DateTime.now()),
    ));
  }

  /// (S3 H4) hash do ativo de uma foto, para recheck no upload.
  ///
  /// >>> BUG (achado na auditoria de fotos, 2026-11-12) — a leitura nunca
  /// encontrava a hash.
  ///
  /// A implementação anterior filtrava por
  ///   `entidadeUuid = fotoUuid  AND  papel = 'derivado'`
  /// mas a linha VIVA em `ativos_brutos` é criada por `registrarFotoCatalogo`
  /// (database.dart:2176-2191) com:
  ///   uuid         = 'legado-ativo-<fotoUuid>'
  ///   entidadeUuid = <parcelaUuid>     (a PARCELA, não a foto)
  ///   papel        = 'bruto'           (default da tabela, mrv_tables.dart:313)
  ///
  /// Resultado: o filtro nunca casava, `hashDoAtivoDaFoto` devolvia SEMPRE
  /// null e o guard de integridade no upload (sync_service.dart) ficava
  /// permanentemente desligado — a promessa "cada foto recebe SHA-256" não se
  /// cumpria no push.
  ///
  /// Dono: `ativos_brutos` é a fonte. A leitura segue o `uuid` do ACTIVO
  /// (`legado-ativo-<fotoUuid>`), que é a chave real da linha.
  Future<String?> hashDoAtivoDaFoto(String fotoUuid) async {
    // caminho real da linha viva: 'legado-ativo-<fotoUuid>'
    final row = await (select(ativosBrutos)
          ..where((t) => t.uuid.equals('legado-ativo-$fotoUuid'))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
          ..limit(1))
        .getSingleOrNull();
    if (row != null) return row.sha256;

    // compatibilidade: activos registados com outro esquema (derivado por
    // entidade) — mantém o caminho anterior como fallback.
    final legado = await (select(ativosBrutos)
          ..where((t) =>
              t.entidadeUuid.equals(fotoUuid) & t.papel.equals('derivado'))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
          ..limit(1))
        .getSingleOrNull();
    return legado?.sha256;
  }

  /// RG-06: true se existe incidente BLOQUEADOR de crédito ainda aberto que
  /// atinja a entidade (ou global — entidadeUuid null bloqueia tudo).
  Future<bool> haIncidenteBloqueadorAberto(String? entidadeUuid) async {
    final query = selectOnly(incidentes)
      ..addColumns([incidentes.uuid.count()])
      ..where(incidentes.bloqueiaUsoParaCredito.equals(true) &
          incidentes.resolvidoEm.isNull());
    if (entidadeUuid != null) {
      query.where(incidentes.entidadeUuid.equals(entidadeUuid) |
          incidentes.entidadeUuid.isNull());
    }
    final row = await query.getSingle();
    return (row.read(incidentes.uuid.count()) ?? 0) > 0;
  }

  /// RG-06: incidentes abertos (qualquer severidade) ligados à entidade.
  Future<List<Incidente>> incidentesAbertos(String entidadeUuid) async {
    return (select(incidentes)
          ..where((t) =>
              t.entidadeUuid.equals(entidadeUuid) & t.resolvidoEm.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.detectadoEm)]))
        .get();
  }

  /// (S3 H6 / RC-07) Recalcula o hash dos arquivos do catálogo e compara.
  /// Rodar SOB DEMANDA (custa I/O). Divergência nunca sobrescreve —
  /// abre incidente e o valor original permanece.
  Future<({int verificados, int divergentes, int ilegiveis})>
      verificarIntegridadeAtivos() async {
    final ativos = await (select(ativosBrutos)
          ..where((t) => t.caminhoOriginal.isNotNull() & t.sha256.isNotNull()))
        .get();
    int verificados = 0;
    int divergentes = 0;
    int ilegiveis = 0;

    for (final a in ativos) {
      final path = a.caminhoOriginal!;
      final file = io.File(path);
      if (!await file.exists()) {
        ilegiveis++;
        continue;
      }
      final bytes = await file.readAsBytes();
      final hash = sha256.convert(bytes).toString();
      verificados++;
      if (hash != a.sha256) {
        divergentes++;
        await into(incidentes).insert(IncidentesCompanion.insert(
          uuid: _novoUuid(),
          tipo: 'integridade_divergente',
          entidadeTipo: const Value('ativo'),
          entidadeUuid: Value(a.uuid),
          severidade: 'bloqueadora',
          bloqueiaUsoParaCredito: const Value(true),
          descricao: Value(
              'recheck divergente: catalogo=${a.sha256} arquivo=$hash'),
        ));
      }
    }
    return (verificados: verificados, divergentes: divergentes, ilegiveis: ilegiveis);
  }
  // <<< t14 S3: fim

  /// (t14 v26) Grava o id do servidor da parcela dona desta planta.
  /// Só preenche se ainda estiver NULL — nunca sobrescreve (um id errado
  /// ligaria a planta à parcela errada). O guard no WHERE é o que garante:
  /// update sem casa = 0 linhas, sem dano.
  Future<void> registrarParcelaServerId(
      String plantaUuid, String parcelaServerId) async {
    await (update(plantas)
          ..where((t) =>
              t.uuid.equals(plantaUuid) & t.parcelaServerId.isNull()))
        .write(PlantasCompanion(
            parcelaServerId: Value(parcelaServerId)));
  }

  Future<int> deleteFotoParcela(String uuid) =>
      (delete(fotosParcela)..where((t) => t.uuid.equals(uuid))).go();

  Future<int> deleteAllFotosByParcela(String parcelaUuid) =>
      (delete(fotosParcela)..where((t) => t.parcelaUuid.equals(parcelaUuid)))
          .go();

  Future<void> marcarFotoSynced(String uuid) =>
      (update(fotosParcela)..where((t) => t.uuid.equals(uuid)))
          .write(const FotosParcelaCompanion(synced: Value(true)));

  Future<List<FotosParcelaData>> getFotosNaoSincronizadas() =>
      (select(fotosParcela)
            ..where((t) => t.synced.equals(false) & t.deletedAt.isNull()))
          .get();

  // ========== SOFT-DELETE ==========

  /// Soft-deleta uma parcela (marca deletedAt + deletedBy, não remove do DB).
  Future<void> softDeleteParcela(String uuid, {String? deletedBy}) async {
    final now = DateTime.now();
    await transaction(() async {
      await (update(parcelas)..where((t) => t.uuid.equals(uuid)))
          .write(ParcelasCompanion(
        deletedAt: Value(now),
        deletedBy: Value(deletedBy),
      ));
      await (update(plantas)
            ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
          .write(PlantasCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      await (update(fotosParcela)
            ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
          .write(FotosParcelaCompanion(deletedAt: Value(now)));
      await logAudit('soft_delete_parcela',
          entityType: 'parcela',
          entityUuid: uuid,
          userId: deletedBy,
          oldValue: 'ativo',
          newValue: 'deletado');
    });
  }

  /// Restaura uma parcela soft-deletada.
  Future<void> restaurarParcela(String uuid) async {
    final parcela = await getParcelaByUuid(uuid, includeDeleted: true);
    if (parcela == null || parcela.deletedAt == null) return;
    final deletedAtTs = parcela.deletedAt!;
    await transaction(() async {
      await (update(parcelas)..where((t) => t.uuid.equals(uuid)))
          .write(const ParcelasCompanion(
        deletedAt: Value(null),
      ));
      await (update(plantas)
            ..where((t) =>
                t.parcelaUuid.equals(uuid) & t.deletedAt.equals(deletedAtTs)))
          .write(PlantasCompanion(deletedAt: Value(null), updatedAt: Value(DateTime.now())));
      await (update(fotosParcela)
            ..where((t) =>
                t.parcelaUuid.equals(uuid) & t.deletedAt.equals(deletedAtTs)))
          .write(const FotosParcelaCompanion(deletedAt: Value(null)));
      await logAudit('restore_parcela',
          entityType: 'parcela',
          entityUuid: uuid,
          oldValue: 'deletado',
          newValue: 'restaurado');
    });
  }

  /// Lista parcelas soft-deletadas (lixeira).
  Future<List<Parcela>> getParcelasDeletadas(
      {String? userId, bool isAdmin = false}) {
    final query = select(parcelas)..where((t) => t.deletedAt.isNotNull());
    if (!isAdmin && userId != null) {
      query.where((t) =>
          t.createdBy.equals(userId) |
          t.createdBy.equals('') |
          t.userId.equals(userId));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.deletedAt)]);
    return query.get();
  }

  /// RC-06/RC-07 (MRV): purge DESTRÓI evidência. Regras endurecidas:
  /// - sem `confirmarDestruicao: true`, não apaga nada (return 0);
  /// - piso de retenção de 10 anos (retencaoMinimaDias): valores menores
  ///   são corrigidos para o piso — MRV não admite destroying evidence em 30d;
  /// - cada parcela purgada é registrada na trilha encadeada ANTES de apagar.
  static const int retencaoMinimaDias = 3650; // 10 anos

  Future<int> purgarDeletados({
    int diasRetencao = retencaoMinimaDias,
    bool confirmarDestruicao = false,
  }) async {
    if (!confirmarDestruicao) return 0;
    final retencao = diasRetencao < retencaoMinimaDias
        ? retencaoMinimaDias
        : diasRetencao;
    final cutoff = DateTime.now().subtract(Duration(days: retencao));
    final parcelasParaPurgar = await (select(parcelas)
          ..where((t) =>
              t.deletedAt.isNotNull() & t.deletedAt.isSmallerThanValue(cutoff)))
        .get();
    final photoPaths = <String>[];
    for (final p in parcelasParaPurgar) {
      final fotos = await (select(fotosParcela)
            ..where((t) => t.parcelaUuid.equals(p.uuid)))
          .get();
      photoPaths.addAll(fotos.map((f) => f.filePath));
      final plantasRows = await (select(plantas)
            ..where((t) => t.parcelaUuid.equals(p.uuid)))
          .get();
      for (final planta in plantasRows) {
        if (planta.fotoEspeciePath != null)
          photoPaths.add(planta.fotoEspeciePath!);
      }
    }

    // Evidência da destruição vai pra trilha ANTES de apagar (RC-06).
    for (final p in parcelasParaPurgar) {
      await logTrilha(
        acao: 'purge_parcela',
        entidadeTipo: 'parcela',
        entidadeUuid: p.uuid,
        antes: 'soft-deletada em ${p.deletedAt?.toIso8601String()}',
        depois: 'hard-delete por purge (retencao $retencao dias)',
        origem: 'app',
      );
    }

    int count = 0;
    await ImageService.deletePhotos(photoPaths);
    await transaction(() async {
      for (final p in parcelasParaPurgar) {
        await deleteAllPlantasByParcela(p.uuid);
        await deleteAllFotosByParcela(p.uuid);
        await deleteParcela(p.uuid);
        count++;
      }
    });

    return count;
  }

  /// RC-06/RC-07 (MRV): "limpar dados da parcela" vira SOFT-DELETE —
  /// plantas e fotos são marcadas com deletedAt (ficam no DB e na trilha),
  /// nada é hard-deletado. Arquivos de foto não são tocados aqui.
  Future<void> softDeleteDadosParcela(String uuid, {String? by}) async {
    final now = DateTime.now();
    final nPlantas = await (select(plantas)
          ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
        .get()
        .then((l) => l.length);
    final nFotos = await (select(fotosParcela)
          ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
        .get()
        .then((l) => l.length);
    await transaction(() async {
      await (update(plantas)
            ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
          .write(PlantasCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      await (update(fotosParcela)
            ..where((t) => t.parcelaUuid.equals(uuid) & t.deletedAt.isNull()))
          .write(FotosParcelaCompanion(deletedAt: Value(now)));
      await logAudit(
        'parcela_dados_limpos',
        entityType: 'parcela',
        entityUuid: uuid,
        userId: by,
        details:
            'soft-delete: $nPlantas plantas, $nFotos fotos (retencao preservada)',
        oldValue: 'com dados',
        newValue: 'soft-delete',
      );
    });
  }

  // ========== AUDIT LOG ==========

  /// Move as plantas e fotos de uma parcela-rascunho para a parcela real.
  ///
  /// Cenário: o utilizador preenche a Etapa 3 (Plantas) de uma parcela NOVA.
  /// `ensureParcelaExists` cria a linha em `parcelas` como rascunho (sem dono)
  /// para satisfazer a FK `plantas.parcela_uuid`. Se, ao concluir, existir uma
  /// parcela DISPONÍVEL com a mesma propriedade/UT/número, o wizard passa a
  /// trabalhar nessa parcela. As plantas já medidas têm de acompanhar a
  /// mudança — perdê-las seria perda de dados de campo.
  ///
  /// O rascunho fica soft-deleted (retenção preservada) e as plantas/fotos
  /// passam a apontar para a parcela real.
  Future<void> migrarDadosParaParcela({
    required String deRascunho,
    required String paraParcela,
  }) async {
    final nPlantas = await (select(plantas)
          ..where((t) => t.parcelaUuid.equals(deRascunho) & t.deletedAt.isNull()))
        .get()
        .then((l) => l.length);
    final nFotos = await (select(fotosParcela)
          ..where((t) => t.parcelaUuid.equals(deRascunho) & t.deletedAt.isNull()))
        .get()
        .then((l) => l.length);
    if (nPlantas == 0 && nFotos == 0) return;
    final now = DateTime.now();
    await transaction(() async {
      await (update(plantas)
            ..where((t) => t.parcelaUuid.equals(deRascunho) & t.deletedAt.isNull()))
          .write(PlantasCompanion(
            parcelaUuid: Value(paraParcela),
            synced: const Value(false),
            updatedAt: Value(now),
          ));
      await (update(fotosParcela)
            ..where((t) => t.parcelaUuid.equals(deRascunho) & t.deletedAt.isNull()))
          .write(FotosParcelaCompanion(parcelaUuid: Value(paraParcela)));
      await logAudit(
        'parcela_dados_migrados',
        entityType: 'parcela',
        entityUuid: paraParcela,
        details: 'migrados do rascunho $deRascunho: $nPlantas plantas, $nFotos fotos',
        oldValue: deRascunho,
        newValue: paraParcela,
      );
    });
  }

  /// Registra uma ação no log de auditoria (tabela legada) E na trilha
  /// encadeada por hash (RG-04 — imutável, append-only).
  Future<void> logAudit(
    String action, {
    String? entityType,
    String? entityUuid,
    String? userId,
    String? details,
    String? oldValue,
    String? newValue,
  }) async {
    await into(auditLog).insert(AuditLogCompanion.insert(
      action: action,
      entityType: Value(entityType),
      entityUuid: Value(entityUuid),
      userId: Value(userId),
      details: Value(details),
      oldValue: Value(oldValue),
      newValue: Value(newValue),
    ));
    await logTrilha(
      acao: action,
      entidadeTipo: entityType,
      entidadeUuid: entityUuid,
      usuarioUuid: userId,
      antes: oldValue,
      depois: newValue != null ? newValue : details,
      origem: 'app',
    );
  }

  /// RG-04: insere na trilha de auditoria encadeada por hash.
  /// entryHash = sha256(prevHash | acao | entidade | antes | depois | ts | origem).
  /// A cadeia quebra se qualquer entrada for alterada depois.
  Future<int> logTrilha({
    required String acao,
    String? entidadeTipo,
    String? entidadeUuid,
    String? usuarioUuid,
    String? antes,
    String? depois,
    required String origem,
  }) async {
    // Último hash da cadeia (maior idSeq)
    final ultimo = await (select(trilhaAuditoria)
          ..orderBy([(t) => OrderingTerm.desc(t.idSeq)])
          ..limit(1))
        .getSingleOrNull();
    final prevHash = ultimo?.entryHash ?? 'GENESIS';

    // RC-05: ts vem do relógio CONFIÁVEL (device + offset medido contra o
    // servidor). O relógio bruto do device vai no payload como
    // 'ts_dispositivo' e o offset entra no hash — adulterar o relógio quebra
    // a cadeia. Trunca pra SEGUNDOS UTC porque o drift guarda DateTime no
    // SQLite como epoch em segundos (descarta ms).
    final tsDispositivoBruto = DateTime.now().toUtc();
    final offsetMs = (await ClockService.offsetMedido())?.inMilliseconds ?? 0;
    // Trunca o relógio bruto pra segundos (o drift guarda epoch em segundos)
    final tsDisp = DateTime.fromMillisecondsSinceEpoch(
        (tsDispositivoBruto.millisecondsSinceEpoch ~/ 1000) * 1000,
        isUtc: true);
    // tsServidor = relógio ajustado (device + offset), também em segundos
    final ts = DateTime.fromMillisecondsSinceEpoch(
        ((tsDisp.millisecondsSinceEpoch + offsetMs) ~/ 1000) * 1000,
        isUtc: true);
    final payload = jsonEncode({
      'prev': prevHash,
      'acao': acao,
      'entidade_tipo': entidadeTipo,
      'entidade_uuid': entidadeUuid,
      'usuario_uuid': usuarioUuid,
      'antes': antes,
      'depois': depois,
      'ts_dispositivo': tsDisp.toIso8601String(),
      'offset_relogio_ms': offsetMs,
      'origem': origem,
    });
    final entryHash =
        sha256.convert(utf8.encode(payload)).toString();

    return await into(trilhaAuditoria).insert(TrilhaAuditoriaCompanion.insert(
      entidadeTipo: Value(entidadeTipo),
      entidadeUuid: Value(entidadeUuid),
      acao: acao,
      antes: Value(antes),
      depois: Value(depois),
      usuarioUuid: Value(usuarioUuid),
      tsServidor: Value(ts), // tempo ajustado (device + offset, RC-05)
      tsDispositivo: Value(tsDisp), // relógio bruto do aparelho (truncado)
      offsetRelogioMs: Value(offsetMs), // RC-05: offset entra na linha e no hash
      origem: origem,
      prevHash: Value(prevHash),
      entryHash: Value(entryHash),
    ));
  }

  /// RG-04: verifica a integridade da cadeia local.
  /// Retorna null se íntegra, ou a descrição da quebra.
  Future<String?> verificarCadeiaAuditoria() async {
    final entradas = await (select(trilhaAuditoria)
          ..orderBy([(t) => OrderingTerm.asc(t.idSeq)]))
        .get();
    String prev = 'GENESIS';
    for (final e in entradas) {
      if (e.prevHash != prev) {
        return 'Cadeia quebrada em idSeq=${e.idSeq}: prevHash esperado '
            '$prev, encontrado ${e.prevHash}';
      }
      final payload = jsonEncode({
        'prev': e.prevHash,
        'acao': e.acao,
        'entidade_tipo': e.entidadeTipo,
        'entidade_uuid': e.entidadeUuid,
        'usuario_uuid': e.usuarioUuid,
        'antes': e.antes,
        'depois': e.depois,
        // drift lê DateTime de volta em horário local; normaliza pro mesmo
        // instante UTC (ms) usado no cálculo do hash no insert
        'ts_dispositivo': e.tsDispositivo == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                    e.tsDispositivo!.millisecondsSinceEpoch,
                    isUtc: true)
                .toIso8601String(),
        // RC-05 (v29): entradas novas trazem o offset no hash; entradas
        // legadas (coluna null) foram hasheadas SEM a chave — reproduzir
        // exatamente pra não quebrar a cadeia na migração.
        if (e.offsetRelogioMs != null) 'offset_relogio_ms': e.offsetRelogioMs,
        'origem': e.origem,
      });
      final esperado = sha256.convert(utf8.encode(payload)).toString();
      if (e.entryHash != esperado) {
        return 'Hash divergente em idSeq=${e.idSeq}: esperado $esperado, '
            'encontrado ${e.entryHash}';
      }
      prev = e.entryHash!;
    }
    return null; // íntegra
  }

  /// Retorna últimas entradas do audit log.
  Future<List<AuditLogData>> getAuditLog({
    int limit = 100,
    int offset = 0,
    String? entityType,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    final query = select(auditLog)
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
      ..limit(limit, offset: offset);
    if (entityType != null) {
      query.where((t) => t.entityType.equals(entityType));
    }
    if (startDate != null) {
      query.where((t) => t.createdAt.isBiggerOrEqualValue(startDate));
    }
    if (endDate != null) {
      query.where((t) => t.createdAt.isSmallerOrEqualValue(endDate));
    }
    return query.get();
  }

  /// (Q1) Purga automática da auditoria DESLIGADA por padrão.
  ///
  /// Antes: beforeOpen chamava este método em CADA abertura do app e ele fazia
  /// DELETE de linhas com >90 dias — a trilha de auditoria se auto-destruía,
  /// perdendo evidência exatamente quando a auditoria externa pediria histórico.
  ///
  /// Segundo achado (Q1): o DELETE antigo comparava `created_at` (INTEGER,
  /// epoch seconds — formato padrão do drift) com `datetime('now',...)`, que
  /// devolve TEXTO. No SQLite, INTEGER < TEXT é SEMPRE verdadeiro, então a
  /// purga nem respeitava os 90 dias: apagava a tabela INTEIRA a cada abertura.
  /// Corrigido com CAST(strftime('%s',...) AS INTEGER).
  ///
  /// Agora: no-op enquanto `auditAutoPurgeEnabled` for false (default). Só com
  /// decisão EXPLÍCITA do operador (liga a flag) a purga roda — e ainda assim é
  /// hard delete, por isso está documentada como ação destrutiva deliberada.
  /// O histórico permanece integral no comportamento padrão.
  static bool auditAutoPurgeEnabled = false;

  Future<void> purgarAuditLog(
      {Duration retencao = const Duration(days: 90)}) async {
    if (!auditAutoPurgeEnabled) return;
    final dias = retencao.inDays;
    // created_at é INTEGER (epoch seconds) no drift — compara com inteiro.
    await customStatement(
        "DELETE FROM audit_log WHERE created_at < CAST(strftime('%s', 'now', '-$dias days') AS INTEGER)");
  }

  // ========== FIRST-RUN ADMIN SETUP ==========

  /// Verifica se existe algum usuário no sistema (first-run check).
  Future<bool> hasAnyUser() async {
    final count = usuarios.id.count();
    final query = selectOnly(usuarios)
      ..addColumns([count])
      ..where(usuarios.ativo.equals(true));
    final result = await query.getSingle();
    return (result.read(count) ?? 0) > 0;
  }

  /// Cria o primeiro usuário como admin (first-run wizard).
  Future<int> criarPrimeiroAdmin(
      String uuid, String nome, String email, String senha) async {
    return insertUsuario(UsuariosCompanion.insert(
      uuid: uuid,
      nome: nome,
      email: email,
      senha: senha,
      isAdmin: const Value(true),
    ));
  }

  /// Atualiza a senha de um usuário (já hasheia automaticamente via insertUsuario-style).
  Future<void> atualizarSenha(String uuid, String novaSenha) async {
    final hashed = PasswordService.hashPassword(novaSenha);
    await (update(usuarios)..where((t) => t.uuid.equals(uuid)))
        .write(UsuariosCompanion(senha: Value(hashed)));
  }

  Future<List<({String path, String uuid, String source})>>
      getAllPhotoPaths() async {
    final results = <({String path, String uuid, String source})>[];
    final fotos = await (select(fotosParcela)).get();
    for (final f in fotos) {
      results.add((path: f.filePath, uuid: f.uuid, source: 'foto'));
    }
    final todasPlantas = await (select(plantas)).get();
    for (final p in todasPlantas) {
      if (p.fotoEspeciePath != null) {
        results.add((path: p.fotoEspeciePath!, uuid: p.uuid, source: 'planta'));
      }
    }
    return results;
  }

  /// (Q2) Marca a foto da parcela como ausente (soft) — NUNCA deleta a linha.
  /// A evidência de que a foto existiu permanece no banco para auditoria.
  Future<void> cleanMissingFotoParcela(String uuid) async {
    final foto = await (select(fotosParcela)
          ..where((t) => t.uuid.equals(uuid)))
        .getSingleOrNull();
    if (foto == null) return;

    await (update(fotosParcela)..where((t) => t.uuid.equals(uuid)))
        .write(const FotosParcelaCompanion(arquivoAusente: Value(true)));

    // >>> t9 S2: catalogo de evidencia
    // uuid do ativo = 'legado-ativo-' || uuid da foto — MESMO esquema do
    // backfill v21, para que a linha existente seja atualizada e não duplicada.
    await _sincAtivosBrutos(
      ativoUuid: 'legado-ativo-${foto.uuid}',
      entidadeTipo: 'parcela',
      // entidade_uuid é a PARCELA, não a foto — é assim que o backfill v21
      // gravou, e misturar os dois critérios duplicaria a linha.
      entidadeUuid: foto.parcelaUuid,
      caminhoOriginal: foto.filePath,
      capturadoEm: foto.createdAt,
      status: 'ausente',
    );
    // <<< t9 S2: fim
  }

  /// (Q2) Marca a foto da planta como ausente (soft) — MANTÉM fotoEspeciePath
  /// (evidência do caminho original); apenas sinaliza a ausência.
  Future<void> cleanMissingFotoPlanta(String uuid) async {
    final planta = await (select(plantas)
          ..where((t) => t.uuid.equals(uuid)))
        .getSingleOrNull();
    if (planta == null) return;

    await (update(plantas)..where((t) => t.uuid.equals(uuid)))
        .write(PlantasCompanion(
            fotoAusente: const Value(true),
            updatedAt: Value(DateTime.now())));

    // >>> t9 S2: catalogo de evidencia
    // Decisão D-1 (ids-e-momentos.md §3.2): no caminho AO VIVO o tipo é
    // 'planta' e o entidade_uuid é o uuid da PLANTA — não o 'legado-med-'
    // inventado pelo backfill, que é artefato de migração.
    // O uuid do ativo mantém o prefixo 'legado-ativo-' só para alcançar a
    // linha já backfillada desta mesma planta; linhas novas passam a usar
    // 'ativo-' via _registrarFotoPresente (H3).
    await _sincAtivosBrutos(
      ativoUuid: 'legado-ativo-${planta.uuid}',
      entidadeTipo: 'planta',
      entidadeUuid: planta.uuid,
      caminhoOriginal: planta.fotoEspeciePath,
      capturadoEm: planta.createdAt,
      status: 'ausente',
    );
    // <<< t9 S2: fim
  }

  // >>> t9 S2: inicio — sincronia do catálogo de evidência
  /// Sincroniza ativos_brutos com o estado do arquivo em disco.
  ///
  /// NUNCA deleta linha: cria se não existir (foto nascida DEPOIS da migração
  /// v21) e atualiza se existir (linha backfillada). É o ponto onde o detector
  /// (checkAndFixOrphanedPhotos) e o catálogo finalmente se encontram.
  ///
  /// sha256 fica NULL de propósito: calcular hash é o S3, que depende do gate
  /// Q4. Não inventar hash.
  Future<void> _sincAtivosBrutos({
    required String ativoUuid,
    required String entidadeTipo,
    required String entidadeUuid,
    required String? caminhoOriginal,
    required DateTime? capturadoEm,
    required String status, // 'pendente_hash' | 'ausente' | 'presente'
  }) async {
    final existente = await (select(ativosBrutos)
          ..where((t) => t.uuid.equals(ativoUuid)))
        .getSingleOrNull();

    // RC-13/RC-14: dispositivo que registrou + EXIF preservado (o app copia
    // os bytes originais da foto — savePhotoLocally usa copy, não re-encode)
    String? dispUuid;
    try {
      final prefs = await SharedPreferences.getInstance();
      dispUuid = prefs.getString('device_uuid');
    } catch (_) {
      dispUuid = null; // ex.: teste puro sem binding — sem dispositivo
    }

    if (existente == null) {
      await into(ativosBrutos).insert(AtivosBrutosCompanion.insert(
        // required = valor cru no Companion.insert (Value é para update/nullable)
        uuid: ativoUuid,
        entidadeTipo: entidadeTipo,
        entidadeUuid: entidadeUuid,
        papel: const Value('bruto'),
        mime: const Value('image/jpeg'),
        caminhoOriginal: Value(caminhoOriginal),
        capturadoEm: Value(capturadoEm),
        status: Value(status),
        sha256Verificado: const Value(false),
        dispositivoUuid: Value(dispUuid), // RC-13
        exifPreservado: const Value(true), // RC-14: bytes originais copiados
      ));
    } else {
      await (update(ativosBrutos)..where((t) => t.uuid.equals(ativoUuid)))
          .write(AtivosBrutosCompanion(
        status: Value(status),
        caminhoOriginal: Value(caminhoOriginal),
        dispositivoUuid: Value(dispUuid), // RC-13
        exifPreservado: const Value(true), // RC-14
        updatedAt: Value(DateTime.now()),
      ));
    }
  }

  /// Caminho "foto nova" (G1): registra a linha no catálogo com
  /// status='pendente_hash' (arquivo existe; hash é o S3).
  ///
  /// ADAPTAÇÃO AO D-1 (aplicador, dono do H4): o patch sugere prefixo 'ativo-'
  /// para o caminho ao vivo, mas 'legado-ativo-<uuid>' é a identidade que o
  /// backfill v21 gravou. Usar prefixo diferente criaria uma SEGUNDA linha para
  /// objetos que já existiam na migração (foto backfillada / planta com foto) —
  /// duplicata silenciosa. Aqui o prefixo é único: atualiza a linha existente
  /// e cria só quando não há. O espírito do D-1 (não inventar 'legado-med-'
  /// no caminho ao vivo) está mantido: entidade_tipo/entidade_uuid novos usam
  /// 'planta' + plantas.uuid; linhas legadas conservam sua identidade.
  Future<void> registrarFotoCatalogo({
    required String objetoUuid,
    required String entidadeTipo, // 'parcela' | 'planta'
    required String entidadeUuid,
    required String? caminhoOriginal,
    required DateTime? capturadoEm,
  }) async {
    await _sincAtivosBrutos(
      ativoUuid: 'legado-ativo-$objetoUuid',
      entidadeTipo: entidadeTipo,
      entidadeUuid: entidadeUuid,
      caminhoOriginal: caminhoOriginal,
      capturadoEm: capturadoEm,
      status: 'pendente_hash',
    );
  }

  // >>> t9 S2: inicio — arquivo reapareceu (ex.: restore de backup)
  /// HOJE as flags são write-once: nada as desliga. Se o usuário restaurar um
  /// backup e os arquivos voltarem, a linha continua marcada como ausente para
  /// sempre — e o catálogo junto. Estes dois métodos fecham esse buraco.
  ///
  /// O guard `WHERE <flag> = true` é o que torna barato: no estado normal zero
  /// linhas casam, e o UPDATE não faz nada.

  Future<void> restaurarFotoParcela(String uuid) async {
    final foto = await (select(fotosParcela)
          ..where((t) => t.uuid.equals(uuid)))
        .getSingleOrNull();
    if (foto == null || !foto.arquivoAusente) return;

    final linhas = await (update(fotosParcela)
          ..where((t) => t.uuid.equals(uuid) & t.arquivoAusente.equals(true)))
        .write(const FotosParcelaCompanion(arquivoAusente: Value(false)));
    if (linhas == 0) return;

    await _sincAtivosBrutos(
      ativoUuid: 'legado-ativo-${foto.uuid}',
      entidadeTipo: 'parcela',
      entidadeUuid: foto.parcelaUuid,
      caminhoOriginal: foto.filePath,
      capturadoEm: foto.createdAt,
      status: 'presente',
    );
  }

  Future<void> restaurarFotoPlanta(String uuid) async {
    final planta = await (select(plantas)
          ..where((t) => t.uuid.equals(uuid)))
        .getSingleOrNull();
    if (planta == null || !planta.fotoAusente) return;

    final linhas = await (update(plantas)
          ..where((t) => t.uuid.equals(uuid) & t.fotoAusente.equals(true)))
        .write(PlantasCompanion(
            fotoAusente: const Value(false),
            updatedAt: Value(DateTime.now())));
    if (linhas == 0) return;

    await _sincAtivosBrutos(
      ativoUuid: 'legado-ativo-${planta.uuid}',
      entidadeTipo: 'planta',
      entidadeUuid: planta.uuid,
      caminhoOriginal: planta.fotoEspeciePath,
      capturadoEm: planta.createdAt,
      status: 'presente',
    );
  }
  // <<< t9 S2: fim

  /// Verifica e corrige referências órfãs de fotos no banco de dados.
  /// Retorna (orphanedCount, unreferencedFilesCount)
  Future<(int, int)> checkAndFixOrphanedPhotos() async {
    final allPaths = await getAllPhotoPaths();
    final missingFromDb = <String>[];
    final existingPaths = <String>[];

    for (final entry in allPaths) {
      final file = io.File(entry.path);
      if (!await file.exists()) {
        missingFromDb.add(entry.path);
      } else {
        existingPaths.add(entry.path);
      }
    }

    // (Q2) MARCA referências a arquivos ausentes — nunca deleta (evidência).
    int markedCount = 0;
    for (final entry in allPaths) {
      final file = io.File(entry.path);
      if (!await file.exists()) {
        if (entry.source == 'foto') {
          await cleanMissingFotoParcela(entry.uuid);
        } else {
          await cleanMissingFotoPlanta(entry.uuid);
        }
        markedCount++;
      } else {
        // >>> t9 S2: inicio — arquivo voltou (restore de backup etc.)
        if (entry.source == 'foto') {
          await restaurarFotoParcela(entry.uuid);
        } else {
          await restaurarFotoPlanta(entry.uuid);
        }
        // <<< t9 S2: fim
      }
    }

    // Find files on disk not in DB
    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = io.Directory(p.join(appDir.path, 'fotos'));
    int unreferencedCount = 0;
    if (await photosDir.exists()) {
      await for (final entity in photosDir.list(recursive: true)) {
        if (entity is io.File) {
          final path = entity.path;
          if (!existingPaths.contains(path)) {
            unreferencedCount++;
          }
        }
      }
    }

    return (markedCount, unreferencedCount);
  }

  Future<({bool ok, String? error})> checkIntegrity() async {
    try {
      final integrityRows = await customSelect('PRAGMA integrity_check').get();
      final integrityResult =
          integrityRows.first.read<String>('integrity_check');
      if (integrityResult != 'ok') {
        return (ok: false, error: 'Integrity check: $integrityResult');
      }

      final fkRows = await customSelect('PRAGMA foreign_key_check').get();
      if (fkRows.isNotEmpty) {
        return (
          ok: false,
          error: 'Foreign key violation (${fkRows.length} row(s))'
        );
      }

      return (ok: true, error: null);
    } catch (e) {
      return (ok: false, error: 'Database check error: $e');
    }
  }
}
