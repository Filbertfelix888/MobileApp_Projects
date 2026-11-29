import 'package:uuid/uuid.dart';

import 'local_database.dart';
import 'sync_models.dart';
import 'sync_queue_service.dart';

/// Offline-first repository untuk Project (= board), List, Task (= card),
/// dan overlay Team Activity Feed.
///
/// Setiap mutasi menulis secara atomik ke SQLite + `sync_queue` + aktivitas
/// lokal pending, sehingga UI langsung ter-update dan perubahan tersimpan
/// walau aplikasi ditutup atau tidak ada internet.
class OfflineProjectRepository {
  final LocalDatabase _localDb;
  final SyncQueueService _queueService;
  final Uuid _uuid;

  OfflineProjectRepository({
    required LocalDatabase localDb,
    required SyncQueueService queueService,
    Uuid? uuid,
  }) : _localDb = localDb,
       _queueService = queueService,
       _uuid = uuid ?? const Uuid();

  // ---------------------------------------------------------------------------
  // PROJECTS (= boards)
  // ---------------------------------------------------------------------------

  Future<List<LocalProject>> getProjects({
    required String accountUserId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_projects',
      where: 'account_user_id = ? AND deleted_at IS NULL',
      whereArgs: [accountUserId],
      orderBy: 'updated_at DESC',
    );
    return rows.map(LocalProject.fromDbMap).toList();
  }

  Future<LocalProject> createProject({
    required String accountUserId,
    required String actorName,
    required String title,
    String description = '',
    DateTime? dueDate,
  }) async {
    if (title.trim().isEmpty) {
      throw ArgumentError('Judul project tidak boleh kosong.');
    }
    final now = DateTime.now().toUtc();
    final localId = 'local_proj_${_uuid.v4()}';
    final opId = _uuid.v4();

    final project = LocalProject(
      localId: localId,
      accountUserId: accountUserId,
      title: title.trim(),
      description: description,
      dueDate: dueDate,
      version: 1,
      syncStatus: SyncStatus.pendingCreate,
      createdAt: now,
      updatedAt: now,
    );

    final queueItem = SyncQueueItem(
      operationId: opId,
      idempotencyKey: 'idem_$opId',
      accountUserId: accountUserId,
      projectLocalId: localId,
      entityType: EntityType.board,
      entityLocalId: localId,
      operationType: SyncOperationType.create,
      baseVersion: 0,
      payload: project.toPayload(),
      createdAt: now,
    );

    await _localDb.runInTransaction((txn) async {
      await txn.insert('local_projects', project.toDbMap());
      await _queueService.enqueueInTransaction(txn, queueItem);
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: localId,
          opId: opId,
          action: 'project_created',
          summary: 'Membuat project "${project.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
    });

    return project;
  }

  Future<LocalProject> updateProject({
    required String accountUserId,
    required String actorName,
    required String projectLocalId,
    String? title,
    String? description,
    DateTime? dueDate,
  }) async {
    return _localDb.runInTransaction((txn) async {
      final rows = await txn.query(
        'local_projects',
        where: 'local_id = ? AND account_user_id = ? AND deleted_at IS NULL',
        whereArgs: [projectLocalId, accountUserId],
      );
      if (rows.isEmpty) {
        throw StateError('Project tidak ditemukan di database lokal.');
      }
      final current = LocalProject.fromDbMap(rows.first);
      final baseSnapshot = current.toPayload();
      final changedFields = <String>[];
      final delta = <String, dynamic>{};

      if (title != null && title.trim() != current.title) {
        changedFields.add('title');
        delta['title'] = title.trim();
      }
      if (description != null && description != current.description) {
        changedFields.add('description');
        delta['description'] = description;
      }
      if (dueDate != null && dueDate != current.dueDate) {
        changedFields.add('due_date');
        delta['due_date'] = dueDate.toUtc().toIso8601String();
      }
      if (changedFields.isEmpty) return current;

      final now = DateTime.now().toUtc();
      final updated = current.copyWith(
        title: title?.trim(),
        description: description,
        dueDate: dueDate,
        syncStatus: current.syncStatus == SyncStatus.pendingCreate
            ? SyncStatus.pendingCreate
            : SyncStatus.pendingUpdate,
        updatedAt: now,
      );

      final opId = _uuid.v4();
      await txn.update(
        'local_projects',
        updated.toDbMap(),
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [current.localId, accountUserId],
      );
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: current.localId,
          projectServerId: current.serverId,
          entityType: EntityType.board,
          entityLocalId: current.localId,
          entityServerId: current.serverId,
          operationType: SyncOperationType.update,
          baseVersion: current.version,
          baseSnapshot: baseSnapshot,
          changedFields: changedFields,
          payload: delta,
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: current.localId,
          projectServerId: current.serverId,
          opId: opId,
          action: 'project_updated',
          summary: 'Memperbarui project "${updated.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
      return updated;
    });
  }

