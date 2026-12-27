import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:on_audio_query/on_audio_query.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/local_library_organizer.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../core/music_playback/playback_models.dart';
import '../../../../../database/database.dart' hide MusicTrack;
import '../../../../../theme/app_skin_manager.dart';
import '../components/heart_button.dart';
import '../components/poweramp_track_context_sheet.dart';
import '../music_formatters.dart';
import 'all_tracks_sliver.dart';

enum _LocalViewMode { all, folders, artists, albums, genres }

Widget _buildLocalViewModePills({
  required AppSkin skin,
  required _LocalViewMode selected,
  required ValueChanged<_LocalViewMode> onSelect,
  required int folderCount,
  required int artistCount,
  required int albumCount,
  required int genreCount,
}) {
  final items = [
    (_LocalViewMode.all, 'All', Icons.queue_music_rounded, null),
    (_LocalViewMode.folders, 'Folders', Icons.folder_rounded, folderCount),
    (_LocalViewMode.artists, 'Artists', Icons.person_rounded, artistCount),
    (_LocalViewMode.albums, 'Albums', Icons.album_rounded, albumCount),
    (_LocalViewMode.genres, 'Genres', Icons.category_rounded, genreCount),
  ];

  return SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Row(
      children: items.map((item) {
        final isSelected = selected == item.$1;
        final label = item.$4 != null ? '${item.$2} (${item.$4})' : item.$2;
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => onSelect(item.$1),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: isSelected ? skin.accent : skin.bg1,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: isSelected ? Colors.transparent : skin.bg2,
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item.$3,
                    size: 14,
                    color: isSelected ? skin.accentContrast : skin.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      color: isSelected ? skin.accentContrast : skin.fg,
                      fontSize: 12,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    ),
  );
}

Widget _buildCategoryHeader({
  required AppSkin skin,
  required String title,
  required String subtitle,
  required VoidCallback onBack,
  required VoidCallback? onPlayAll,
}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(8, 2, 16, 8),
    child: Row(
      children: [
        IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: skin.fg),
          tooltip: 'Back',
          onPressed: onBack,
        ),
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
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                subtitle,
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
        if (onPlayAll != null)
          FilledButton.icon(
            onPressed: onPlayAll,
            icon: const Icon(Icons.play_arrow_rounded, size: 17),
            label: const Text('Play All'),
            style: FilledButton.styleFrom(
              backgroundColor: skin.accent,
              foregroundColor: skin.accentContrast,
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
            ),
          ),
      ],
    ),
  );
}

Widget _buildCategoryTile({
  required AppSkin skin,
  required IconData icon,
  required String title,
  required String subtitle,
  required VoidCallback onTap,
  VoidCallback? onPlayAll,
}) {
  return ListTile(
    leading: Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: skin.accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: skin.bg2, width: 0.7),
      ),
      child: Icon(icon, color: skin.accent, size: 22),
    ),
    title: Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: skin.fg, fontWeight: FontWeight.w600, fontSize: 14.5),
    ),
    subtitle: Text(
      subtitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: skin.textMuted, fontSize: 12),
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onPlayAll != null)
          IconButton(
            icon: Icon(Icons.play_circle_fill_rounded, color: skin.accent, size: 28),
            tooltip: 'Play all',
            onPressed: onPlayAll,
          ),
        Icon(Icons.chevron_right_rounded, color: skin.textMuted.withValues(alpha: 0.6), size: 20),
      ],
    ),
    onTap: onTap,
  );
}

class OfflineTracksSliver extends StatefulWidget {
  const OfflineTracksSliver({
    super.key,
    required this.currentTrackId,
    required this.canPlay,
    required this.playbackController,
    required this.onDeleteOffline,
    required this.onWebNotice,
    required this.streamUrlFor,
  });

  final String currentTrackId;
  final bool canPlay;
  final PlaybackController playbackController;
  final void Function(OfflineMusicTrack track) onDeleteOffline;
  final VoidCallback onWebNotice;
  final String Function(String trackId) streamUrlFor;

  @override
  State<OfflineTracksSliver> createState() => _OfflineTracksSliverState();
}

class _OfflineTracksSliverState extends State<OfflineTracksSliver> {
  bool _isScanning = false;
  String _scanStatus = '';
  double _scanProgress = 0.0;
  _LocalViewMode _viewMode = _LocalViewMode.folders;
  String? _selectedGroup;

