import 'dart:convert';

/// Model & enum untuk Offline Mode & Automatic Synchronization.
/// Mengikuti template v2 (PostgreSQL adapted) — kosakata sync sama
/// dengan backend:
/// - "board"   -> tabel boards   (di aplikasi ini board adalah project)
/// - "list"    -> tabel lists
/// - "card"    -> tabel cards    (kartu kanban adalah task)
/// - "comment" -> tabel comments
/// ID server selalu public_id (UUID) dari backend.
/// Nama kolom lokal (project_local_id, dsb.) hanya penyimpanan internal
/// SQLite dan tidak ikut protokol sync.

/// Sync lifecycle state for every locally cached entity.
enum SyncStatus {
  synced('SYNCED'),
  pendingCreate('PENDING_CREATE'),
  pendingUpdate('PENDING_UPDATE'),
  pendingDelete('PENDING_DELETE'),
  conflict('CONFLICT'),
  failed('FAILED');

  final String value;
  const SyncStatus(this.value);

  static SyncStatus fromString(String raw) => SyncStatus.values.firstWhere(
    (e) => e.value == raw,
    orElse: () => SyncStatus.synced,
  );
}

enum SyncOperationType {
  create('CREATE'),
  update('UPDATE'),
  delete('DELETE');

  final String value;
  const SyncOperationType(this.value);

  static SyncOperationType fromString(String raw) =>
      SyncOperationType.values.firstWhere((e) => e.value == raw);
}

enum EntityType {
  board('board'),
  list('list'),
  card('card'),
  comment('comment');

  final String value;
  const EntityType(this.value);

  static EntityType fromString(String raw) =>
      EntityType.values.firstWhere((e) => e.value == raw);
}

/// Three primary runtime connection states.
enum ConnectionStateStatus { online, offline, syncing }

enum SyncQueueStatus {
  pending('PENDING'),
  inProgress('IN_PROGRESS'),
  failed('FAILED'),
  permanentFailure('PERMANENT_FAILURE'),
  conflict('CONFLICT');

  final String value;
  const SyncQueueStatus(this.value);

  static SyncQueueStatus fromString(String raw) => SyncQueueStatus.values
      .firstWhere((e) => e.value == raw, orElse: () => SyncQueueStatus.pending);
}

/// Persistent queue entry stored in SQLite `sync_queue`.
class SyncQueueItem {
  final String operationId;
  final String idempotencyKey;
  final String accountUserId;
  final String projectLocalId;
  final String? projectServerId;
  final EntityType entityType;
  final String entityLocalId;
  final String? entityServerId;
  final String? parentLocalId;
  final String? parentServerId;
  final SyncOperationType operationType;
  final int baseVersion;
  final Map<String, dynamic>? baseSnapshot;
  final List<String> changedFields;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  final int retryCount;
  final DateTime? nextRetryAt;
  final String? lastError;
  final SyncQueueStatus status;

  const SyncQueueItem({
    required this.operationId,
    required this.idempotencyKey,
    required this.accountUserId,
    required this.projectLocalId,
    this.projectServerId,
    required this.entityType,
    required this.entityLocalId,
    this.entityServerId,
    this.parentLocalId,
    this.parentServerId,
    required this.operationType,
    required this.baseVersion,
    this.baseSnapshot,
    this.changedFields = const [],
    required this.payload,
    required this.createdAt,
    this.retryCount = 0,
    this.nextRetryAt,
    this.lastError,
    this.status = SyncQueueStatus.pending,
  });

  Map<String, Object?> toDbMap() => {
    'operation_id': operationId,
    'idempotency_key': idempotencyKey,
    'account_user_id': accountUserId,
    'project_local_id': projectLocalId,
    'project_server_id': projectServerId,
    'entity_type': entityType.value,
    'entity_local_id': entityLocalId,
    'entity_server_id': entityServerId,
    'parent_local_id': parentLocalId,
    'parent_server_id': parentServerId,
    'operation_type': operationType.value,
    'base_version': baseVersion,
    'base_snapshot_json': baseSnapshot != null
        ? jsonEncode(baseSnapshot)
        : null,
    'changed_fields_json': jsonEncode(changedFields),
    'payload_json': jsonEncode(payload),
    'created_at': createdAt.toUtc().toIso8601String(),
    'retry_count': retryCount,
    'next_retry_at': nextRetryAt?.toUtc().toIso8601String(),
    'last_error': lastError,
    'status': status.value,
  };