  Future<void> deleteProject({
    required String accountUserId,
    required String projectLocalId,
  }) async {
    await _deleteEntity(
      accountUserId: accountUserId,
      table: 'local_projects',
      entityType: EntityType.board,
      entityLocalId: projectLocalId,
      projectLocalId: projectLocalId,
    );
  }

  // ---------------------------------------------------------------------------
  // LISTS
  // ---------------------------------------------------------------------------

  Future<List<LocalList>> getListsForProject({
    required String accountUserId,
    required String projectLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_lists',
      where:
          'account_user_id = ? AND project_local_id = ? AND deleted_at IS NULL',
      whereArgs: [accountUserId, projectLocalId],
      orderBy: 'position ASC, created_at ASC',
    );
    return rows.map(LocalList.fromDbMap).toList();
  }

  Future<LocalList> createList({
    required String accountUserId,
    required String actorName,
    required String projectLocalId,
    String? projectServerId,
    required String title,
    int position = 0,
  }) async {
    if (title.trim().isEmpty) {
      throw ArgumentError('Judul list tidak boleh kosong.');
    }
    final now = DateTime.now().toUtc();
    final localId = 'local_list_${_uuid.v4()}';
    final opId = _uuid.v4();

    final list = LocalList(
      localId: localId,
      accountUserId: accountUserId,
      projectLocalId: projectLocalId,
      projectServerId: projectServerId,
      title: title.trim(),
      position: position,
      version: 1,
      syncStatus: SyncStatus.pendingCreate,
      createdAt: now,
      updatedAt: now,
    );

    await _localDb.runInTransaction((txn) async {
      await txn.insert('local_lists', list.toDbMap());
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          entityType: EntityType.list,
          entityLocalId: localId,
          parentLocalId: projectLocalId,
          parentServerId: projectServerId,
          operationType: SyncOperationType.create,
          baseVersion: 0,
          payload: list.toPayload(),
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          opId: opId,
          action: 'list_created',
          summary: 'Membuat list "${list.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
    });

    return list;
  }

  Future<LocalList> updateList({
    required String accountUserId,
    required String actorName,
    required String listLocalId,
    String? title,
    int? position,
  }) async {
    return _localDb.runInTransaction((txn) async {
      final rows = await txn.query(
        'local_lists',
        where: 'local_id = ? AND account_user_id = ? AND deleted_at IS NULL',
        whereArgs: [listLocalId, accountUserId],
      );
      if (rows.isEmpty) {
        throw StateError('List tidak ditemukan di database lokal.');
      }
      final current = LocalList.fromDbMap(rows.first);
      final baseSnapshot = current.toPayload();
      final changedFields = <String>[];
      final delta = <String, dynamic>{};

      if (title != null && title.trim() != current.title) {
        changedFields.add('title');
        delta['title'] = title.trim();
      }
      if (position != null && position != current.position) {
        changedFields.add('position');
        delta['position'] = position;
      }
      if (changedFields.isEmpty) return current;

      final now = DateTime.now().toUtc();
      final updated = current.copyWith(
        title: title?.trim(),
        position: position,
        syncStatus: current.syncStatus == SyncStatus.pendingCreate
            ? SyncStatus.pendingCreate
            : SyncStatus.pendingUpdate,
        updatedAt: now,
      );

      final opId = _uuid.v4();
      await txn.update(
        'local_lists',
        updated.toDbMap(),
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [current.localId, accountUserId],
      );
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          entityType: EntityType.list,
          entityLocalId: current.localId,
          entityServerId: current.serverId,
          parentLocalId: current.projectLocalId,
          parentServerId: current.projectServerId,
          operationType: SyncOperationType.update,
          baseVersion: current.version,
          baseSnapshot: baseSnapshot,
          changedFields: changedFields,
          payload: delta,
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          opId: opId,
          action: 'list_updated',
          summary: 'Memperbarui list "${updated.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
      return updated;
    });
  }

