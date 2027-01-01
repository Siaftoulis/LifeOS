import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/repositories/models/youtube_models.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';

enum SponsorBlockAction { autoSkip, manualSkip, off }

class SponsorBlockCategoryMeta {
  const SponsorBlockCategoryMeta({
    required this.key,
    required this.label,
    required this.description,
    required this.color,
    required this.defaultAction,
  });

  final String key;
  final String label;
  final String description;
  final Color color;
  final SponsorBlockAction defaultAction;
}

class WatchProgressEntry {
  const WatchProgressEntry({
    required this.positionSec,
    required this.durationSec,
    required this.updatedAtMs,
  });

  factory WatchProgressEntry.fromJson(Map<String, dynamic> json) =>
      WatchProgressEntry(
        positionSec: (json['pos'] as num?)?.toInt() ?? 0,
        durationSec: (json['dur'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['ts'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'pos': positionSec,
        'dur': durationSec,
        'ts': updatedAtMs,
      };

  final int positionSec;
  final int durationSec;
  final int updatedAtMs;

  double get ratio {
    if (durationSec <= 0 || positionSec <= 0) return 0.0;
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }
}

/// Evaluation result from [SponsorBlockEngine.evaluate].
class SponsorBlockDecision {
  const SponsorBlockDecision({
    this.autoSkipSegment,
    this.manualSkipSegment,
  });

  final SponsorBlockSegment? autoSkipSegment;
  final SponsorBlockSegment? manualSkipSegment;
}

/// Pure, deterministic SponsorBlock evaluation engine.
class SponsorBlockEngine {
  static SponsorBlockDecision evaluate({
    required double positionSec,
    required List<SponsorBlockSegment> segments,
    required bool enabled,
    required Map<String, SponsorBlockAction> actions,
    required Set<String> skippedUuids,
  }) {
    if (!enabled || segments.isEmpty || positionSec < 0) {
      return const SponsorBlockDecision();
    }
    for (final seg in segments) {
      if (seg.end <= seg.start) continue;
      if (positionSec >= seg.start && positionSec < seg.end - 0.35) {
        final mode = actions[seg.category] ?? SponsorBlockAction.off;
        if (mode == SponsorBlockAction.off) continue;
        if (mode == SponsorBlockAction.autoSkip && !skippedUuids.contains(seg.uuid)) {
          return SponsorBlockDecision(autoSkipSegment: seg);
        }
        if (mode == SponsorBlockAction.manualSkip) {
          return SponsorBlockDecision(manualSkipSegment: seg);
        }
      }
    }
    return const SponsorBlockDecision();
  }
}

/// Persistent YouTube ReVanced preferences, local watch progress, search
/// history, and local-first Watch Later / History caches.
class YoutubeRevancedSettings extends ChangeNotifier {
  YoutubeRevancedSettings._();

  static final YoutubeRevancedSettings instance = YoutubeRevancedSettings._();

  static const List<SponsorBlockCategoryMeta> categories = [
    SponsorBlockCategoryMeta(
      key: 'sponsor',
      label: 'Sponsor',
      description: 'Paid promotion, paid referrals, and direct advertisements',
      color: Color(0xFF00D400),
      defaultAction: SponsorBlockAction.autoSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'selfpromo',
      label: 'Unpaid / Self Promotion',
      description: 'Merch, Patreon, channel plugs, and self-sponsorships',
      color: Color(0xFFFFFF00),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'interaction',
      label: 'Interaction Reminder',
      description: 'Like, subscribe, and notification bell reminders',
      color: Color(0xFFCC00FF),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'intro',
      label: 'Intermission / Intro',
      description: 'Intro animations, pauses, and static title cards',
      color: Color(0xFF00FFFF),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'outro',
      label: 'Endcards / Credits',
      description: 'Credits or YouTube endcard overlays',
      color: Color(0xFF0202ED),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'preview',
      label: 'Preview / Recap',
      description: 'Quick recap of previous episodes or preview of current video',
      color: Color(0xFF008FD6),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'music_offtopic',
      label: 'Non-Music Section',
      description: 'Non-music intros, outros, and skits in music videos',
      color: Color(0xFFFF9900),
      defaultAction: SponsorBlockAction.autoSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'filler',
      label: 'Filler Tangent / Jokes',
      description: 'Tangential scenes added only for filler or humor',
      color: Color(0xFF7300FF),
      defaultAction: SponsorBlockAction.off,
    ),
  ];

  static const List<String> qualityChoices = [
    'Auto',
    '2160p',
    '1440p',
    '1080p',
    '720p',
    '480p',
    '360p',
  ];

  static const List<int> seekStepChoices = [5, 10, 15, 30];

  static const _prefsKey = 'lifeos_yt_revanced_settings_v1';
  static const _progressKey = 'lifeos_yt_watch_progress_v1';
  static const _searchHistoryKey = 'lifeos_yt_search_history_v1';
  static const _localHistoryKey = 'lifeos_yt_local_history_v1';
  static const _localWatchLaterKey = 'lifeos_yt_local_watch_later_v1';

  bool _loaded = false;
  bool sponsorBlockEnabled = true;
  bool rydEnabled = true;
  bool hideShorts = false;
  bool autoplayNext = true;
  bool backgroundPlayback = true;
  bool ambientMode = true;
  bool rememberPosition = true;
  String defaultQuality = 'Auto';
  int seekStepSeconds = 10;

  final Map<String, SponsorBlockAction> categoryActions = {
    for (final c in categories) c.key: c.defaultAction,
  };

  List<String> searchHistory = [];
  List<YoutubeVideo> localHistory = [];
  List<YoutubeVideo> localWatchLater = [];
  final Map<String, WatchProgressEntry> watchProgress = {};

  static Color colorForCategory(String category) {
    for (final c in categories) {
      if (c.key == category) return c.color;
    }
    return const Color(0xFF00D400);
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw);
        if (map is Map) {
          sponsorBlockEnabled = map['sb'] != false;
          rydEnabled = map['ryd'] != false;
          hideShorts = map['hide_shorts'] == true;
          autoplayNext = map['autoplay'] != false;
          backgroundPlayback = map['bg_play'] != false;
          ambientMode = map['ambient'] != false;
          rememberPosition = map['remember_pos'] != false;
          final dq = map['default_quality']?.toString() ?? 'Auto';
          if (qualityChoices.contains(dq)) defaultQuality = dq;
          final step = (map['seek_step'] as num?)?.toInt() ?? 10;
          if (seekStepChoices.contains(step)) seekStepSeconds = step;
          final rawCats = map['categories'];
          if (rawCats is Map) {
            for (final entry in rawCats.entries) {
              final k = entry.key.toString();
              final v = entry.value.toString();
              for (final a in SponsorBlockAction.values) {
                if (a.name == v) {
                  categoryActions[k] = a;
                  break;
                }
              }
            }
          }
        }
      }

      final rawProg = prefs.getString(_progressKey);
      if (rawProg != null && rawProg.isNotEmpty) {
        final map = jsonDecode(rawProg);
        if (map is Map) {
          for (final e in map.entries) {
            if (e.value is Map) {
              watchProgress[e.key.toString()] = WatchProgressEntry.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
            }
          }
        }
      }

      searchHistory = List<String>.from(prefs.getStringList(_searchHistoryKey) ?? const []);

      final rawHist = prefs.getString(_localHistoryKey);
      if (rawHist != null && rawHist.isNotEmpty) {
        final list = jsonDecode(rawHist);
        if (list is List) {
          localHistory = list
              .whereType<Map>()
              .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      }

      final rawWl = prefs.getString(_localWatchLaterKey);
      if (rawWl != null && rawWl.isNotEmpty) {
        final list = jsonDecode(rawWl);
        if (list is List) {
          localWatchLater = list
              .whereType<Map>()
              .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'sb': sponsorBlockEnabled,
          'ryd': rydEnabled,
          'hide_shorts': hideShorts,
          'autoplay': autoplayNext,
          'bg_play': backgroundPlayback,
          'ambient': ambientMode,
          'remember_pos': rememberPosition,
          'default_quality': defaultQuality,
          'seek_step': seekStepSeconds,
          'categories': {
            for (final e in categoryActions.entries) e.key: e.value.name,
          },
        }),
      );
    } catch (_) {}
  }