  factory SyncQueueItem.fromDbMap(Map<String, Object?> map) => SyncQueueItem(
    operationId: map['operation_id'] as String,
    idempotencyKey: map['idempotency_key'] as String,
    accountUserId: map['account_user_id'] as String,
    projectLocalId: map['project_local_id'] as String,
    projectServerId: map['project_server_id'] as String?,
    entityType: EntityType.fromString(map['entity_type'] as String),
    entityLocalId: map['entity_local_id'] as String,
    entityServerId: map['entity_server_id'] as String?,
    parentLocalId: map['parent_local_id'] as String?,
    parentServerId: map['parent_server_id'] as String?,
    operationType: SyncOperationType.fromString(
      map['operation_type'] as String,
    ),
    baseVersion: (map['base_version'] as num?)?.toInt() ?? 0,
    baseSnapshot: map['base_snapshot_json'] != null
        ? jsonDecode(map['base_snapshot_json'] as String)
              as Map<String, dynamic>
        : null,
    changedFields: map['changed_fields_json'] != null
        ? List<String>.from(
            jsonDecode(map['changed_fields_json'] as String) as List,
          )
        : const [],
    payload: jsonDecode(map['payload_json'] as String) as Map<String, dynamic>,
    createdAt: DateTime.parse(map['created_at'] as String),
    retryCount: (map['retry_count'] as num?)?.toInt() ?? 0,
    nextRetryAt: map['next_retry_at'] != null
        ? DateTime.parse(map['next_retry_at'] as String)
        : null,
    lastError: map['last_error'] as String?,
    status: SyncQueueStatus.fromString(map['status'] as String),
  );

  Map<String, dynamic> toPushJson() => {
    'operation_id': operationId,
    'idempotency_key': idempotencyKey,
    'board_public_id': projectServerId ?? '',
    'board_local_id': projectLocalId,
    'entity_type': entityType.value,
    'operation_type': operationType.value,
    'entity_local_id': entityLocalId,
    'entity_public_id': entityServerId,
    'parent_local_id': parentLocalId,
    'parent_public_id': parentServerId,
    'base_version': baseVersion,
    'base_snapshot': baseSnapshot,
    'changed_fields': changedFields,
    'payload': payload,
    'client_timestamp': createdAt.toUtc().toIso8601String(),
  };
}

class FieldConflict {
  final String field;
  final dynamic baseValue;
  final dynamic localValue;
  final dynamic serverValue;

  const FieldConflict({
    required this.field,
    this.baseValue,
    required this.localValue,
    required this.serverValue,
  });

  Map<String, dynamic> toJson() => {
    'field': field,
    'base_value': baseValue,
    'local_value': localValue,
    'server_value': serverValue,
  };

  factory FieldConflict.fromJson(Map<String, dynamic> json) => FieldConflict(
    field: json['field'] as String,
    baseValue: json['base_value'],
    localValue: json['local_value'],
    serverValue: json['server_value'],
  );
}

/// Persisted conflict record so unresolved conflicts survive app restarts.
class SyncConflict {
  final String conflictId;
  final String accountUserId;
  final String operationId;
  final EntityType entityType;
  final String entityLocalId;
  final String entityServerId;
  final String entityTitle;
  final String conflictType; // "field_conflict" | "delete_update_conflict"
  final int serverVersion;
  final Map<String, dynamic> localPayload;
  final Map<String, dynamic> serverRecord;
  final List<FieldConflict> fieldConflicts;
  final DateTime detectedAt;

