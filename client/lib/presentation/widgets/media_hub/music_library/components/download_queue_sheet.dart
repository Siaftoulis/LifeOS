import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/direct_youtube_stream_resolver.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../music_formatters.dart';

enum _QueueFilter { all, active, failed, saved }

class DownloadQueueSheet extends StatefulWidget {
  const DownloadQueueSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const DownloadQueueSheet(),
    );
  }

  @override
  State<DownloadQueueSheet> createState() => _DownloadQueueSheetState();
}

class _DownloadQueueSheetState extends State<DownloadQueueSheet> {
  Timer? _pollTimer;
  bool _isFetching = false;
  bool _isRetryingAll = false;
  final Set<String> _expandedErrors = {};
  final Set<String> _retryingIds = {};
  _QueueFilter _filter = _QueueFilter.all;

  @override
  void initState() {
    super.initState();
    _refreshQueue();
    MusicRepository.instance.downloadQueue.addListener(_onQueueUpdated);
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    MusicRepository.instance.downloadQueue.removeListener(_onQueueUpdated);
    super.dispose();
  }

  void _onQueueUpdated() {
    if (mounted) _checkAndSchedulePolling();
  }

  Future<void> _refreshQueue() async {
    await MusicRepository.instance.loadDownloadQueue();
    if (mounted) _checkAndSchedulePolling();
  }

  bool _isActiveStatus(String status) {
    final s = status.toUpperCase();
    return s == 'PENDING' || s == 'DOWNLOADING';
  }

  bool _isRetryableStatus(String status) {
    final s = status.toUpperCase();
    return s == 'FAILED' || s == 'CANCELLED';
  }

  void _checkAndSchedulePolling() {
    if (!mounted) return;
    final queue = MusicRepository.instance.downloadQueue.value;
    final hasActive = queue.any((item) => _isActiveStatus(item.status));

    if (!hasActive) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }

