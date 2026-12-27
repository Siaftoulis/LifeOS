import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'audio_dsp_service.dart';

class NativeAudioDspEngine {
  static final Set<Player> _activePlayers = {};
  static final Map<String, Player> _playersById = {};
  static final Map<Player, String> _transitionFilters = {};
  static final Map<Player, String> _lastAppliedFilters = {};
  static String _currentFilterString = '';

  static void registerPlayer(Player player, {String? id}) {
    _activePlayers.add(player);
    _lastAppliedFilters.remove(player);
    if (id != null && id.isNotEmpty) {
      _playersById[id] = player;
    }
    applyFiltersToPlayer(player);
  }

  static void unregisterPlayer(Player player, {String? id}) {
    _activePlayers.remove(player);
    _transitionFilters.remove(player);
    _lastAppliedFilters.remove(player);
    if (id != null && _playersById[id] == player) {
      _playersById.remove(id);
    } else {
      _playersById.removeWhere((_, v) => v == player);
    }
  }

  /// Composes the user's EQ filter chain with an optional transient DJ transition
  /// filter so custom EQ/tone/reverb stays active on top throughout Automix blends.
  static String composeFilterChain(String userEqFilter, String transitionFilter) {
    final t = transitionFilter.trim();
    final eq = userEqFilter.trim();
    if (t.isEmpty) return eq;
    if (eq.isEmpty) return 'lavfi=[$t]';
    if (eq.startsWith('lavfi=[') && eq.endsWith(']')) {
      final inner = eq.substring(7, eq.length - 1).trim();
      if (inner.isEmpty) return 'lavfi=[$t]';
      return 'lavfi=[$t,$inner]';
    }
    return '$t,$eq';
  }

  static Future<void> applyFiltersToPlayer(Player player) async {
    final baseFilter = _currentFilterString.isNotEmpty
        ? _currentFilterString
        : AudioDspService.instance.buildMpvFilterString();
    _currentFilterString = baseFilter;
    final transition = _transitionFilters[player] ?? '';
    await _setFilter(player, composeFilterChain(baseFilter, transition));
  }

  static Future<void> _setFilter(Player player, String filterString) async {
    if (_lastAppliedFilters[player] == filterString) return;
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await (platform as dynamic).setProperty('af', filterString);
        _lastAppliedFilters[player] = filterString;
        debugPrint('NativeAudioDspEngine: Injected "af" -> "$filterString"');
      }
    } catch (e) {
      debugPrint('NativeAudioDspEngine error applying filter: $e');
    }
  }

  static void applyMpvFilters(String filterString) {
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    _currentFilterString = filterString;
    for (final player in _activePlayers) {
      final transition = _transitionFilters[player] ?? '';
      _setFilter(player, composeFilterChain(filterString, transition));
    }
  }

  /// Applies a temporary per-deck DJ transition filter (e.g. highpass sweep)
  /// without mutating the user's saved EQ settings.
  static void setPlayerTransitionFilter(String playerId, String transitionFilter) {
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) return;
    final player = _playersById[playerId];
    if (player == null) return;
    if (transitionFilter.trim().isEmpty) {
      if (!_transitionFilters.containsKey(player)) return;
      _transitionFilters.remove(player);
    } else {
      _transitionFilters[player] = transitionFilter.trim();
    }
    final base = _currentFilterString.isNotEmpty
        ? _currentFilterString
        : AudioDspService.instance.buildMpvFilterString();
    _setFilter(player, composeFilterChain(base, _transitionFilters[player] ?? ''));
  }

  /// Clears all temporary DJ transition filters, restoring pure user EQ on every deck.
  static void clearAllTransitionFilters() {
    if (_transitionFilters.isEmpty) return;
    final affected = List<Player>.from(_transitionFilters.keys);
    _transitionFilters.clear();
    final base = _currentFilterString.isNotEmpty
        ? _currentFilterString
        : AudioDspService.instance.buildMpvFilterString();
    for (final p in affected) {
      if (_activePlayers.contains(p)) {
        _setFilter(p, base);
      }
    }
  }
}
