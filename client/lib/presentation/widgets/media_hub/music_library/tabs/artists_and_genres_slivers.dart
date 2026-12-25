import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../components/music_cover_art.dart';
import '../components/poweramp_motion.dart';
import 'all_tracks_sliver.dart';

class ArtistsSliver extends StatelessWidget {
  const ArtistsSliver({
    super.key,
    required this.artistGroups,
    required this.selectedArtist,
    required this.canPlay,
    required this.offlineDownloading,
    required this.onSelectArtist,
    required this.onClearArtist,
    required this.onPlayTrackList,
    required this.onDownloadOffline,
    required this.onDeleteTrack,
    required this.onWebNotice,
    this.subscribedArtists = const [],
  });

  final Map<String, List<MusicTrack>> artistGroups;
  final List<YtmLibraryArtist> subscribedArtists;
  final String? selectedArtist;
  final bool canPlay;
  final Set<String> offlineDownloading;
  final ValueChanged<String> onSelectArtist;
  final VoidCallback onClearArtist;
  final void Function(List<MusicTrack> list, int index) onPlayTrackList;
  final void Function(MusicTrack track) onDownloadOffline;
  final void Function(MusicTrack track) onDeleteTrack;
  final VoidCallback onWebNotice;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    if (artistGroups.isEmpty && subscribedArtists.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox());
    }

    if (selectedArtist != null && artistGroups.containsKey(selectedArtist)) {
      final artistTracks = artistGroups[selectedArtist]!;
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_back_rounded,
                        color: skin.fg),
                    onPressed: onClearArtist,
                  ),
                  Text(
                    selectedArtist!,
                    style: TextStyle(
                        color: skin.fg,
                        fontSize: 18,
                        fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  if (canPlay)
                    ElevatedButton.icon(
                      onPressed: () => onPlayTrackList(artistTracks, 0),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Play All'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: skin.accent,
                        foregroundColor: skin.accentContrast,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final t = artistTracks[i];
                final isOffline = MusicRepository.instance.isOffline(t.id);
                return TrackTile(
                  track: t,
                  currentList: artistTracks,
                  index: i,
                  isOfflineLocal: isOffline,
                  isDownloadingOffline: offlineDownloading.contains(t.id),
                  canPlay: canPlay,
                  onDownloadOffline: onDownloadOffline,
                  onDeleteTrack: onDeleteTrack,
                  onPlay: onPlayTrackList,
                  onWebNotice: onWebNotice,
                );
              },
              childCount: artistTracks.length,
            ),
          ),
        ],
      );
    }

    final artists = artistGroups.keys.toList();
    final localNames = artists.map((n) => n.toLowerCase()).toSet();
    final remoteOnly = subscribedArtists
        .where((a) => a.name.trim().isNotEmpty && !localNames.contains(a.name.trim().toLowerCase()))
        .toList();

    return SliverMainAxisGroup(
      slivers: [
        if (artists.isNotEmpty)
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final artist = artists[i];
                final tracks = artistGroups[artist]!;
                final thumb = tracks.firstWhere(
                  (t) => t.thumbnail.isNotEmpty || t.thumbnailUrl.isNotEmpty,
                  orElse: () => tracks.first,
                );
                final thumbUrl = thumb.thumbnail.isNotEmpty ? thumb.thumbnail : thumb.thumbnailUrl;
                return PowerampStaggeredEntrance(
                  index: i,
                  child: ListTile(
                    leading: ClipOval(
                      child: thumbUrl.isNotEmpty
                          ? MusicCoverArt(
                              url: thumbUrl,
                              trackId: 'artist_${thumb.id}',
                              size: 46,
                              borderRadius: 23,
                              showShadow: false,
                            )
                          : CircleAvatar(
                              radius: 23,
                              backgroundColor: skin.bg2,
                              child: Icon(Icons.person_rounded, color: skin.aqua),
                            ),
                    ),
                    title: Text(
                      artist,
                      style: TextStyle(
                          color: skin.fg,
                          fontWeight: FontWeight.w600,
                          fontSize: 15.5),
                    ),
                    subtitle: Text(
                      '${tracks.length} song${tracks.length > 1 ? 's' : ''} · Tap for artist page',
                      style: TextStyle(color: skin.textMuted, fontSize: 12.5),
                    ),
                    trailing: canPlay
                        ? IconButton(
                            icon: Icon(Icons.play_circle_fill_rounded,
                                color: skin.accent, size: 34),
                            tooltip: 'Play $artist',
                            onPressed: () => onPlayTrackList(tracks, 0),
                          )
                        : Icon(Icons.phonelink_lock_rounded,
                            color: skin.textMuted, size: 20),
                    onTap: () => MusicNavigation.openArtist(
                      context,
                      artistId: thumb.artistId,
                      artistName: artist,
                      thumbnailHint: thumbUrl,
                    ),
                  ),
                );
              },
              childCount: artists.length,
            ),
          ),
        if (remoteOnly.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
              child: Text(
                'SUBSCRIBED ON YOUTUBE MUSIC (${remoteOnly.length})',
                style: TextStyle(
                  color: skin.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final a = remoteOnly[i];
                return ListTile(
                  leading: ClipOval(
                    child: a.thumbnailUrl.isNotEmpty
                        ? MusicCoverArt(
                            url: a.thumbnailUrl,
                            trackId: 'ytm_artist_${a.artistId}',
                            size: 46,
                            borderRadius: 23,
                            showShadow: false,
                          )
                        : CircleAvatar(
                            radius: 23,
                            backgroundColor: skin.bg2,
                            child: Icon(Icons.person_rounded, color: skin.aqua),
                          ),
                  ),
                  title: Text(
                    a.name,
                    style: TextStyle(
                        color: skin.fg,
                        fontWeight: FontWeight.w600,
                        fontSize: 15),
                  ),
                  subtitle: Text(
                    a.subscribers.isNotEmpty
                        ? '${a.subscribers} · YouTube Music'
                        : 'Subscribed · Tap for artist page',
                    style: TextStyle(color: skin.textMuted, fontSize: 12),
                  ),
                  trailing: Icon(Icons.chevron_right_rounded,
                      color: skin.textMuted.withValues(alpha: 0.6), size: 20),
                  onTap: () => MusicNavigation.openArtist(
                    context,
                    artistId: a.artistId,
                    artistName: a.name,
                    thumbnailHint: a.thumbnailUrl,
                  ),
                );
              },
              childCount: remoteOnly.length,
            ),
          ),
        ],
      ],
    );
  }
}

