import 'package:flutter/material.dart';
import '../../../../../api_client.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../components/heart_button.dart';
import '../components/poweramp_track_context_sheet.dart';
import '../components/music_cover_art.dart';
import '../components/poweramp_motion.dart';
import '../music_formatters.dart';
import '../track_metadata_modal.dart';

class TrackThumbnail extends StatelessWidget {
  const TrackThumbnail({
    super.key,
    required this.url,
    this.trackId,
    this.filePath,
    this.size = 48,
    this.borderRadius = 8,
  });

  final String url;
  final String? trackId;
  final String? filePath;
  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    return MusicCoverArt(
      url: url,
      trackId: trackId,
      filePath: filePath,
      size: size,
      borderRadius: borderRadius,
      showShadow: false,
    );
  }
}

class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    required this.currentList,
    required this.index,
    required this.isOfflineLocal,
    required this.isDownloadingOffline,
    required this.canPlay,
    required this.onDownloadOffline,
    required this.onDeleteTrack,
    required this.onPlay,
    required this.onWebNotice,
    this.onAddToPlaylist,
  });

  final MusicTrack track;
  final List<MusicTrack> currentList;
  final int index;
  final bool isOfflineLocal;
  final bool isDownloadingOffline;
  final bool canPlay;
  final void Function(MusicTrack track) onDownloadOffline;
  final void Function(MusicTrack track) onDeleteTrack;
  final void Function(List<MusicTrack> list, int index) onPlay;
  final VoidCallback onWebNotice;
  final VoidCallback? onAddToPlaylist;

  void _showMetadata(BuildContext context) {
    final streamUrl =
        '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(track.id)}&proxy=true';
    TrackMetadataModal.show(
      context,
      title: track.title,
      artist: track.artist,
      album: track.album,
      trackId: track.id,
      url: streamUrl,
      duration: Duration(seconds: track.duration.round()),
      track: track,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width >= 720;
    final skin = context.skin;

    return PowerampStaggeredEntrance(
      key: ValueKey('track_tile_${track.id}_$index'),
      index: index,
      child: MouseRegion(
        onEnter: (_) => PlaybackController.instance.precacheTrack(track.id),
        child: ListTile(
          leading: GestureDetector(
            onTap: () => _showMetadata(context),
            child: TrackThumbnail(
              url: track.thumbnail.isNotEmpty ? track.thumbnail : track.thumbnailUrl,
              trackId: track.id,
              filePath: track.filePath,
              size: 48,
              borderRadius: 6,
            ),
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: skin.fg, fontWeight: FontWeight.w600),
          ),
          subtitle: Row(
            children: [
              Flexible(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => MusicNavigation.openArtist(
                    context,
                    artistId: track.artistId,
                    artistName: track.artist,
                    thumbnailHint: track.thumbnail.isNotEmpty
                        ? track.thumbnail
                        : track.thumbnailUrl,
                  ),
                  child: Text(
                    track.artist.isNotEmpty ? track.artist : 'Unknown Artist',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 13,
                      decoration: TextDecoration.underline,
                      decorationColor: skin.textMuted.withValues(alpha: 0.3),
                    ),
                  ),
                ),
              ),
              if (track.album.isNotEmpty || track.duration > 0 || isOfflineLocal)
                Flexible(
                  child: Text(
                    '${track.album.isNotEmpty ? ' · ${track.album}' : ''}${track.duration > 0 ? ' · ${formatTrackDuration(track.duration)}' : ''}${isOfflineLocal ? ' · 📱' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: skin.textMuted, fontSize: 13),
                  ),
                ),
            ],
          ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HeartButton(track: track, size: 20),
          const SizedBox(width: 4),
          if (isOfflineLocal)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Icon(Icons.download_done_rounded,
                  color: skin.accent, size: 20),
            )
          else if (isDownloadingOffline)
            Padding(
              padding: const EdgeInsets.all(10),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: skin.aqua),
              ),
            )
          else
            IconButton(
              icon: Icon(Icons.download_for_offline_rounded,
                  color: skin.aqua, size: 20),
              tooltip: 'Save to this device (offline)',
              onPressed: () => onDownloadOffline(track),
            ),
          if (isWide) ...[
            if (onAddToPlaylist != null)
              IconButton(
                icon: Icon(Icons.playlist_add_rounded,
                    color: skin.textMuted, size: 22),
                tooltip: 'Add to Playlist',
                onPressed: onAddToPlaylist,
              ),
            IconButton(
              icon: Icon(Icons.info_outline_rounded,
                  color: skin.textMuted, size: 20),
              tooltip: 'Inspect Audio Specs',
              onPressed: () => _showMetadata(context),
            ),
            IconButton(
              icon: Icon(Icons.delete_outline_rounded,
                  color: skin.red, size: 20),
              tooltip: 'Delete Song',
              onPressed: () => onDeleteTrack(track),
            ),
          ] else ...[
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert_rounded,
                  color: skin.textMuted, size: 20),
              tooltip: 'More actions',
              color: skin.bg1,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
              ),
              onSelected: (val) {
                if (val == 'playlist') {
                  onAddToPlaylist?.call();
                } else if (val == 'specs') {
                  _showMetadata(context);
                } else if (val == 'delete') {
                  onDeleteTrack(track);
                }
              },
              itemBuilder: (ctx) => [
                if (onAddToPlaylist != null)
                  PopupMenuItem(
                    value: 'playlist',
                    child: Row(
                      children: [
                        Icon(Icons.playlist_add_rounded,
                            color: skin.fg, size: 20),
                        const SizedBox(width: 10),
                        Text('Add to Playlist',
                            style: TextStyle(color: skin.fg, fontSize: 13)),
                      ],
                    ),
                  ),
                PopupMenuItem(
                  value: 'specs',
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded,
                          color: skin.fg, size: 20),
                      const SizedBox(width: 10),
                      Text('Audio Specs',
                          style: TextStyle(color: skin.fg, fontSize: 13)),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(Icons.delete_outline_rounded,
                          color: skin.red, size: 20),
                      const SizedBox(width: 10),
                      Text(
                        'Delete Song',
                        style: TextStyle(
                            color: skin.red,
                            fontWeight: FontWeight.w600,
                            fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      onTap: () {
        if (!canPlay) {
          onWebNotice();
          return;
        }
        onPlay(currentList, index);
      },
        onLongPress: () {
          PowerampTrackContextSheet.show(
            context,
            track: track,
            onDelete: () => onDeleteTrack(track),
          );
        },
      ),
    ),
    );
  }
}