  Future<void> _pickAndScanFolder() async {
    if (kIsWeb) return;
    try {
      final selectedDir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Select Local Music Folder',
      );
      if (selectedDir == null || selectedDir.isEmpty) return;

      setState(() {
        _isScanning = true;
        _scanStatus = 'Scanning music folder...';
        _scanProgress = 0.0;
      });

      final count = await MusicRepository.instance.scanLocalDirectory(
        selectedDir,
        onProgress: (curr, total, name) {
          if (mounted) {
            setState(() {
              _scanProgress = total > 0 ? (curr / total) : 0.0;
              _scanStatus = '$curr / $total: $name';
            });
          }
        },
      );

      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(count > 0
                ? 'Imported $count local track${count == 1 ? '' : 's'} with metadata & cover art'
                : 'No supported audio files found in selected folder'),
            backgroundColor: count > 0 ? context.skin.accent : context.skin.bg1,
          ),
        );
      }
    } catch (e) {
      debugPrint('Folder scan error: $e');
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to scan folder: $e'),
            backgroundColor: context.skin.red,
          ),
        );
      }
    }
  }

  Future<void> _pickAudioFiles() async {
    if (kIsWeb) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Select Audio Files',
        type: FileType.custom,
        allowedExtensions: ['mp3', 'm4a', 'flac', 'wav', 'ogg', 'aac', 'opus'],
        allowMultiple: true,
      );

      if (result == null || result.paths.isEmpty) return;
      final validPaths = result.paths.whereType<String>().toList();
      if (validPaths.isEmpty) return;

      setState(() {
        _isScanning = true;
        _scanStatus = 'Importing audio files...';
        _scanProgress = 0.0;
      });

      final count = await MusicRepository.instance.importLocalAudioFiles(
        validPaths,
        onProgress: (curr, total, name) {
          if (mounted) {
            setState(() {
              _scanProgress = total > 0 ? (curr / total) : 0.0;
              _scanStatus = '$curr / $total: $name';
            });
          }
        },
      );

      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Imported $count audio track${count == 1 ? '' : 's'} with metadata & cover art'),
            backgroundColor: context.skin.accent,
          ),
        );
      }
    } catch (e) {
      debugPrint('File pick error: $e');
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to import audio files: $e'),
            backgroundColor: context.skin.red,
          ),
        );
      }
    }
  }

  Future<void> _quickScanWindowsMusic() async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile == null) return;
      final musicPath = '$userProfile\\Music';
      final musicDir = Directory(musicPath);
      if (!await musicDir.exists()) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Music directory not found at $musicPath'),
            backgroundColor: context.skin.bg1,
          ),
        );
        return;
      }

      setState(() {
        _isScanning = true;
        _scanStatus = 'Scanning Windows Music folder...';
        _scanProgress = 0.0;
      });

      final count = await MusicRepository.instance.scanLocalDirectory(
        musicPath,
        onProgress: (curr, total, name) {
          if (mounted) {
            setState(() {
              _scanProgress = total > 0 ? (curr / total) : 0.0;
              _scanStatus = '$curr / $total: $name';
            });
          }
        },
      );

      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Imported $count tracks from Windows Music library'),
            backgroundColor: context.skin.accent,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _scanStatus = '';
        });
      }
    }
  }

  Widget _buildScanHeader(AppSkin skin, int trackCount) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: skin.bg2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.download_done_rounded, color: skin.accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Offline Storage · $trackCount tracks',
                  style: TextStyle(
                    color: skin.fg,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Auto-organized into Folders, Artists, Albums, and Genres using tags and folder structure.',
            style: TextStyle(color: skin.textMuted, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _isScanning ? null : _pickAndScanFolder,
                icon: const Icon(Icons.folder_open_rounded, size: 16),
                label: const Text('Scan Folder'),
                style: FilledButton.styleFrom(
                  backgroundColor: skin.accent.withValues(alpha: 0.2),
                  foregroundColor: skin.accent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              OutlinedButton.icon(
                onPressed: _isScanning ? null : _pickAudioFiles,
                icon: const Icon(Icons.audio_file_rounded, size: 16),
                label: const Text('Add Files'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: skin.fg,
                  side: BorderSide(color: skin.bg2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              ),
              if (trackCount > 0 && widget.canPlay)
                FilledButton.icon(
                  onPressed: () async {
                    final list = MusicRepository.instance.offlineTracks.value;
                    if (list.isEmpty) return;
                    final seed = (List.of(list)..shuffle()).first;
                    final item = PlaybackItem(
                      id: seed.id,
                      url: seed.filePath,
                      title: seed.title,
                      artist: seed.artist ?? 'Unknown Artist',
                      thumbnail: seed.thumbnail ?? '',
                      album: seed.album ?? '',
                      filePath: seed.filePath,
                    );
                    await widget.playbackController.playTrackAndStartRadio(item);
                  },
                  icon: const Icon(Icons.sensors_rounded, size: 16),
                  label: const Text('Offline Radio'),
                  style: FilledButton.styleFrom(
                    backgroundColor: skin.yellow.withValues(alpha: 0.18),
                    foregroundColor: skin.yellow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              if (!kIsWeb && Platform.isWindows)
                TextButton.icon(
                  onPressed: _isScanning ? null : _quickScanWindowsMusic,
                  icon: Icon(Icons.music_note_rounded, size: 16, color: skin.blue),
                  label: Text('Windows Music Folder', style: TextStyle(color: skin.blue)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
          if (_isScanning) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _scanProgress > 0 ? _scanProgress : null,
                backgroundColor: skin.bg2,
                valueColor: AlwaysStoppedAnimation<Color>(skin.accent),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _scanStatus,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: skin.textMuted, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOfflineTrackTile(
    BuildContext context,
    AppSkin skin,
    List<OfflineMusicTrack> list,
    List<LocalTrackEntry> groupEntries,
    int groupIndex,
  ) {
    final entry = groupEntries[groupIndex];
    final o = list[entry.rawIndex];
    final isPlaying = widget.currentTrackId == o.id;
    final isLocalFile = o.id.startsWith('local_') ||
        (o.filePath.length > 2 && o.filePath[1] == ':') ||
        (!kIsWeb && o.filePath.startsWith('/') && !o.filePath.startsWith('/api/'));

    List<PlaybackItem> buildGroupQueue() => groupEntries.map((ge) {
          final x = list[ge.rawIndex];
          return PlaybackItem(
            id: x.id,
            url: x.filePath.isNotEmpty ? x.filePath : widget.streamUrlFor(x.id),
            title: ge.title,
            artist: ge.artist,
            thumbnail: x.thumbnail ?? '',
            album: ge.album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : ge.album,
            genre: ge.genre,
            filePath: x.filePath,
          );
        }).toList();

    final track = MusicTrack(
      id: o.id,
      title: entry.title,
      artist: entry.artist,
      album: entry.album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : entry.album,
      thumbnail: o.thumbnail ?? '',
      thumbnailUrl: o.thumbnail ?? '',
      filePath: o.filePath,
      duration: o.duration.toDouble(),
    );

    return ListTile(
      leading: Stack(
        children: [
          TrackThumbnail(
            url: o.thumbnail ?? '',
            trackId: o.id,
            filePath: o.filePath,
            size: 48,
            borderRadius: 6,
          ),
          if (isPlaying)
            Positioned(
              right: 2,
              bottom: 2,
              child: Icon(Icons.graphic_eq_rounded, color: skin.accent, size: 16),
            ),
        ],
      ),
      title: Text(
        entry.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: isPlaying ? skin.accent : skin.fg,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        '${entry.artist}${entry.album != LocalLibraryOrganizer.unknownAlbumLabel ? ' · ${entry.album}' : ''}${o.duration > 0 ? ' · ${formatTrackDuration(o.duration)}' : ''} · ${isLocalFile ? entry.folderLabel : 'Vault'}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: skin.textMuted, fontSize: 12.5),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HeartButton(track: track),
          IconButton(
            icon: Icon(Icons.more_vert_rounded, color: skin.textMuted, size: 20),
            tooltip: 'Track actions',
            onPressed: () => PowerampTrackContextSheet.show(
              context,
              track: track,
              onDelete: () => widget.onDeleteOffline(o),
            ),
          ),
          if (widget.canPlay)
            IconButton(
              icon: Icon(Icons.play_circle_fill_rounded, color: skin.accent, size: 30),
              onPressed: () => widget.playbackController
                  .playQueue(buildGroupQueue(), startIndex: groupIndex),
            )
          else
            Tooltip(
              message: 'Playback is available in the LifeOS native app',
              child: Icon(Icons.phonelink_lock_rounded, color: skin.textMuted, size: 20),
            ),
        ],
      ),
      onTap: widget.canPlay
          ? () => widget.playbackController
              .playQueue(buildGroupQueue(), startIndex: groupIndex)
          : widget.onWebNotice,
      onLongPress: () => PowerampTrackContextSheet.show(
        context,
        track: track,
        onDelete: () => widget.onDeleteOffline(o),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return ValueListenableBuilder<List<OfflineMusicTrack>>(
      valueListenable: MusicRepository.instance.offlineTracks,
      builder: (context, list, _) {
        if (list.isEmpty) {
          return SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: _buildScanHeader(skin, 0)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.album_rounded,
                            size: 54, color: skin.textMuted.withValues(alpha: 0.4)),
                        const SizedBox(height: 14),
                        Text(
                          'No local tracks imported yet.\nScan a music folder or pick audio files to make them\nplayable offline, sorted by Folders, Artists, Albums & Genres.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: skin.textMuted,
                            fontSize: 14,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final organized = LocalLibraryOrganizer.organize([
          for (int idx = 0; idx < list.length; idx++)
            LocalTrackEntry(
              id: list[idx].id,
              title: list[idx].title,
              artist: list[idx].artist ?? '',
              album: list[idx].album ?? '',
              genre: '',
              filePath: list[idx].filePath,
              durationSec: list[idx].duration.toDouble(),
              thumbnail: list[idx].thumbnail ?? '',
              isPhone: false,
              rawIndex: idx,
            ),
        ]);

        final Map<String, List<LocalTrackEntry>> activeGroups;
        final IconData groupIcon;
        switch (_viewMode) {
          case _LocalViewMode.folders:
            activeGroups = organized.byFolder;
            groupIcon = Icons.folder_rounded;
          case _LocalViewMode.artists:
            activeGroups = organized.byArtist;
            groupIcon = Icons.person_rounded;
          case _LocalViewMode.albums:
            activeGroups = organized.byAlbum;
            groupIcon = Icons.album_rounded;
          case _LocalViewMode.genres:
            activeGroups = organized.byGenre;
            groupIcon = Icons.category_rounded;
          case _LocalViewMode.all:
            activeGroups = const {};
            groupIcon = Icons.music_note_rounded;
        }

        final selectedKey = (_selectedGroup != null && activeGroups.containsKey(_selectedGroup))
            ? _selectedGroup
            : null;
        final displayedTracks = selectedKey != null
            ? activeGroups[selectedKey]!
            : organized.tracks;

        List<PlaybackItem> buildPlayQueue(List<LocalTrackEntry> groupEntries) =>
            groupEntries.map((ge) {
              final x = list[ge.rawIndex];
              return PlaybackItem(
                id: x.id,
                url: x.filePath.isNotEmpty ? x.filePath : widget.streamUrlFor(x.id),
                title: ge.title,
                artist: ge.artist,
                thumbnail: x.thumbnail ?? '',
                album: ge.album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : ge.album,
                genre: ge.genre,
                filePath: x.filePath,
              );
            }).toList();

        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(child: _buildScanHeader(skin, list.length)),
            SliverToBoxAdapter(
              child: _buildLocalViewModePills(
                skin: skin,
                selected: _viewMode,
                folderCount: organized.byFolder.length,
                artistCount: organized.byArtist.length,
                albumCount: organized.byAlbum.length,
                genreCount: organized.byGenre.length,
                onSelect: (mode) => setState(() {
                  _viewMode = mode;
                  _selectedGroup = null;
                }),
              ),
            ),
            if (_viewMode != _LocalViewMode.all && selectedKey == null)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    final key = activeGroups.keys.elementAt(i);
                    final entries = activeGroups[key]!;
                    final label = _viewMode == _LocalViewMode.folders
                        ? (organized.folderLabels[key] ?? key)
                        : key;
                    return _buildCategoryTile(
                      skin: skin,
                      icon: groupIcon,
                      title: label,
                      subtitle: '${entries.length} track${entries.length == 1 ? '' : 's'}',
                      onTap: () => setState(() => _selectedGroup = key),
                      onPlayAll: widget.canPlay
                          ? () => widget.playbackController
                              .playQueue(buildPlayQueue(entries), startIndex: 0)
                          : null,
                    );
                  },
                  childCount: activeGroups.length,
                ),
              )
            else ...[
              if (selectedKey != null)
                SliverToBoxAdapter(
                  child: _buildCategoryHeader(
                    skin: skin,
                    title: _viewMode == _LocalViewMode.folders
                        ? (organized.folderLabels[selectedKey] ?? selectedKey)
                        : selectedKey,
                    subtitle: '${displayedTracks.length} track${displayedTracks.length == 1 ? '' : 's'}',
                    onBack: () => setState(() => _selectedGroup = null),
                    onPlayAll: widget.canPlay
                        ? () => widget.playbackController
                            .playQueue(buildPlayQueue(displayedTracks), startIndex: 0)
                        : null,
                  ),
                ),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) => _buildOfflineTrackTile(
                    context,
                    skin,
                    list,
                    displayedTracks,
                    i,
                  ),
                  childCount: displayedTracks.length,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class PhoneSongsSliver extends StatefulWidget {
  const PhoneSongsSliver({
    super.key,
    required this.phoneSongs,
    required this.playbackController,
  });

  final List<SongModel> phoneSongs;
  final PlaybackController playbackController;

  @override
  State<PhoneSongsSliver> createState() => _PhoneSongsSliverState();
}

class _PhoneSongsSliverState extends State<PhoneSongsSliver> {
  _LocalViewMode _viewMode = _LocalViewMode.folders;
  String? _selectedGroup;

  String _fmt(double ms) {
    final s = (ms / 1000).round();
    final m = s ~/ 60;
    final remS = s % 60;
    return '$m:${remS.toString().padLeft(2, '0')}';
  }

  Future<void> _importAllToVault(BuildContext context) async {
    final paths = widget.phoneSongs
        .map((s) => s.data)
        .where((p) => p.isNotEmpty)
        .toList();
    if (paths.isEmpty) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Importing ${paths.length} device songs to vault...'),
        backgroundColor: context.skin.bg1,
      ),
    );

    final count = await MusicRepository.instance.importLocalAudioFiles(paths);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Imported $count phone songs into local library'),
          backgroundColor: context.skin.accent,
        ),
      );
    }
  }

  List<PlaybackItem> _buildPhoneQueue(List<LocalTrackEntry> groupEntries) {
    return groupEntries.map((ge) {
      final x = widget.phoneSongs[ge.rawIndex];
      final p = x.data.isNotEmpty ? x.data : (x.uri ?? '');
      final thumb = x.data.isNotEmpty ? x.data : 'phone_${x.id}';
      return PlaybackItem(
        id: 'phone_${x.id}',
        url: p,
        title: ge.title,
        artist: ge.artist,
        thumbnail: thumb,
        album: ge.album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : ge.album,
        genre: ge.genre,
        filePath: x.data,
      );
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final songs = widget.phoneSongs;
    final organized = LocalLibraryOrganizer.organize([
      for (int idx = 0; idx < songs.length; idx++)
        LocalTrackEntry(
          id: 'phone_${songs[idx].id}',
          title: songs[idx].title,
          artist: songs[idx].artist ?? '',
          album: songs[idx].album ?? '',
          genre: songs[idx].genre ?? '',
          filePath: songs[idx].data.isNotEmpty ? songs[idx].data : (songs[idx].uri ?? ''),
          durationSec: (songs[idx].duration ?? 0) / 1000.0,
          thumbnail: songs[idx].data.isNotEmpty ? songs[idx].data : 'phone_${songs[idx].id}',
          isPhone: true,
          rawIndex: idx,
        ),
    ]);

    final Map<String, List<LocalTrackEntry>> activeGroups;
    final IconData groupIcon;
    switch (_viewMode) {
      case _LocalViewMode.folders:
        activeGroups = organized.byFolder;
        groupIcon = Icons.folder_rounded;
      case _LocalViewMode.artists:
        activeGroups = organized.byArtist;
        groupIcon = Icons.person_rounded;
      case _LocalViewMode.albums:
        activeGroups = organized.byAlbum;
        groupIcon = Icons.album_rounded;
      case _LocalViewMode.genres:
        activeGroups = organized.byGenre;
        groupIcon = Icons.category_rounded;
      case _LocalViewMode.all:
        activeGroups = const {};
        groupIcon = Icons.music_note_rounded;
    }

    final selectedKey = (_selectedGroup != null && activeGroups.containsKey(_selectedGroup))
        ? _selectedGroup
        : null;
    final displayedTracks = selectedKey != null
        ? activeGroups[selectedKey]!
        : organized.tracks;

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Device Storage (${songs.length})',
                        style: TextStyle(
                          color: skin.fg,
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Sorted automatically by Folders, Artists, Albums & Genres',
                        style: TextStyle(color: skin.textMuted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: songs.isEmpty ? null : () => _importAllToVault(context),
                  icon: const Icon(Icons.download_done_rounded, size: 16),
                  label: const Text('Index All'),
                  style: TextButton.styleFrom(
                    foregroundColor: skin.accent,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (songs.isNotEmpty)
          SliverToBoxAdapter(
            child: _buildLocalViewModePills(
              skin: skin,
              selected: _viewMode,
              folderCount: organized.byFolder.length,
              artistCount: organized.byArtist.length,
              albumCount: organized.byAlbum.length,
              genreCount: organized.byGenre.length,
              onSelect: (mode) => setState(() {
                _viewMode = mode;
                _selectedGroup = null;
              }),
            ),
          ),
        if (_viewMode != _LocalViewMode.all && selectedKey == null)
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final key = activeGroups.keys.elementAt(i);
                final entries = activeGroups[key]!;
                final label = _viewMode == _LocalViewMode.folders
                    ? (organized.folderLabels[key] ?? key)
                    : key;
                return _buildCategoryTile(
                  skin: skin,
                  icon: groupIcon,
                  title: label,
                  subtitle: '${entries.length} song${entries.length == 1 ? '' : 's'}',
                  onTap: () => setState(() => _selectedGroup = key),
                  onPlayAll: () => widget.playbackController
                      .playQueue(_buildPhoneQueue(entries), startIndex: 0),
                );
              },
              childCount: activeGroups.length,
            ),
          )
        else ...[
          if (selectedKey != null)
            SliverToBoxAdapter(
              child: _buildCategoryHeader(
                skin: skin,
                title: _viewMode == _LocalViewMode.folders
                    ? (organized.folderLabels[selectedKey] ?? selectedKey)
                    : selectedKey,
                subtitle: '${displayedTracks.length} song${displayedTracks.length == 1 ? '' : 's'}',
                onBack: () => setState(() => _selectedGroup = null),
                onPlayAll: () => widget.playbackController
                    .playQueue(_buildPhoneQueue(displayedTracks), startIndex: 0),
              ),
            ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final entry = displayedTracks[i];
                final s = songs[entry.rawIndex];
                final thumb = s.data.isNotEmpty ? s.data : 'phone_${s.id}';
                final track = MusicTrack(
                  id: 'phone_${s.id}',
                  title: entry.title,
                  artist: entry.artist,
                  album: entry.album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : entry.album,
                  thumbnail: thumb,
                  thumbnailUrl: thumb,
                  filePath: s.data.isNotEmpty ? s.data : (s.uri ?? ''),
                  duration: (s.duration ?? 0) / 1000,
                );

                return ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: QueryArtworkWidget(
                        id: s.id,
                        type: ArtworkType.AUDIO,
                        artworkWidth: 48,
                        artworkHeight: 48,
                        artworkBorder: BorderRadius.circular(8),
                        nullArtworkWidget: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: skin.bg1,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.music_note_rounded, color: skin.accent, size: 24),
                        ),
                      ),
                    ),
                  ),
                  title: Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: skin.fg, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: skin.accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: skin.accent.withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          (s.fileExtension.isNotEmpty ? s.fileExtension : 'AUDIO').toUpperCase(),
                          style: TextStyle(
                            color: skin.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${entry.artist} · ${entry.folderLabel} · ${_fmt((s.duration ?? 0).toDouble())}',
                          style: TextStyle(color: skin.textMuted, fontSize: 12.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      HeartButton(track: track),
                      IconButton(
                        icon: Icon(Icons.more_vert_rounded, color: skin.textMuted, size: 20),
                        tooltip: 'Track actions',
                        onPressed: () => PowerampTrackContextSheet.show(
                          context,
                          track: track,
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.play_circle_fill_rounded, color: skin.accent, size: 30),
                        onPressed: () => widget.playbackController
                            .playQueue(_buildPhoneQueue(displayedTracks), startIndex: i),
                      ),
                    ],
                  ),
                  onTap: () => widget.playbackController
                      .playQueue(_buildPhoneQueue(displayedTracks), startIndex: i),
                  onLongPress: () => PowerampTrackContextSheet.show(
                    context,
                    track: track,
                  ),
                );
              },
              childCount: displayedTracks.length,
            ),
          ),
        ],
      ],
    );
  }
}