  void setSponsorBlockEnabled(bool v) {
    sponsorBlockEnabled = v;
    unawaited(_saveSettings());
  }

  void setCategoryAction(String category, SponsorBlockAction action) {
    categoryActions[category] = action;
    unawaited(_saveSettings());
  }

  void setRydEnabled(bool v) {
    rydEnabled = v;
    unawaited(_saveSettings());
  }

  void setHideShorts(bool v) {
    hideShorts = v;
    unawaited(_saveSettings());
  }

  void setAutoplayNext(bool v) {
    autoplayNext = v;
    unawaited(_saveSettings());
  }

  void setBackgroundPlayback(bool v) {
    backgroundPlayback = v;
    unawaited(_saveSettings());
  }

  void setAmbientMode(bool v) {
    ambientMode = v;
    unawaited(_saveSettings());
  }

  void setRememberPosition(bool v) {
    rememberPosition = v;
    unawaited(_saveSettings());
  }

  void setDefaultQuality(String quality) {
    defaultQuality = quality;
    unawaited(_saveSettings());
  }

  void setSeekStepSeconds(int seconds) {
    seekStepSeconds = seconds;
    unawaited(_saveSettings());
  }

  void recordSearchQuery(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return;
    searchHistory.removeWhere((q) => q.toLowerCase() == clean.toLowerCase());
    searchHistory.insert(0, clean);
    if (searchHistory.length > 20) {
      searchHistory = searchHistory.sublist(0, 20);
    }
    notifyListeners();
    unawaited(_persistSearchHistory());
  }

