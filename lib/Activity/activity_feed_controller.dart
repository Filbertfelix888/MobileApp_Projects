import 'dart:async';

import 'package:flutter/foundation.dart';

import 'activity_feed_model.dart';
import 'activity_feed_service.dart';

/// Status state management Team Activity Feed.
enum ActivityFeedStatus {
  initialLoading,
  loadingMore,
  success,
  empty,
  error,
  refreshing,
}

/// Controller Team Activity Feed menggunakan `ChangeNotifier` bawaan Flutter.
///
/// INTEGRATION:
/// - Jika project existing memakai Provider: bungkus dengan `ChangeNotifierProvider`.
/// - Jika project existing memakai Riverpod/Bloc/GetX: seluruh logika pagination,
///   deduplikasi, dan buffer real-time pada class ini dapat langsung dipindahkan
///   ke Notifier/Cubit/GetxController existing.
class ActivityFeedController extends ChangeNotifier {
  final String projectId;
  final ActivityFeedRepository repository;
  final ActivityRealtimeSource? realtimeSource;
  final int pageSize;

  ActivityFeedController({
    required this.projectId,
    required this.repository,
    this.realtimeSource,
    this.pageSize = 20,
  });

  ActivityFeedStatus _status = ActivityFeedStatus.initialLoading;
  ActivityFeedStatus get status => _status;

  final List<ActivityLog> _items = [];
  List<ActivityLog> get items => List.unmodifiable(_items);

  /// Menyimpan ID aktivitas yang sudah dimuat untuk mencegah duplikasi
  /// baik dari pagination maupun event real-time.
  final Set<String> _knownIds = <String>{};

  /// Buffer aktivitas baru yang masuk ketika user sedang scroll membaca histori lama,
  /// agar posisi scroll user TIDAK melompat ke atas secara paksa.
  final List<ActivityLog> _pendingRealtimeItems = [];
  int get pendingNewCount => _pendingRealtimeItems.length;

  bool _isUserScrolledDown = false;
  bool get isUserScrolledDown => _isUserScrolledDown;

  ActivityPagination _pagination = const ActivityPagination(
    page: 1,
    limit: 20,
    total: 0,
    totalPages: 0,
  );
  ActivityPagination get pagination => _pagination;
  bool get hasMore => _pagination.hasMore;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  bool _isFetching = false;
  StreamSubscription<ActivityLog>? _realtimeSub;

  /// Memuat halaman pertama dan memulai langganan real-time (jika tersedia).
  Future<void> initialize() async {
    await loadInitial();
    _subscribeRealtime();
  }

  Future<void> loadInitial() async {
    if (_isFetching) return;
    _isFetching = true;
    _status = ActivityFeedStatus.initialLoading;
    _errorMessage = null;
    notifyListeners();

    try {
      final result = await repository.fetchActivities(
        projectId: projectId,
        page: 1,
        limit: pageSize,
      );
      _replaceAll(result);
    } catch (e) {
      _status = ActivityFeedStatus.error;
      _errorMessage = e.toString();
    } finally {
      _isFetching = false;
      notifyListeners();
    }
  }

  /// Pull-to-refresh: memuat ulang halaman pertama dan menggabungkan item terbaru.
  Future<void> refresh() async {
    if (_isFetching) return;
    _isFetching = true;
    _status = ActivityFeedStatus.refreshing;
    _errorMessage = null;
    notifyListeners();

    try {
      final result = await repository.fetchActivities(
        projectId: projectId,
        page: 1,
        limit: pageSize,
      );
      _pendingRealtimeItems.clear();
      _replaceAll(result);
    } catch (e) {
      // Jika sudah ada data sebelumnya, pertahankan data agar layar tidak kosong tiba-tiba
      if (_items.isEmpty) {
        _status = ActivityFeedStatus.error;
      } else {
        _status = ActivityFeedStatus.success;
      }
      _errorMessage = e.toString();
    } finally {
      _isFetching = false;
      notifyListeners();
    }
  }

  /// Infinite scrolling: memuat halaman berikutnya secara lazy.
  Future<void> loadMore() async {
    if (_isFetching || !hasMore) return;
    _isFetching = true;
    _status = ActivityFeedStatus.loadingMore;
    notifyListeners();

    try {
      final nextPage = _pagination.page + 1;
      final result = await repository.fetchActivities(
        projectId: projectId,
        page: nextPage,
        limit: pageSize,
      );

      for (final item in result.items) {
        if (item.id.isNotEmpty && _knownIds.add(item.id)) {
          _items.add(item);
        }
      }
      _pagination = result.pagination;
      _status = _items.isEmpty
          ? ActivityFeedStatus.empty
          : ActivityFeedStatus.success;
    } catch (e) {
      _errorMessage = e.toString();
      _status = _items.isEmpty
          ? ActivityFeedStatus.error
          : ActivityFeedStatus.success;
    } finally {
      _isFetching = false;
      notifyListeners();
    }
  }

  /// Dipanggil oleh ScrollController di UI untuk memberitahu apakah user sedang membaca histori lama.
  void setScrolledDown(bool scrolledDown) {
    if (_isUserScrolledDown == scrolledDown) return;
    _isUserScrolledDown = scrolledDown;
    if (!scrolledDown && _pendingRealtimeItems.isNotEmpty) {
      applyPendingRealtimeItems();
    }
  }

  /// Menangani aktivitas baru dari WebSocket / Supabase Realtime / Polling.
  /// - Mencegah duplikasi dengan `_knownIds`.
  /// - Hanya menerima aktivitas milik `projectId` yang sedang aktif.
  /// - Menjaga posisi scroll saat user sedang membaca histori lama.
  void onRealtimeEvent(ActivityLog event) {
    if (event.projectId != projectId) return;
    if (event.id.isEmpty || _knownIds.contains(event.id)) return;

    _knownIds.add(event.id);

    if (_isUserScrolledDown) {
      _pendingRealtimeItems.insert(0, event);
      notifyListeners();
      return;
    }

    _items.insert(0, event);
    _status = ActivityFeedStatus.success;
    notifyListeners();
  }

  /// Memasukkan seluruh aktivitas yang ditahan di buffer saat user mengetuk indikator
  /// "X aktivitas baru" atau kembali ke bagian paling atas list.
  void applyPendingRealtimeItems() {
    if (_pendingRealtimeItems.isEmpty) return;
    _items.insertAll(0, _pendingRealtimeItems);
    _pendingRealtimeItems.clear();
    _status = ActivityFeedStatus.success;
    notifyListeners();
  }

  void _replaceAll(ActivityFeedPage result) {
    _items.clear();
    _knownIds.clear();
    for (final item in result.items) {
      if (item.id.isEmpty || _knownIds.add(item.id)) {
        _items.add(item);
      }
    }
    _pagination = result.pagination;
    _status = _items.isEmpty
        ? ActivityFeedStatus.empty
        : ActivityFeedStatus.success;
  }

  void _subscribeRealtime() {
    final source = realtimeSource;
    if (source == null) return;
    _realtimeSub?.cancel();
    _realtimeSub = source
        .subscribeProjectActivities(projectId)
        .listen(onRealtimeEvent, onError: (_) {});
  }

  @override
  void dispose() {
    _realtimeSub?.cancel();
    realtimeSource?.dispose();
    super.dispose();
  }
}
