import 'package:flutter/material.dart';

import 'activity_feed_controller.dart';
import 'activity_feed_service.dart';
import 'activity_feed_empty_state.dart';
import 'activity_feed_loading_state.dart';
import 'activity_feed_timeline.dart';

/// Halaman/Tab Team Activity Feed yang terintegrasi di dalam halaman Project Detail.
///
/// INTEGRATION:
/// Pasang widget ini sebagai salah satu tab di `ProjectDetailScreen` existing, misalnya:
/// ```dart
/// TabBarView(
///   children: [
///     ProjectOverviewTab(project: project),
///     ProjectBoardTab(project: project),
///     ProjectCalendarTab(project: project),
///     ActivityFeedScreen(
///       projectId: project.id,
///       projectName: project.name,
///       repository: activityFeedRepository,
///       realtimeSource: activityRealtimeSource, // opsional
///     ),
///   ],
/// )
/// ```
class ActivityFeedScreen extends StatefulWidget {
  final String projectId;
  final String projectName;
  final ActivityFeedRepository repository;
  final ActivityRealtimeSource? realtimeSource;

  /// Opsional: jika ingin inject controller dari luar (misal saat testing atau Provider existing).
  final ActivityFeedController? controller;

  /// Set `false` jika `ProjectDetailScreen` existing sudah menampilkan header nama project.
  final bool showHeader;

  const ActivityFeedScreen({
    super.key,
    required this.projectId,
    required this.projectName,
    required this.repository,
    this.realtimeSource,
    this.controller,
    this.showHeader = true,
  });

  @override
  State<ActivityFeedScreen> createState() => _ActivityFeedScreenState();
}

class _ActivityFeedScreenState extends State<ActivityFeedScreen>
    with AutomaticKeepAliveClientMixin {
  late final ActivityFeedController _controller;
  late final bool _ownsController;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ??
        ActivityFeedController(
          projectId: widget.projectId,
          repository: widget.repository,
          realtimeSource: widget.realtimeSource,
        );
    _controller.initialize();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.projectName,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Activity Feed',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Segarkan aktivitas',
                  onPressed: _controller.refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
        Expanded(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              switch (_controller.status) {
                case ActivityFeedStatus.initialLoading:
                  return const ActivityFeedLoadingState();
                case ActivityFeedStatus.empty:
                  return ActivityFeedEmptyState(onRefresh: _controller.refresh);
                case ActivityFeedStatus.error:
                  return ActivityFeedErrorState(
                    message:
                        _controller.errorMessage ??
                        'Terjadi kesalahan saat memuat aktivitas.',
                    onRetry: _controller.loadInitial,
                  );
                case ActivityFeedStatus.success:
                case ActivityFeedStatus.loadingMore:
                case ActivityFeedStatus.refreshing:
                  return ActivityFeedTimeline(
                    items: _controller.items,
                    isLoadingMore:
                        _controller.status == ActivityFeedStatus.loadingMore,
                    hasMore: _controller.hasMore,
                    pendingNewCount: _controller.pendingNewCount,
                    onRefresh: _controller.refresh,
                    onLoadMore: _controller.loadMore,
                    onScrolledDownChanged: _controller.setScrolledDown,
                    onTapNewActivities: _controller.applyPendingRealtimeItems,
                  );
              }
            },
          ),
        ),
      ],
    );
  }
}
