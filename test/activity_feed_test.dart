import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:my_mobile_app/Activity/activity_feed_controller.dart';
import 'package:my_mobile_app/Activity/activity_feed_model.dart';
import 'package:my_mobile_app/Activity/activity_feed_service.dart';
import 'package:my_mobile_app/Activity/activity_feed_screen.dart';
import 'package:my_mobile_app/Activity/activity_feed_empty_state.dart';
import 'package:my_mobile_app/Activity/activity_feed_loading_state.dart';

class _FakeActivityFeedRepository implements ActivityFeedRepository {
  final Future<ActivityFeedPage> Function(String projectId, int page, int limit)
  onFetch;

  _FakeActivityFeedRepository(this.onFetch);

  @override
  Future<ActivityFeedPage> fetchActivities({
    required String projectId,
    int page = 1,
    int limit = 20,
  }) => onFetch(projectId, page, limit);
}

class _FakeRealtimeSource implements ActivityRealtimeSource {
  final StreamController<ActivityLog> controller =
      StreamController<ActivityLog>.broadcast();

  @override
  Stream<ActivityLog> subscribeProjectActivities(String projectId) =>
      controller.stream;

  void emit(ActivityLog log) => controller.add(log);

  @override
  void dispose() {
    controller.close();
  }
}

ActivityLog _buildLog({
  required String id,
  String projectId = 'project_001',
  String userName = 'Jerry Lim',
  String actionType = ActivityActionTypes.taskCompleted,
  String description = 'Jerry Lim menyelesaikan task Design Login Page',
  DateTime? createdAt,
}) {
  return ActivityLog(
    id: id,
    projectId: projectId,
    user: ActivityUser(id: 'user_001', name: userName),
    actionType: actionType,
    description: description,
    metadata: const {'task_id': 'task_001', 'task_name': 'Design Login Page'},
    createdAt: createdAt ?? DateTime(2026, 11, 28, 10, 30),
  );
}

