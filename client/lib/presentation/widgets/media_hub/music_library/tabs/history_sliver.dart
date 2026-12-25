import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'all_tracks_sliver.dart';

/// Shows synced YouTube Music & local listening history (deduplicated recent plays
/// appear first in the feed; this view shows the full chronological history list).
class HistorySliver extends StatelessWidget {
  const HistorySliver({
    super.key,
    required this.canPlay,
    required this.offlineDownloading,
    required this.onDownloadOffline,
    required this.onDeleteTrack,
    required this.onPlayTrackList,
    required this.onWebNotice,
    required this.onAddToPlaylist,
  });

  final bool canPlay;
  final Set<String> offlineDownloading;
  final void Function(MusicTrack track) onDownloadOffline;
  final void Function(MusicTrack track) onDeleteTrack;
  final void Function(List<MusicTrack> list, int index) onPlayTrackList;
  final VoidCallback onWebNotice;
  final void Function(MusicTrack track) onAddToPlaylist;

  static final RegExp _ytIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static bool isPlaceholderTrack(MusicTrack t) {
    return t.title.startsWith('Track ') && _ytIdRe.hasMatch(t.id);
  }

  static List<MusicTrack> eventsToTracks(List<ListeningEvent> events) {
    final out = <MusicTrack>[];
    for (final ev in events) {
      if (ev.trackId.isEmpty) continue;
      final thumb = ev.thumbnailUrl.isNotEmpty
          ? ev.thumbnailUrl
          : (_ytIdRe.hasMatch(ev.trackId)
              ? 'https://i.ytimg.com/vi/${ev.trackId}/hqdefault.jpg'
              : '');
      out.add(MusicTrack(
        id: ev.trackId,
        title: ev.title.isNotEmpty ? ev.title : 'Track ${ev.trackId}',
        artist: ev.artist.isNotEmpty ? ev.artist : 'Unknown Artist',
        album: ev.album,
        thumbnail: thumb,
        thumbnailUrl: thumb,
        duration: (ev.durationMs ?? 0) / 1000.0,
        playCount: 1,
        lastPlayedAt: ev.playedAt,
      ));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return ValueListenableBuilder<List<ListeningEvent>>(
      valueListenable: MusicRepository.instance.listeningHistory,
      builder: (context, events, _) {
        final tracks = eventsToTracks(events);
        if (tracks.isEmpty) {
          return SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.history_rounded,
                        color: skin.textMuted, size: 48),
                    const SizedBox(height: 16),
                    Text(
                      'No listening history yet',
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Play a song or sync your Google Account to see your YouTube Music history here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: skin.textMuted, fontSize: 14),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        skin.blue.withValues(alpha: 0.22),
                        skin.bg1,
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(20),
                    border:
                        Border.all(color: skin.blue.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: skin.blue.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(Icons.history_rounded,
                            color: skin.blue, size: 30),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Listening History',
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 19,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${tracks.length} recent plays from YouTube Music & LifeOS',
                              style: TextStyle(
                                  color: skin.textMuted, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                      if (canPlay)
                        IconButton(
                          icon: Icon(Icons.play_circle_fill_rounded,
                              color: skin.accent, size: 38),
                          tooltip: 'Play History',
                          onPressed: () => onPlayTrackList(tracks, 0),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            SliverList(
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
                    onPlay: onPlayTrackList,
                    onWebNotice: onWebNotice,
                    onAddToPlaylist: () => onAddToPlaylist(t),
                  );
                },
                childCount: tracks.length,
              ),
            ),
          ],
        );
      },
    );
  }
}