enum TrackSortOption {
  titleAsc('Title (A-Z)', Icons.sort_by_alpha_rounded),
  titleDesc('Title (Z-A)', Icons.sort_by_alpha_rounded),
  artistAsc('Artist (A-Z)', Icons.person_outline_rounded),
  dateAddedDesc('Date Added (Newest)', Icons.access_time_rounded),
  dateAddedAsc('Date Added (Oldest)', Icons.history_rounded),
  durationDesc('Duration (Longest)', Icons.timer_outlined),
  durationAsc('Duration (Shortest)', Icons.timer_rounded);

  final String label;
  final IconData icon;
  const TrackSortOption(this.label, this.icon);
}

/// Pure helper to filter and sort library tracks without mutating source list.
List<MusicTrack> filterAndSortTracks(
  List<MusicTrack> source, {
  required String query,
  required TrackSortOption sortOption,
}) {
  var list = List<MusicTrack>.from(source);
  if (query.trim().isNotEmpty) {
    final q = query.trim().toLowerCase();
    list = list.where((t) {
      return t.title.toLowerCase().contains(q) ||
          t.artist.toLowerCase().contains(q) ||
          t.album.toLowerCase().contains(q);
    }).toList();
  }
  switch (sortOption) {
    case TrackSortOption.titleAsc:
      list.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      break;
    case TrackSortOption.titleDesc:
      list.sort((a, b) => b.title.toLowerCase().compareTo(a.title.toLowerCase()));
      break;
    case TrackSortOption.artistAsc:
      list.sort((a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()));
      break;
    case TrackSortOption.dateAddedDesc:
      list.sort((a, b) => (b.addedAt ?? 0).compareTo(a.addedAt ?? 0));
      break;
    case TrackSortOption.dateAddedAsc:
      list.sort((a, b) => (a.addedAt ?? 0).compareTo(b.addedAt ?? 0));
      break;
    case TrackSortOption.durationDesc:
      list.sort((a, b) => b.duration.compareTo(a.duration));
      break;
    case TrackSortOption.durationAsc:
      list.sort((a, b) => a.duration.compareTo(b.duration));
      break;
  }
  return list;
}

