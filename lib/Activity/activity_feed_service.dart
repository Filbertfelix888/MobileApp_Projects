import 'dart:async';

import '../network.dart';
import 'activity_feed_model.dart';

/// Exception khusus untuk kegagalan pengambilan Activity Feed dengan pesan
/// ramah user.
class ActivityFeedException implements Exception {
  final String message;
  final int? statusCode;

  const ActivityFeedException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Kontrak repository agar mudah diganti dengan implementasi jaringan
/// existing maupun fake pada testing.
abstract class ActivityFeedRepository {
  Future<ActivityFeedPage> fetchActivities({
    required String projectId,
    int page = 1,
    int limit = 20,
  });
}

/// Kontrak opsional untuk stream real-time (WebSocket / Realtime / Polling
/// fallback).
abstract class ActivityRealtimeSource {
  Stream<ActivityLog> subscribeProjectActivities(String projectId);
  void dispose();
}

/// Implementasi repository yang memakai [Network] existing, sehingga token
/// sesi, base URL environment (QA/DEV), dan penanganan 401 mengikuti pola
/// yang sama dengan BoardService, TaskService, dan DashboardService.
///
/// Endpoint mengikuti spesifikasi template Team Activity Feed:
/// `GET /api/projects/:projectId/activities?page=1&limit=20`
/// (projectId di sini adalah public_id board yang dibuka di
/// ProjectDetailPage).
class NetworkActivityFeedRepository implements ActivityFeedRepository {
  final int? expectedGeneration;

  const NetworkActivityFeedRepository({this.expectedGeneration});

  @override
  Future<ActivityFeedPage> fetchActivities({
    required String projectId,
    int page = 1,
    int limit = 20,
  }) async {
    final path = Uri(
      path: '/api/projects/${Uri.encodeComponent(projectId)}/activities',
      queryParameters: {'page': '$page', 'limit': '$limit'},
    ).toString();

    final dynamic response;
    try {
      response = await Network.get(
        path,
        expectedGeneration: expectedGeneration,
      );
    } on NetworkHttpException catch (error) {
      throw ActivityFeedException(error.message, statusCode: error.statusCode);
    }

    if (response is! Map) {
      throw const ActivityFeedException('Data aktivitas tidak valid');
    }
    return ActivityFeedPage.fromJson(Map<String, dynamic>.from(response));
  }
}

/// Fallback real-time berbasis polling ringan apabila backend belum memiliki
/// WebSocket/Realtime. Hanya mengambil halaman pertama secara berkala lalu
/// memancarkan item baru.
class PollingActivityRealtimeSource implements ActivityRealtimeSource {
  final ActivityFeedRepository repository;
  final Duration interval;

  Timer? _timer;
  StreamController<ActivityLog>? _controller;

  PollingActivityRealtimeSource({
    required this.repository,
    this.interval = const Duration(seconds: 20),
  });

  @override
  Stream<ActivityLog> subscribeProjectActivities(String projectId) {
    dispose();
    _controller = StreamController<ActivityLog>.broadcast();

    _timer = Timer.periodic(interval, (_) async {
      try {
        final page = await repository.fetchActivities(
          projectId: projectId,
          page: 1,
          limit: 10,
        );
        // Emit dari yang lebih lama ke terbaru agar urutan insert di
        // controller tetap benar.
        for (final item in page.items.reversed) {
          if (_controller != null && !_controller!.isClosed) {
            _controller!.add(item);
          }
        }
      } catch (_) {
        // Kegagalan polling diam-diam diabaikan agar tidak mengganggu UX.
      }
    });

    return _controller!.stream;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _controller?.close();
    _controller = null;
  }
}