  const SyncConflict({
    required this.conflictId,
    required this.accountUserId,
    required this.operationId,
    required this.entityType,
    required this.entityLocalId,
    required this.entityServerId,
    required this.entityTitle,
    required this.conflictType,
    required this.serverVersion,
    required this.localPayload,
    required this.serverRecord,
    required this.fieldConflicts,
    required this.detectedAt,
  });

  Map<String, Object?> toDbMap() => {
    'conflict_id': conflictId,
    'account_user_id': accountUserId,
    'operation_id': operationId,
    'entity_type': entityType.value,
    'entity_local_id': entityLocalId,
    'entity_server_id': entityServerId,
    'entity_title': entityTitle,
    'conflict_type': conflictType,
    'server_version': serverVersion,
    'local_payload_json': jsonEncode(localPayload),
    'server_record_json': jsonEncode(serverRecord),
    'field_conflicts_json': jsonEncode(
      fieldConflicts.map((e) => e.toJson()).toList(),
    ),
    'detected_at': detectedAt.toUtc().toIso8601String(),
  };

  factory SyncConflict.fromDbMap(Map<String, Object?> map) => SyncConflict(
    conflictId: map['conflict_id'] as String,
    accountUserId: map['account_user_id'] as String,
    operationId: map['operation_id'] as String,
    entityType: EntityType.fromString(map['entity_type'] as String),
    entityLocalId: map['entity_local_id'] as String,
    entityServerId: map['entity_server_id'] as String,
    entityTitle: map['entity_title'] as String? ?? 'Untitled',
    conflictType: map['conflict_type'] as String,
    serverVersion: (map['server_version'] as num?)?.toInt() ?? 1,
    localPayload:
        jsonDecode(map['local_payload_json'] as String) as Map<String, dynamic>,
    serverRecord:
        jsonDecode(map['server_record_json'] as String) as Map<String, dynamic>,
    fieldConflicts: (jsonDecode(map['field_conflicts_json'] as String) as List)
        .map((e) => FieldConflict.fromJson(e as Map<String, dynamic>))
        .toList(),
    detectedAt: DateTime.parse(map['detected_at'] as String),
  );
}

/// Cached project (= board) model aligned with backend fields + sync metadata.
class LocalProject {
  final String localId;
  final String? serverId;
  final String accountUserId;
  final String title;
  final String description;
  final DateTime? dueDate;
  final int version;
  final SyncStatus syncStatus;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? lastSyncedAt;

  const LocalProject({
    required this.localId,
    this.serverId,
    required this.accountUserId,
    required this.title,
    this.description = '',
    this.dueDate,
    this.version = 1,
    this.syncStatus = SyncStatus.synced,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.lastSyncedAt,
  });

  Map<String, dynamic> toPayload() => {
    'title': title,
    'description': description,
    'due_date': dueDate?.toUtc().toIso8601String(),
  };

  Map<String, Object?> toDbMap() => {
    'local_id': localId,
    'server_id': serverId,
    'account_user_id': accountUserId,
    'title': title,
    'description': description,
    'due_date': dueDate?.toUtc().toIso8601String(),
    'version': version,
    'sync_status': syncStatus.value,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
    'last_synced_at': lastSyncedAt?.toUtc().toIso8601String(),
  };

  factory LocalProject.fromDbMap(Map<String, Object?> map) => LocalProject(
    localId: map['local_id'] as String,
    serverId: map['server_id'] as String?,
    accountUserId: map['account_user_id'] as String,
    title: map['title'] as String,
    description: (map['description'] as String?) ?? '',
    dueDate: map['due_date'] != null
        ? DateTime.parse(map['due_date'] as String)
        : null,
    version: (map['version'] as num?)?.toInt() ?? 1,
    syncStatus: SyncStatus.fromString(map['sync_status'] as String),
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
    deletedAt: map['deleted_at'] != null
        ? DateTime.parse(map['deleted_at'] as String)
        : null,
    lastSyncedAt: map['last_synced_at'] != null
        ? DateTime.parse(map['last_synced_at'] as String)
        : null,
  );

