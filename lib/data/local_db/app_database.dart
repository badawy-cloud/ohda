/// قاعدة البيانات المحلية (drift/SQLite) — بديل Hive الملزم:
/// - sync_queue: عمليات دون اتصال بترتيب صارم (seq) وحالة رفض ظاهرة.
/// - image_queue: طابور صور منفصل لا يعطّل العمليات.
/// - cache_entries: كاش كتالوج/عملاء/لقطة جلسة للدخول دون اتصال.
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/sync_op.dart';

part 'app_database.g.dart';

class SyncQueueEntries extends Table {
  TextColumn get clientOpId => text()();
  IntColumn get seq => integer()();
  TextColumn get type => text()();
  TextColumn get payloadJson => text()();
  IntColumn get createdAtMs => integer()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('pending'))();

  @override
  Set<Column> get primaryKey => {clientOpId};
}

class ImageQueueEntries extends Table {
  TextColumn get id => text()();
  TextColumn get kind => text()();
  TextColumn get storagePath => text()();
  TextColumn get localPath => text()();
  TextColumn get linkedOpId => text().nullable()();
  TextColumn get ownerUserId => text().nullable()();
  IntColumn get createdAtMs => integer()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get status => text().withDefault(const Constant('pending'))();

  @override
  Set<Column> get primaryKey => {id};
}

class CacheEntries extends Table {
  TextColumn get cacheKey => text()();
  TextColumn get valueJson => text()();
  IntColumn get updatedAtMs => integer()();

  @override
  Set<Column> get primaryKey => {cacheKey};
}

@DriftDatabase(tables: [SyncQueueEntries, ImageQueueEntries, CacheEntries])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// قاعدة حقيقية في مجلد مستندات التطبيق.
  factory AppDatabase.open() => AppDatabase(LazyDatabase(() async {
        final dir = await getApplicationDocumentsDirectory();
        final file = File(p.join(dir.path, 'ohda.sqlite'));
        return NativeDatabase.createInBackground(file);
      }));

  /// للاختبارات.
  factory AppDatabase.memory() => AppDatabase(NativeDatabase.memory());

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onUpgrade: (m, from, to) async {
          // v2: ختم صاحب الصورة في طابور الصور نفسه، بدل استنتاجه من
          // العملية المرتبطة اللي ممكن تخرج من الذاكرة قبل رفع الصورة.
          if (from < 2) {
            await m.addColumn(imageQueueEntries, imageQueueEntries.ownerUserId);
          }
        },
      );

  // ---------- طابور العمليات ----------
  Future<List<SyncOp>> loadSyncOps() async {
    final rows = await (select(syncQueueEntries)
          ..orderBy([(t) => OrderingTerm.asc(t.seq)]))
        .get();
    return rows
        .map((r) => SyncOp(
              clientOpId: r.clientOpId,
              type: r.type,
              payload:
                  Map<String, dynamic>.from(jsonDecode(r.payloadJson) as Map),
              createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAtMs),
              seq: r.seq,
              attempts: r.attempts,
              lastError: r.lastError,
              status: SyncStatus.values.firstWhere((s) => s.name == r.status,
                  orElse: () => SyncStatus.pending),
            ))
        .toList();
  }

  Future<int> nextSeq() async {
    final maxSeq = syncQueueEntries.seq.max();
    final row =
        await (selectOnly(syncQueueEntries)..addColumns([maxSeq])).getSingle();
    return (row.read(maxSeq) ?? 0) + 1;
  }

  Future<void> upsertSyncOp(SyncOp op) =>
      into(syncQueueEntries).insertOnConflictUpdate(SyncQueueEntriesCompanion(
        clientOpId: Value(op.clientOpId),
        seq: Value(op.seq),
        type: Value(op.type),
        payloadJson: Value(jsonEncode(op.payload)),
        createdAtMs: Value(op.createdAt.millisecondsSinceEpoch),
        attempts: Value(op.attempts),
        lastError: Value(op.lastError),
        status: Value(op.status.name),
      ));

  Future<void> deleteSyncOp(String clientOpId) =>
      (delete(syncQueueEntries)..where((t) => t.clientOpId.equals(clientOpId)))
          .go();

  // ---------- طابور الصور ----------
  Future<List<ImageOp>> loadImageOps() async {
    final rows = await (select(imageQueueEntries)
          ..orderBy([(t) => OrderingTerm.asc(t.createdAtMs)]))
        .get();
    return rows
        .map((r) => ImageOp(
              id: r.id,
              kind: r.kind,
              storagePath: r.storagePath,
              localPath: r.localPath,
              linkedOpId: r.linkedOpId,
              ownerUserId: r.ownerUserId,
              createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAtMs),
              attempts: r.attempts,
              lastError: r.lastError,
              status: SyncStatus.values.firstWhere((s) => s.name == r.status,
                  orElse: () => SyncStatus.pending),
            ))
        .toList();
  }

  Future<void> upsertImageOp(ImageOp op) =>
      into(imageQueueEntries).insertOnConflictUpdate(ImageQueueEntriesCompanion(
        id: Value(op.id),
        kind: Value(op.kind),
        storagePath: Value(op.storagePath),
        localPath: Value(op.localPath),
        linkedOpId: Value(op.linkedOpId),
        ownerUserId: Value(op.ownerUserId),
        createdAtMs: Value(op.createdAt.millisecondsSinceEpoch),
        attempts: Value(op.attempts),
        lastError: Value(op.lastError),
        status: Value(op.status.name),
      ));

  Future<void> deleteImageOp(String id) =>
      (delete(imageQueueEntries)..where((t) => t.id.equals(id))).go();

  // ---------- الكاش ----------
  Future<void> putCache(String key, Object value) =>
      into(cacheEntries).insertOnConflictUpdate(CacheEntriesCompanion(
        cacheKey: Value(key),
        valueJson: Value(jsonEncode(value)),
        updatedAtMs: Value(DateTime.now().millisecondsSinceEpoch),
      ));

  Future<T?> getCache<T>(String key) async {
    final row = await (select(cacheEntries)
          ..where((t) => t.cacheKey.equals(key)))
        .getSingleOrNull();
    if (row == null) return null;
    try {
      return jsonDecode(row.valueJson) as T;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteCache(String key) =>
      (delete(cacheEntries)..where((t) => t.cacheKey.equals(key))).go();
}

/// مفاتيح الكاش.
abstract final class CacheKeys {
  static const catalog = 'catalog_v2';
  static const customers = 'customers_v2';
  static const snapshot = 'snapshot_v2';
  static const session = 'session_v2';
  static const recentSynced = 'recent_synced_v2';
}