    if (_pollTimer == null || !_pollTimer!.isActive) {
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (!mounted || _isFetching) return;
        _isFetching = true;
        try {
          final prevActiveIds = MusicRepository.instance.downloadQueue.value
              .where((i) => _isActiveStatus(i.status))
              .map((i) => i.id)
              .toSet();

          await MusicRepository.instance.loadDownloadQueue();
          if (!mounted) return;

          final newQueue = MusicRepository.instance.downloadQueue.value;
          final newlyCompleted = newQueue.any((i) =>
              prevActiveIds.contains(i.id) &&
              i.status.toUpperCase() == 'COMPLETED');
          if (newlyCompleted) {
            MusicRepository.instance.refresh();
          }

          if (!newQueue.any((i) => _isActiveStatus(i.status))) {
            _pollTimer?.cancel();
            _pollTimer = null;
          }
        } catch (e) {
          debugPrint('Download queue poll error: $e');
        } finally {
          _isFetching = false;
        }
      });
    }
  }

  Future<void> _retryItem(DownloadQueueItem item) async {
    if (_retryingIds.contains(item.id)) return;
    setState(() => _retryingIds.add(item.id));
    final ok = await MusicRepository.instance.enqueueDownload(
      DownloadQueueCreate(
        trackId: item.trackId,
        url: item.url,
        priority: item.priority,
        wifiOnly: item.wifiOnly,
        chargingOnly: item.chargingOnly,
        qualityMode: item.qualityMode.isNotEmpty ? item.qualityMode : 'best',
      ),
    );
    await _refreshQueue();
    if (!mounted) return;
    setState(() => _retryingIds.remove(item.id));
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not retry download. Check connection.')),
      );
    }
  }

  Future<void> _retryAllFailed(List<DownloadQueueItem> items) async {
    if (_isRetryingAll || items.isEmpty) return;
    setState(() => _isRetryingAll = true);
    int queued = 0;
    for (final item in items) {
      final ok = await MusicRepository.instance.enqueueDownload(
        DownloadQueueCreate(
          trackId: item.trackId,
          url: item.url,
          priority: item.priority,
          wifiOnly: item.wifiOnly,
          chargingOnly: item.chargingOnly,
          qualityMode: item.qualityMode.isNotEmpty ? item.qualityMode : 'best',
        ),
      );
      if (ok) queued++;
    }
    await _refreshQueue();
    if (!mounted) return;
    setState(() => _isRetryingAll = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          queued == 1
              ? 'Queued 1 song to try again.'
              : 'Queued $queued songs to try again.',
        ),
      ),
    );
  }

  Color _statusColor(String status, AppSkin skin) {
    switch (status.toUpperCase()) {
      case 'DOWNLOADING':
        return skin.aqua;
      case 'COMPLETED':
        return skin.green;
      case 'FAILED':
        return skin.red;
      case 'CANCELLED':
        return skin.textMuted;
      default:
        return skin.yellow;
    }
  }

  String _formatBytesMb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
  }

  String _thumbFor(DownloadQueueItem item, Map<String, MusicTrack> metadata) {
    final raw = item.displayThumbnail(metadata).trim();
    if (raw.isNotEmpty) return raw;
    if (DirectYouTubeStreamResolver.isYouTubeVideoId(item.trackId)) {
      return 'https://i.ytimg.com/vi/${item.trackId.trim()}/hqdefault.jpg';
    }
    return '';
  }

  List<DownloadQueueItem> _applyFilter(List<DownloadQueueItem> queue) {
    switch (_filter) {
      case _QueueFilter.active:
        return queue.where((i) => _isActiveStatus(i.status)).toList();
      case _QueueFilter.failed:
        return queue.where((i) => _isRetryableStatus(i.status)).toList();
      case _QueueFilter.saved:
        return queue
            .where((i) => i.status.toUpperCase() == 'COMPLETED')
            .toList();
      case _QueueFilter.all:
        return queue;
    }
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return Container(
      height: MediaQuery.of(context).size.height * 0.78,
      decoration: BoxDecoration(
        color: skin.bg0,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 32,
            offset: Offset(0, -8),
          )
        ],
      ),
      child: ValueListenableBuilder<List<DownloadQueueItem>>(
        valueListenable: MusicRepository.instance.downloadQueue,
        builder: (context, queue, _) {
          final activeCount =
              queue.where((i) => _isActiveStatus(i.status)).length;
          final failedItems =
              queue.where((i) => i.status.toUpperCase() == 'FAILED').toList();
          final failedOrCancelledCount =
              queue.where((i) => _isRetryableStatus(i.status)).length;
          final savedCount = queue
              .where((i) => i.status.toUpperCase() == 'COMPLETED')
              .length;
          final historyCount = savedCount + failedOrCancelledCount;
          final filtered = _applyFilter(queue);

          final summaryParts = <String>[];
          if (activeCount > 0) summaryParts.add('$activeCount active');
          if (failedOrCancelledCount > 0) {
            summaryParts.add('$failedOrCancelledCount need attention');
          }
          if (savedCount > 0) summaryParts.add('$savedCount saved');
          final summaryText = summaryParts.isNotEmpty
              ? summaryParts.join(' · ')
              : 'No songs waiting right now';

          return Column(
            children: [
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: skin.fg.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: skin.accent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.download_rounded,
                          color: skin.accent, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Downloads',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            summaryText,
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.refresh_rounded,
                          color: skin.textMuted, size: 20),
                      tooltip: 'Refresh',
                      onPressed: _refreshQueue,
                    ),
                    if (historyCount > 0)
                      TextButton(
                        onPressed: () async {
                          await MusicRepository.instance
                              .clearCompletedDownloads();
                          await _refreshQueue();
                        },
                        child: Text(
                          'Clear History',
                          style: TextStyle(
                            color: skin.textMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Text(
                  'Finished downloads are saved to your Home Server Library. To play without internet, choose "Save for Offline" on any song.',
                  style: TextStyle(
                    color: skin.textMuted.withValues(alpha: 0.85),
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ),
              if (queue.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _filterChip('All (${queue.length})',
                                  _QueueFilter.all, skin),
                              const SizedBox(width: 6),
                              _filterChip('Active ($activeCount)',
                                  _QueueFilter.active, skin),
                              const SizedBox(width: 6),
                              _filterChip('Failed ($failedOrCancelledCount)',
                                  _QueueFilter.failed, skin),
                              const SizedBox(width: 6),
                              _filterChip('Saved ($savedCount)',
                                  _QueueFilter.saved, skin),
                            ],
                          ),
                        ),
                      ),
                      if (failedItems.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: skin.accent,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: _isRetryingAll
                              ? null
                              : () => _retryAllFailed(failedItems),
                          icon: _isRetryingAll
                              ? SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: skin.accent,
                                  ),
                                )
                              : const Icon(Icons.replay_rounded, size: 15),
                          label: const Text(
                            'Retry Failed',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              Divider(color: skin.bg2, height: 1),
              Expanded(
                child: RefreshIndicator(
                  color: skin.accent,
                  onRefresh: _refreshQueue,
                  child: filtered.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            const SizedBox(height: 84),
                            Icon(
                              queue.isEmpty
                                  ? Icons.cloud_done_rounded
                                  : Icons.filter_list_off_rounded,
                              color: skin.textMuted,
                              size: 44,
                            ),
                            const SizedBox(height: 12),
                            Center(
                              child: Text(
                                queue.isEmpty
                                    ? 'Nothing downloading yet'
                                    : 'No downloads in this filter',
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Center(
                              child: Text(
                                queue.isEmpty
                                    ? 'Tap the download icon on any song to save it.'
                                    : 'Switch to All to see the rest of your history.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            return _buildQueueCard(filtered[i], skin);
                          },
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _filterChip(String label, _QueueFilter value, AppSkin skin) {
    final selected = _filter == value;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => setState(() => _filter = value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? skin.accent.withValues(alpha: 0.18) : skin.bg1,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? skin.accent.withValues(alpha: 0.65)
                : skin.fg.withValues(alpha: 0.09),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? skin.accent : skin.textMuted,
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildQueueCard(DownloadQueueItem item, AppSkin skin) {
    final metadata = MusicRepository.instance.knownTrackMetadata;
    final color = _statusColor(item.status, skin);
    final upper = item.status.toUpperCase();
    final isFailed = upper == 'FAILED';
    final isDownloading = upper == 'DOWNLOADING';
    final isActive = _isActiveStatus(item.status);
    final canRetry = _isRetryableStatus(item.status);
    final isRetrying = _retryingIds.contains(item.id);
    final title = item.displayTitle(metadata);
    final artist = item.displayArtist(metadata);
    final thumb = _thumbFor(item, metadata);
    final isExpanded = _expandedErrors.contains(item.id);
    final friendlyErr = DownloadQueueItem.friendlyErrorMessage(item.errorMessage);
    final hasRawDetails = item.errorMessage.trim().isNotEmpty &&
        item.errorMessage.trim() != friendlyErr;
    final bytesInfo = (item.totalBytes != null && item.totalBytes! > 0)
        ? '${_formatBytesMb(item.downloadedBytes)} / ${_formatBytesMb(item.totalBytes!)}'
        : (item.downloadedBytes > 0 ? _formatBytesMb(item.downloadedBytes) : '');

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isFailed
              ? skin.red.withValues(alpha: 0.35)
              : skin.fg.withValues(alpha: 0.06),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 42,
                  height: 42,
                  color: skin.bg0,
                  child: thumb.isNotEmpty
                      ? Image.network(
                          sanitizeMusicThumbnailUrl(thumb, maxSize: 96),
                          key: ValueKey('dlq_${item.trackId}_$thumb'),
                          width: 42,
                          height: 42,
                          cacheWidth: 96,
                          fit: BoxFit.cover,
                          gaplessPlayback: false,
                          errorBuilder: (_, __, ___) => Icon(
                            Icons.music_note_rounded,
                            color: skin.aqua,
                            size: 18,
                          ),
                        )
                      : Icon(
                          Icons.music_note_rounded,
                          color: skin.aqua,
                          size: 18,
                        ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${artist.isNotEmpty ? artist : "Unknown Artist"} · ${item.friendlyQualityLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (canRetry)
                IconButton(
                  icon: isRetrying
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: skin.accent,
                          ),
                        )
                      : Icon(Icons.replay_rounded,
                          color: skin.accent, size: 20),
                  tooltip: 'Retry download',
                  constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                  padding: EdgeInsets.zero,
                  onPressed: isRetrying ? null : () => _retryItem(item),
                ),
              if (isActive)
                IconButton(
                  icon: Icon(Icons.close_rounded,
                      color: skin.textMuted, size: 20),
                  tooltip: 'Cancel download',
                  constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                  padding: EdgeInsets.zero,
                  onPressed: () async {
                    await MusicRepository.instance.cancelDownload(item.id);
                    await _refreshQueue();
                  },
                ),
            ],
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  item.friendlyStatusLabel,
                  style: TextStyle(
                    color: color,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (bytesInfo.isNotEmpty)
                Text(
                  bytesInfo,
                  style: TextStyle(
                    color: skin.textMuted,
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                  ),
                ),
            ],
          ),
          if (isDownloading) ...[
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (item.progress != null && item.progress! > 0)
                    ? item.progress
                    : null,
                backgroundColor: skin.bg0,
                valueColor: AlwaysStoppedAnimation<Color>(color),
                minHeight: 4,
              ),
            ),
          ],
          if (isFailed) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: hasRawDetails
                  ? () {
                      setState(() {
                        if (isExpanded) {
                          _expandedErrors.remove(item.id);
                        } else {
                          _expandedErrors.add(item.id);
                        }
                      });
                    }
                  : null,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: skin.red.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: skin.red.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.error_outline_rounded,
                            color: skin.red, size: 15),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            friendlyErr,
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 11.5,
                              height: 1.3,
                            ),
                          ),
                        ),
                        if (hasRawDetails)
                          Icon(
                            isExpanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            color: skin.textMuted,
                            size: 16,
                          ),
                      ],
                    ),
                    if (hasRawDetails && isExpanded) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Technical details: ${item.errorMessage.trim()}',
                        style: TextStyle(
                          color: skin.textMuted,
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
