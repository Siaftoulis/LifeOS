import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../components/music_cover_art.dart';
import '../components/poweramp_motion.dart';
import '../music_formatters.dart';
import 'history_sliver.dart';

/// YouTube Music-style Home Feed over the ambient blurred backdrop:
/// 1. Mood / Activity filter pills
/// 2. Your Synced Playlists carousel
/// 3. Speed Dial (3x3 quick-launch cover grid)
/// 4. Quick Picks (swipeable 4-row horizontal track columns)
/// 5. Listen Again (from real YouTube Music & local listening history)
/// 6. Subscribed Artists circular carousel
/// 7. Mixed For You (populated dual-tone mix cards with artwork tint)
/// 8. Artist Radio Spotlight
/// 9. Forgotten Favorites / Fresh Picks
///
/// Prioritizes the connected YouTube Music account (Likes, History, Playlists,
/// Subscribed Artists) and only falls back to live mood searches when empty.
class FeedHomeSliver extends StatefulWidget {
  const FeedHomeSliver({
    super.key,
    required this.tracks,
    required this.recommendedTracks,
    required this.dailyMixTracks,
    required this.likedTracks,
    required this.canPlay,
    required this.onPlayTrack,
    required this.onPlayTrackList,
    required this.onDownloadTrack,
    required this.onAddToPlaylist,
    this.onOpenPlaylist,
  });

  final List<MusicTrack> tracks;
  final List<MusicTrack> recommendedTracks;
  final List<MusicTrack> dailyMixTracks;
  final List<MusicTrack> likedTracks;
  final bool canPlay;
  final void Function(MusicTrack track) onPlayTrack;
  final void Function(List<MusicTrack> list, int index) onPlayTrackList;
  final void Function(MusicTrack track) onDownloadTrack;
  final void Function(MusicTrack track) onAddToPlaylist;
  final void Function(Playlist playlist)? onOpenPlaylist;

  @override
  State<FeedHomeSliver> createState() => _FeedHomeSliverState();
}

class _FeedHomeSliverState extends State<FeedHomeSliver> {
  String _activeMood = 'All';
  final Map<String, List<MusicTrack>> _liveMoodCache = {};
  bool _isLoadingLive = false;
  int _fetchSeq = 0;

  static const List<(String id, String label, IconData icon, String query)> _moods = [
    ('All', 'All', Icons.all_inclusive_rounded, 'top hits music'),
    ('Energize', 'Energize', Icons.bolt_rounded, 'upbeat pop dance hits'),
    ('Relax', 'Relax', Icons.spa_rounded, 'chill acoustic lofi music'),
    ('Workout', 'Workout', Icons.fitness_center_rounded, 'workout gym hip hop edm'),
    ('Focus', 'Focus', Icons.headphones_rounded, 'instrumental lofi focus'),
    ('Party', 'Party', Icons.nightlife_rounded, 'party club dance remix'),
    ('Greek', 'Greek Hits', Icons.music_note_rounded, 'greek hits pop laika'),
  ];

  @override
  void initState() {
    super.initState();
    _ensureLiveTracksForMood(_activeMood);
  }

  List<MusicTrack> _dedupedHistoryTracks() {
    final seen = <String>{};
    final out = <MusicTrack>[];
    for (final t in HistorySliver.eventsToTracks(MusicRepository.instance.listeningHistory.value)) {
      if (t.id.isNotEmpty && seen.add(t.id)) out.add(t);
    }
    return out;
  }

