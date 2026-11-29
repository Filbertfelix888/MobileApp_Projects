import 'package:flutter/material.dart';

import 'activity_feed_model.dart';
import 'activity_feed_item.dart';

/// Menampilkan daftar aktivitas yang dikelompokkan berdasarkan tanggal (Hari Ini, Kemarin,
/// atau tanggal lengkap) dengan dukungan pull-to-refresh, infinite scrolling,
/// dan indikator aktivitas baru agar posisi scroll tidak terganggu.
class ActivityFeedTimeline extends StatefulWidget {
  final List<ActivityLog> items;
  final bool isLoadingMore;
  final bool hasMore;
  final int pendingNewCount;
  final Future<void> Function() onRefresh;
  final VoidCallback onLoadMore;
  final ValueChanged<bool> onScrolledDownChanged;
  final VoidCallback onTapNewActivities;

  const ActivityFeedTimeline({
    super.key,
    required this.items,
    required this.isLoadingMore,
    required this.hasMore,
    required this.pendingNewCount,
    required this.onRefresh,
    required this.onLoadMore,
    required this.onScrolledDownChanged,
    required this.onTapNewActivities,
  });

  @override
  State<ActivityFeedTimeline> createState() => _ActivityFeedTimelineState();
}

class _ActivityFeedTimelineState extends State<ActivityFeedTimeline> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_handleScroll)
      ..dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;

    // Deteksi apakah user sedang membaca histori lama (> 120px dari atas)
    widget.onScrolledDownChanged(position.pixels > 120);

    // Trigger infinite scroll saat mendekati 200px dari bawah
    if (widget.hasMore &&
        !widget.isLoadingMore &&
        position.pixels >= position.maxScrollExtent - 200) {
      widget.onLoadMore();
    }
  }

  void _scrollToTopAndApply() {
    widget.onTapNewActivities();
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final grouped = _groupByDate(widget.items);
    final entries = grouped.entries.toList();

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: ListView.builder(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            itemCount: entries.length + (widget.isLoadingMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == entries.length) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                  ),
                );
              }

              final group = entries[index];
              final groupItems = group.value;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DateGroupHeader(label: group.key),
                  const SizedBox(height: 10),
                  for (var i = 0; i < groupItems.length; i++)
                    ActivityFeedItem(
                      activity: groupItems[i],
                      isLastInGroup: i == groupItems.length - 1,
                    ),
                  const SizedBox(height: 8),
                ],
              );
            },
          ),
        ),
        if (widget.pendingNewCount > 0)
          Positioned(
            top: 12,
            left: 0,
            right: 0,
            child: Center(
              child: FilledButton.tonalIcon(
                onPressed: _scrollToTopAndApply,
                icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                label: Text('${widget.pendingNewCount} aktivitas baru'),
              ),
            ),
          ),
      ],
    );
  }

  Map<String, List<ActivityLog>> _groupByDate(List<ActivityLog> items) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    final map = <String, List<ActivityLog>>{};
    for (final item in items) {
      final d = item.createdAt;
      final itemDay = DateTime(d.year, d.month, d.day);

      String label;
      if (itemDay == today) {
        label = 'Hari Ini';
      } else if (itemDay == yesterday) {
        label = 'Kemarin';
      } else {
        label = ActivityFeedItem.formatIndonesianDate(d);
      }

      map.putIfAbsent(label, () => <ActivityLog>[]).add(item);
    }
    return map;
  }
}

class _DateGroupHeader extends StatelessWidget {
  final String label;

  const _DateGroupHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Text(
        label,
        style: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurfaceVariant,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}