  LocalProject copyWith({
    String? serverId,
    String? title,
    String? description,
    DateTime? dueDate,
    int? version,
    SyncStatus? syncStatus,
    DateTime? updatedAt,
    DateTime? deletedAt,
    DateTime? lastSyncedAt,
  }) => LocalProject(
    localId: localId,
    serverId: serverId ?? this.serverId,
    accountUserId: accountUserId,
    title: title ?? this.title,
    description: description ?? this.description,
    dueDate: dueDate ?? this.dueDate,
    version: version ?? this.version,
    syncStatus: syncStatus ?? this.syncStatus,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
  );
}

/// Cached board list model aligned with backend fields + sync metadata.
class LocalList {
  final String localId;
  final String? serverId;
  final String accountUserId;
  final String projectLocalId;
  final String? projectServerId;
  final String title;
  final int position;
  final int version;
  final SyncStatus syncStatus;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? lastSyncedAt;

  const LocalList({
    required this.localId,
    this.serverId,
    required this.accountUserId,
    required this.projectLocalId,
    this.projectServerId,
    required this.title,
    this.position = 0,
    this.version = 1,
    this.syncStatus = SyncStatus.synced,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.lastSyncedAt,
  });

  Map<String, dynamic> toPayload() => {'title': title, 'position': position};

  Map<String, Object?> toDbMap() => {
    'local_id': localId,
    'server_id': serverId,
    'account_user_id': accountUserId,
    'project_local_id': projectLocalId,
    'project_server_id': projectServerId,
    'title': title,
    'position': position,
    'version': version,
    'sync_status': syncStatus.value,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
    'last_synced_at': lastSyncedAt?.toUtc().toIso8601String(),
  };

  factory LocalList.fromDbMap(Map<String, Object?> map) => LocalList(
    localId: map['local_id'] as String,
    serverId: map['server_id'] as String?,
    accountUserId: map['account_user_id'] as String,
    projectLocalId: map['project_local_id'] as String,
    projectServerId: map['project_server_id'] as String?,
    title: map['title'] as String,
    position: (map['position'] as num?)?.toInt() ?? 0,
    version: (map['version'] as num?)?.toInt() ?? 1,
    syncStatus: SyncStatus.fromString(map['sync_status'] as String),
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
    deletedAt: map['deleted_at'] != null
        ? DateTime.parse(map['deleted_at'] as String)
        : null,
    lastSyncedAt: map['last_synced_at'] != null
        ? DateTime.parse(map['last_synced_at'] as String)
        : null,
  );

  LocalList copyWith({
    String? serverId,
    String? projectServerId,
    String? title,
    int? position,
    int? version,
    SyncStatus? syncStatus,
    DateTime? updatedAt,
    DateTime? deletedAt,
    DateTime? lastSyncedAt,
  }) => LocalList(
    localId: localId,
    serverId: serverId ?? this.serverId,
    accountUserId: accountUserId,
    projectLocalId: projectLocalId,
    projectServerId: projectServerId ?? this.projectServerId,
    title: title ?? this.title,
    position: position ?? this.position,
    version: version ?? this.version,
    syncStatus: syncStatus ?? this.syncStatus,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
  );
}

/// Cached task (= card) model aligned with backend fields + sync metadata.
class LocalTask {
  final String localId;
  final String? serverId;
  final String accountUserId;
  final String projectLocalId;
  final String? projectServerId;
  final String? listLocalId;
  final String? listServerId;
  final String title;
  final String description;
  final DateTime? dueDate;
  final int position;
  final int version;
  final SyncStatus syncStatus;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? lastSyncedAt;

  const LocalTask({
    required this.localId,
    this.serverId,
    required this.accountUserId,
    required this.projectLocalId,
    this.projectServerId,
    this.listLocalId,
    this.listServerId,
    required this.title,
    this.description = '',
    this.dueDate,
    this.position = 0,
    this.version = 1,
    this.syncStatus = SyncStatus.synced,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.lastSyncedAt,
  });

