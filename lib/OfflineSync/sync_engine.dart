import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'connectivity_service.dart';
import 'local_database.dart';
import 'sync_models.dart';
import 'sync_queue_service.dart';

typedef AuthTokenProvider = Future<String?> Function();
typedef CurrentUserIdProvider = Future<String?> Function();

class SyncRunSummary {
  final int applied;
  final int merged;
  final int conflicts;
  final int failed;
  final bool pulledSuccessfully;

  const SyncRunSummary({
    this.applied = 0,
    this.merged = 0,
    this.conflicts = 0,
    this.failed = 0,
    this.pulledSuccessfully = false,
  });
}

/// Core Automatic Synchronization Engine.
/// - Triggered automatically on app start, reconnect, app resume, refresh, and post-local-write.
/// - Enforces single-flight execution mutex to prevent duplicate requests or infinite loops.
/// - Verifies active user ID before every request so pending changes from Account A are never sent
///   using Account B's auth token.
/// - Endpoint backend: POST /api/v1/sync/push dan GET /api/v1/sync/pull.
class SyncEngine with WidgetsBindingObserver {
  final String apiBaseUrl;
  final String deviceId;
  final LocalDatabase localDb;
  final SyncQueueService queueService;
  final ConnectivityService connectivityService;
  final AuthTokenProvider authTokenProvider;
  final CurrentUserIdProvider currentUserIdProvider;
  final http.Client _httpClient;
  final Uuid _uuid;

  bool _isSyncRunning = false;
  StreamSubscription<ConnectionStateStatus>? _connSub;
  final StreamController<SyncRunSummary> _syncCompletedController =
      StreamController<SyncRunSummary>.broadcast();

  SyncEngine({
    required this.apiBaseUrl,
    required this.deviceId,
    required this.localDb,
    required this.queueService,
    required this.connectivityService,
    required this.authTokenProvider,
    required this.currentUserIdProvider,
    http.Client? httpClient,
    Uuid? uuid,
  }) : _httpClient = httpClient ?? http.Client(),
       _uuid = uuid ?? const Uuid();

  Stream<SyncRunSummary> get onSyncCompleted => _syncCompletedController.stream;
  bool get isSyncing => _isSyncRunning;

  /// Registers automatic triggers: reconnect stream + app lifecycle resume + initial sync.
  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    await connectivityService.initialize();

    // Pakai status dasar (isOnline), bukan nilai event: setSyncing() juga
    // memancarkan `online` setelah sync selesai dan akan memicu loop.
    var wasOnline = connectivityService.isOnline;
    _connSub = connectivityService.statusStream.listen((_) {
      final nowOnline = connectivityService.isOnline;
      if (nowOnline && !wasOnline) {
        triggerSync(reason: 'connectivity_restored');
      }
      wasOnline = nowOnline;
    });