  Future<void> deleteList({
    required String accountUserId,
    required String listLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_lists',
      where: 'local_id = ? AND account_user_id = ?',
      whereArgs: [listLocalId, accountUserId],
    );
    if (rows.isEmpty) return;
    final list = LocalList.fromDbMap(rows.first);
    await _deleteEntity(
      accountUserId: accountUserId,
      table: 'local_lists',
      entityType: EntityType.list,
      entityLocalId: listLocalId,
      projectLocalId: list.projectLocalId,
      projectServerId: list.projectServerId,
      parentLocalId: list.projectLocalId,
      parentServerId: list.projectServerId,
    );
  }

  // ---------------------------------------------------------------------------
  // TASKS (= cards)
  // ---------------------------------------------------------------------------

  /// Reads all non-deleted tasks for a project, strictly isolated by `accountUserId`.
  Future<List<LocalTask>> getTasksForProject({
    required String accountUserId,
    required String projectLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_tasks',
      where:
          'account_user_id = ? AND project_local_id = ? AND deleted_at IS NULL',
      whereArgs: [accountUserId, projectLocalId],
      orderBy: 'position ASC, updated_at DESC',
    );
    return rows.map(LocalTask.fromDbMap).toList();
  }

  /// Creates a task offline or online: writes locally as PENDING_CREATE and enqueues sync.
  Future<LocalTask> createTask({
    required String accountUserId,
    required String actorName,
    required String projectLocalId,
    String? projectServerId,
    String? listLocalId,
    String? listServerId,
    required String title,
    String description = '',
    DateTime? dueDate,
    int position = 0,
  }) async {
    if (title.trim().isEmpty) {
      throw ArgumentError('Judul task tidak boleh kosong.');
    }

    final now = DateTime.now().toUtc();
    final localId = 'local_task_${_uuid.v4()}';
    final opId = _uuid.v4();

    final task = LocalTask(
      localId: localId,
      accountUserId: accountUserId,
      projectLocalId: projectLocalId,
      projectServerId: projectServerId,
      listLocalId: listLocalId,
      listServerId: listServerId,
      title: title.trim(),
      description: description,
      dueDate: dueDate,
      position: position,
      version: 1,
      syncStatus: SyncStatus.pendingCreate,
      createdAt: now,
      updatedAt: now,
    );

    await _localDb.runInTransaction((txn) async {
      await txn.insert('local_tasks', task.toDbMap());
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          entityType: EntityType.card,
          entityLocalId: localId,
          parentLocalId: listLocalId,
          parentServerId: listServerId,
          operationType: SyncOperationType.create,
          baseVersion: 0,
          payload: task.toPayload(),
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          opId: opId,
          action: 'card_created',
          summary: 'Membuat kartu "${task.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
    });

    return task;
  }