class GenresSliver extends StatelessWidget {
  const GenresSliver({
    super.key,
    required this.genreGroups,
    required this.selectedGenre,
    required this.canPlay,
    required this.offlineDownloading,
    required this.onSelectGenre,
    required this.onClearGenre,
    required this.onPlayTrackList,
    required this.onDownloadOffline,
    required this.onDeleteTrack,
    required this.onWebNotice,
  });

  final Map<String, List<MusicTrack>> genreGroups;
  final String? selectedGenre;
  final bool canPlay;
  final Set<String> offlineDownloading;
  final ValueChanged<String> onSelectGenre;
  final VoidCallback onClearGenre;
  final void Function(List<MusicTrack> list, int index) onPlayTrackList;
  final void Function(MusicTrack track) onDownloadOffline;
  final void Function(MusicTrack track) onDeleteTrack;
  final VoidCallback onWebNotice;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    if (genreGroups.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox());
    }

    if (selectedGenre != null && genreGroups.containsKey(selectedGenre)) {
      final genreTracks = genreGroups[selectedGenre]!;
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_back_rounded,
                        color: skin.fg),
                    onPressed: onClearGenre,
                  ),
                  Text(
                    selectedGenre!,
                    style: TextStyle(
                        color: skin.fg,
                        fontSize: 18,
                        fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  if (canPlay)
                    ElevatedButton.icon(
                      onPressed: () => onPlayTrackList(genreTracks, 0),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Play Genre'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: skin.accent,
                        foregroundColor: skin.accentContrast,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final t = genreTracks[i];
                final isOffline = MusicRepository.instance.isOffline(t.id);
                return TrackTile(
                  track: t,
                  currentList: genreTracks,
                  index: i,
                  isOfflineLocal: isOffline,
                  isDownloadingOffline: offlineDownloading.contains(t.id),
                  canPlay: canPlay,
                  onDownloadOffline: onDownloadOffline,
                  onDeleteTrack: onDeleteTrack,
                  onPlay: onPlayTrackList,
                  onWebNotice: onWebNotice,
                );
              },
              childCount: genreTracks.length,
            ),
          ),
        ],
      );
    }

    final genres = genreGroups.keys.toList();
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 280,
          mainAxisExtent: 100,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, i) {
            final genre = genres[i];
            final tracks = genreGroups[genre]!;
            return InkWell(
              onTap: () => onSelectGenre(genre),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: skin.bg1,
                  borderRadius: BorderRadius.circular(16),
                  border:
                      Border.all(color: Colors.white.withValues(alpha: 0.08)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            genre,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.fg,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${tracks.length} tracks',
                            style: TextStyle(
                                color: skin.textMuted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    if (canPlay)
                      IconButton(
                        icon: Icon(Icons.play_circle_fill_rounded,
                            color: skin.accent, size: 34),
                        tooltip: 'Play Mix',
                        onPressed: () => onPlayTrackList(tracks, 0),
                      )
                    else
                      Icon(Icons.phonelink_lock_rounded,
                          color: skin.textMuted, size: 20),
                  ],
                ),
              ),
            );
          },
          childCount: genres.length,
        ),
      ),
    );
  }
}
