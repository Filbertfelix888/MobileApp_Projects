import 'dart:async';

import 'package:flutter/foundation.dart';

import 'local_database.dart';
import 'sync_models.dart';
import 'offline_project_repository.dart';
import 'connectivity_service.dart';
import 'sync_engine.dart';
import 'sync_queue_service.dart';

/// UI-facing controller exposing reactive sync state for Offline Banner, Sync Status Badge,
/// Sync Center, and Conflict Resolution Sheet.
/// Compatible with Provider (`ChangeNotifierProvider`), Riverpod, or manual `ListenableBuilder`.
class SyncController extends ChangeNotifier {
  final LocalDatabase localDb;
  final SyncQueueService queueService;
  final ConnectivityService connectivityService;
  final SyncEngine syncEngine;
  final OfflineProjectRepository repository;

  String? _activeUserId;
  ConnectionStateStatus _connectionStatus = ConnectionStateStatus.offline;
  List<SyncQueueItem> _queueItems = const [];
  List<SyncConflict> _conflicts = const [];
  DateTime? _lastSyncedAt;
  int _sessionSyncedCount = 0;

  StreamSubscription<ConnectionStateStatus>? _connSub;
  StreamSubscription<SyncRunSummary>? _syncSub;

  SyncController({
    required this.localDb,
    required this.queueService,
    required this.connectivityService,
    required this.syncEngine,
    required this.repository,
  });

  ConnectionStateStatus get connectionStatus => _connectionStatus;
  List<SyncQueueItem> get queueItems => _queueItems;
  List<SyncConflict> get conflicts => _conflicts;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  int get sessionSyncedCount => _sessionSyncedCount;

  int get pendingCount => _queueItems
      .where(
        (e) =>
            e.status == SyncQueueStatus.pending ||
            e.status == SyncQueueStatus.inProgress,
      )
      .length;

  int get failedCount => _queueItems
      .where(
        (e) =>
            e.status == SyncQueueStatus.failed ||
            e.status == SyncQueueStatus.permanentFailure,
      )
      .length;

  int get conflictCount => _conflicts.length;

  bool get hasErrors => failedCount > 0 || conflictCount > 0;

  Future<void> initializeForUser(String userId) async {
    _activeUserId = userId;
    _connectionStatus = connectivityService.currentStatus;

    _connSub?.cancel();
    _connSub = connectivityService.statusStream.listen((status) {
      _connectionStatus = status;
      notifyListeners();
    });

    _syncSub?.cancel();
    _syncSub = syncEngine.onSyncCompleted.listen((summary) async {
      _sessionSyncedCount += summary.applied + summary.merged;
      await refreshState();
    });

    await refreshState();
  }

  Future<void> refreshState() async {
    final userId = _activeUserId;
    if (userId == null) return;

    _queueItems = await queueService.getAllOperationsForUser(userId);
    _conflicts = await repository.getConflicts(userId);

    final db = await localDb.database;
    final meta = await db.query(
      'sync_metadata',
      where: 'account_user_id = ?',
      whereArgs: [userId],
    );
    if (meta.isNotEmpty && meta.first['last_synced_at'] != null) {
      _lastSyncedAt = DateTime.tryParse(meta.first['last_synced_at'] as String);
    } else {
      _lastSyncedAt = null;
    }

    notifyListeners();
  }

  Future<SyncRunSummary> syncNow() async {
    final summary = await syncEngine.triggerSync(reason: 'user_sync_now');
    await refreshState();
    return summary;
  }

  Future<SyncRunSummary> retryFailed() async {
    final userId = _activeUserId;
    if (userId == null) return const SyncRunSummary();
    await queueService.resetFailedOperations(userId);
    await refreshState();
    return syncNow();
  }

  Future<void> resolveKeepServer(SyncConflict conflict) async {
    await syncEngine.resolveConflictKeepServer(conflict);
    await refreshState();
  }

  Future<void> resolveWithCustomPayload(
    SyncConflict conflict,
    Map<String, dynamic> payload,
  ) async {
    await syncEngine.resolveConflictWithPayload(conflict, payload);
    await refreshState();
  }

  /// Checks whether the current user has unsynced pending changes before logging out.
  Future<int> getUnsyncedCountForLogout() async {
    final userId = _activeUserId;
    if (userId == null) return 0;
    return queueService.countPendingForUser(userId);
  }

  /// Safe logout cleanup: clears read cache while preserving pending queue unless user confirms discard.
  Future<void> handleLogout({required bool discardPending}) async {
    final userId = _activeUserId;
    if (userId != null) {
      await localDb.clearUserCache(userId, discardPending: discardPending);
    }
    _activeUserId = null;
    _queueItems = const [];
    _conflicts = const [];
    _lastSyncedAt = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _syncSub?.cancel();
    super.dispose();
  }
}