  /// Updates a task. Captures `baseSnapshot` and `changedFields` so the
  /// backend can perform safe field-level auto-merge. Perpindahan list
  /// dilakukan lewat [newListLocalId]/[newListServerId] (payload `list_id`).
  Future<LocalTask> updateTask({
    required String accountUserId,
    required String actorName,
    required String taskLocalId,
    String? title,
    String? description,
    DateTime? dueDate,
    int? position,
    String? newListLocalId,
    String? newListServerId,
  }) async {
    return _localDb.runInTransaction((txn) async {
      final rows = await txn.query(
        'local_tasks',
        where: 'local_id = ? AND account_user_id = ? AND deleted_at IS NULL',
        whereArgs: [taskLocalId, accountUserId],
      );
      if (rows.isEmpty) {
        throw StateError('Task tidak ditemukan di database lokal.');
      }

      final current = LocalTask.fromDbMap(rows.first);
      final baseSnapshot = current.toPayload();
      final changedFields = <String>[];
      final deltaPayload = <String, dynamic>{};

      if (title != null && title.trim() != current.title) {
        changedFields.add('title');
        deltaPayload['title'] = title.trim();
      }
      if (description != null && description != current.description) {
        changedFields.add('description');
        deltaPayload['description'] = description;
      }
      if (dueDate != null && dueDate != current.dueDate) {
        changedFields.add('due_date');
        deltaPayload['due_date'] = dueDate.toUtc().toIso8601String();
      }
      if (position != null && position != current.position) {
        changedFields.add('position');
        deltaPayload['position'] = position;
      }
      if (newListLocalId != null && newListLocalId != current.listLocalId) {
        changedFields.add('list_id');
        if (newListServerId != null) {
          deltaPayload['list_id'] = newListServerId;
        }
      }

      if (changedFields.isEmpty) return current;

      final now = DateTime.now().toUtc();
      final updated = current.copyWith(
        title: title?.trim(),
        description: description,
        dueDate: dueDate,
        position: position,
        listLocalId: newListLocalId,
        listServerId: newListServerId,
        syncStatus: current.syncStatus == SyncStatus.pendingCreate
            ? SyncStatus.pendingCreate
            : SyncStatus.pendingUpdate,
        updatedAt: now,
      );

      final opId = _uuid.v4();
      await txn.update(
        'local_tasks',
        updated.toDbMap(),
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [current.localId, accountUserId],
      );
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          entityType: EntityType.card,
          entityLocalId: current.localId,
          entityServerId: current.serverId,
          parentLocalId: newListLocalId ?? current.listLocalId,
          parentServerId: newListServerId ?? current.listServerId,
          operationType: SyncOperationType.update,
          baseVersion: current.version,
          baseSnapshot: baseSnapshot,
          changedFields: changedFields,
          payload: deltaPayload,
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          opId: opId,
          action: 'card_updated',
          summary: 'Memperbarui kartu "${updated.title}" (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );

      return updated;
    });
  }

  /// Soft-deletes a task offline (tombstone) and enqueues PENDING_DELETE.
  /// If the task was created offline and never synced, cancels the CREATE
  /// and removes it cleanly.
  Future<void> deleteTask({
    required String accountUserId,
    required String taskLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_tasks',
      where: 'local_id = ? AND account_user_id = ?',
      whereArgs: [taskLocalId, accountUserId],
    );
    if (rows.isEmpty) return;
    final task = LocalTask.fromDbMap(rows.first);
    await _deleteEntity(
      accountUserId: accountUserId,
      table: 'local_tasks',
      entityType: EntityType.card,
      entityLocalId: taskLocalId,
      projectLocalId: task.projectLocalId,
      projectServerId: task.projectServerId,
      parentLocalId: task.listLocalId,
      parentServerId: task.listServerId,
    );
  }

  // ---------------------------------------------------------------------------
  // COMMENTS (komentar kartu)
  // ---------------------------------------------------------------------------

  /// Reads all non-deleted comments for a card, strictly isolated by `accountUserId`.
  Future<List<LocalComment>> getCommentsForCard({
    required String accountUserId,
    required String cardLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_comments',
      where: 'account_user_id = ? AND card_local_id = ? AND deleted_at IS NULL',
      whereArgs: [accountUserId, cardLocalId],
      orderBy: 'created_at ASC',
    );
    return rows.map(LocalComment.fromDbMap).toList();
  }