  Map<String, dynamic> toPayload() => {
    'title': title,
    'description': description,
    'due_date': dueDate?.toUtc().toIso8601String(),
    'position': position,
    if (listServerId != null) 'list_id': listServerId,
  };

  Map<String, Object?> toDbMap() => {
    'local_id': localId,
    'server_id': serverId,
    'account_user_id': accountUserId,
    'project_local_id': projectLocalId,
    'project_server_id': projectServerId,
    'list_local_id': listLocalId,
    'list_server_id': listServerId,
    'title': title,
    'description': description,
    'due_date': dueDate?.toUtc().toIso8601String(),
    'position': position,
    'version': version,
    'sync_status': syncStatus.value,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
    'last_synced_at': lastSyncedAt?.toUtc().toIso8601String(),
  };

  factory LocalTask.fromDbMap(Map<String, Object?> map) => LocalTask(
    localId: map['local_id'] as String,
    serverId: map['server_id'] as String?,
    accountUserId: map['account_user_id'] as String,
    projectLocalId: map['project_local_id'] as String,
    projectServerId: map['project_server_id'] as String?,
    listLocalId: map['list_local_id'] as String?,
    listServerId: map['list_server_id'] as String?,
    title: map['title'] as String,
    description: (map['description'] as String?) ?? '',
    dueDate: map['due_date'] != null
        ? DateTime.parse(map['due_date'] as String)
        : null,
    position: (map['position'] as num?)?.toInt() ?? 0,
    version: (map['version'] as num?)?.toInt() ?? 1,
    syncStatus: SyncStatus.fromString(map['sync_status'] as String),
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
    deletedAt: map['deleted_at'] != null
        ? DateTime.parse(map['deleted_at'] as String)
        : null,
    lastSyncedAt: map['last_synced_at'] != null
        ? DateTime.parse(map['last_synced_at'] as String)
        : null,
  );

  LocalTask copyWith({
    String? serverId,
    String? projectServerId,
    String? listLocalId,
    String? listServerId,
    String? title,
    String? description,
    DateTime? dueDate,
    int? position,
    int? version,
    SyncStatus? syncStatus,
    DateTime? updatedAt,
    DateTime? deletedAt,
    DateTime? lastSyncedAt,
  }) => LocalTask(
    localId: localId,
    serverId: serverId ?? this.serverId,
    accountUserId: accountUserId,
    projectLocalId: projectLocalId,
    projectServerId: projectServerId ?? this.projectServerId,
    listLocalId: listLocalId ?? this.listLocalId,
    listServerId: listServerId ?? this.listServerId,
    title: title ?? this.title,
    description: description ?? this.description,
    dueDate: dueDate ?? this.dueDate,
    position: position ?? this.position,
    version: version ?? this.version,
    syncStatus: syncStatus ?? this.syncStatus,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
  );
}

/// Cached card comment model aligned with backend `comments` fields + sync metadata.
class LocalComment {
  final String localId;
  final String? serverId;
  final String accountUserId;
  final String projectLocalId;
  final String? projectServerId;
  final String? cardLocalId;
  final String? cardServerId;
  final String authorId;
  final String message;
  final int version;
  final SyncStatus syncStatus;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final DateTime? lastSyncedAt;

  const LocalComment({
    required this.localId,
    this.serverId,
    required this.accountUserId,
    required this.projectLocalId,
    this.projectServerId,
    this.cardLocalId,
    this.cardServerId,
    required this.authorId,
    required this.message,
    this.version = 1,
    this.syncStatus = SyncStatus.synced,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.lastSyncedAt,
  });

  Map<String, dynamic> toPayload() => {'message': message};

