import 'package:flutter/material.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../core/music_playback/playback_controller.dart';
import '../../../../theme/app_skin_manager.dart';
import 'components/download_quality_dialog.dart';
import 'components/music_cover_art.dart';
import 'components/poweramp_motion.dart';
import 'components/poweramp_track_context_sheet.dart';
import 'music_formatters.dart';
import 'tabs/feed_home_sliver.dart';

/// YouTube Music-style Search screen with Top Hit, Artists, Albums, and Songs.
/// Retains the historical class name for compatibility with existing callers.
class PowerampSearchView extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClear;
  final void Function(MusicTrack track) onPlayTrack;
  final List<MusicTrack>? remoteResults;
  final List<ArtistSummary>? richArtists;
  final List<AlbumSummary>? richAlbums;
  final MusicTrack? richTopHit;
  final bool isSearching;
  final String? searchError;
  final List<MusicTrack>? recommendedTracks;
  final List<MusicTrack>? dailyMixTracks;
  final void Function(MusicTrack track)? onDownloadTrack;
  final void Function(MusicTrack track)? onAddToPlaylist;
  final void Function(Playlist playlist)? onOpenPlaylist;
  final VoidCallback? onRetrySearch;
  final VoidCallback? onBack;

  const PowerampSearchView({
    super.key,
    required this.controller,
    required this.onQueryChanged,
    required this.onClear,
    required this.onPlayTrack,
    this.onPlayTrackList,
    this.remoteResults,
    this.richArtists,
    this.richAlbums,
    this.richTopHit,
    this.isSearching = false,
    this.searchError,
    this.recommendedTracks,
    this.dailyMixTracks,
    this.onDownloadTrack,
    this.onAddToPlaylist,
    this.onOpenPlaylist,
    this.onRetrySearch,
    this.onBack,
  });

  final void Function(List<MusicTrack> tracks, int index)? onPlayTrackList;

  @override
  State<PowerampSearchView> createState() => _PowerampSearchViewState();
}

class _PowerampSearchViewState extends State<PowerampSearchView> {
  int _selectedFilterIndex = 0; // 0: All, 1: YouTube Music, 2: Albums, 3: Artists, ...
  bool _selectionMode = false;
  final Set<String> _selectedTrackIds = {};

  final List<String> _categories = [
    'All',
    'Songs',
    'Albums',
    'Artists',
    'Local',
  ];

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final query = widget.controller.text.trim().toLowerCase();