  /// Creates a comment offline or online: writes locally as PENDING_CREATE and enqueues sync.
  Future<LocalComment> createComment({
    required String accountUserId,
    required String actorName,
    required String projectLocalId,
    String? projectServerId,
    String? cardLocalId,
    String? cardServerId,
    required String message,
  }) async {
    if (message.trim().isEmpty) {
      throw ArgumentError('Komentar tidak boleh kosong.');
    }

    final now = DateTime.now().toUtc();
    final localId = 'local_comment_${_uuid.v4()}';
    final opId = _uuid.v4();

    final comment = LocalComment(
      localId: localId,
      accountUserId: accountUserId,
      projectLocalId: projectLocalId,
      projectServerId: projectServerId,
      cardLocalId: cardLocalId,
      cardServerId: cardServerId,
      authorId: accountUserId,
      message: message.trim(),
      version: 1,
      syncStatus: SyncStatus.pendingCreate,
      createdAt: now,
      updatedAt: now,
    );

    await _localDb.runInTransaction((txn) async {
      await txn.insert('local_comments', comment.toDbMap());
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          entityType: EntityType.comment,
          entityLocalId: localId,
          parentLocalId: cardLocalId,
          parentServerId: cardServerId,
          operationType: SyncOperationType.create,
          baseVersion: 0,
          payload: comment.toPayload(),
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          opId: opId,
          action: 'comment_created',
          summary: 'Menambahkan komentar pada kartu (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );
    });

    return comment;
  }

