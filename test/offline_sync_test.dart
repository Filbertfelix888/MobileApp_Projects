import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:my_mobile_app/OfflineSync/local_database.dart';
import 'package:my_mobile_app/OfflineSync/offline_project_repository.dart';
import 'package:my_mobile_app/OfflineSync/sync_models.dart';
import 'package:my_mobile_app/OfflineSync/sync_queue_service.dart';

/// Test suite Offline Mode & Automatic Synchronization.
/// Memakai database SQLite in-memory (sqflite_common_ffi) dengan skema
/// yang sama persis dengan produksi (LocalDatabase.createSchema).
void main() {
  sqfliteFfiInit();

  late LocalDatabase localDb;
  late SyncQueueService queueService;
  late OfflineProjectRepository repo;

  setUp(() async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) => LocalDatabase.createSchema(db),
      ),
    );
    localDb = LocalDatabase(testDatabase: db);
    queueService = SyncQueueService(localDb);
    repo = OfflineProjectRepository(
      localDb: localDb,
      queueService: queueService,
    );
  });

  tearDown(() async {
    await localDb.close();
  });

  test(
    'Offline CREATE + UPDATE task menyatu jadi satu operasi CREATE',
    () async {
      final created = await repo.createTask(
        accountUserId: 'user_felix',
        actorName: 'Felix',
        projectLocalId: 'proj_1',
        projectServerId: 'srv_proj_1',
        title: 'Offline Task',
      );

      await repo.updateTask(
        accountUserId: 'user_felix',
        actorName: 'Felix',
        taskLocalId: created.localId,
        description: 'Diedit saat offline',
      );

      final tasks = await repo.getTasksForProject(
        accountUserId: 'user_felix',
        projectLocalId: 'proj_1',
      );
      expect(tasks.length, 1);
      expect(tasks.first.description, 'Diedit saat offline');
      expect(tasks.first.syncStatus, SyncStatus.pendingCreate);

      final queue = await queueService.getAllOperationsForUser('user_felix');
      expect(
        queue.length,
        1,
        reason: 'CREATE + UPDATE harus menyatu menjadi 1 operasi',
      );
      expect(queue.first.operationType, SyncOperationType.create);
      expect(queue.first.payload['description'], 'Diedit saat offline');
    },
  );

  test(
    'Offline CREATE + DELETE task saling membatalkan tanpa ke server',
    () async {
      final created = await repo.createTask(
        accountUserId: 'user_felix',
        actorName: 'Felix',
        projectLocalId: 'proj_1',
        title: 'Task sementara',
      );

      await repo.deleteTask(
        accountUserId: 'user_felix',
        taskLocalId: created.localId,
      );

      final tasks = await repo.getTasksForProject(
        accountUserId: 'user_felix',
        projectLocalId: 'proj_1',
      );
      expect(tasks, isEmpty);

      final queue = await queueService.getAllOperationsForUser('user_felix');
      expect(
        queue,
        isEmpty,
        reason: 'CREATE + DELETE harus saling membatalkan',
      );
    },
  );

  test('Isolasi multi-akun: cache akun A tidak bocor ke akun B', () async {
    await repo.createTask(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      projectLocalId: 'proj_shared',
      title: 'Task privat Felix',
    );

    final justynTasks = await repo.getTasksForProject(
      accountUserId: 'user_justyn',
      projectLocalId: 'proj_shared',
    );
    expect(
      justynTasks,
      isEmpty,
      reason: 'Akun B tidak boleh melihat cache lokal akun A',
    );

    final justynQueue = await queueService.getAllOperationsForUser(
      'user_justyn',
    );
    expect(
      justynQueue,
      isEmpty,
      reason: 'Akun B tidak boleh menyinkron antrean akun A',
    );
  });

  test('Aktivitas lokal pending muncul di feed saat offline', () async {
    await repo.createTask(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      projectLocalId: 'proj_1',
      title: 'Bangun Offline Feed',
    );

    final activities = await repo.getActivitiesForProject(
      accountUserId: 'user_felix',
      projectLocalId: 'proj_1',
    );
    expect(activities.length, 1);
    expect(activities.first.isPendingLocal, isTrue);
    expect(activities.first.action, 'card_created');
    expect(activities.first.summary, contains('menunggu sinkron'));
  });

  test('Urutan dependensi antrean: board -> list -> card -> comment', () async {
    final project = await repo.createProject(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      title: 'Project Offline',
    );
    final list = await repo.createList(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      projectLocalId: project.localId,
      title: 'To Do',
    );
    final task = await repo.createTask(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      projectLocalId: project.localId,
      listLocalId: list.localId,
      title: 'Task pertama',
    );
    await repo.createComment(
      accountUserId: 'user_felix',
      actorName: 'Felix',
      projectLocalId: project.localId,
      cardLocalId: task.localId,
      message: 'Komentar pertama',
    );

    final ready = await queueService.getReadyOperations('user_felix');
    expect(ready.length, 4);
    expect(ready[0].entityType, EntityType.board);
    expect(ready[1].entityType, EntityType.list);
    expect(ready[2].entityType, EntityType.card);
    expect(ready[3].entityType, EntityType.comment);
    // Protokol push memakai nama field template v2.
    final pushJson = ready[3].toPushJson();
    expect(pushJson['entity_type'], 'comment');
    expect(pushJson['board_local_id'], project.localId);
    expect(pushJson['payload']['message'], 'Komentar pertama');

    final comments = await repo.getCommentsForCard(
      accountUserId: 'user_felix',
      cardLocalId: task.localId,
    );
    expect(comments.length, 1);
    expect(comments.first.syncStatus, SyncStatus.pendingCreate);
  });

  test(
    'UPDATE lalu DELETE pada task tersinkron menjadi satu operasi DELETE',
    () async {
      // Sisipkan task yang sudah tersinkron (punya server_id) secara langsung.
      final db = await localDb.database;
      final now = DateTime.now().toUtc().toIso8601String();
      await db.insert('local_tasks', {
        'local_id': 'task_synced_1',
        'server_id': 'srv_task_1',
        'account_user_id': 'user_felix',
        'project_local_id': 'proj_1',
        'project_server_id': 'srv_proj_1',
        'title': 'Task lama',
        'description': '',
        'version': 3,
        'sync_status': 'SYNCED',
        'created_at': now,
        'updated_at': now,
      });

      await repo.updateTask(
        accountUserId: 'user_felix',
        actorName: 'Felix',
        taskLocalId: 'task_synced_1',
        title: 'Task lama (revisi)',
      );
      await repo.deleteTask(
        accountUserId: 'user_felix',
        taskLocalId: 'task_synced_1',
      );

      final queue = await queueService.getAllOperationsForUser('user_felix');
      expect(queue.length, 1);
      expect(queue.first.operationType, SyncOperationType.delete);
      expect(
        queue.first.baseVersion,
        3,
        reason: 'base_version operasi awal harus dipertahankan',
      );
    },
  );
}
