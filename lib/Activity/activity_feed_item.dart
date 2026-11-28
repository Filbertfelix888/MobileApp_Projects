import 'package:flutter/material.dart';

import 'activity_feed_model.dart';

/// Komponen item aktivitas individual pada Team Activity Feed.
/// Menampilkan avatar/inisial, nama anggota, deskripsi natural, timestamp, dan ikon sesuai action_type.
class ActivityFeedItem extends StatelessWidget {
  final ActivityLog activity;
  final bool isLastInGroup;

  const ActivityFeedItem({
    super.key,
    required this.activity,
    this.isLastInGroup = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visual = _resolveActionVisual(activity.actionType, colorScheme);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Kolom kiri: Avatar + garis timeline tipis
          SizedBox(
            width: 44,
            child: Column(
              children: [
                _buildAvatarWithBadge(context, visual),
                if (!isLastInGroup)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // Kolom kanan: Konten aktivitas
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          activity.user.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        formatActivityTime(activity.createdAt),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    activity.description,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurface.withValues(alpha: 0.88),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    formatIndonesianDateTime(activity.createdAt),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatarWithBadge(BuildContext context, _ActionVisual visual) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasAvatar =
        activity.user.avatar != null && activity.user.avatar!.trim().isNotEmpty;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: colorScheme.primaryContainer,
          backgroundImage: hasAvatar
              ? NetworkImage(activity.user.avatar!)
              : null,
          child: hasAvatar
              ? null
              : Text(
                  activity.user.initials,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
        ),
        Positioned(
          right: -3,
          bottom: -3,
          child: Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: colorScheme.surface,
              shape: BoxShape.circle,
              border: Border.all(color: colorScheme.outlineVariant, width: 1),
            ),
            child: Icon(visual.icon, size: 11, color: visual.color),
          ),
        ),
      ],
    );
  }

  static _ActionVisual _resolveActionVisual(
    String actionType,
    ColorScheme colorScheme,
  ) {
    switch (actionType) {
      case ActivityActionTypes.taskCreated:
        return _ActionVisual(Icons.add_task_rounded, colorScheme.primary);
      case ActivityActionTypes.taskCompleted:
        return const _ActionVisual(
          Icons.check_circle_rounded,
          Color(0xFF1E8E3E),
        );
      case ActivityActionTypes.taskReopened:
        return _ActionVisual(Icons.replay_rounded, colorScheme.tertiary);
      case ActivityActionTypes.taskStatusChanged:
        return _ActionVisual(Icons.sync_alt_rounded, colorScheme.secondary);
      case ActivityActionTypes.taskAssigned:
        return _ActionVisual(Icons.person_rounded, colorScheme.primary);
      case ActivityActionTypes.taskUnassigned:
        return _ActionVisual(
          Icons.person_off_outlined,
          colorScheme.onSurfaceVariant,
        );
      case ActivityActionTypes.taskDeleted:
      case ActivityActionTypes.cardDeleted:
      case ActivityActionTypes.listDeleted:
        return _ActionVisual(Icons.delete_outline_rounded, colorScheme.error);
      case ActivityActionTypes.cardCreated:
      case ActivityActionTypes.cardUpdated:
        return _ActionVisual(Icons.view_kanban_outlined, colorScheme.primary);
      case ActivityActionTypes.listCreated:
      case ActivityActionTypes.listUpdated:
        return _ActionVisual(Icons.view_list_rounded, colorScheme.secondary);
      case ActivityActionTypes.memberAdded:
        return _ActionVisual(
          Icons.person_add_alt_1_rounded,
          colorScheme.primary,
        );
      case ActivityActionTypes.memberRemoved:
        return _ActionVisual(Icons.person_remove_outlined, colorScheme.error);
      case ActivityActionTypes.projectCreated:
      case ActivityActionTypes.projectUpdated:
        return _ActionVisual(Icons.folder_outlined, colorScheme.primary);
      default:
        return _ActionVisual(
          Icons.history_rounded,
          colorScheme.onSurfaceVariant,
        );
    }
  }

  /// Format jam ringkas `HH.mm` (misal: `09.15`).
  static String formatActivityTime(DateTime dateTime) {
    final hh = dateTime.hour.toString().padLeft(2, '0');
    final mm = dateTime.minute.toString().padLeft(2, '0');
    return '$hh.$mm';
  }

  /// Format lengkap Bahasa Indonesia: `Senin, 16 November 2026 • 09.15`.
  static String formatIndonesianDateTime(DateTime dateTime) {
    return '${formatIndonesianDate(dateTime)} • ${formatActivityTime(dateTime)}';
  }

  /// Format tanggal Bahasa Indonesia: `Senin, 16 November 2026`.
  static String formatIndonesianDate(DateTime dateTime) {
    const weekdays = [
      'Senin',
      'Selasa',
      'Rabu',
      'Kamis',
      'Jumat',
      'Sabtu',
      'Minggu',
    ];
    const months = [
      'Januari',
      'Februari',
      'Maret',
      'April',
      'Mei',
      'Juni',
      'Juli',
      'Agustus',
      'September',
      'Oktober',
      'November',
      'Desember',
    ];
    final dayName = weekdays[(dateTime.weekday - 1).clamp(0, 6)];
    final monthName = months[(dateTime.month - 1).clamp(0, 11)];
    return '$dayName, ${dateTime.day} $monthName ${dateTime.year}';
  }
}

class _ActionVisual {
  final IconData icon;
  final Color color;

  const _ActionVisual(this.icon, this.color);
}
