import 'package:flutter/material.dart';

import 'sync_controller.dart';
import 'sync_models.dart';

/// Compact connection & sync status indicator for AppBar or Project Header.
class SyncStatusBadge extends StatelessWidget {
  final SyncController controller;
  final VoidCallback onTap;

  const SyncStatusBadge({
    super.key,
    required this.controller,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final status = controller.connectionStatus;
        final pending = controller.pendingCount;
        final hasErrors = controller.hasErrors;

        IconData icon;
        Color color;
        String label;

        if (status == ConnectionStateStatus.syncing) {
          icon = Icons.sync;
          color = Colors.blue.shade700;
          label = 'Menyinkronkan...';
        } else if (status == ConnectionStateStatus.offline) {
          icon = Icons.cloud_off_rounded;
          color = Colors.orange.shade800;
          label = pending > 0 ? 'Offline ($pending)' : 'Offline';
        } else if (hasErrors) {
          icon = Icons.error_outline_rounded;
          color = Colors.red.shade700;
          label = controller.conflictCount > 0
              ? '${controller.conflictCount} konflik'
              : '${controller.failedCount} gagal';
        } else if (pending > 0) {
          icon = Icons.cloud_upload_outlined;
          color = Colors.amber.shade800;
          label = '$pending menunggu';
        } else {
          icon = Icons.cloud_done_outlined;
          color = Colors.green.shade700;
          label = 'Tersinkron';
        }

        return InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: color.withValues(alpha: 0.30)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (status == ConnectionStateStatus.syncing)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                else
                  Icon(icon, size: 16, color: color),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Non-intrusive top banner shown automatically when offline, syncing, or
/// when sync errors/conflicts exist. Place above your main body content
/// inside a Column so it never overlays or blocks primary content.
class OfflineStatusBanner extends StatelessWidget {
  final SyncController controller;
  final VoidCallback onOpenSyncCenter;

  const OfflineStatusBanner({
    super.key,
    required this.controller,
    required this.onOpenSyncCenter,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final status = controller.connectionStatus;
        final pending = controller.pendingCount;
        final conflicts = controller.conflictCount;
        final failed = controller.failedCount;

        if (status == ConnectionStateStatus.online &&
            pending == 0 &&
            conflicts == 0 &&
            failed == 0) {
          return const SizedBox.shrink();
        }

        Color bgColor;
        Color fgColor;
        IconData icon;
        String message;

        if (status == ConnectionStateStatus.offline) {
          bgColor = const Color(0xFFFFF4E5);
          fgColor = const Color(0xFF9A5000);
          icon = Icons.cloud_off_rounded;
          message = 'Kamu sedang offline. Tetap bisa bekerja — perubahan akan tersinkron otomatis saat kembali online.';
        } else if (status == ConnectionStateStatus.syncing) {
          bgColor = const Color(0xFFE8F2FF);
          fgColor = const Color(0xFF0F4C81);
          icon = Icons.sync;
          message = 'Menyinkronkan perubahanmu...';
        } else if (conflicts > 0 || failed > 0) {
          bgColor = const Color(0xFFFDECEC);
          fgColor = const Color(0xFF9E1F1F);
          icon = Icons.warning_amber_rounded;
          message = conflicts > 0
              ? '$conflicts perubahan berkonflik dan perlu ditinjau.'
              : 'Sebagian perubahan belum berhasil tersinkron.';
        } else {
          bgColor = const Color(0xFFFFF8E1);
          fgColor = const Color(0xFF8A6100);
          icon = Icons.schedule_rounded;
          message = '$pending perubahan menunggu sinkron.';
        }

        return Material(
          color: bgColor,
          child: InkWell(
            onTap: onOpenSyncCenter,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: fgColor),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      message,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: fgColor,
                      ),
                    ),
                  ),
                  Text(
                    'Detail',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: fgColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