  void removeSearchQuery(String query) {
    searchHistory.remove(query);
    notifyListeners();
    unawaited(_persistSearchHistory());
  }

  Future<void> clearSearchHistory() async {
    searchHistory = [];
    notifyListeners();
    await _persistSearchHistory();
  }

  Future<void> _persistSearchHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_searchHistoryKey, searchHistory);
    } catch (_) {}
  }

  void recordWatchedVideo(YoutubeVideo video) {
    if (video.id.isEmpty) return;
    localHistory.removeWhere((v) => v.id == video.id);
    localHistory.insert(0, video);
    if (localHistory.length > 60) {
      localHistory = localHistory.sublist(0, 60);
    }
    notifyListeners();
    unawaited(_persistLocalLists());
  }

  bool isInWatchLater(String videoId) =>
      localWatchLater.any((v) => v.id == videoId);

  bool toggleWatchLater(YoutubeVideo video) {
    final existed = isInWatchLater(video.id);
    if (existed) {
      localWatchLater.removeWhere((v) => v.id == video.id);
    } else {
      localWatchLater.insert(0, video);
      if (localWatchLater.length > 100) {
        localWatchLater = localWatchLater.sublist(0, 100);
      }
    }
    notifyListeners();
    unawaited(_persistLocalLists());
    return !existed;
  }

  Future<void> _persistLocalLists() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _localHistoryKey,
        jsonEncode(localHistory.map((v) => v.toJson()).toList()),
      );
      await prefs.setString(
        _localWatchLaterKey,
        jsonEncode(localWatchLater.map((v) => v.toJson()).toList()),
      );
    } catch (_) {}
  }

  void saveWatchProgress(String videoId, Duration position, Duration duration) {
    if (!rememberPosition || videoId.isEmpty || duration.inSeconds < 15) return;
    final posSec = position.inSeconds;
    final durSec = duration.inSeconds;
    // Clear resume point if completed (>95%) or barely started (<5s)
    if (posSec >= (durSec * 0.95).round()) {
      watchProgress[videoId] = WatchProgressEntry(
        positionSec: durSec,
        durationSec: durSec,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } else if (posSec >= 5) {
      watchProgress[videoId] = WatchProgressEntry(
        positionSec: posSec,
        durationSec: durSec,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } else {
      return;
    }
    if (watchProgress.length > 150) {
      final entries = watchProgress.entries.toList()
        ..sort((a, b) => b.value.updatedAtMs.compareTo(a.value.updatedAtMs));
      watchProgress
        ..clear()
        ..addEntries(entries.take(120));
    }
    unawaited(_persistWatchProgress());
  }

  Duration? getResumePosition(String videoId) {
    if (!rememberPosition) return null;
    final e = watchProgress[videoId];
    if (e == null || e.durationSec <= 0) return null;
    if (e.positionSec < 8 || e.ratio >= 0.94) return null;
    return Duration(seconds: e.positionSec);
  }

  double getProgressRatio(String videoId) => watchProgress[videoId]?.ratio ?? 0.0;

  Future<void> clearWatchHistory() async {
    localHistory = [];
    watchProgress.clear();
    notifyListeners();
    await _persistLocalLists();
    await _persistWatchProgress();
  }

  Future<void> _persistWatchProgress() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _progressKey,
        jsonEncode({
          for (final e in watchProgress.entries) e.key: e.value.toJson(),
        }),
      );
    } catch (_) {}
  }
}

