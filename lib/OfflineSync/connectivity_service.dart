import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

import 'sync_models.dart';

/// Determines true backend reachability (not merely Wi-Fi/cellular radio state).
/// - Uses `connectivity_plus` for OS network change events.
/// - Verifies actual backend availability via `GET /api/health` with short timeout.
/// - Debounces rapid network flaps and uses capped periodic probing when backend is down.
class ConnectivityService {
  final String healthCheckUrl;
  final http.Client _httpClient;
  final Connectivity _connectivity;
  final Duration healthTimeout;

  final StreamController<ConnectionStateStatus> _statusController =
      StreamController<ConnectionStateStatus>.broadcast();

  ConnectionStateStatus _currentStatus = ConnectionStateStatus.offline;
  bool _isSyncing = false;
  bool _isChecking = false;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _debounceTimer;
  Timer? _recoveryProbeTimer;
  int _consecutiveFailures = 0;

  ConnectivityService({
    required this.healthCheckUrl,
    http.Client? httpClient,
    Connectivity? connectivity,
    this.healthTimeout = const Duration(seconds: 4),
  }) : _httpClient = httpClient ?? http.Client(),
       _connectivity = connectivity ?? Connectivity();

  ConnectionStateStatus get currentStatus =>
      _isSyncing ? ConnectionStateStatus.syncing : _currentStatus;

  bool get isOnline => _currentStatus == ConnectionStateStatus.online;

  Stream<ConnectionStateStatus> get statusStream => _statusController.stream;

  /// Start listening to OS connectivity changes and run an initial backend health check.
  Future<void> initialize() async {
    await checkBackendReachability();
    _connectivitySub = _connectivity.onConnectivityChanged.listen((results) {
      _debounceTimer?.cancel();
      _debounceTimer = Timer(const Duration(milliseconds: 600), () {
        final hasTransport = results.any((r) => r != ConnectivityResult.none);
        if (!hasTransport) {
          _updateBaseStatus(ConnectionStateStatus.offline);
          _recoveryProbeTimer?.cancel();
        } else {
          checkBackendReachability();
        }
      });
    });
  }

  /// Marks active syncing state without losing underlying online/offline truth.
  void setSyncing(bool syncing) {
    if (_isSyncing == syncing) return;
    _isSyncing = syncing;
    _statusController.add(currentStatus);
  }

  /// Probes the actual backend health endpoint so Wi-Fi without server access reports OFFLINE.
  Future<bool> checkBackendReachability() async {
    if (_isChecking) return isOnline;
    _isChecking = true;
    try {
      final results = await _connectivity.checkConnectivity();
      final hasTransport = results.any((r) => r != ConnectivityResult.none);
      if (!hasTransport) {
        _updateBaseStatus(ConnectionStateStatus.offline);
        return false;
      }

      final response = await _httpClient
          .get(Uri.parse(healthCheckUrl))
          .timeout(healthTimeout);

      if (response.statusCode >= 200 && response.statusCode < 300) {
        _consecutiveFailures = 0;
        _recoveryProbeTimer?.cancel();
        _updateBaseStatus(ConnectionStateStatus.online);
        return true;
      } else {
        _handleBackendUnavailable();
        return false;
      }
    } catch (_) {
      _handleBackendUnavailable();
      return false;
    } finally {
      _isChecking = false;
    }
  }

  void _handleBackendUnavailable() {
    _updateBaseStatus(ConnectionStateStatus.offline);
    _consecutiveFailures++;
    // Capped exponential probe (10s -> 20s -> 40s -> max 120s) to avoid infinite request spam
    final seconds = (10 * (1 << (_consecutiveFailures - 1).clamp(0, 4))).clamp(
      10,
      120,
    );
    _recoveryProbeTimer?.cancel();
    _recoveryProbeTimer = Timer(Duration(seconds: seconds), () {
      checkBackendReachability();
    });
  }

  void _updateBaseStatus(ConnectionStateStatus next) {
    if (_currentStatus == next) return;
    _currentStatus = next;
    _statusController.add(currentStatus);
  }

  Future<void> dispose() async {
    await _connectivitySub?.cancel();
    _debounceTimer?.cancel();
    _recoveryProbeTimer?.cancel();
    await _statusController.close();
  }
}