class AllTracksFilterBar extends StatelessWidget {
  const AllTracksFilterBar({
    super.key,
    required this.controller,
    required this.sortOption,
    required this.onQueryChanged,
    required this.onSortOptionChanged,
    required this.totalCount,
    required this.filteredCount,
    required this.onClearQuery,
  });

  final TextEditingController controller;
  final TrackSortOption sortOption;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<TrackSortOption> onSortOptionChanged;
  final int totalCount;
  final int filteredCount;
  final VoidCallback onClearQuery;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final isFiltered = controller.text.trim().isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded,
                color: skin.textMuted, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: controller,
                onChanged: onQueryChanged,
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 13,
                ),
                decoration: InputDecoration(
                  hintText: 'Filter tracks, artists, albums...',
                  hintStyle: TextStyle(
                    color: skin.textMuted,
                    fontSize: 13,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
            if (isFiltered)
              IconButton(
                icon: Icon(Icons.close_rounded,
                    color: skin.textMuted, size: 16),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                tooltip: 'Clear filter',
                onPressed: onClearQuery,
              ),
            const SizedBox(width: 6),
            Container(
              height: 16,
              width: 1,
              color: skin.bg2,
            ),
            const SizedBox(width: 6),
            PopupMenuButton<TrackSortOption>(
              tooltip: 'Sort tracks: ${sortOption.label}',
              color: skin.bg1,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
              ),
              onSelected: onSortOptionChanged,
              itemBuilder: (ctx) => TrackSortOption.values.map((opt) {
                final isSelected = opt == sortOption;
                return PopupMenuItem<TrackSortOption>(
                  value: opt,
                  child: Row(
                    children: [
                      Icon(opt.icon,
                          color: isSelected
                              ? skin.accent
                              : skin.textMuted,
                          size: 18),
                      const SizedBox(width: 10),
                      Text(
                        opt.label,
                        style: TextStyle(
                          color: isSelected
                              ? skin.accent
                              : skin.fg,
                          fontSize: 13,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(sortOption.icon,
                        color: skin.accent, size: 16),
                    const SizedBox(width: 4),
                    Text(
                      isFiltered ? '$filteredCount/$totalCount' : '$totalCount',
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AllTracksSliver extends StatelessWidget {
  const AllTracksSliver({
    super.key,
    required this.tracks,
    required this.offlineDownloading,
    required this.canPlay,
    required this.onDownloadOffline,
    required this.onDeleteTrack,
    required this.onPlay,
    required this.onWebNotice,
    this.onAddToPlaylist,
    this.emptyMessage,
  });

  final List<MusicTrack> tracks;
  final Set<String> offlineDownloading;
  final bool canPlay;
  final void Function(MusicTrack track) onDownloadOffline;
  final void Function(MusicTrack track) onDeleteTrack;
  final void Function(List<MusicTrack> list, int index) onPlay;
  final VoidCallback onWebNotice;
  final void Function(MusicTrack track)? onAddToPlaylist;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context) {
    if (tracks.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
          child: Center(
            child: Text(
              emptyMessage ??
                  'No downloaded songs yet.\nSearch YouTube Music above to download!',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.skin.textMuted, fontSize: 14),
            ),
          ),
        ),
      );
    }
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, i) {
          final t = tracks[i];
          final isOffline = MusicRepository.instance.isOffline(t.id);
          return TrackTile(
            track: t,
            currentList: tracks,
            index: i,
            isOfflineLocal: isOffline,
            isDownloadingOffline: offlineDownloading.contains(t.id),
            canPlay: canPlay,
            onDownloadOffline: onDownloadOffline,
            onDeleteTrack: onDeleteTrack,
            onPlay: onPlay,
            onWebNotice: onWebNotice,
            onAddToPlaylist:
                onAddToPlaylist != null ? () => onAddToPlaylist!(t) : null,
          );
        },
        childCount: tracks.length,
      ),
    );
  }
}