/// ReVanced Preferences bottom sheet themed with the active LifeOS [AppSkin].
class RevancedSettingsSheet extends StatelessWidget {
  const RevancedSettingsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const RevancedSettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final settings = YoutubeRevancedSettings.instance;

    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollCtrl) {
        return Container(
          decoration: BoxDecoration(
            color: skin.bg1,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
          ),
          child: ListenableBuilder(
            listenable: settings,
            builder: (context, _) {
              return ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: skin.fg.withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: skin.red.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(Icons.shield_rounded, color: skin.red, size: 20),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ReVanced Settings',
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'SponsorBlock · Return Dislike · Playback · Layout',
                              style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: skin.textMuted),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  _sectionHeader('SPONSORBLOCK', skin),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.fast_forward_rounded,
                    iconColor: const Color(0xFF00D400),
                    title: 'Enable SponsorBlock',
                    subtitle: 'Auto-skip or show skip buttons for community-marked segments',
                    value: settings.sponsorBlockEnabled,
                    onChanged: settings.setSponsorBlockEnabled,
                  ),
                  if (settings.sponsorBlockEnabled)
                    Container(
                      margin: const EdgeInsets.only(top: 6, bottom: 12),
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      decoration: BoxDecoration(
                        color: skin.bg0,
                        borderRadius: BorderRadius.circular(LifeTokens.r12),
                        border: Border.all(color: skin.fg.withValues(alpha: 0.06)),
                      ),
                      child: Column(
                        children: [
                          for (final cat in YoutubeRevancedSettings.categories)
                            _categoryRow(cat, settings, skin),
                        ],
                      ),
                    ),

                  const SizedBox(height: 8),
                  _sectionHeader('COMMUNITY & INTERFACE', skin),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.thumb_down_alt_rounded,
                    iconColor: skin.orange,
                    title: 'Return YouTube Dislike',
                    subtitle: 'Show community-restored dislike counts on watch pages',
                    value: settings.rydEnabled,
                    onChanged: settings.setRydEnabled,
                  ),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.hide_source_rounded,
                    iconColor: skin.red,
                    title: 'Hide Shorts',
                    subtitle: 'Filter Shorts out of Home, Subscriptions, and Search feeds',
                    value: settings.hideShorts,
                    onChanged: settings.setHideShorts,
                  ),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.blur_on_rounded,
                    iconColor: skin.purple,
                    title: 'Ambient Mode',
                    subtitle: 'Subtle cinematic glow behind the docked video player',
                    value: settings.ambientMode,
                    onChanged: settings.setAmbientMode,
                  ),

                  const SizedBox(height: 12),
                  _sectionHeader('PLAYBACK', skin),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.headphones_rounded,
                    iconColor: skin.aqua,
                    title: 'Background & Minimized Playback',
                    subtitle: 'Keep playing when minimizing to mini-player or locking screen',
                    value: settings.backgroundPlayback,
                    onChanged: settings.setBackgroundPlayback,
                  ),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.playlist_play_rounded,
                    iconColor: skin.green,
                    title: 'Autoplay Next Video',
                    subtitle: 'Automatically play Up Next / Related when a video ends',
                    value: settings.autoplayNext,
                    onChanged: settings.setAutoplayNext,
                  ),
                  _toggleTile(
                    skin: skin,
                    icon: Icons.restore_rounded,
                    iconColor: skin.blue,
                    title: 'Remember Watch Position',
                    subtitle: 'Resume unfinished videos and display progress bars on cards',
                    value: settings.rememberPosition,
                    onChanged: settings.setRememberPosition,
                  ),
                  const SizedBox(height: 8),
                  _choiceRow(
                    skin: skin,
                    label: 'Preferred Video Quality',
                    options: YoutubeRevancedSettings.qualityChoices,
                    selected: settings.defaultQuality,
                    onSelected: settings.setDefaultQuality,
                  ),
                  const SizedBox(height: 10),
                  _choiceRow(
                    skin: skin,
                    label: 'Double-Tap Seek Step',
                    options: YoutubeRevancedSettings.seekStepChoices
                        .map((s) => '${s}s')
                        .toList(),
                    selected: '${settings.seekStepSeconds}s',
                    onSelected: (v) {
                      final parsed = int.tryParse(v.replaceAll('s', '')) ?? 10;
                      settings.setSeekStepSeconds(parsed);
                    },
                  ),

                  const SizedBox(height: 16),
                  _sectionHeader('LOCAL DATA', skin),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: skin.fg,
                            side: BorderSide(color: skin.fg.withValues(alpha: 0.16)),
                          ),
                          onPressed: () {
                            settings.clearSearchHistory();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Search history cleared')),
                            );
                          },
                          icon: const Icon(Icons.history_toggle_off_rounded, size: 17),
                          label: const Text('Clear Searches'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: skin.red,
                            side: BorderSide(color: skin.red.withValues(alpha: 0.35)),
                          ),
                          onPressed: () {
                            settings.clearWatchHistory();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Local watch history cleared')),
                            );
                          },
                          icon: const Icon(Icons.delete_outline_rounded, size: 17),
                          label: const Text('Clear Watch Data'),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _sectionHeader(String title, AppSkin skin) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, left: 2),
      child: Text(
        title,
        style: TextStyle(
          color: skin.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _toggleTile({
    required AppSkin skin,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      secondary: Icon(icon, color: iconColor, size: 21),
      title: Text(
        title,
        style: TextStyle(color: skin.fg, fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(color: skin.textMuted, fontSize: 11.5),
      ),
      activeThumbColor: skin.accent,
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _categoryRow(
    SponsorBlockCategoryMeta cat,
    YoutubeRevancedSettings settings,
    AppSkin skin,
  ) {
    final current = settings.categoryActions[cat.key] ?? cat.defaultAction;
    String labelFor(SponsorBlockAction a) {
      switch (a) {
        case SponsorBlockAction.autoSkip:
          return 'Auto';
        case SponsorBlockAction.manualSkip:
          return 'Button';
        case SponsorBlockAction.off:
          return 'Off';
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: cat.color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cat.label,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  cat.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: skin.textMuted, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in SponsorBlockAction.values)
                  InkWell(
                    borderRadius: BorderRadius.circular(7),
                    onTap: () => settings.setCategoryAction(cat.key, a),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: current == a ? skin.accent : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        labelFor(a),
                        style: TextStyle(
                          color: current == a
                              ? LifeTokens.contrastOn(skin.accent)
                              : skin.textMuted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _choiceRow({
    required AppSkin skin,
    required String label,
    required List<String> options,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(color: skin.fg, fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final opt in options)
              ChoiceChip(
                label: Text(
                  opt,
                  style: TextStyle(
                    color: selected == opt
                        ? LifeTokens.contrastOn(skin.accent)
                        : skin.fg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                selected: selected == opt,
                selectedColor: skin.accent,
                backgroundColor: skin.bg0,
                side: BorderSide(color: skin.fg.withValues(alpha: 0.1)),
                onSelected: (_) => onSelected(opt),
              ),
          ],
        ),
      ],
    );
  }
}