void main() {
  group('ActivityFeedController unit tests', () {
    test('pagination loads page 1 and page 2 without duplicates', () async {
      final repo = _FakeActivityFeedRepository((projectId, page, limit) async {
        if (page == 1) {
          return ActivityFeedPage(
            items: [
              _buildLog(id: 'act_1'),
              _buildLog(id: 'act_2'),
            ],
            pagination: const ActivityPagination(
              page: 1,
              limit: 2,
              total: 3,
              totalPages: 2,
            ),
          );
        }
        return ActivityFeedPage(
          items: [
            _buildLog(id: 'act_2'), // duplikat sengaja untuk uji deduplikasi
            _buildLog(id: 'act_3'),
          ],
          pagination: const ActivityPagination(
            page: 2,
            limit: 2,
            total: 3,
            totalPages: 2,
          ),
        );
      });

      final controller = ActivityFeedController(
        projectId: 'project_001',
        repository: repo,
        pageSize: 2,
      );

      await controller.loadInitial();
      expect(controller.status, ActivityFeedStatus.success);
      expect(controller.items.length, 2);
      expect(controller.hasMore, isTrue);

      await controller.loadMore();
      expect(controller.items.map((e) => e.id).toList(), [
        'act_1',
        'act_2',
        'act_3',
      ]);
      expect(controller.hasMore, isFalse);

      controller.dispose();
    });

    test('realtime update inserts new event, ignores duplicates, and buffers when scrolled down', () async {
      final realtime = _FakeRealtimeSource();
      final repo = _FakeActivityFeedRepository((projectId, page, limit) async {
        return ActivityFeedPage(
          items: [_buildLog(id: 'act_1')],
          pagination: const ActivityPagination(
            page: 1,
            limit: 20,
            total: 1,
            totalPages: 1,
          ),
        );
      });

      final controller = ActivityFeedController(
        projectId: 'project_001',
        repository: repo,
        realtimeSource: realtime,
      );

      await controller.initialize();
      expect(controller.items.length, 1);

      // Event duplikat harus diabaikan
      realtime.emit(_buildLog(id: 'act_1'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.length, 1);

      // Event baru saat di posisi paling atas langsung masuk urutan pertama
      realtime.emit(
        _buildLog(id: 'act_2', description: 'Felix membuat task baru'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.first.id, 'act_2');
      expect(controller.items.length, 2);

      // Event baru saat user sedang scroll ke bawah masuk buffer pendingNewCount
      controller.setScrolledDown(true);
      realtime.emit(
        _buildLog(id: 'act_3', description: 'Justyn mengubah status task'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.pendingNewCount, 1);
      expect(controller.items.length, 2);

      // Ketika user mengetuk indikator, buffer dimasukkan ke daftar utama
      controller.applyPendingRealtimeItems();
      expect(controller.pendingNewCount, 0);
      expect(controller.items.first.id, 'act_3');
      expect(controller.items.length, 3);

      controller.dispose();
    });
  });

  group('ActivityFeedPage parsing', () {
    test('parses template envelope with pagination', () {
      final page = ActivityFeedPage.fromJson({
        'success': true,
        'data': [
          {
            'id': 'act_1',
            'project_id': 'project_001',
            'user': {'id': 'user_001', 'name': 'Jerry Lim', 'avatar': null},
            'action_type': 'task_completed',
            'description': 'Jerry Lim menyelesaikan task Design Login Page',
            'metadata': {'task_id': 'task_001'},
            'created_at': '2026-11-28T10:30:00Z',
          },
        ],
        'pagination': {'page': 1, 'limit': 20, 'total': 1, 'total_pages': 1},
      });

      expect(page.items.length, 1);
      expect(page.items.single.user.name, 'Jerry Lim');
      expect(page.items.single.user.initials, 'JL');
      expect(page.pagination.hasMore, isFalse);
    });

    test('parses meta pagination and username fallback', () {
      final page = ActivityFeedPage.fromJson({
        'data': [
          {
            'id': 'act_2',
            'board_id': 'board_001',
            'user': {'id': 'user_002', 'username': 'felix'},
            'action_type': 'member_added',
            'description': '',
            'created_at': 'not-a-date',
          },
        ],
        'meta': {'page': 1, 'limit': 20, 'total': 5, 'totalPages': 3},
      });

      expect(page.items.single.projectId, 'board_001');
      expect(page.items.single.user.name, 'felix');
      expect(page.items.single.description, 'Melakukan pembaruan pada project');
      expect(page.pagination.hasMore, isTrue);
    });
  });

  group('ActivityFeedScreen widget tests', () {
    testWidgets('shows loading state then renders activity item', (
      tester,
    ) async {
      final completer = Completer<ActivityFeedPage>();
      final repo = _FakeActivityFeedRepository((_, _, _) => completer.future);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActivityFeedScreen(
              projectId: 'project_001',
              projectName: 'Mobile App Project',
              repository: repo,
            ),
          ),
        ),
      );

      expect(find.byType(ActivityFeedLoadingState), findsOneWidget);

      completer.complete(
        ActivityFeedPage(
          items: [_buildLog(id: 'act_1')],
          pagination: const ActivityPagination(
            page: 1,
            limit: 20,
            total: 1,
            totalPages: 1,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mobile App Project'), findsOneWidget);
      expect(find.text('Activity Feed'), findsOneWidget);
      expect(find.text('Jerry Lim'), findsOneWidget);
      expect(
        find.text('Jerry Lim menyelesaikan task Design Login Page'),
        findsOneWidget,
      );
    });

    testWidgets('shows empty state when no activity exists', (tester) async {
      final repo = _FakeActivityFeedRepository((_, _, _) async {
        return const ActivityFeedPage(
          items: [],
          pagination: ActivityPagination(
            page: 1,
            limit: 20,
            total: 0,
            totalPages: 0,
          ),
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActivityFeedScreen(
              projectId: 'project_001',
              projectName: 'Mobile App Project',
              repository: repo,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ActivityFeedEmptyState), findsOneWidget);
      expect(find.text('Belum ada aktivitas'), findsOneWidget);
    });

    testWidgets('shows error state and retries on button tap', (tester) async {
      var attempts = 0;
      final repo = _FakeActivityFeedRepository((_, _, _) async {
        attempts++;
        if (attempts == 1) {
          throw const ActivityFeedException('Koneksi bermasalah');
        }
        return ActivityFeedPage(
          items: [_buildLog(id: 'act_retry')],
          pagination: const ActivityPagination(
            page: 1,
            limit: 20,
            total: 1,
            totalPages: 1,
          ),
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActivityFeedScreen(
              projectId: 'project_001',
              projectName: 'Mobile App Project',
              repository: repo,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ActivityFeedErrorState), findsOneWidget);
      await tester.tap(find.text('Coba lagi'));
      await tester.pumpAndSettle();

      expect(find.text('Jerry Lim'), findsOneWidget);
    });
  });
}
