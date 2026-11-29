import 'package:flutter/material.dart';

import 'sync_models.dart';
import 'sync_controller.dart';
import 'conflict_resolution_sheet.dart';
import 'sync_feedback_helper.dart';

/// Full Sync Center screen displaying connection state, last sync timestamp,
/// pending/syncing/failed queue items, and conflicts requiring attention.
class SyncCenterPage extends StatelessWidget {
  final SyncController controller;

  const SyncCenterPage({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pusat Sinkronisasi'),
        actions: [
          IconButton(
            tooltip: 'Segarkan status',
            icon: const Icon(Icons.refresh),
            onPressed: () => controller.refreshState(),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final status = controller.connectionStatus;
          final pendingItems = controller.queueItems
              .where(
                (e) =>
                    e.status == SyncQueueStatus.pending ||
                    e.status == SyncQueueStatus.inProgress,
              )
              .toList();
          final failedItems = controller.queueItems
              .where(
                (e) =>
                    e.status == SyncQueueStatus.failed ||
                    e.status == SyncQueueStatus.permanentFailure,
              )
              .toList();
          final conflicts = controller.conflicts;

          return RefreshIndicator(
            onRefresh: () async => controller.syncNow(),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildSummaryCard(context, status),
                const SizedBox(height: 16),
                _buildActionButtons(context, status, failedItems.isNotEmpty),
                const SizedBox(height: 24),
                if (conflicts.isNotEmpty) ...[
                  _sectionHeader(
                    'Konflik yang Perlu Ditinjau (${conflicts.length})',
                  ),
                  const SizedBox(height: 8),
                  ...conflicts.map((c) => _buildConflictTile(context, c)),
                  const SizedBox(height: 20),
                ],
                if (failedItems.isNotEmpty) ...[
                  _sectionHeader('Perubahan Gagal (${failedItems.length})'),
                  const SizedBox(height: 8),
                  ...failedItems.map(_buildQueueTile),
                  const SizedBox(height: 20),
                ],
                _sectionHeader(
                  'Menunggu & Menyinkronkan (${pendingItems.length})',
                ),
                const SizedBox(height: 8),
                if (pendingItems.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Semua perubahan sudah tersinkron.'),
                    ),
                  )
                else
                  ...pendingItems.map(_buildQueueTile),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSummaryCard(BuildContext context, ConnectionStateStatus status) {
    final lastSynced = controller.lastSyncedAt != null
        ? controller.lastSyncedAt!.toLocal().toString().substring(0, 19)
        : 'Belum pernah sinkron';

    final statusText = switch (status) {
      ConnectionStateStatus.online => 'Online',
      ConnectionStateStatus.offline => 'Offline',
      ConnectionStateStatus.syncing => 'Menyinkronkan...',
    };

    return Card(
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Koneksi: $statusText',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  'Sinkron terakhir: $lastSynced',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _metric(
                  'Menunggu',
                  controller.pendingCount,
                  Colors.amber.shade800,
                ),
                _metric(
                  'Tersinkron',
                  controller.sessionSyncedCount,
                  Colors.green.shade700,
                ),
                _metric('Gagal', controller.failedCount, Colors.red.shade700),
                _metric('Konflik', controller.conflictCount, Colors.deepOrange),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, int value, Color color) => Column(
    children: [
      Text(
        '$value',
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
      const SizedBox(height: 2),
      Text(label, style: const TextStyle(fontSize: 12)),
    ],
  );

  Widget _buildActionButtons(
    BuildContext context,
    ConnectionStateStatus status,
    bool hasFailed,
  ) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: status == ConnectionStateStatus.syncing
                ? null
                : () async {
                    final summary = await controller.syncNow();
                    if (!context.mounted) return;
                    if (summary.failed > 0) {
                      SyncFeedbackHelper.showSyncFailed(context);
                    } else if (summary.applied > 0 || summary.merged > 0) {
                      SyncFeedbackHelper.showSyncSuccess(context);
                    }
                  },
            icon: const Icon(Icons.sync),
            label: const Text('Sinkronkan Sekarang'),
          ),
        ),
        if (hasFailed) ...[
          const SizedBox(width: 12),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: status == ConnectionStateStatus.syncing
                  ? null
                  : () => controller.retryFailed(),
              icon: const Icon(Icons.replay),
              label: const Text('Coba Lagi yang Gagal'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildConflictTile(BuildContext context, SyncConflict conflict) {
    return Card(
      color: const Color(0xFFFFF3EE),
      child: ListTile(
        leading: const Icon(Icons.merge_type, color: Colors.deepOrange),
        title: Text(
          conflict.entityTitle,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          conflict.conflictType == 'delete_update_conflict'
              ? 'Dihapus atau diubah anggota tim lain'
              : '${conflict.fieldConflicts.length} field berkonflik',
        ),
        trailing: TextButton(
          onPressed: () {
            showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              builder: (_) => ConflictResolutionSheet(
                conflict: conflict,
                controller: controller,
              ),
            );
          },
          child: const Text('Tinjau Konflik'),
        ),
      ),
    );
  }

  Widget _buildQueueTile(SyncQueueItem item) {
    final title =
        item.payload['title'] ??
        item.payload['name'] ??
        '${item.entityType.value} (${item.entityLocalId.substring(0, 8)})';
    return Card(
      child: ListTile(
        leading: Icon(
          item.status == SyncQueueStatus.failed ||
                  item.status == SyncQueueStatus.permanentFailure
              ? Icons.error_outline
              : Icons.cloud_upload_outlined,
          color:
              item.status == SyncQueueStatus.failed ||
                  item.status == SyncQueueStatus.permanentFailure
              ? Colors.red.shade700
              : Colors.blueGrey,
        ),
        title: Text(
          '${item.operationType.value} ${item.entityType.value}: $title',
        ),
        subtitle: Text(
          item.lastError != null
              ? 'Error: ${item.lastError} (percobaan: ${item.retryCount})'
              : 'Status: ${item.status.value}',
        ),
      ),
    );
  }

  Widget _sectionHeader(String text) => Text(
    text,
    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
  );
}
