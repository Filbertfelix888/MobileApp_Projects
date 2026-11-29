import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../environment_config.dart';
import '../session_manager.dart';
import 'connectivity_service.dart';
import 'local_database.dart';
import 'offline_project_repository.dart';
import 'sync_controller.dart';
import 'sync_engine.dart';
import 'sync_queue_service.dart';

/// Titik masuk tunggal fitur Offline Mode & Automatic Synchronization.
///
/// Mengikuti pola aplikasi ini (kelas statis seperti Network &
/// SessionManager): membangun seluruh graph sync dari sesi yang sedang
/// aktif, dan aman dipanggil berkali-kali — inisialisasi hanya terjadi
/// sekali per user. Kegagalan inisialisasi (mis. plugin belum siap di
/// test) tidak pernah mengganggu aplikasi utama; fitur sync hanya
/// tidak aktif.
class OfflineSync {
  static SyncController? _controller;
  static String? _initializedUserId;
  static Future<void>? _initializing;

  static SyncController? get controller => _controller;
  static bool get isInitialized => _controller != null;

  /// Inisialisasi sync bila ada sesi login yang tersimpan. Dipanggil dari
  /// main() (sesi lama yang ter-restore) dan dari halaman project
  /// (setelah login baru).
  static Future<void> initializeIfLoggedIn() {
    return _initializing ??= _initialize().whenComplete(() {
      _initializing = null;
    });
  }

  static Future<void> _initialize() async {
    try {
      final session = await SessionManager.getSession();
      final userId = session?['public_id']?.toString();
      if (userId == null || userId.isEmpty) return;
      if (_controller != null && _initializedUserId == userId) return;

      final baseUrl = EnvironmentConfig.baseUrl;
      final localDb = LocalDatabase();
      final queueService = SyncQueueService(localDb);
      final connectivityService = ConnectivityService(
        healthCheckUrl: '$baseUrl/api/health',
      );
      final repository = OfflineProjectRepository(
        localDb: localDb,
        queueService: queueService,
      );
      final engine = SyncEngine(
        apiBaseUrl: baseUrl,
        deviceId: await _deviceId(),
        localDb: localDb,
        queueService: queueService,
        connectivityService: connectivityService,
        authTokenProvider: () => SessionManager.getToken(),
        currentUserIdProvider: () async {
          final s = await SessionManager.getSession();
          return s?['public_id']?.toString();
        },
      );
      final controller = SyncController(
        localDb: localDb,
        queueService: queueService,
        connectivityService: connectivityService,
        syncEngine: engine,
        repository: repository,
      );

      _controller = controller;
      _initializedUserId = userId;

      await controller.initializeForUser(userId);
      await engine.start();
    } catch (_) {
      // Fitur sync tidak boleh menjatuhkan aplikasi utama.
      _controller = null;
      _initializedUserId = null;
    }
  }

  /// Device ID persisten untuk header push (dibuat sekali per install).
  static Future<String> _deviceId() async {
    const key = 'OFFLINE_SYNC_DEVICE_ID';
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(key);
    if (existing != null && existing.isNotEmpty) return existing;
    final created = const Uuid().v4();
    await prefs.setString(key, created);
    return created;
  }

  /// Dipakai test untuk mereset state statis.
  static void resetForTesting() {
    _controller = null;
    _initializedUserId = null;
    _initializing = null;
  }
}