    if (connectivityService.isOnline) {
      unawaited(triggerSync(reason: 'app_start'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      connectivityService.checkBackendReachability().then((online) {
        if (online) {
          triggerSync(reason: 'app_resumed');
        }
      });
    }
  }

  /// Runs a full Push -> Remap -> Pull synchronization cycle safely.
  Future<SyncRunSummary> triggerSync({String reason = 'manual'}) async {
    if (_isSyncRunning) {
      return const SyncRunSummary();
    }

    final userId = await currentUserIdProvider();
    final token = await authTokenProvider();
    if (userId == null || userId.isEmpty || token == null || token.isEmpty) {
      return const SyncRunSummary();
    }

    final online = await connectivityService.checkBackendReachability();
    if (!online) {
      return const SyncRunSummary();
    }

    _isSyncRunning = true;
    connectivityService.setSyncing(true);

    int applied = 0;
    int merged = 0;
    int conflicts = 0;
    int failed = 0;
    bool pulled = false;

    try {
      // 1. PUSH pending queue for active user only
      final readyOps = await queueService.getReadyOperations(userId);
      if (readyOps.isNotEmpty) {
        await queueService.markInProgress(
          readyOps.map((e) => e.operationId).toList(),
        );

        // Re-verify active user right before network dispatch (account-switch safety)
        final activeUserNow = await currentUserIdProvider();
        if (activeUserNow != userId) {
          return const SyncRunSummary();
        }

        final pushResp = await _httpClient
            .post(
              Uri.parse('$apiBaseUrl/api/v1/sync/push'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({
                'device_id': deviceId,
                'operations': readyOps.map((e) => e.toPushJson()).toList(),
              }),
            )
            .timeout(const Duration(seconds: 20));

        if (pushResp.statusCode >= 200 && pushResp.statusCode < 300) {
          final body = jsonDecode(pushResp.body) as Map<String, dynamic>;
          final results = (body['results'] as List? ?? const [])
              .cast<Map<String, dynamic>>();
          final opById = {for (final o in readyOps) o.operationId: o};

          for (final res in results) {
            final opId = res['operation_id'] as String;
            final op = opById[opId];
            if (op == null) continue;

            final status = res['status'] as String;
            switch (status) {
              case 'applied':
              case 'merged':
              case 'duplicate':
                await _applyPushSuccess(userId, op, res);
                if (status == 'merged') {
                  merged++;
                } else {
                  applied++;
                }
                break;
              case 'conflict':
                await _storeConflict(userId, op, res);
                conflicts++;
                break;
              default:
                await queueService.markFailedWithBackoff(
                  op,
                  (res['error_message'] as String?) ?? 'Sync error',
                );
                failed++;
            }
          }
        } else {
          for (final op in readyOps) {
            await queueService.markFailedWithBackoff(
              op,
              'HTTP ${pushResp.statusCode}',
            );
            failed++;
          }
        }
      }

      // 2. PULL incremental server changes + tombstones + official Team Activity Feed
      pulled = await _pullIncremental(userId, token);

      final summary = SyncRunSummary(
        applied: applied,
        merged: merged,
        conflicts: conflicts,
        failed: failed,
        pulledSuccessfully: pulled,
      );
      _syncCompletedController.add(summary);
      return summary;
    } catch (e) {
      // Never wipe local cache on sync error
      final summary = SyncRunSummary(
        applied: applied,
        merged: merged,
        conflicts: conflicts,
        failed: failed + 1,
        pulledSuccessfully: false,
      );
      _syncCompletedController.add(summary);
      return summary;
    } finally {
      _isSyncRunning = false;
      connectivityService.setSyncing(false);
    }
  }

  /// Applies confirmed server_id, updates child local references, removes queue item,
  /// and cleans up pending local activity placeholder once server logs it.
  Future<void> _applyPushSuccess(
    String userId,
    SyncQueueItem op,
    Map<String, dynamic> res,
  ) async {
    final serverId = res['entity_public_id'] as String?;
    final newVersion = (res['new_version'] as num?)?.toInt();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    await localDb.runInTransaction((txn) async {
      // 1. Persist local -> server ID mapping & propagate to dependent records/queue items
      if (serverId != null && serverId.isNotEmpty) {
        await txn.insert('id_mappings', {
          'local_id': op.entityLocalId,
          'server_id': serverId,
          'account_user_id': userId,
          'entity_type': op.entityType.value,
          'mapped_at': nowIso,
        }, conflictAlgorithm: ConflictAlgorithm.replace);

        if (op.entityType == EntityType.board) {
          await txn.update(
            'sync_queue',
            {'project_server_id': serverId},
            where: 'account_user_id = ? AND project_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
          await txn.update(
            'local_lists',
            {'project_server_id': serverId},
            where: 'account_user_id = ? AND project_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
          await txn.update(
            'local_tasks',
            {'project_server_id': serverId},
            where: 'account_user_id = ? AND project_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
          await txn.update(
            'local_comments',
            {'project_server_id': serverId},
            where: 'account_user_id = ? AND project_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
        }
        await txn.update(
          'sync_queue',
          {'parent_server_id': serverId},
          where: 'account_user_id = ? AND parent_local_id = ?',
          whereArgs: [userId, op.entityLocalId],
        );
        if (op.entityType == EntityType.list) {
          await txn.update(
            'local_tasks',
            {'list_server_id': serverId},
            where: 'account_user_id = ? AND list_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
        }
        if (op.entityType == EntityType.card) {
          await txn.update(
            'local_comments',
            {'card_server_id': serverId},
            where: 'account_user_id = ? AND card_local_id = ?',
            whereArgs: [userId, op.entityLocalId],
          );
        }
      }

      // 2. Update entity table
      final table = _tableForEntity(op.entityType);
      if (op.operationType == SyncOperationType.delete) {
        await txn.delete(
          table,
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [op.entityLocalId, userId],
        );
      } else {
        final updateFields = <String, Object?>{
          'sync_status': SyncStatus.synced.value,
          'last_synced_at': nowIso,
        };
        if (serverId != null && serverId.isNotEmpty) {
          updateFields['server_id'] = serverId;
        }
        if (newVersion != null) {
          updateFields['version'] = newVersion;
        }
        // Apply merged server values if backend performed field-level auto-merge
        final serverRecord = res['server_record'] as Map<String, dynamic>?;
        if (serverRecord != null) {
          for (final key in _recordFieldsFor(op.entityType)) {
            if (serverRecord[key] != null) {
              updateFields[key] = serverRecord[key];
            }
          }
        }

        await txn.update(
          table,
          updateFields,
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [op.entityLocalId, userId],
        );
      }

      // 3. Remove completed operation from queue
      await txn.delete(
        'sync_queue',
        where: 'operation_id = ?',
        whereArgs: [op.operationId],
      );

      // 4. Remove pending local activity placeholder (official server activity arrives on Pull)
      await txn.delete(
        'local_activities',
        where: 'account_user_id = ? AND client_operation_id = ? AND is_pending_local = 1',
        whereArgs: [userId, op.operationId],
      );
    });
  }

  /// Persists conflict details in `sync_conflicts` without discarding the user's local changes.
  Future<void> _storeConflict(
    String userId,
    SyncQueueItem op,
    Map<String, dynamic> res,
  ) async {
    final fieldConflicts = (res['conflicts'] as List? ?? const [])
        .map((e) => FieldConflict.fromJson(e as Map<String, dynamic>))
        .toList();
    final serverRecord =
        (res['server_record'] as Map<String, dynamic>?) ?? const {};

    final conflict = SyncConflict(
      conflictId: _uuid.v4(),
      accountUserId: userId,
      operationId: op.operationId,
      entityType: op.entityType,
      entityLocalId: op.entityLocalId,
      entityServerId:
          (res['entity_public_id'] as String?) ?? op.entityServerId ?? '',
      entityTitle: (op.payload['title'] ?? serverRecord['title'] ?? 'Item')
          .toString(),
      conflictType: (res['conflict_type'] as String?) ?? 'field_conflict',
      serverVersion: (res['new_version'] as num?)?.toInt() ?? 1,
      localPayload: op.payload,
      serverRecord: serverRecord,
      fieldConflicts: fieldConflicts,
      detectedAt: DateTime.now().toUtc(),
    );

    await localDb.runInTransaction((txn) async {
      await txn.insert(
        'sync_conflicts',
        conflict.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.update(
        'sync_queue',
        {
          'status': SyncQueueStatus.conflict.value,
          'last_error': res['error_message'] ?? 'Conflict detected',
        },
        where: 'operation_id = ?',
        whereArgs: [op.operationId],
      );
      await txn.update(
        _tableForEntity(op.entityType),
        {'sync_status': SyncStatus.conflict.value},
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [op.entityLocalId, userId],
      );
    });
  }

  /// Pulls incremental updates & tombstones using composite cursor without
  /// overwriting pending local edits.
  Future<bool> _pullIncremental(String userId, String token) async {
    final db = await localDb.database;
    final metaRows = await db.query(
      'sync_metadata',
      where: 'account_user_id = ?',
      whereArgs: [userId],
    );
    String cursor = metaRows.isNotEmpty
        ? (metaRows.first['last_pull_cursor'] as String? ?? '')
        : '';

    bool hasMore = true;
    int safetyPages = 0;

    while (hasMore && safetyPages < 20) {
      safetyPages++;
      final uri = Uri.parse('$apiBaseUrl/api/v1/sync/pull')
          .replace(queryParameters: {'cursor': cursor, 'limit': '100'});
      final resp = await _httpClient
          .get(uri, headers: {'Authorization': 'Bearer $token'})
          .timeout(const Duration(seconds: 20));

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return false;
      }

      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final nextCursor = (body['next_cursor'] as String?) ?? cursor;
      hasMore = (body['has_more'] as bool?) ?? false;
      final nowIso = DateTime.now().toUtc().toIso8601String();

      await localDb.runInTransaction((txn) async {
        // --- Boards (= projects) ---
        for (final pr
            in (body['boards'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final serverId = pr['id'].toString();
          final existing = await txn.query(
            'local_projects',
            where: 'account_user_id = ? AND server_id = ?',
            whereArgs: [userId, serverId],
          );
          if (existing.isNotEmpty &&
              existing.first['sync_status'] != SyncStatus.synced.value) {
            continue; // Preserve unsynced local changes
          }
          final localId = existing.isNotEmpty
              ? existing.first['local_id'] as String
              : (pr['client_local_id'] as String? ?? 'srv_proj_$serverId');
          await txn.insert('local_projects', {
            'local_id': localId,
            'server_id': serverId,
            'account_user_id': userId,
            'title': pr['title'] ?? '',
            'description': pr['description'] ?? '',
            'due_date': pr['due_date']?.toString(),
            'version': (pr['version'] as num?)?.toInt() ?? 1,
            'sync_status': SyncStatus.synced.value,
            'created_at': pr['created_at']?.toString() ?? nowIso,
            'updated_at': pr['updated_at']?.toString() ?? nowIso,
            'deleted_at': null,
            'last_synced_at': nowIso,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // --- Lists ---
        for (final li
            in (body['lists'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final serverId = li['id'].toString();
          final existing = await txn.query(
            'local_lists',
            where: 'account_user_id = ? AND server_id = ?',
            whereArgs: [userId, serverId],
          );
          if (existing.isNotEmpty &&
              existing.first['sync_status'] != SyncStatus.synced.value) {
            continue;
          }
          final projectServerId = li['board_public_id']?.toString();
          final projectLocalId =
              await _resolveLocalId(
                txn,
                userId,
                'local_projects',
                projectServerId,
              ) ??
              'srv_proj_$projectServerId';
          final localId = existing.isNotEmpty
              ? existing.first['local_id'] as String
              : (li['client_local_id'] as String? ?? 'srv_list_$serverId');
          await txn.insert('local_lists', {
            'local_id': localId,
            'server_id': serverId,
            'account_user_id': userId,
            'project_local_id': projectLocalId,
            'project_server_id': projectServerId,
            'title': li['title'] ?? '',
            'position': (li['position'] as num?)?.toInt() ?? 0,
            'version': (li['version'] as num?)?.toInt() ?? 1,
            'sync_status': SyncStatus.synced.value,
            'created_at': li['created_at']?.toString() ?? nowIso,
            'updated_at': li['updated_at']?.toString() ?? nowIso,
            'deleted_at': null,
            'last_synced_at': nowIso,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // --- Cards (= tasks) ---
        for (final t
            in (body['cards'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final serverId = t['id'].toString();
          final existing = await txn.query(
            'local_tasks',
            where: 'account_user_id = ? AND server_id = ?',
            whereArgs: [userId, serverId],
          );
          if (existing.isNotEmpty &&
              existing.first['sync_status'] != SyncStatus.synced.value) {
            continue; // Preserve unsynced local changes
          }
          final projectServerId = (t['board_public_id'] ?? t['project_id'])
              ?.toString();
          final listServerId = (t['list_public_id'] ?? t['list_id'])
              ?.toString();
          final projectLocalId =
              await _resolveLocalId(
                txn,
                userId,
                'local_projects',
                projectServerId,
              ) ??
              'srv_proj_$projectServerId';
          final listLocalId = await _resolveLocalId(
            txn,
            userId,
            'local_lists',
            listServerId,
          );
          final localId = existing.isNotEmpty
              ? existing.first['local_id'] as String
              : (t['client_local_id'] as String? ?? 'srv_task_$serverId');
          await txn.insert('local_tasks', {
            'local_id': localId,
            'server_id': serverId,
            'account_user_id': userId,
            'project_local_id': projectLocalId,
            'project_server_id': projectServerId,
            'list_local_id': listLocalId,
            'list_server_id': listServerId,
            'title': t['title'] ?? '',
            'description': t['description'] ?? '',
            'due_date': t['due_date']?.toString(),
            'position': (t['position'] as num?)?.toInt() ?? 0,
            'version': (t['version'] as num?)?.toInt() ?? 1,
            'sync_status': SyncStatus.synced.value,
            'created_at': t['created_at']?.toString() ?? nowIso,
            'updated_at': t['updated_at']?.toString() ?? nowIso,
            'deleted_at': null,
            'last_synced_at': nowIso,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // --- Comments ---
        for (final cm
            in (body['comments'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final serverId = cm['id'].toString();
          final existing = await txn.query(
            'local_comments',
            where: 'account_user_id = ? AND server_id = ?',
            whereArgs: [userId, serverId],
          );
          if (existing.isNotEmpty &&
              existing.first['sync_status'] != SyncStatus.synced.value) {
            continue; // Preserve unsynced local changes
          }
          final projectServerId = cm['board_public_id']?.toString();
          final cardServerId = cm['card_public_id']?.toString();
          final projectLocalId =
              await _resolveLocalId(
                txn,
                userId,
                'local_projects',
                projectServerId,
              ) ??
              'srv_proj_$projectServerId';
          final cardLocalId = await _resolveLocalId(
            txn,
            userId,
            'local_tasks',
            cardServerId,
          );
          final localId = existing.isNotEmpty
              ? existing.first['local_id'] as String
              : (cm['client_local_id'] as String? ?? 'srv_cmt_$serverId');
          await txn.insert('local_comments', {
            'local_id': localId,
            'server_id': serverId,
            'account_user_id': userId,
            'project_local_id': projectLocalId,
            'project_server_id': projectServerId,
            'card_local_id': cardLocalId,
            'card_server_id': cardServerId,
            'author_id': cm['user_public_id']?.toString() ?? '',
            'message': cm['message'] ?? '',
            'version': (cm['version'] as num?)?.toInt() ?? 1,
            'sync_status': SyncStatus.synced.value,
            'created_at': cm['created_at']?.toString() ?? nowIso,
            'updated_at': cm['updated_at']?.toString() ?? nowIso,
            'deleted_at': null,
            'last_synced_at': nowIso,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // --- Official Team Activity Feed logs ---
        for (final a
            in (body['activities'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final serverId = a['id'].toString();
          final clientOpId = a['client_operation_id'] as String?;
          if (clientOpId != null && clientOpId.isNotEmpty) {
            await txn.delete(
              'local_activities',
              where: 'account_user_id = ? AND client_operation_id = ?',
              whereArgs: [userId, clientOpId],
            );
          }
          final projectServerId = (a['board_public_id'] ?? a['project_id'])
              ?.toString();
          final projectLocalId =
              await _resolveLocalId(
                txn,
                userId,
                'local_projects',
                projectServerId,
              ) ??
              'srv_proj_$projectServerId';
          await txn.insert('local_activities', {
            'local_id': 'srv_act_$serverId',
            'server_id': serverId,
            'client_operation_id': clientOpId,
            'account_user_id': userId,
            'project_local_id': projectLocalId,
            'project_server_id': projectServerId,
            'actor_id': a['actor_id']?.toString() ?? '',
            'actor_name': a['actor_name']?.toString() ?? 'Team Member',
            'action': a['action']?.toString() ?? 'activity',
            'summary': a['summary']?.toString() ?? '',
            'is_pending_local': 0,
            'created_at': a['created_at']?.toString() ?? nowIso,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        // --- Tombstones: deleted server items never resurrect locally ---
        for (final tomb
            in (body['tombstones'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final type = EntityType.fromString(tomb['entity_type'] as String);
          final serverId = (tomb['public_id'] ?? tomb['server_id']).toString();
          await txn.delete(
            _tableForEntity(type),
            where: 'account_user_id = ? AND server_id = ? AND sync_status = ?',
            whereArgs: [userId, serverId, SyncStatus.synced.value],
          );
        }

        // Advance cursor atomically
        await txn.insert('sync_metadata', {
          'account_user_id': userId,
          'last_pull_cursor': nextCursor,
          'last_synced_at': nowIso,
          'last_sync_error': null,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });

      cursor = nextCursor;
    }

    return true;
  }

  Future<String?> _resolveLocalId(
    Transaction txn,
    String userId,
    String table,
    String? serverId,
  ) async {
    if (serverId == null || serverId.isEmpty) return null;
    final rows = await txn.query(
      table,
      columns: ['local_id'],
      where: 'account_user_id = ? AND server_id = ?',
      whereArgs: [userId, serverId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['local_id'] as String?;
  }

  /// Conflict Resolution Option 1: Accept server version and discard conflicting local edit.
  Future<void> resolveConflictKeepServer(SyncConflict conflict) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await localDb.runInTransaction((txn) async {
      final table = _tableForEntity(conflict.entityType);
      if (conflict.serverRecord['deleted_at'] != null) {
        await txn.delete(
          table,
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [conflict.entityLocalId, conflict.accountUserId],
        );
      } else {
        final update = <String, Object?>{
          'version': conflict.serverVersion,
          'sync_status': SyncStatus.synced.value,
          'last_synced_at': nowIso,
        };
        for (final k in _recordFieldsFor(conflict.entityType)) {
          if (conflict.serverRecord.containsKey(k)) {
            update[k] = conflict.serverRecord[k];
          }
        }
        await txn.update(
          table,
          update,
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [conflict.entityLocalId, conflict.accountUserId],
        );
      }
      await txn.delete(
        'sync_queue',
        where: 'operation_id = ?',
        whereArgs: [conflict.operationId],
      );
      await txn.delete(
        'sync_conflicts',
        where: 'conflict_id = ?',
        whereArgs: [conflict.conflictId],
      );
    });
  }

  /// Conflict Resolution Option 2/3: Keep local or custom merged payload on top of latest server version and re-sync.
  Future<void> resolveConflictWithPayload(
    SyncConflict conflict,
    Map<String, dynamic> resolvedPayload,
  ) async {
    final newOpId = _uuid.v4();
    await localDb.runInTransaction((txn) async {
      await txn.update(
        'sync_queue',
        {
          'operation_id': newOpId,
          'idempotency_key': 'idem_$newOpId',
          'base_version': conflict.serverVersion,
          'base_snapshot_json': jsonEncode(conflict.serverRecord),
          'payload_json': jsonEncode(resolvedPayload),
          'changed_fields_json': jsonEncode(resolvedPayload.keys.toList()),
          'status': SyncQueueStatus.pending.value,
          'retry_count': 0,
          'next_retry_at': null,
          'last_error': null,
        },
        where: 'operation_id = ?',
        whereArgs: [conflict.operationId],
      );
      await txn.update(
        _tableForEntity(conflict.entityType),
        {
          'version': conflict.serverVersion,
          'sync_status': SyncStatus.pendingUpdate.value,
        },
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [conflict.entityLocalId, conflict.accountUserId],
      );
      await txn.delete(
        'sync_conflicts',
        where: 'conflict_id = ?',
        whereArgs: [conflict.conflictId],
      );
    });

    unawaited(triggerSync(reason: 'conflict_resolved'));
  }

  static List<String> _recordFieldsFor(EntityType type) {
    switch (type) {
      case EntityType.board:
        return ['title', 'description', 'due_date'];
      case EntityType.list:
        return ['title', 'position'];
      case EntityType.card:
        return ['title', 'description', 'due_date', 'position'];
      case EntityType.comment:
        return ['message'];
    }
  }

  static String _tableForEntity(EntityType type) {
    switch (type) {
      case EntityType.board:
        return 'local_projects';
      case EntityType.list:
        return 'local_lists';
      case EntityType.card:
        return 'local_tasks';
      case EntityType.comment:
        return 'local_comments';
    }
  }

  Future<void> dispose() async {
    WidgetsBinding.instance.removeObserver(this);
    await _connSub?.cancel();
    await _syncCompletedController.close();
  }
}
