import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'local_database.dart';
import 'sync_models.dart';

/// Manages the persistent `sync_queue` in SQLite with:
/// - Queue coalescing (CREATE+UPDATE -> CREATE, CREATE+DELETE -> cancel, UPDATE+UPDATE -> merged UPDATE)
/// - Dependency ordering (`project -> board -> list -> task`)
/// - Exponential backoff with max retry cap (`permanentFailure`)
class SyncQueueService {
  static const int maxRetries = 5;
  static const Duration baseBackoff = Duration(seconds: 5);
  static const Duration maxBackoff = Duration(minutes: 5);

  final LocalDatabase _localDb;

  SyncQueueService(this._localDb);

  /// Enqueues an operation inside an existing SQLite transaction with smart coalescing.
  /// Returns `true` if a queue entry exists after coalescing, or `false` if CREATE+DELETE cancelled out.
  Future<bool> enqueueInTransaction(Transaction txn, SyncQueueItem item) async {
    // Check for any existing pending/failed operation on the exact same entity
    final existingRows = await txn.query(
      'sync_queue',
      where: 'account_user_id = ? AND entity_type = ? AND entity_local_id = ? AND status IN (?, ?)',
      whereArgs: [
        item.accountUserId,
        item.entityType.value,
        item.entityLocalId,
        SyncQueueStatus.pending.value,
        SyncQueueStatus.failed.value,
      ],
      orderBy: 'created_at ASC',
    );

    if (existingRows.isEmpty) {
      await txn.insert('sync_queue', item.toDbMap());
      return true;
    }

    final existing = SyncQueueItem.fromDbMap(existingRows.first);

    // Case 1: Created offline, then edited offline -> merge into single CREATE
    if (existing.operationType == SyncOperationType.create &&
        item.operationType == SyncOperationType.update) {
      final mergedPayload = Map<String, dynamic>.from(existing.payload)
        ..addAll(item.payload);
      await txn.update(
        'sync_queue',
        {
          'payload_json': jsonEncode(mergedPayload),
          'status': SyncQueueStatus.pending.value,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
        },
        where: 'operation_id = ?',
        whereArgs: [existing.operationId],
      );
      return true;
    }

    // Case 2: Created offline, then deleted offline before ever syncing -> cancel out!
    if (existing.operationType == SyncOperationType.create &&
        item.operationType == SyncOperationType.delete) {
      await txn.delete(
        'sync_queue',
        where: 'operation_id = ?',
        whereArgs: [existing.operationId],
      );
      return false;
    }

    // Case 3: Updated offline multiple times -> merge payload & union changedFields
    // Preserves the original `base_version` and `base_snapshot` from when the user started editing.
    if (existing.operationType == SyncOperationType.update &&
        item.operationType == SyncOperationType.update) {
      final mergedPayload = Map<String, dynamic>.from(existing.payload)
        ..addAll(item.payload);
      final mergedFields = <String>{
        ...existing.changedFields,
        ...item.changedFields,
      }.toList();
      await txn.update(
        'sync_queue',
        {
          'payload_json': jsonEncode(mergedPayload),
          'changed_fields_json': jsonEncode(mergedFields),
          'status': SyncQueueStatus.pending.value,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
        },
        where: 'operation_id = ?',
        whereArgs: [existing.operationId],
      );
      return true;
    }

    // Case 4: Updated offline, then deleted offline -> replace UPDATE with DELETE
    if (existing.operationType == SyncOperationType.update &&
        item.operationType == SyncOperationType.delete) {
      await txn.update(
        'sync_queue',
        {
          'operation_type': SyncOperationType.delete.value,
          'payload_json': jsonEncode(item.payload),
          'status': SyncQueueStatus.pending.value,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
        },
        where: 'operation_id = ?',
        whereArgs: [existing.operationId],
      );
      return true;
    }

    await txn.insert(
      'sync_queue',
      item.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// Fetches operations eligible to sync right now (pending or failed whose backoff elapsed),
  /// ordered by entity dependency rank (`board -> list -> card -> comment`).
  Future<List<SyncQueueItem>> getReadyOperations(String accountUserId) async {
    final db = await _localDb.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rows = await db.query(
      'sync_queue',
      where: '''
        account_user_id = ?
        AND (
          status = ?
          OR (status = ? AND (next_retry_at IS NULL OR next_retry_at <= ?))
        )
      ''',
      whereArgs: [
        accountUserId,
        SyncQueueStatus.pending.value,
        SyncQueueStatus.failed.value,
        nowIso,
      ],
      orderBy: 'created_at ASC',
    );

    final items = rows.map(SyncQueueItem.fromDbMap).toList();
    items.sort((a, b) {
      final rankA = _dependencyRank(a.entityType);
      final rankB = _dependencyRank(b.entityType);
      if (rankA != rankB) return rankA.compareTo(rankB);
      return a.createdAt.compareTo(b.createdAt);
    });
    return items;
  }

  Future<List<SyncQueueItem>> getAllOperationsForUser(
    String accountUserId,
  ) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'sync_queue',
      where: 'account_user_id = ?',
      whereArgs: [accountUserId],
      orderBy: 'created_at DESC',
    );
    return rows.map(SyncQueueItem.fromDbMap).toList();
  }

