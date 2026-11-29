import 'package:flutter/material.dart';

/// Consistent user feedback for offline CRUD, sync confirmation, retry
/// safety, and logout confirmation when pending changes exist.
class SyncFeedbackHelper {
  static void showSavedLocally(BuildContext context, {String entity = 'Task'}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$entity tersimpan lokal. Akan tersinkron otomatis saat kamu online.',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  static void showSyncSuccess(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Perubahan berhasil tersinkron.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  static void showSyncFailed(BuildContext context) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Perubahan belum bisa tersinkron. Data lokalmu aman dan akan dicoba lagi.',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Warns the user before logging out if unsynced offline changes remain
  /// in `sync_queue`.
  /// Returns:
  /// - `null` if user cancels logout
  /// - `false` if user logs out while preserving pending queue for when
  ///   they sign back in
  /// - `true` if user explicitly chooses to discard unsynced changes
  static Future<bool?> confirmLogoutWithPendingChanges(
    BuildContext context, {
    required int pendingCount,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Masih Ada Perubahan Belum Tersinkron'),
        content: Text(
          'Kamu punya $pendingCount perubahan offline yang belum terkirim ke server. '
          'Perubahan itu tidak akan pernah terkirim memakai akun lain.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('Batal'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Simpan & Keluar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Buang & Keluar'),
          ),
        ],
      ),
    );
  }
}