  Map<String, Object?> toDbMap() => {
    'local_id': localId,
    'server_id': serverId,
    'account_user_id': accountUserId,
    'project_local_id': projectLocalId,
    'project_server_id': projectServerId,
    'card_local_id': cardLocalId,
    'card_server_id': cardServerId,
    'author_id': authorId,
    'message': message,
    'version': version,
    'sync_status': syncStatus.value,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'deleted_at': deletedAt?.toUtc().toIso8601String(),
    'last_synced_at': lastSyncedAt?.toUtc().toIso8601String(),
  };

  factory LocalComment.fromDbMap(Map<String, Object?> map) => LocalComment(
    localId: map['local_id'] as String,
    serverId: map['server_id'] as String?,
    accountUserId: map['account_user_id'] as String,
    projectLocalId: map['project_local_id'] as String,
    projectServerId: map['project_server_id'] as String?,
    cardLocalId: map['card_local_id'] as String?,
    cardServerId: map['card_server_id'] as String?,
    authorId: (map['author_id'] as String?) ?? '',
    message: (map['message'] as String?) ?? '',
    version: (map['version'] as num?)?.toInt() ?? 1,
    syncStatus: SyncStatus.fromString(map['sync_status'] as String),
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
    deletedAt: map['deleted_at'] != null
        ? DateTime.parse(map['deleted_at'] as String)
        : null,
    lastSyncedAt: map['last_synced_at'] != null
        ? DateTime.parse(map['last_synced_at'] as String)
        : null,
  );

  LocalComment copyWith({
    String? serverId,
    String? projectServerId,
    String? cardLocalId,
    String? cardServerId,
    String? message,
    int? version,
    SyncStatus? syncStatus,
    DateTime? updatedAt,
    DateTime? deletedAt,
    DateTime? lastSyncedAt,
  }) => LocalComment(
    localId: localId,
    serverId: serverId ?? this.serverId,
    accountUserId: accountUserId,
    projectLocalId: projectLocalId,
    projectServerId: projectServerId ?? this.projectServerId,
    cardLocalId: cardLocalId ?? this.cardLocalId,
    cardServerId: cardServerId ?? this.cardServerId,
    authorId: authorId,
    message: message ?? this.message,
    version: version ?? this.version,
    syncStatus: syncStatus ?? this.syncStatus,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
  );
}

/// Cached Team Activity Feed item (integrates with existing Team Activity Feed).
class LocalActivityItem {
  final String localId;
  final String? serverId;
  final String? clientOperationId;
  final String accountUserId;
  final String projectLocalId;
  final String? projectServerId;
  final String actorId;
  final String actorName;
  final String action;
  final String summary;
  final bool isPendingLocal;
  final DateTime createdAt;

  const LocalActivityItem({
    required this.localId,
    this.serverId,
    this.clientOperationId,
    required this.accountUserId,
    required this.projectLocalId,
    this.projectServerId,
    required this.actorId,
    required this.actorName,
    required this.action,
    required this.summary,
    required this.isPendingLocal,
    required this.createdAt,
  });

  Map<String, Object?> toDbMap() => {
    'local_id': localId,
    'server_id': serverId,
    'client_operation_id': clientOperationId,
    'account_user_id': accountUserId,
    'project_local_id': projectLocalId,
    'project_server_id': projectServerId,
    'actor_id': actorId,
    'actor_name': actorName,
    'action': action,
    'summary': summary,
    'is_pending_local': isPendingLocal ? 1 : 0,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory LocalActivityItem.fromDbMap(Map<String, Object?> map) =>
      LocalActivityItem(
        localId: map['local_id'] as String,
        serverId: map['server_id'] as String?,
        clientOperationId: map['client_operation_id'] as String?,
        accountUserId: map['account_user_id'] as String,
        projectLocalId: map['project_local_id'] as String,
        projectServerId: map['project_server_id'] as String?,
        actorId: map['actor_id'] as String,
        actorName: (map['actor_name'] as String?) ?? 'You',
        action: map['action'] as String,
        summary: map['summary'] as String,
        isPendingLocal: (map['is_pending_local'] as num?) == 1,
        createdAt: DateTime.parse(map['created_at'] as String),
      );
}