  Future<int> countPendingForUser(String accountUserId) async {
    final db = await _localDb.database;
    final result = await db.rawQuery(
      '''
      SELECT COUNT(*) as cnt FROM sync_queue
      WHERE account_user_id = ? AND status IN (?, ?, ?, ?)
      ''',
      [
        accountUserId,
        SyncQueueStatus.pending.value,
        SyncQueueStatus.inProgress.value,
        SyncQueueStatus.failed.value,
        SyncQueueStatus.permanentFailure.value,
      ],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  Future<void> markInProgress(List<String> operationIds) async {
    if (operationIds.isEmpty) return;
    final db = await _localDb.database;
    final placeholders = List.filled(operationIds.length, '?').join(',');
    await db.rawUpdate(
      'UPDATE sync_queue SET status = ? WHERE operation_id IN ($placeholders)',
      [SyncQueueStatus.inProgress.value, ...operationIds],
    );
  }

  Future<void> removeOperation(String operationId) async {
    final db = await _localDb.database;
    await db.delete(
      'sync_queue',
      where: 'operation_id = ?',
      whereArgs: [operationId],
    );
  }

  Future<void> markConflict(String operationId, String message) async {
    final db = await _localDb.database;
    await db.update(
      'sync_queue',
      {'status': SyncQueueStatus.conflict.value, 'last_error': message},
      where: 'operation_id = ?',
      whereArgs: [operationId],
    );
  }

  /// Applies exponential backoff and caps at `maxRetries` to avoid infinite retry loops.
  Future<void> markFailedWithBackoff(
    SyncQueueItem item,
    String errorMessage,
  ) async {
    final db = await _localDb.database;
    final nextRetryCount = item.retryCount + 1;
    final isPermanent = nextRetryCount >= maxRetries;
    final delaySeconds = min(
      maxBackoff.inSeconds,
      baseBackoff.inSeconds * pow(2, item.retryCount).toInt(),
    );
    final nextRetryAt = DateTime.now().toUtc().add(
      Duration(seconds: delaySeconds),
    );

    await db.update(
      'sync_queue',
      {
        'retry_count': nextRetryCount,
        'status': isPermanent
            ? SyncQueueStatus.permanentFailure.value
            : SyncQueueStatus.failed.value,
        'next_retry_at': isPermanent ? null : nextRetryAt.toIso8601String(),
        'last_error': errorMessage,
      },
      where: 'operation_id = ?',
      whereArgs: [item.operationId],
    );
  }

  /// Resets failed / permanentFailure items back to PENDING when user taps "Retry Failed".
  Future<void> resetFailedOperations(String accountUserId) async {
    final db = await _localDb.database;
    await db.update(
      'sync_queue',
      {
        'status': SyncQueueStatus.pending.value,
        'retry_count': 0,
        'next_retry_at': null,
      },
      where: 'account_user_id = ? AND status IN (?, ?)',
      whereArgs: [
        accountUserId,
        SyncQueueStatus.failed.value,
        SyncQueueStatus.permanentFailure.value,
      ],
    );
  }

  static int _dependencyRank(EntityType type) {
    switch (type) {
      case EntityType.board:
        return 1;
      case EntityType.list:
        return 2;
      case EntityType.card:
        return 3;
      case EntityType.comment:
        return 4;
    }
  }
}