    return ValueListenableBuilder<List<MusicTrack>>(
      valueListenable: MusicRepository.instance.tracks,
      builder: (context, allTracks, _) {
        // Filter tracks according to search query
        final matchingTracks = query.isEmpty
            ? allTracks
            : allTracks.where((t) {
                final matchTitle = t.title.toLowerCase().contains(query);
                final matchArtist = t.artist.toLowerCase().contains(query);
                final matchAlbum = t.album.toLowerCase().contains(query);
                return matchTitle || matchArtist || matchAlbum;
              }).toList();

        final existingIds = matchingTracks.map((t) => t.id).toSet();
        final combinedTracks = [
          ...matchingTracks,
          if (widget.remoteResults != null)
            ...widget.remoteResults!.where((t) => !existingIds.contains(t.id)),
        ];

        // Group into Albums
        final Map<String, List<MusicTrack>> albumsMap = {};
        for (final t in combinedTracks) {
          final alb = t.album.trim().isNotEmpty ? t.album.trim() : 'Unknown Album';
          albumsMap.putIfAbsent(alb, () => []).add(t);
        }

        // Group into Artists
        final Map<String, List<MusicTrack>> artistsMap = {};
        for (final t in combinedTracks) {
          final art = t.artist.trim().isNotEmpty ? t.artist.trim() : 'Unknown Artist';
          artistsMap.putIfAbsent(art, () => []).add(t);
        }

        final isDark = skin.isDark;
        final barBg = isDark ? const Color(0xFF212121) : skin.bg1;

        return Column(
          children: [
            // YouTube Music Top Search Input Bar
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
              child: Row(
                children: [
                  if (widget.onBack != null)
                    IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: skin.fg, size: 24),
                      tooltip: 'Back',
                      onPressed: widget.onBack,
                    )
                  else
                    const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      height: 44,
                      decoration: BoxDecoration(
                        color: barBg,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: Row(
                        children: [
                          const SizedBox(width: 14),
                          Icon(Icons.search_rounded, color: skin.textMuted, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: widget.controller,
                              autofocus: widget.onBack != null,
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w500,
                              ),
                              decoration: InputDecoration(
                                hintText: 'Search songs, albums, artists',
                                hintStyle: TextStyle(color: skin.textMuted, fontSize: 14.5),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                errorBorder: InputBorder.none,
                                focusedErrorBorder: InputBorder.none,
                                filled: false,
                                isDense: true,
                              ),
                              onChanged: (val) {
                                setState(() {});
                                widget.onQueryChanged(val);
                              },
                              onSubmitted: (val) {
                                setState(() {});
                                widget.onQueryChanged(val);
                              },
                            ),
                          ),
                          if (widget.controller.text.isNotEmpty)
                            IconButton(
                              icon: Icon(Icons.close_rounded, color: skin.textMuted, size: 20),
                              onPressed: () {
                                widget.onClear();
                                setState(() {});
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.isSearching)
              LinearProgressIndicator(
                minHeight: 2,
                color: isDark ? Colors.white : skin.accent,
                backgroundColor: Colors.transparent,
              ),

            if (query.isEmpty)
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    FeedHomeSliver(
                      tracks: allTracks,
                      recommendedTracks: widget.recommendedTracks ?? const [],
                      dailyMixTracks: widget.dailyMixTracks ?? const [],
                      likedTracks: MusicRepository.instance.likedTracks.value,
                      canPlay: true,
                      onPlayTrack: widget.onPlayTrack,
                      onPlayTrackList: widget.onPlayTrackList ??
                          (list, index) => widget.onPlayTrack(list[index]),
                      onDownloadTrack: widget.onDownloadTrack ?? (_) {},
                      onAddToPlaylist: widget.onAddToPlaylist ?? (_) {},
                      onOpenPlaylist: widget.onOpenPlaylist,
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 120)),
                  ],
                ),
              )
            else ...[
              // Category Filter Pills Carousel
              SizedBox(
                height: 38,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  itemCount: _categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final cat = _categories[index];
                    final isSelected = _selectedFilterIndex == index;
                    return ChoiceChip(
                      label: Text(cat),
                      selected: isSelected,
                      selectedColor: Colors.white.withValues(alpha: 0.18),
                      backgroundColor: skin.bg1,
                      side: BorderSide(
                        color: isSelected ? Colors.white30 : Colors.transparent,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      labelStyle: TextStyle(
                        color: isSelected ? skin.fg : skin.textMuted,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                        fontSize: 12.5,
                      ),
                      onSelected: (_) {
                        setState(() => _selectedFilterIndex = index);
                      },
                    );
                  },
                ),
              ),

              const SizedBox(height: 8),

              // Quick Actions Bar: [ Shuffle ] [ Play ] [ Select ] [ ⋮ ]
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(
                  children: [
                    _buildActionButton(
                      icon: Icons.shuffle_rounded,
                      skin: skin,
                      onTap: () {
                        if (combinedTracks.isNotEmpty) {
                          final shuffled = List<MusicTrack>.from(combinedTracks)..shuffle();
                          widget.onPlayTrack(shuffled.first);
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _buildActionButton(
                      icon: Icons.play_arrow_rounded,
                      skin: skin,
                      onTap: () {
                        if (combinedTracks.isNotEmpty) {
                          widget.onPlayTrack(combinedTracks.first);
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _buildPillActionButton(
                      label: _selectionMode ? 'Done' : 'Select',
                      isActive: _selectionMode,
                      skin: skin,
                      onTap: () {
                        setState(() {
                          _selectionMode = !_selectionMode;
                          if (!_selectionMode) _selectedTrackIds.clear();
                        });
                      },
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(Icons.more_vert_rounded, color: skin.textMuted, size: 22),
                      onPressed: () {},
                    ),
                  ],
                ),
              ),

              const Divider(height: 1, color: Colors.white10),

              // Grouped Results List
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
                  children: [
                  // 0a. YouTube Music Top Hit card (artist / album / song)
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 1) &&
                      widget.richTopHit != null) ...[
                    _buildSectionHeader('Top Result', skin),
                    _buildTopHitCard(widget.richTopHit!, skin),
                    const SizedBox(height: 10),
                  ],

                  // 0b. YouTube Music Artists carousel
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 3) &&
                      widget.richArtists != null &&
                      widget.richArtists!.isNotEmpty) ...[
                    _buildSectionHeader('Artists', skin),
                    SizedBox(
                      height: 132,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: widget.richArtists!.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 14),
                        itemBuilder: (context, i) {
                          final a = widget.richArtists![i];
                          return PowerampStaggeredEntrance(
                            index: i,
                            child: PowerampPressScale(
                              onTap: () => MusicNavigation.openArtist(
                                context,
                                artistId: a.id,
                                artistName: a.name,
                                thumbnailHint: a.thumbnail,
                              ),
                              child: SizedBox(
                                width: 86,
                                child: Column(
                                  children: [
                                    ClipOval(
                                      child: a.thumbnail.isNotEmpty
                                          ? MusicCoverArt(
                                              url: a.thumbnail,
                                              size: 80,
                                              borderRadius: 40,
                                            )
                                          : Container(
                                              width: 80,
                                              height: 80,
                                              color: skin.bg2,
                                              child: Icon(Icons.person_rounded,
                                                  color: skin.aqua, size: 32),
                                            ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      a.name,
                                      maxLines: 2,
                                      textAlign: TextAlign.center,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: skin.fg,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],

                  // 0c. YouTube Music Albums carousel
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 2) &&
                      widget.richAlbums != null &&
                      widget.richAlbums!.isNotEmpty) ...[
                    _buildSectionHeader('Albums & Releases', skin),
                    SizedBox(
                      height: 170,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: widget.richAlbums!.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (context, i) {
                          final alb = widget.richAlbums![i];
                          return PowerampStaggeredEntrance(
                            index: i,
                            child: PowerampPressScale(
                              onTap: () => MusicNavigation.openAlbum(
                                context,
                                albumId: alb.id,
                                albumTitle: alb.title,
                                artistName: alb.artist,
                                artistId: alb.artistId,
                                thumbnailHint: alb.thumbnail,
                              ),
                              child: SizedBox(
                                width: 118,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: MusicCoverArt(
                                        url: alb.thumbnail,
                                        size: 118,
                                        borderRadius: 10,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      alb.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: skin.fg,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      [if (alb.artist.isNotEmpty) alb.artist, if (alb.year.isNotEmpty) alb.year].join(' · '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: skin.textMuted, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],

                  // 0. YouTube Music Online Section (shown when All or YouTube Music is selected)
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 1) &&
                      widget.remoteResults != null &&
                      widget.remoteResults!.isNotEmpty) ...[
                    _buildSectionHeader('Songs', skin),
                    ...widget.remoteResults!.asMap().entries.map(
                          (entry) => PowerampStaggeredEntrance(
                            index: entry.key,
                            child: _buildRemoteTrackTile(entry.value, skin),
                          ),
                        ),
                    const SizedBox(height: 12),
                  ] else if (widget.isSearching && (_selectedFilterIndex == 0 || _selectedFilterIndex == 1)) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(color: skin.accent, strokeWidth: 2.2),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              'Searching YouTube Music Online...',
                              style: TextStyle(color: skin.textMuted, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ] else if (widget.searchError != null && (_selectedFilterIndex == 0 || _selectedFilterIndex == 1)) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline_rounded, color: skin.red, size: 36),
                            const SizedBox(height: 8),
                            Text(
                              widget.searchError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: skin.textMuted, fontSize: 13),
                            ),
                            if (widget.onRetrySearch != null) ...[
                              const SizedBox(height: 12),
                              ElevatedButton.icon(
                                onPressed: widget.onRetrySearch,
                                icon: const Icon(Icons.refresh_rounded, size: 16),
                                label: const Text('Retry'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: skin.bg1,
                                  foregroundColor: skin.fg,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ] else if (_selectedFilterIndex == 1) ...[
                    if (widget.isSearching)
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(color: skin.accent),
                              const SizedBox(height: 12),
                              Text(
                                'Searching YouTube Music...',
                                style: TextStyle(color: skin.textMuted, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.travel_explore_rounded, size: 48, color: skin.textMuted),
                              const SizedBox(height: 12),
                              Text(
                                'Search YouTube Music for online tracks, remixes & albums',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: skin.textMuted, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],

                  // 1. Albums Section
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 2) &&
                      albumsMap.isNotEmpty) ...[
                    _buildSectionHeader('Albums', skin),
                    ...albumsMap.entries.take(5).map((e) {
                      final albumTracks = e.value;
                      final first = albumTracks.first;
                      final totalSec = albumTracks.fold<double>(0.0, (acc, t) => acc + t.duration);
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 2),
                        leading: MusicCoverArt(
                          url: first.thumbnail,
                          trackId: 'album_${e.key}_${first.id}',
                          size: 48,
                          borderRadius: 6,
                          showShadow: false,
                          fallback: Container(
                            width: 48,
                            height: 48,
                            color: skin.bg2,
                            child: Icon(Icons.album_rounded, color: skin.accent, size: 24),
                          ),
                        ),
                        title: Text(
                          e.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.fg,
                            fontWeight: FontWeight.bold,
                            fontSize: 14.5,
                          ),
                        ),
                        subtitle: Text(
                          '${first.artist.isNotEmpty ? first.artist : "Unknown Artist"}\n♪ ${albumTracks.length} | ${formatTrackDuration(totalSec)}',
                          style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                        ),
                        isThreeLine: true,
                        onTap: () {
                          if (first.albumId.isNotEmpty) {
                            MusicNavigation.openAlbum(
                              context,
                              albumId: first.albumId,
                              albumTitle: e.key,
                              artistName: first.artist,
                              artistId: first.artistId,
                              thumbnailHint: first.thumbnail,
                            );
                          } else if (albumTracks.isNotEmpty) {
                            widget.onPlayTrack(albumTracks.first);
                          }
                        },
                      );
                    }),
                    const SizedBox(height: 12),
                  ],

                  // 2. Artists Section
                  if ((_selectedFilterIndex == 0 || _selectedFilterIndex == 3) &&
                      artistsMap.isNotEmpty) ...[
                    _buildSectionHeader('Artists', skin),
                    ...artistsMap.entries.take(4).map((e) {
                      final artTracks = e.value;
                      final first = artTracks.first;
                      final totalSec = artTracks.fold<double>(0.0, (acc, t) => acc + t.duration);
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 2),
                        leading: CircleAvatar(
                          radius: 24,
                          backgroundColor: skin.bg2,
                          backgroundImage: first.thumbnail.isNotEmpty
                              ? NetworkImage(sanitizeMusicThumbnailUrl(first.thumbnail, maxSize: 96))
                              : null,
                          child: first.thumbnail.isEmpty
                              ? Icon(Icons.person_rounded, color: skin.accent, size: 24)
                              : null,
                        ),
                        title: Text(
                          e.key,
                          style: TextStyle(
                            color: skin.fg,
                            fontWeight: FontWeight.bold,
                            fontSize: 14.5,
                          ),
                        ),
                        subtitle: Text(
                          '♪ ${artTracks.length} | ${formatTrackDuration(totalSec)}',
                          style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                        ),
                        onTap: () {
                          MusicNavigation.openArtist(
                            context,
                            artistId: first.artistId,
                            artistName: e.key,
                            thumbnailHint: first.thumbnail,
                          );
                        },
                      );
                    }),
                    const SizedBox(height: 12),
                  ],

                  // 3. All Songs Section
                  if (_selectedFilterIndex == 0 || _selectedFilterIndex >= 4) ...[
                    _buildSectionHeader('All Songs', skin),
                    ...combinedTracks.map((t) {
                      final isSelected = _selectedTrackIds.contains(t.id);
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(vertical: 2),
                        leading: _selectionMode
                            ? Checkbox(
                                value: isSelected,
                                activeColor: skin.accent,
                                onChanged: (v) {
                                  setState(() {
                                    if (v == true) {
                                      _selectedTrackIds.add(t.id);
                                    } else {
                                      _selectedTrackIds.remove(t.id);
                                    }
                                  });
                                },
                              )
                            : MusicCoverArt(
                                url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
                                trackId: t.id,
                                filePath: t.filePath,
                                size: 44,
                                borderRadius: 6,
                                showShadow: false,
                              ),
                        title: Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.fg,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          '${t.artist.isNotEmpty ? t.artist : "Unknown"} · ${formatTrackDuration(t.duration)} | audio',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                        ),
                        onTap: () {
                          if (_selectionMode) {
                            setState(() {
                              if (isSelected) {
                                _selectedTrackIds.remove(t.id);
                              } else {
                                _selectedTrackIds.add(t.id);
                              }
                            });
                          } else {
                            if (widget.onPlayTrackList != null) {
                              final idx = combinedTracks.indexOf(t);
                              widget.onPlayTrackList!(combinedTracks, idx >= 0 ? idx : 0);
                            } else {
                              widget.onPlayTrack(t);
                            }
                          }
                        },
                        onLongPress: () {
                          PowerampTrackContextSheet.show(context, track: t);
                        },
                      );
                    }),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
      },
    );
  }

  Widget _buildRemoteTrackTile(MusicTrack t, AppSkin skin) {
    return MouseRegion(
      onEnter: (_) => PlaybackController.instance.precacheTrack(t.id),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(vertical: 2),
        leading: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Container(
                width: 44,
                height: 44,
                color: skin.bg2,
                child: t.thumbnail.isNotEmpty
                    ? Image.network(
                        sanitizeMusicThumbnailUrl(t.thumbnail, maxSize: 96),
                        key: ValueKey('rem_${t.id}_${t.thumbnail}'),
                        width: 44,
                        height: 44,
                        cacheWidth: 96,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Icon(
                          Icons.music_note_rounded,
                          color: skin.accent,
                          size: 22,
                        ),
                      )
                    : Icon(
                        Icons.music_note_rounded,
                        color: skin.accent,
                        size: 22,
                      ),
              ),
            ),
            Positioned(
              right: 2,
              bottom: 2,
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: Colors.redAccent,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 10),
              ),
            ),
          ],
        ),
        title: Text(
          t.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: skin.fg,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
        subtitle: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => MusicNavigation.openArtist(
            context,
            artistId: t.artistId,
            artistName: t.artist,
            thumbnailHint: t.thumbnail,
          ),
          child: Text(
            '${t.artist.isNotEmpty ? t.artist : "YouTube Music"}${t.duration > 0 ? " · ${formatTrackDuration(t.duration)}" : ""}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: skin.textMuted,
              fontSize: 12.5,
            ),
          ),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.download_rounded, size: 20),
          color: skin.accent,
          tooltip: 'Download to LifeOS library',
          onPressed: () async {
            final mode = await DownloadQualitySheet.show(context, track: t);
            if (mode == null) return;
            MusicRepository.instance.download(t, qualityMode: mode);
            if (context.mounted) {
              final label = mode == 'best' ? 'Lossless/HQ' : 'Fast';
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Downloading "${t.title}" ($label)...'),
                  backgroundColor: skin.bg1,
                ),
              );
            }
          },
        ),
        onTap: () {
          widget.onPlayTrack(t);
        },
        onLongPress: () {
          PowerampTrackContextSheet.show(context, track: t);
        },
      ),
    );
  }

  Widget _buildTopHitCard(MusicTrack hit, AppSkin skin) {
    final isArtist = hit.resultType == 'artist';
    final isAlbum = hit.resultType == 'album';
    return PowerampPressScale(
      onTap: () {
        if (isArtist) {
          MusicNavigation.openArtist(
            context,
            artistId: hit.artistId.isNotEmpty ? hit.artistId : hit.id,
            artistName: hit.title,
            thumbnailHint: hit.thumbnail,
          );
        } else if (isAlbum) {
          MusicNavigation.openAlbum(
            context,
            albumId: hit.albumId.isNotEmpty ? hit.albumId : hit.id,
            albumTitle: hit.title,
            artistName: hit.artist,
            artistId: hit.artistId,
            thumbnailHint: hit.thumbnail,
          );
        } else {
          widget.onPlayTrack(hit);
        }
      },
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              skin.accent.withValues(alpha: 0.16),
              skin.bg1,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: skin.accent.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(isArtist ? 34 : 10),
              child: MusicCoverArt(
                url: hit.thumbnail,
                size: 68,
                borderRadius: isArtist ? 34 : 10,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: skin.accent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      isArtist
                          ? 'ARTIST'
                          : isAlbum
                              ? 'ALBUM'
                              : 'TOP SONG',
                      style: TextStyle(
                        color: skin.accent,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    hit.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: skin.fg,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hit.subtitle.isNotEmpty
                        ? hit.subtitle
                        : (hit.artist.isNotEmpty ? hit.artist : 'YouTube Music'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: skin.textMuted, fontSize: 12.5),
                  ),
                ],
              ),
            ),
            Icon(
              isArtist || isAlbum
                  ? Icons.chevron_right_rounded
                  : Icons.play_circle_fill_rounded,
              color: skin.accent,
              size: isArtist || isAlbum ? 28 : 40,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, AppSkin skin) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              color: skin.fg,
              fontSize: 13,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              height: 0.8,
              color: Colors.white12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton({
    required IconData icon,
    required AppSkin skin,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: skin.bg1,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white10),
          ),
          child: Icon(icon, color: skin.fg, size: 20),
        ),
      ),
    );
  }

  Widget _buildPillActionButton({
    required String label,
    required bool isActive,
    required AppSkin skin,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: isActive ? skin.accent.withValues(alpha: 0.2) : skin.bg1,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: isActive ? skin.accent : Colors.white12,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isActive ? skin.accent : skin.fg,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }
}
