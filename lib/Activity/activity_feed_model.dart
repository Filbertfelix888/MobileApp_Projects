// Model data Team Activity Feed untuk Flutter.
// Dirancang immutable dengan parsing aman (fallback jika field opsional null).

class ActivityUser {
  final String id;
  final String name;
  final String? avatar;

  const ActivityUser({required this.id, required this.name, this.avatar});

  factory ActivityUser.fromJson(Map<dynamic, dynamic>? json) {
    if (json == null) {
      return const ActivityUser(id: '', name: 'Anggota Tim');
    }
    final rawName =
        (json['name'] ?? json['username'] ?? json['full_name'] ?? '')
            .toString()
            .trim();
    return ActivityUser(
      id: (json['id'] ?? '').toString(),
      name: rawName.isEmpty ? 'Anggota Tim' : rawName,
      avatar: (json['avatar'] ?? json['avatar_url'])?.toString(),
    );
  }

  /// Menghasilkan maksimal 2 huruf inisial untuk fallback avatar.
  String get initials {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }
}

class ActivityLog {
  final String id;
  final String projectId;
  final ActivityUser user;
  final String actionType;
  final String description;
  final Map<String, dynamic> metadata;
  final DateTime createdAt;

  const ActivityLog({
    required this.id,
    required this.projectId,
    required this.user,
    required this.actionType,
    required this.description,
    required this.metadata,
    required this.createdAt,
  });

  factory ActivityLog.fromJson(Map<dynamic, dynamic> json) {
    final rawDesc = (json['description'] ?? '').toString().trim();
    final rawMeta = json['metadata'];
    final parsedDate =
        DateTime.tryParse((json['created_at'] ?? '').toString())?.toLocal() ??
        DateTime.now();

    return ActivityLog(
      id: (json['id'] ?? '').toString(),
      projectId: (json['project_id'] ?? json['board_id'] ?? '').toString(),
      user: ActivityUser.fromJson(
        json['user'] is Map ? json['user'] as Map : null,
      ),
      actionType: (json['action_type'] ?? 'unknown').toString(),
      description: rawDesc.isEmpty
          ? 'Melakukan pembaruan pada project'
          : rawDesc,
      metadata: rawMeta is Map
          ? rawMeta.map((key, value) => MapEntry(key.toString(), value))
          : const {},
      createdAt: parsedDate,
    );
  }
}

class ActivityPagination {
  final int page;
  final int limit;
  final int total;
  final int totalPages;

  const ActivityPagination({
    required this.page,
    required this.limit,
    required this.total,
    required this.totalPages,
  });

  bool get hasMore => page < totalPages;

  factory ActivityPagination.fromJson(Map<dynamic, dynamic>? json) {
    if (json == null) {
      return const ActivityPagination(
        page: 1,
        limit: 20,
        total: 0,
        totalPages: 0,
      );
    }
    return ActivityPagination(
      page: (json['page'] as num?)?.toInt() ?? 1,
      limit: (json['limit'] as num?)?.toInt() ?? 20,
      total: (json['total'] as num?)?.toInt() ?? 0,
      totalPages:
          (json['total_pages'] as num?)?.toInt() ??
          (json['totalPages'] as num?)?.toInt() ??
          0,
    );
  }
}

class ActivityFeedPage {
  final List<ActivityLog> items;
  final ActivityPagination pagination;

  const ActivityFeedPage({required this.items, required this.pagination});

  factory ActivityFeedPage.fromJson(Map<String, dynamic> json) {
    final rawList = json['data'];
    final items = rawList is List
        ? rawList.whereType<Map>().map(ActivityLog.fromJson).toList()
        : <ActivityLog>[];

    // Template memakai key `pagination`; sebagian endpoint existing memakai
    // key `meta` untuk informasi halaman yang sama.
    final rawPagination = json['pagination'] ?? json['meta'];
    final pagination = ActivityPagination.fromJson(
      rawPagination is Map ? rawPagination : null,
    );

    return ActivityFeedPage(items: items, pagination: pagination);
  }
}

/// Konstanta action_type yang sinkron 1:1 dengan backend.
class ActivityActionTypes {
  static const String projectCreated = 'project_created';
  static const String projectUpdated = 'project_updated';

  static const String cardCreated = 'card_created';
  static const String cardUpdated = 'card_updated';
  static const String cardDeleted = 'card_deleted';

  static const String listCreated = 'list_created';
  static const String listUpdated = 'list_updated';
  static const String listDeleted = 'list_deleted';

  static const String taskCreated = 'task_created';
  static const String taskUpdated = 'task_updated';
  static const String taskCompleted = 'task_completed';
  static const String taskReopened = 'task_reopened';
  static const String taskDeleted = 'task_deleted';
  static const String taskStatusChanged = 'task_status_changed';
  static const String taskAssigned = 'task_assigned';
  static const String taskUnassigned = 'task_unassigned';

  static const String memberAdded = 'member_added';
  static const String memberRemoved = 'member_removed';
}