  Future<void> _ensureLiveTracksForMood(String moodId) async {
    if (_liveMoodCache.containsKey(moodId)) return;
    final personal = _mergedBaseTracks();
    final hasAccountData = MusicRepository.instance.playlists.value.isNotEmpty ||
        MusicRepository.instance.ytmArtists.value.isNotEmpty ||
        MusicRepository.instance.ytmHomeShelves.value.isNotEmpty ||
        MusicRepository.instance.listeningHistory.value.isNotEmpty ||
        MusicRepository.instance.likedTracks.value.isNotEmpty;
    // Never overwrite a connected YouTube Music home feed with generic "top hits".
    if (moodId == 'All' && (hasAccountData || personal.isNotEmpty)) return;
    final localMatches = _filterByMood(personal, moodId);
    if (localMatches.length >= 6) return;

    final query = _moods.firstWhere((m) => m.$1 == moodId, orElse: () => _moods.first).$4;
    final seq = ++_fetchSeq;
    if (mounted) setState(() => _isLoadingLive = true);
    try {
      final res = await MusicRepository.instance.searchRich(query);
      if (!mounted || seq != _fetchSeq) return;
      final fetched = res.tracks
          .where((t) => t.id.isNotEmpty && t.title.isNotEmpty)
          .take(24)
          .toList();
      if (fetched.isNotEmpty) {
        setState(() {
          _liveMoodCache[moodId] = fetched;
        });
      }
    } catch (_) {
      // Offline or unauthenticated; gracefully fall back to local tracks.
    } finally {
      if (mounted && seq == _fetchSeq) {
        setState(() => _isLoadingLive = false);
      }
    }
  }

  List<MusicTrack> _mergedBaseTracks() {
    final seen = <String>{};
    final out = <MusicTrack>[];
    void addAll(Iterable<MusicTrack> list) {
      for (final t in list) {
        if (t.id.isEmpty) continue;
        if (seen.add(t.id)) out.add(t);
      }
    }

    // Account activity first so Speed Dial & Quick Picks reflect the user's YTM account.
    for (final s in MusicRepository.instance.ytmHomeShelves.value) {
      addAll(s.tracks);
    }
    addAll(_dedupedHistoryTracks());
    addAll(widget.likedTracks);
    addAll(MusicRepository.instance.likedTracks.value);
    addAll(widget.dailyMixTracks);
    addAll(widget.recommendedTracks);
    addAll(widget.tracks);
    return out;
  }

  bool _matchesMood(MusicTrack t, String mood) {
    if (mood == 'All') return true;
    final text = '${t.title} ${t.artist} ${t.album} ${t.genre}'.toLowerCase();
    switch (mood) {
      case 'Energize':
        return text.contains('rock') ||
            text.contains('metal') ||
            text.contains('pop') ||
            text.contains('dance') ||
            text.contains('club') ||
            (t.duration > 0 && t.duration <= 210);
      case 'Relax':
        return text.contains('chill') ||
            text.contains('acoustic') ||
            text.contains('slow') ||
            text.contains('ambient') ||
            text.contains('piano') ||
            text.contains('ballad') ||
            text.contains('lofi');
      case 'Workout':
        return text.contains('hip') ||
            text.contains('rap') ||
            text.contains('trap') ||
            text.contains('edm') ||
            text.contains('electronic') ||
            text.contains('gym') ||
            text.contains('phonk');
      case 'Focus':
        return text.contains('lofi') ||
            text.contains('lo-fi') ||
            text.contains('instrumental') ||
            text.contains('ambient') ||
            text.contains('jazz') ||
            text.contains('study') ||
            text.contains('classical');
      case 'Party':
        return text.contains('remix') ||
            text.contains('party') ||
            text.contains('club') ||
            text.contains('house') ||
            text.contains('techno') ||
            text.contains('dance');
      case 'Greek':
        final greekRegex = RegExp(r'[\u0370-\u03FF]');
        return greekRegex.hasMatch(t.title) ||
            greekRegex.hasMatch(t.artist) ||
            text.contains('laiko') ||
            text.contains('zeimbekiko') ||
            text.contains('greek');
      default:
        return true;
    }
  }