  /// Updates a comment's message. Captures `baseSnapshot` and
  /// `changedFields` so the backend can perform safe field-level auto-merge.
  Future<LocalComment> updateComment({
    required String accountUserId,
    required String actorName,
    required String commentLocalId,
    required String message,
  }) async {
    return _localDb.runInTransaction((txn) async {
      final rows = await txn.query(
        'local_comments',
        where: 'local_id = ? AND account_user_id = ? AND deleted_at IS NULL',
        whereArgs: [commentLocalId, accountUserId],
      );
      if (rows.isEmpty) {
        throw StateError('Komentar tidak ditemukan di database lokal.');
      }

      final current = LocalComment.fromDbMap(rows.first);
      if (message.trim() == current.message) return current;

      final now = DateTime.now().toUtc();
      final updated = current.copyWith(
        message: message.trim(),
        syncStatus: current.syncStatus == SyncStatus.pendingCreate
            ? SyncStatus.pendingCreate
            : SyncStatus.pendingUpdate,
        updatedAt: now,
      );

      final opId = _uuid.v4();
      await txn.update(
        'local_comments',
        updated.toDbMap(),
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [current.localId, accountUserId],
      );
      await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          entityType: EntityType.comment,
          entityLocalId: current.localId,
          entityServerId: current.serverId,
          parentLocalId: current.cardLocalId,
          parentServerId: current.cardServerId,
          operationType: SyncOperationType.update,
          baseVersion: current.version,
          baseSnapshot: current.toPayload(),
          changedFields: const ['message'],
          payload: {'message': message.trim()},
          createdAt: now,
        ),
      );
      await txn.insert(
        'local_activities',
        _pendingActivity(
          accountUserId: accountUserId,
          actorName: actorName,
          projectLocalId: current.projectLocalId,
          projectServerId: current.projectServerId,
          opId: opId,
          action: 'comment_updated',
          summary: 'Memperbarui komentar pada kartu (menunggu sinkron)',
          now: now,
        ).toDbMap(),
      );

      return updated;
    });
  }

  /// Soft-deletes a comment offline (tombstone) and enqueues PENDING_DELETE.
  Future<void> deleteComment({
    required String accountUserId,
    required String commentLocalId,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_comments',
      where: 'local_id = ? AND account_user_id = ?',
      whereArgs: [commentLocalId, accountUserId],
    );
    if (rows.isEmpty) return;
    final comment = LocalComment.fromDbMap(rows.first);
    await _deleteEntity(
      accountUserId: accountUserId,
      table: 'local_comments',
      entityType: EntityType.comment,
      entityLocalId: commentLocalId,
      projectLocalId: comment.projectLocalId,
      projectServerId: comment.projectServerId,
      parentLocalId: comment.cardLocalId,
      parentServerId: comment.cardServerId,
    );
  }

  // ---------------------------------------------------------------------------
  // SHARED DELETE / READS
  // ---------------------------------------------------------------------------

  Future<void> _deleteEntity({
    required String accountUserId,
    required String table,
    required EntityType entityType,
    required String entityLocalId,
    required String projectLocalId,
    String? projectServerId,
    String? parentLocalId,
    String? parentServerId,
  }) async {
    await _localDb.runInTransaction((txn) async {
      final rows = await txn.query(
        table,
        where: 'local_id = ? AND account_user_id = ?',
        whereArgs: [entityLocalId, accountUserId],
      );
      if (rows.isEmpty) return;

      final now = DateTime.now().toUtc();
      final opId = _uuid.v4();
      final serverId = rows.first['server_id'] as String?;
      final version = (rows.first['version'] as num?)?.toInt() ?? 1;

      final stillQueued = await _queueService.enqueueInTransaction(
        txn,
        SyncQueueItem(
          operationId: opId,
          idempotencyKey: 'idem_$opId',
          accountUserId: accountUserId,
          projectLocalId: projectLocalId,
          projectServerId: projectServerId,
          entityType: entityType,
          entityLocalId: entityLocalId,
          entityServerId: serverId,
          parentLocalId: parentLocalId,
          parentServerId: parentServerId,
          operationType: SyncOperationType.delete,
          baseVersion: version,
          payload: const {},
          createdAt: now,
        ),
      );

      if (!stillQueued) {
        // Created offline and deleted before sync -> purge locally
        await txn.delete(
          table,
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [entityLocalId, accountUserId],
        );
      } else {
        await txn.update(
          table,
          {
            'deleted_at': now.toIso8601String(),
            'sync_status': SyncStatus.pendingDelete.value,
            'updated_at': now.toIso8601String(),
          },
          where: 'local_id = ? AND account_user_id = ?',
          whereArgs: [entityLocalId, accountUserId],
        );
      }
    });
  }

  LocalActivityItem _pendingActivity({
    required String accountUserId,
    required String actorName,
    required String projectLocalId,
    String? projectServerId,
    required String opId,
    required String action,
    required String summary,
    required DateTime now,
  }) {
    return LocalActivityItem(
      localId: 'local_act_${_uuid.v4()}',
      clientOperationId: opId,
      accountUserId: accountUserId,
      projectLocalId: projectLocalId,
      projectServerId: projectServerId,
      actorId: accountUserId,
      actorName: actorName,
      action: action,
      summary: summary,
      isPendingLocal: true,
      createdAt: now,
    );
  }

  /// Reads cached Team Activity Feed items (official synced + pending local overlay).
  Future<List<LocalActivityItem>> getActivitiesForProject({
    required String accountUserId,
    required String projectLocalId,
    int limit = 50,
  }) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'local_activities',
      where: 'account_user_id = ? AND project_local_id = ?',
      whereArgs: [accountUserId, projectLocalId],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(LocalActivityItem.fromDbMap).toList();
  }

  /// Returns unresolved conflicts for the current user (persisted across app restarts).
  Future<List<SyncConflict>> getConflicts(String accountUserId) async {
    final db = await _localDb.database;
    final rows = await db.query(
      'sync_conflicts',
      where: 'account_user_id = ?',
      whereArgs: [accountUserId],
      orderBy: 'detected_at DESC',
    );
    return rows.map(SyncConflict.fromDbMap).toList();
  }
}
