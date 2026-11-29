import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../environment_config.dart';
import '../session_manager.dart';
import 'connectivity_service.dart';
import 'local_database.dart';
import 'offline_project_repository.dart';
import 'sync_controller.dart';
import 'sync_models.dart';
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

  /// Login BE mengembalikan `data.user.public_id` / `data.user.name`
  /// (bukan di level atas sesi).
  static String? userIdOf(Map<String, dynamic>? session) {
    final user = session?['user'];
    return user is Map ? user['public_id']?.toString() : null;
  }

  static String? userNameOf(Map<String, dynamic>? session) {
    final user = session?['user'];
    return user is Map ? user['name']?.toString() : null;
  }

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
      final userId = userIdOf(session);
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
          return userIdOf(s);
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

  /// Jembatan untuk form "Buat proyek baru" yang sudah ada: bila
  /// pembuatan proyek lewat API gagal KARENA backend tidak terjangkau
  /// (offline), proyek disimpan lokal lewat antrean sync dan `true`
  /// dikembalikan. Bila backend terjangkau (berarti error-nya memang
  /// dari server) atau fitur sync tidak aktif, `false` dikembalikan
  /// supaya pemanggil menampilkan error aslinya.
  static Future<bool> saveProjectOfflineIfUnreachable({
    required String title,
    required String description,
    DateTime? dueDate,
  }) async {
    try {
      await initializeIfLoggedIn();
      final controller = _controller;
      if (controller == null) return false;
      final reachable = await controller.connectivityService
          .checkBackendReachability();
      if (reachable) return false;
      final session = await SessionManager.getSession();
      final userId = userIdOf(session);
      if (userId == null || userId.isEmpty) return false;
      final actorName = userNameOf(session) ?? 'Kamu';
      await controller.repository.createProject(
        accountUserId: userId,
        actorName: actorName,
        title: title,
        description: description,
        dueDate: dueDate,
      );
      await controller.refreshState();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Proyek lokal yang belum punya padanan di server (dibuat saat
  /// offline, menunggu sinkron) — untuk ditampilkan di daftar proyek
  /// dengan penanda khusus. Daftar kosong bila sync tidak aktif.
  static Future<List<LocalProject>> pendingProjects() async {
    try {
      await initializeIfLoggedIn();
      final controller = _controller;
      if (controller == null) return const [];
      final session = await SessionManager.getSession();
      final userId = userIdOf(session);
      if (userId == null || userId.isEmpty) return const [];
      final projects = await controller.repository.getProjects(
        accountUserId: userId,
      );
      return projects
          .where((p) => p.serverId == null && p.syncStatus != SyncStatus.synced)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Dipakai test untuk mereset state statis.
  static void resetForTesting() {
    _controller = null;
    _initializedUserId = null;
    _initializing = null;
  }
}
