import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:my_mobile_app/Task/task_comment_section.dart';
import 'package:my_mobile_app/environment_config.dart';
import 'package:my_mobile_app/network.dart';
import 'package:my_mobile_app/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'BACKEND_ENVIRONMENT': 'qa',
      'SESSION_ENVIRONMENT': 'qa',
      SessionManager.sessionKey: jsonEncode({
        'access_token': 'test-token',
        'user': {
          'public_id': 'user-1',
          'name': 'JK',
          'email': 'jk@example.com',
        },
      }),
      'USER_PROFILE_qa_user-1': jsonEncode({
        'name': 'JK',
        'email': 'jk@example.com',
        'role': 'Mobile Developer',
        'avatar_color': 0xFF345BC7,
        'avatar_preset': 'initials',
        'has_custom_avatar': true,
      }),
    });
    EnvironmentConfig.resetForTesting();
    SessionManager.resetForTesting();
    Network.client = MockClient((request) async {
      return http.Response('{"message":"not mocked"}', 404);
    });
  });

  tearDown(() {
    Network.client = http.Client();
  });

  testWidgets(
    'TaskCommentSection supports adding, replying, right-aligned delete via API',
    (tester) async {
      final List<Map<String, dynamic>> serverComments = [];
      int nextId = 1;

      Network.client = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/api/v1/cards/task-123/comments') {
          return http.Response(
            jsonEncode({'status': 'Success', 'data': serverComments}),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/api/v1/cards/task-123/comments') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final created = {
            'id': 'cmt-${nextId++}',
            'task_id': 'task-123',
            'author_id': 'user-1',
            'author_name': 'JK',
            'author_email': 'jk@example.com',
            'author_role': 'Mobile Developer',
            'author_color': 0xFF345BC7,
            'author_preset': 'initials',
            'content': body['content'],
            if (body['parent_id'] != null) 'parent_id': body['parent_id'],
            if (body['reply_to_author'] != null)
              'reply_to_author': body['reply_to_author'],
            'created_at': DateTime.now().toIso8601String(),
          };
          serverComments.add(created);
          return http.Response(
            jsonEncode({'status': 'Created', 'data': created}),
            201,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path.startsWith('/api/v1/comments/')) {
          final id = request.url.pathSegments.last;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          for (var i = 0; i < serverComments.length; i++) {
            if (serverComments[i]['id'] == id) {
              serverComments[i] = {
                ...serverComments[i],
                'content': body['content'],
                'edited_at': DateTime.now().toIso8601String(),
              };
              return http.Response(
                jsonEncode({'status': 'Success', 'data': serverComments[i]}),
                200,
              );
            }
          }
          return http.Response('{"message":"not found"}', 404);
        }
        if (request.method == 'DELETE' &&
            request.url.path.startsWith('/api/v1/comments/')) {
          final id = request.url.pathSegments.last;
          serverComments.removeWhere((c) => c['id'] == id || c['parent_id'] == id);
          return http.Response(
            jsonEncode({'status': 'Success', 'data': {'id': id}}),
            200,
          );
        }
        return http.Response('{"message":"not found"}', 404);
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TaskCommentSection(taskId: 'task-123'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Diskusi & Komentar'), findsOneWidget);
      expect(find.text('Belum ada komentar'), findsOneWidget);

      // Add top-level comment
      await tester.enterText(
        find.byType(TextField),
        'UI sudah dirapikan.',
      );
      await tester.tap(find.byTooltip('Kirim Komentar'));
      await tester.pumpAndSettle();

      expect(find.text('UI sudah dirapikan.'), findsOneWidget);
      expect(find.text('JK'), findsOneWidget);
      expect(find.text('Mobile Developer'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      // Edit comment
      await tester.tap(find.byTooltip('Edit komentar'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'UI sudah dirapikan banget.',
      );
      await tester.tap(find.text('Simpan'));
      await tester.pumpAndSettle();

      expect(find.text('UI sudah dirapikan banget.'), findsOneWidget);
      expect(find.text('(diedit)'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is Tooltip && (w.message ?? '').startsWith('Diedit '),
        ),
        findsOneWidget,
      );

      // Verify delete icon is aligned near the right edge of the section
      final sectionRect = tester.getRect(find.byType(TaskCommentSection));
      final deleteRect = tester.getRect(find.byTooltip('Hapus komentar'));
      expect(sectionRect.right - deleteRect.right, lessThan(40));

      // Reply to comment
      await tester.tap(find.text('Balas').first);
      await tester.pumpAndSettle();
      expect(find.text('Membalas JK'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Lanjut testing!');
      await tester.tap(find.byTooltip('Kirim Komentar'));
      await tester.pumpAndSettle();

      expect(find.text('Membalas @JK'), findsOneWidget);
      expect(find.text('Lanjut testing!'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);

      // Reply to the reply itself (button must exist on replies too)
      expect(find.text('Balas'), findsNWidgets(2));
      await tester.tap(find.text('Balas').last);
      await tester.pumpAndSettle();
      expect(find.text('Membalas JK'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Siap lanjut!');
      await tester.tap(find.byTooltip('Kirim Komentar'));
      await tester.pumpAndSettle();

      expect(find.text('Siap lanjut!'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);

      // Delete latest reply
      await tester.tap(find.byTooltip('Hapus komentar').last);
      await tester.pumpAndSettle();

      expect(find.text('Siap lanjut!'), findsNothing);
      expect(find.text('2'), findsOneWidget);

      // Delete first reply
      await tester.tap(find.byTooltip('Hapus komentar').last);
      await tester.pumpAndSettle();

      expect(find.text('Lanjut testing!'), findsNothing);
      expect(find.text('1'), findsOneWidget);
    },
  );

  testWidgets(
    'TaskCommentSection syncs remote comments, edits, deletes, and live profile updates via backend API',
    (tester) async {
      final List<Map<String, dynamic>> remoteProfiles = [
        {
          'public_id': 'user-jerry',
          'name': 'Jerry',
          'email': 'jerry@example.com',
          'job_role': 'UI/UX Designer',
          'avatar_color': 0xFF1F6B45,
          'avatar_preset': 'initials',
          'has_custom_avatar': true,
        },
      ];
      final List<Map<String, dynamic>> remoteComments = [
        {
          'id': 'cmt-existing',
          'task_id': 'task-123',
          'author_id': 'user-jerry',
          'author_name': 'Jerry',
          'author_email': 'jerry@example.com',
          'author_role': 'UI/UX Designer',
          'author_color': 0xFF1F6B45,
          'author_preset': 'initials',
          'content': 'Komentar dari perangkat lain',
          'created_at': '2026-11-28T08:00:00Z',
        },
      ];

      final requests = <http.Request>[];
      Network.client = MockClient((request) async {
        requests.add(request);
        if (request.method == 'GET' && request.url.path == '/api/v1/users/page') {
          return http.Response(
            jsonEncode({'status': 'Success', 'data': remoteProfiles}),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/api/v1/users/me') {
          return http.Response('{"message":"use local"}', 404);
        }
        if (request.method == 'GET' &&
            request.url.path == '/api/v1/cards/task-123/comments') {
          return http.Response(
            jsonEncode({'status': 'Success', 'data': remoteComments}),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/api/v1/cards/task-123/comments') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final created = {
            'id': 'cmt-new-id',
            'task_id': 'task-123',
            'author_id': 'user-1',
            'author_name': 'JK',
            'author_email': 'jk@example.com',
            'author_role': 'Mobile Developer',
            'author_color': 0xFF345BC7,
            'author_preset': 'initials',
            'content': body['content'],
            'created_at': '2026-11-28T08:30:00Z',
          };
          remoteComments.add(created);
          return http.Response(
            jsonEncode({'status': 'Created', 'data': created}),
            201,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/api/v1/comments/cmt-new-id') {
          final updates = jsonDecode(request.body) as Map<String, dynamic>;
          for (var i = 0; i < remoteComments.length; i++) {
            if (remoteComments[i]['id'] == 'cmt-new-id') {
              remoteComments[i] = {
                ...remoteComments[i],
                'content': updates['content'],
                'edited_at': '2026-11-28T08:35:00Z',
              };
              return http.Response(
                jsonEncode({'status': 'Success', 'data': remoteComments[i]}),
                200,
              );
            }
          }
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/api/v1/comments/cmt-new-id') {
          remoteComments.removeWhere((c) => c['id'] == 'cmt-new-id');
          return http.Response(
            jsonEncode({'status': 'Success', 'data': {'id': 'cmt-new-id'}}),
            200,
          );
        }
        return http.Response('{"message":"not found"}', 404);
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TaskCommentSection(taskId: 'task-123'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Remote comment from Jerry should be visible immediately
      expect(find.text('Komentar dari perangkat lain'), findsOneWidget);
      expect(find.text('Jerry'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      // Post new comment -> sent to REST API
      await tester.enterText(find.byType(TextField), 'Mantap, diterima!');
      await tester.tap(find.byTooltip('Kirim Komentar'));
      await tester.pumpAndSettle();

      expect(find.text('Mantap, diterima!'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(
        requests.any(
          (r) =>
              r.method == 'POST' &&
              r.url.path == '/api/v1/cards/task-123/comments',
        ),
        isTrue,
      );

      // Edit own comment -> sends PUT to REST API
      await tester.tap(find.byTooltip('Edit komentar'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'Mantap, sudah diedit!',
      );
      await tester.tap(find.text('Simpan'));
      await tester.pumpAndSettle();

      expect(find.text('Mantap, sudah diedit!'), findsOneWidget);
      expect(find.text('(diedit)'), findsOneWidget);
      expect(
        requests.any(
          (r) =>
              r.method == 'PUT' &&
              r.url.path == '/api/v1/comments/cmt-new-id',
        ),
        isTrue,
      );

      // Delete own comment -> sends DELETE to REST API
      await tester.tap(find.byTooltip('Hapus komentar'));
      await tester.pumpAndSettle();

      expect(find.text('Mantap, sudah diedit!'), findsNothing);
      expect(find.text('1'), findsOneWidget);
      expect(
        requests.any(
          (r) =>
              r.method == 'DELETE' &&
              r.url.path == '/api/v1/comments/cmt-new-id',
        ),
        isTrue,
      );

      // Type a draft and start replying, then simulate a remote comment arriving
      await tester.tap(find.text('Balas'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Lagi ngetik draft...');
      await tester.pump();

      remoteComments.add({
        'id': 'cmt-live',
        'task_id': 'task-123',
        'author_id': 'user-justyn',
        'author_name': 'Justyn',
        'author_email': 'justyn@example.com',
        'author_role': 'Backend Developer',
        'author_color': 0xFF6B3FA0,
        'author_preset': 'initials',
        'content': 'Komentar baru masuk live!',
        'created_at': '2026-11-28T09:00:00Z',
      });

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(find.text('Komentar baru masuk live!'), findsOneWidget);
      expect(find.text('Justyn'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('Membalas Jerry'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'Lagi ngetik draft...',
      );

      // Update Jerry's profile in backend -> old comment must sync to new PFP/role/name
      remoteProfiles[0] = {
        'public_id': 'user-jerry',
        'name': 'Jerry Updated',
        'email': 'jerry@example.com',
        'job_role': 'Lead Designer',
        'avatar_color': 0xFF6B3FA0,
        'avatar_preset': 'developer',
        'has_custom_avatar': true,
      };
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(find.text('Jerry Updated'), findsOneWidget);
      expect(find.text('Lead Designer'), findsOneWidget);
      expect(find.byIcon(Icons.code), findsOneWidget);
    },
  );
}