  List<MusicTrack> _filterByMood(List<MusicTrack> list, String mood) {
    if (mood == 'All') return list;
    return list.where((t) => _matchesMood(t, mood)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return ListenableBuilder(
      listenable: Listenable.merge([
        MusicRepository.instance.likedTracks,
        MusicRepository.instance.playlists,
        MusicRepository.instance.listeningHistory,
        MusicRepository.instance.ytmArtists,
        MusicRepository.instance.ytmHomeShelves,
      ]),
      builder: (context, _) {
        final historyTracks = _dedupedHistoryTracks();
        final syncedPlaylists = MusicRepository.instance.playlists.value;
        final syncedArtists = MusicRepository.instance.ytmArtists.value;
        final ytmShelves = MusicRepository.instance.ytmHomeShelves.value
            .where((s) => s.tracks.isNotEmpty)
            .take(8)
            .toList();
        final hasYtmShelves = _activeMood == 'All' && ytmShelves.isNotEmpty;
        final baseTracks = _mergedBaseTracks();
        final moodLocal = _filterByMood(baseTracks, _activeMood);
        final hasAccountAll = _activeMood == 'All' &&
            (syncedPlaylists.isNotEmpty ||
                syncedArtists.isNotEmpty ||
                ytmShelves.isNotEmpty ||
                historyTracks.isNotEmpty ||
                MusicRepository.instance.likedTracks.value.isNotEmpty);
        final liveForMood = hasAccountAll
            ? const <MusicTrack>[]
            : (_liveMoodCache[_activeMood] ?? const <MusicTrack>[]);

        // Deduplicate combined account/local + mood tracks for this mood.
        final seen = <String>{};
        final pool = <MusicTrack>[];
        for (final t in [...moodLocal, ...liveForMood]) {
          if (t.id.isNotEmpty && seen.add(t.id)) pool.add(t);
        }

        // Prefer titled tracks over legacy "Track <ytId>" placeholders in home shelves.
        final titledPool = pool.where((t) => !HistorySliver.isPlaceholderTrack(t)).toList();
        final displayPool = titledPool.length >= 6 ? titledPool : pool;

        // 1. Speed Dial (up to 9 covers in a 3x3 YouTube Music grid)
        final speedDial = displayPool.take(9).toList();

        // 2. Quick Picks (up to 12 tracks -> 3 swipeable columns of 4 rows)
        final quickPicks = displayPool.take(12).toList();

        // 3. Listen Again (prefer real listening history, then liked/played tracks)
        final likedIds = {
          ...widget.likedTracks.map((l) => l.id),
          ...MusicRepository.instance.likedTracks.value.map((l) => l.id),
        };
        final titledHistory = historyTracks.where((t) => !HistorySliver.isPlaceholderTrack(t)).toList();
        final historyDisplay = titledHistory.length >= 4 ? titledHistory : historyTracks;
        final played = displayPool
            .where((t) => t.playCount > 0 || likedIds.contains(t.id))
            .toList();
        final listenAgain = (_activeMood == 'All' && historyDisplay.isNotEmpty
                ? historyDisplay
                : (played.length >= 4 ? played : displayPool.reversed.toList()))
            .take(12)
            .toList();

        // 4. Top Artist for Artist Spotlight Radio
        String? topArtist;
        final artistCounts = <String, int>{};
        for (final t in pool) {
          final a = t.artist.trim();
          if (a.isNotEmpty && a.toLowerCase() != 'unknown' && a.toLowerCase() != 'unknown artist') {
            artistCounts[a] = (artistCounts[a] ?? 0) + 1;
          }
        }
        if (artistCounts.isNotEmpty) {
          topArtist = artistCounts.entries.reduce((a, b) => a.value > b.value ? a : b).key;
        }
        final artistRadioTracks = topArtist != null
            ? pool.where((t) => t.artist.toLowerCase() == topArtist!.toLowerCase()).toList()
            : <MusicTrack>[];

        // 5. Daily Mixes (only include populated mixes so zero blank gradient boxes!)
        final mixes = _buildMixDefinitions(pool, topArtist).where((m) => m.list.isNotEmpty).toList();

        // 6. Forgotten Favorites / Rediscover
        final forgotten = baseTracks.where((t) => t.playCount > 0).toList().reversed.take(10).toList();

        final showAccountEmpty = pool.isEmpty &&
            syncedPlaylists.isEmpty &&
            syncedArtists.isEmpty &&
            ytmShelves.isEmpty;

        return SliverList(
          delegate: SliverChildListDelegate([
            const SizedBox(height: 4),
            _buildMoodFilterBar(skin),
            const SizedBox(height: 16),

            if (_isLoadingLive && showAccountEmpty) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Center(
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(strokeWidth: 2.4, color: skin.accent),
                  ),
                ),
              ),
            ] else if (showAccountEmpty) ...[
              _buildEmptyDiscoveryPrompt(skin),
            ] else ...[
              // Account Shelf A: Your Playlists (synced from YouTube Music + LifeOS)
              if (_activeMood == 'All' && syncedPlaylists.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Your playlists',
                  subtitle: 'Synced from YouTube Music',
                  skin: skin,
                ),
                const SizedBox(height: 10),
                _buildPlaylistsCarousel(skin, syncedPlaylists),
                const SizedBox(height: 24),
              ],

              // Live personalized YouTube Music Home shelves (`FEmusic_home`)
              if (hasYtmShelves)
                for (final shelf in ytmShelves) ...[
                  _buildSectionHeader(
                    title: shelf.title,
                    subtitle: 'For you on YouTube Music',
                    skin: skin,
                    actionLabel: 'Play all',
                    onAction: () => widget.onPlayTrackList(shelf.tracks, 0),
                  ),
                  const SizedBox(height: 10),
                  if (shelf.tracks.length >= 8 &&
                      shelf.title.toLowerCase().contains('quick'))
                    _buildPagedQuickPicks(shelf.tracks.take(16).toList(), skin)
                  else
                    _buildHorizontalCardCarousel(skin, shelf.tracks.take(18).toList()),
                  const SizedBox(height: 24),
                ],

              // 1. YouTube Music Speed Dial (3x3 quick-launch grid)
              if (!hasYtmShelves && speedDial.length >= 3) ...[
                _buildSectionHeader(
                  title: 'Speed dial',
                  subtitle: hasAccountAll ? 'From your likes & history' : 'Instant play & radio',
                  skin: skin,
                ),
                const SizedBox(height: 10),
                _buildSpeedDialGrid(speedDial),
                const SizedBox(height: 24),
              ],

              // 2. YouTube Music Quick Picks (swipeable 4-row paged columns)
              if (!hasYtmShelves && quickPicks.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Quick picks',
                  subtitle: 'Start radio from a song',
                  skin: skin,
                  actionLabel: 'Play all',
                  onAction: () => widget.onPlayTrackList(quickPicks, 0),
                ),
                const SizedBox(height: 10),
                _buildPagedQuickPicks(quickPicks, skin),
                const SizedBox(height: 24),
              ],

              // 3. Listen Again horizontal square-artwork shelf
              if (listenAgain.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Listen again',
                  subtitle: _activeMood == 'All' && historyTracks.isNotEmpty
                      ? 'Your YouTube Music history'
                      : 'Jump back into your sound',
                  skin: skin,
                  actionLabel: 'More',
                  onAction: () => widget.onPlayTrackList(listenAgain, 0),
                ),
                const SizedBox(height: 10),
                _buildHorizontalCardCarousel(skin, listenAgain),
                const SizedBox(height: 24),
              ],

              // Account Shelf B: Subscribed Artists from YouTube Music
              if (_activeMood == 'All' && syncedArtists.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Subscribed artists',
                  subtitle: '${syncedArtists.length} from YouTube Music',
                  skin: skin,
                ),
                const SizedBox(height: 10),
                _buildSubscribedArtistsCarousel(skin, syncedArtists.take(20).toList()),
                const SizedBox(height: 24),
              ],

              // 4. Mixed For You (populated mixes with artwork background tint)
              if (mixes.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Mixed for you',
                  subtitle: 'Tailored to your mood',
                  skin: skin,
                ),
                const SizedBox(height: 10),
                _buildDailyMixesCarousel(mixes),
                const SizedBox(height: 24),
              ],

