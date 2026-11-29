import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Single SQLite local database for Offline Mode & Automatic Synchronization.
/// - Strict multi-account isolation via `account_user_id` on every table.
/// - Never stores passwords or auth tokens (those stay in SessionManager).
/// - Di aplikasi ini board adalah project, jadi tabel cache-nya adalah
///   local_projects (= board), local_lists, dan local_tasks (= card).
class LocalDatabase {
  static const String _dbName = 'project_management_offline.db';
  static const int _schemaVersion = 1;

  Database? _db;

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    _db = await _initDatabase();
    return _db!;
  }

  /// Optional test constructor to inject an in-memory `sqflite_common_ffi` database.
  LocalDatabase({Database? testDatabase}) : _db = testDatabase;

  Future<Database> _initDatabase() async {
    final dbPath = await getDatabasesPath();
    final fullPath = p.join(dbPath, _dbName);
    return openDatabase(
      fullPath,
      version: _schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        // PRAGMA yang mengembalikan baris harus lewat rawQuery di Android.
        await db.rawQuery('PRAGMA journal_mode = WAL');
      },
      onCreate: (db, version) => createSchema(db),
    );
  }

  /// Membuat seluruh tabel cache + antrean sync. Dipakai onCreate dan test.
  static Future<void> createSchema(DatabaseExecutor db) async {
    // 1. Projects (= boards)
    await db.execute('''
      CREATE TABLE local_projects (
        local_id TEXT PRIMARY KEY,
        server_id TEXT,
        account_user_id TEXT NOT NULL,
        title TEXT NOT NULL,
        description TEXT DEFAULT '',
        due_date TEXT,
        version INTEGER NOT NULL DEFAULT 1,
        sync_status TEXT NOT NULL DEFAULT 'SYNCED',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        last_synced_at TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_projects_user ON local_projects(account_user_id, deleted_at)',
    );
    await db.execute(
      'CREATE INDEX idx_projects_server ON local_projects(account_user_id, server_id)',
    );

    // 2. Board Lists
    await db.execute('''
      CREATE TABLE local_lists (
        local_id TEXT PRIMARY KEY,
        server_id TEXT,
        account_user_id TEXT NOT NULL,
        project_local_id TEXT NOT NULL,
        project_server_id TEXT,
        title TEXT NOT NULL,
        position INTEGER DEFAULT 0,
        version INTEGER NOT NULL DEFAULT 1,
        sync_status TEXT NOT NULL DEFAULT 'SYNCED',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        last_synced_at TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_lists_project ON local_lists(account_user_id, project_local_id)',
    );

    // 3. Tasks (= cards)
    await db.execute('''
      CREATE TABLE local_tasks (
        local_id TEXT PRIMARY KEY,
        server_id TEXT,
        account_user_id TEXT NOT NULL,
        project_local_id TEXT NOT NULL,
        project_server_id TEXT,
        list_local_id TEXT,
        list_server_id TEXT,
        title TEXT NOT NULL,
        description TEXT DEFAULT '',
        due_date TEXT,
        position INTEGER DEFAULT 0,
        version INTEGER NOT NULL DEFAULT 1,
        sync_status TEXT NOT NULL DEFAULT 'SYNCED',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        last_synced_at TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_tasks_project ON local_tasks(account_user_id, project_local_id, deleted_at)',
    );
    await db.execute(
      'CREATE INDEX idx_tasks_server ON local_tasks(account_user_id, server_id)',
    );

    // 3b. Card Comments
    await db.execute('''
      CREATE TABLE local_comments (
        local_id TEXT PRIMARY KEY,
        server_id TEXT,
        account_user_id TEXT NOT NULL,
        project_local_id TEXT NOT NULL,
        project_server_id TEXT,
        card_local_id TEXT,
        card_server_id TEXT,
        author_id TEXT NOT NULL DEFAULT '',
        message TEXT NOT NULL DEFAULT '',
        version INTEGER NOT NULL DEFAULT 1,
        sync_status TEXT NOT NULL DEFAULT 'SYNCED',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        last_synced_at TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_comments_card ON local_comments(account_user_id, card_local_id, deleted_at)',
    );
    await db.execute(
      'CREATE INDEX idx_comments_server ON local_comments(account_user_id, server_id)',
    );

    // 4. Team Activity Feed Cache (Official + Pending Local overlay)
    await db.execute('''
      CREATE TABLE local_activities (
        local_id TEXT PRIMARY KEY,
        server_id TEXT,
        client_operation_id TEXT,
        account_user_id TEXT NOT NULL,
        project_local_id TEXT NOT NULL,
        project_server_id TEXT,
        actor_id TEXT NOT NULL,
        actor_name TEXT NOT NULL,
        action TEXT NOT NULL,
        summary TEXT NOT NULL,
        is_pending_local INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_activities_project ON local_activities(account_user_id, project_local_id, created_at DESC)',
    );

    // 5. Persistent Synchronization Queue
    await db.execute('''
      CREATE TABLE sync_queue (
        operation_id TEXT PRIMARY KEY,
        idempotency_key TEXT NOT NULL UNIQUE,
        account_user_id TEXT NOT NULL,
        project_local_id TEXT NOT NULL,
        project_server_id TEXT,
        entity_type TEXT NOT NULL,
        entity_local_id TEXT NOT NULL,
        entity_server_id TEXT,
        parent_local_id TEXT,
        parent_server_id TEXT,
        operation_type TEXT NOT NULL,
        base_version INTEGER NOT NULL DEFAULT 0,
        base_snapshot_json TEXT,
        changed_fields_json TEXT NOT NULL DEFAULT '[]',
        payload_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at TEXT,
        last_error TEXT,
        status TEXT NOT NULL DEFAULT 'PENDING'
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_queue_user_status ON sync_queue(account_user_id, status, created_at)',
    );

    // 6. Persistent Unresolved Conflicts
    await db.execute('''
      CREATE TABLE sync_conflicts (
        conflict_id TEXT PRIMARY KEY,
        account_user_id TEXT NOT NULL,
        operation_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_local_id TEXT NOT NULL,
        entity_server_id TEXT NOT NULL,
        entity_title TEXT,
        conflict_type TEXT NOT NULL,
        server_version INTEGER NOT NULL DEFAULT 1,
        local_payload_json TEXT NOT NULL,
        server_record_json TEXT NOT NULL,
        field_conflicts_json TEXT NOT NULL,
        detected_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_conflicts_user ON sync_conflicts(account_user_id)',
    );

    // 7. Local-to-Server ID Mapping Table
    await db.execute('''
      CREATE TABLE id_mappings (
        local_id TEXT PRIMARY KEY,
        server_id TEXT NOT NULL,
        account_user_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        mapped_at TEXT NOT NULL
      )
    ''');

    // 8. Per-Account Sync Metadata (cursor & last successful sync)
    await db.execute('''
      CREATE TABLE sync_metadata (
        account_user_id TEXT PRIMARY KEY,
        last_pull_cursor TEXT DEFAULT '',
        last_synced_at TEXT,
        last_sync_error TEXT
      )
    ''');
  }

  Future<T> runInTransaction<T>(
    Future<T> Function(Transaction txn) action,
  ) async {
    final db = await database;
    return db.transaction(action);
  }

  /// Clears read-only cached data for a specific user on logout.
  /// Intentionally preserves `sync_queue` and `sync_conflicts` unless
  /// `discardPending` is explicitly confirmed.
  Future<void> clearUserCache(
    String accountUserId, {
    bool discardPending = false,
  }) async {
    await runInTransaction((txn) async {
      if (discardPending) {
        await txn.delete(
          'sync_queue',
          where: 'account_user_id = ?',
          whereArgs: [accountUserId],
        );
        await txn.delete(
          'sync_conflicts',
          where: 'account_user_id = ?',
          whereArgs: [accountUserId],
        );
      }
      final syncedClause = discardPending ? '' : " AND sync_status = 'SYNCED'";
      for (final table in [
        'local_projects',
        'local_lists',
        'local_tasks',
        'local_comments',
      ]) {
        await txn.delete(
          table,
          where: 'account_user_id = ?$syncedClause',
          whereArgs: [accountUserId],
        );
      }
      await txn.delete(
        'local_activities',
        where: discardPending
            ? 'account_user_id = ?'
            : 'account_user_id = ? AND is_pending_local = 0',
        whereArgs: [accountUserId],
      );
      if (discardPending) {
        await txn.delete(
          'sync_metadata',
          where: 'account_user_id = ?',
          whereArgs: [accountUserId],
        );
      }
    });
  }

  Future<void> close() async {
    if (_db != null && _db!.isOpen) {
      await _db!.close();
      _db = null;
    }
  }
}