              // 5. Artist Spotlight Radio
              if (topArtist != null && artistRadioTracks.isNotEmpty) ...[
                _buildArtistRadioShelf(skin, topArtist, artistRadioTracks),
                const SizedBox(height: 24),
              ],

              // 6. Forgotten Favorites
              if (forgotten.isNotEmpty) ...[
                _buildSectionHeader(
                  title: 'Forgotten favorites',
                  subtitle: 'Songs you used to replay',
                  skin: skin,
                  actionLabel: 'Play all',
                  onAction: () => widget.onPlayTrackList(forgotten, 0),
                ),
                const SizedBox(height: 10),
                _buildHorizontalCardCarousel(skin, forgotten),
                const SizedBox(height: 24),
              ],
            ],
            const SizedBox(height: 12),
          ]),
        );
      },
    );
  }

  Widget _buildPlaylistsCarousel(AppSkin skin, List<Playlist> playlists) {
    return RepaintBoundary(
      child: SizedBox(
        height: 174,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: playlists.length,
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (context, i) {
            final pl = playlists[i];
            return PowerampPressScale(
              onTap: widget.onOpenPlaylist != null ? () => widget.onOpenPlaylist!(pl) : null,
              child: SizedBox(
                width: 128,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: pl.coverArtUrl.isNotEmpty
                          ? MusicCoverArt(
                              url: pl.coverArtUrl,
                              trackId: 'pl_${pl.id}',
                              size: 128,
                              borderRadius: 12,
                              showShadow: false,
                            )
                          : Container(
                              width: 128,
                              height: 128,
                              color: skin.bg2,
                              alignment: Alignment.center,
                              child: Icon(Icons.queue_music_rounded,
                                  color: skin.accent, size: 42),
                            ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${pl.trackCount} track${pl.trackCount == 1 ? '' : 's'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSubscribedArtistsCarousel(AppSkin skin, List<YtmLibraryArtist> artists) {
    return RepaintBoundary(
      child: SizedBox(
        height: 124,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: artists.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (context, i) {
            final a = artists[i];
            return PowerampPressScale(
              onTap: () => MusicNavigation.openArtist(
                context,
                artistId: a.artistId,
                artistName: a.name,
                thumbnailHint: a.thumbnailUrl,
              ),
              child: SizedBox(
                width: 82,
                child: Column(
                  children: [
                    ClipOval(
                      child: a.thumbnailUrl.isNotEmpty
                          ? MusicCoverArt(
                              url: a.thumbnailUrl,
                              trackId: 'ytm_artist_${a.artistId}',
                              size: 76,
                              borderRadius: 38,
                              showShadow: false,
                            )
                          : Container(
                              width: 76,
                              height: 76,
                              color: skin.bg2,
                              alignment: Alignment.center,
                              child: Icon(Icons.person_rounded, color: skin.aqua, size: 32),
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
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildMoodFilterBar(AppSkin skin) {
    final isDark = skin.isDark;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: _moods.map((m) {
          final isSelected = _activeMood == m.$1;
          final bg = isSelected
              ? (isDark ? Colors.white : skin.fg)
              : (isDark ? Colors.white.withValues(alpha: 0.10) : skin.bg1);
          final fg = isSelected
              ? (isDark ? Colors.black : skin.bg0)
              : (isDark ? Colors.white : skin.fg);
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                setState(() => _activeMood = m.$1);
                unawaited(_ensureLiveTracksForMood(m.$1));
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isSelected
                        ? Colors.transparent
                        : (isDark
                            ? Colors.white.withValues(alpha: 0.12)
                            : skin.bg2),
                    width: 0.8,
                  ),
                ),
                child: Text(
                  m.$2,
                  style: TextStyle(
                    color: fg,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSectionHeader({
    required String title,
    required String subtitle,
    required AppSkin skin,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  subtitle.toUpperCase(),
                  style: TextStyle(
                    color: skin.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  title,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ),
          ),
          if (actionLabel != null && onAction != null && widget.canPlay)
            InkWell(
              onTap: onAction,
              borderRadius: BorderRadius.circular(18),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: skin.bg1,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: skin.bg2),
                ),
                child: Text(
                  actionLabel,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// YouTube Music-style 3x3 Speed Dial quick-launch artwork grid (no shrinkWrap GridView pass).
  Widget _buildSpeedDialGrid(List<MusicTrack> tracks) {
    final items = tracks.take(9).toList();
    final rows = <Widget>[];
    for (var r = 0; r < items.length; r += 3) {
      if (r > 0) rows.add(const SizedBox(height: 10));
      rows.add(
        Row(
          children: List.generate(3, (c) {
            final idx = r + c;
            if (idx >= items.length) {
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: c > 0 ? 10 : 0),
                  child: const SizedBox.shrink(),
                ),
              );
            }
            final t = items[idx];
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: c > 0 ? 10 : 0),
                child: AspectRatio(
                  aspectRatio: 1.0,
                  child: PowerampPressScale(
                    onTap: widget.canPlay ? () => widget.onPlayTrack(t) : null,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          MusicCoverArt(
                            url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
                            trackId: t.id,
                            filePath: t.filePath,
                            size: 140,
                            borderRadius: 10,
                            showShadow: false,
                          ),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Color(0xB8000000),
                                ],
                                stops: [0.48, 1.0],
                              ),
                            ),
                          ),
                          Positioned(
                            left: 6,
                            right: 6,
                            bottom: 6,
                            child: Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      );
    }
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(children: rows),
      ),
    );
  }

  /// YouTube Music-style horizontal swipeable 4-row Quick Picks columns.
  Widget _buildPagedQuickPicks(List<MusicTrack> tracks, AppSkin skin) {
    final pageCount = (tracks.length / 4).ceil();
    final screenW = MediaQuery.of(context).size.width;
    final colWidth = (screenW - 52).clamp(260.0, 380.0);

    return RepaintBoundary(
      child: SizedBox(
      height: 256,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: pageCount,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, colIdx) {
          final start = colIdx * 4;
          final end = (start + 4).clamp(0, tracks.length);
          final colTracks = tracks.sublist(start, end);
          return SizedBox(
            width: colWidth,
            child: Column(
              children: List.generate(colTracks.length, (rowIdx) {
                final t = colTracks[rowIdx];
                final globalIdx = start + rowIdx;
                return PowerampPressScale(
                  scale: 0.985,
                  onTap: widget.canPlay
                      ? () => widget.onPlayTrackList(tracks, globalIdx)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        MusicCoverArt(
                          url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
                          trackId: t.id,
                          filePath: t.filePath,
                          size: 52,
                          borderRadius: 6,
                          showShadow: false,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => MusicNavigation.openArtist(
                                  context,
                                  artistId: t.artistId,
                                  artistName: t.artist,
                                  thumbnailHint: t.thumbnail.isNotEmpty
                                      ? t.thumbnail
                                      : t.thumbnailUrl,
                                ),
                                child: Text(
                                  '${t.artist.isNotEmpty ? t.artist : 'LifeOS Audio'}'
                                  '${t.duration > 0 ? ' · ${formatTrackDuration(t.duration)}' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.radio_rounded,
                            color: skin.textMuted,
                            size: 20,
                          ),
                          tooltip: 'Start Radio',
                          onPressed: widget.canPlay ? () => widget.onPlayTrack(t) : null,
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          );
        },
      ),
      ),
    );
  }

  Widget _buildHorizontalCardCarousel(AppSkin skin, List<MusicTrack> tracks) {
    return RepaintBoundary(
      child: SizedBox(
      height: 192,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: tracks.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final t = tracks[i];
          return MouseRegion(
            onEnter: (_) => PlaybackController.instance.precacheTrack(t.id),
            child: PowerampPressScale(
              onTap: widget.canPlay ? () => widget.onPlayTrackList(tracks, i) : null,
              child: SizedBox(
                width: 132,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Stack(
                      children: [
                        MusicCoverArt(
                          url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
                          trackId: t.id,
                          filePath: t.filePath,
                          size: 132,
                          borderRadius: 10,
                          showShadow: false,
                        ),
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black.withValues(alpha: 0.68),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 19,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      t.artist.isNotEmpty ? t.artist : 'LifeOS Audio',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 12,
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
    );
  }

  List<({String title, String subtitle, List<Color> gradient, IconData icon, List<MusicTrack> list})>
      _buildMixDefinitions(List<MusicTrack> pool, String? topArtist) {
    final quick = pool.where((t) => t.duration > 0 && t.duration <= 220).take(20).toList();
    final deep = pool.where((t) => t.duration > 240).take(20).toList();
    return [
      (
        title: 'My Supermix',
        subtitle: topArtist != null ? '$topArtist & similar' : 'Based on your taste',
        gradient: const [Color(0xCC243B8F), Color(0xCC6D28D9)],
        icon: Icons.auto_awesome_rounded,
        list: widget.dailyMixTracks.isNotEmpty ? widget.dailyMixTracks : pool.take(20).toList(),
      ),
      (
        title: 'Energy Boost',
        subtitle: 'Upbeat tracks & fast tempo',
        gradient: const [Color(0xCCB45309), Color(0xCCDC2626)],
        icon: Icons.bolt_rounded,
        list: quick,
      ),
      (
        title: 'Discovery Mix',
        subtitle: 'Fresh songs for your rotation',
        gradient: const [Color(0xCC065F46), Color(0xCC0F766E)],
        icon: Icons.explore_rounded,
        list: widget.recommendedTracks.isNotEmpty
            ? widget.recommendedTracks
            : pool.reversed.take(20).toList(),
      ),
      (
        title: 'Late Night Chill',
        subtitle: 'Extended listens & ballads',
        gradient: const [Color(0xCC312E81), Color(0xCC1E293B)],
        icon: Icons.nightlight_round,
        list: deep,
      ),
    ];
  }

  Widget _buildDailyMixesCarousel(
    List<({String title, String subtitle, List<Color> gradient, IconData icon, List<MusicTrack> list})> mixes,
  ) {
    return RepaintBoundary(
      child: SizedBox(
      height: 158,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: mixes.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, i) {
          final m = mixes[i];
          final cover = m.list.first;
          return PowerampPressScale(
            onTap: widget.canPlay ? () => widget.onPlayTrackList(m.list, 0) : null,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                width: 168,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Opacity(
                      opacity: 0.45,
                      child: MusicCoverArt(
                        url: cover.thumbnail.isNotEmpty ? cover.thumbnail : cover.thumbnailUrl,
                        trackId: cover.id,
                        filePath: cover.filePath,
                        size: 168,
                        borderRadius: 0,
                        showShadow: false,
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: m.gradient,
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Icon(m.icon, color: Colors.white, size: 24),
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.black.withValues(alpha: 0.35),
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                m.title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                m.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.85),
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ],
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
    );
  }

  Widget _buildArtistRadioShelf(AppSkin skin, String artist, List<MusicTrack> tracks) {
    final first = tracks.first;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
            Row(
              children: [
                GestureDetector(
                  onTap: () => MusicNavigation.openArtist(
                    context,
                    artistId: first.artistId,
                    artistName: artist,
                    thumbnailHint: first.thumbnail,
                  ),
                  child: ClipOval(
                    child: MusicCoverArt(
                      url: first.thumbnail.isNotEmpty ? first.thumbnail : first.thumbnailUrl,
                      trackId: first.id,
                      filePath: first.filePath,
                      size: 48,
                      borderRadius: 24,
                      showShadow: false,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Similar to $artist',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: skin.fg,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Artist Radio',
                        style: TextStyle(
                          color: skin.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.canPlay)
                  TextButton.icon(
                    onPressed: () => widget.onPlayTrack(first),
                    style: TextButton.styleFrom(
                      backgroundColor: skin.accent,
                      foregroundColor: skin.accentContrast,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                    ),
                    icon: const Icon(Icons.radio_rounded, size: 16),
                    label: const Text('Radio', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 62,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: tracks.length.clamp(0, 8),
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, i) {
                  final t = tracks[i];
                  return PowerampPressScale(
                    onTap: widget.canPlay ? () => widget.onPlayTrackList(tracks, i) : null,
                    child: Container(
                      width: 176,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: skin.bg0.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: skin.fg.withValues(alpha: 0.06)),
                      ),
                      child: Row(
                        children: [
                          MusicCoverArt(
                            url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
                            trackId: t.id,
                            filePath: t.filePath,
                            size: 42,
                            borderRadius: 6,
                            showShadow: false,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  t.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
      ),
    );
  }

  Widget _buildEmptyDiscoveryPrompt(AppSkin skin) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: skin.fg.withValues(alpha: 0.10)),
        ),
        child: Column(
          children: [
            Icon(Icons.explore_rounded, color: skin.accent, size: 32),
            const SizedBox(height: 10),
            Text(
              'Explore YouTube Music',
              style: TextStyle(
                color: skin.fg,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Tap a mood chip above or retry loading live recommendations.',
              textAlign: TextAlign.center,
              style: TextStyle(color: skin.textMuted, fontSize: 13),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () {
                _liveMoodCache.remove(_activeMood);
                unawaited(_ensureLiveTracksForMood(_activeMood));
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: skin.fg,
                side: BorderSide(color: skin.fg.withValues(alpha: 0.22)),
              ),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Load feed'),
            ),
          ],
        ),
      ),
    );
  }
}
