import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../../../../core/repositories/music_repository.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../../../../../theme/life_tokens.dart';
import '../../../common/google_login_webview.dart';
import 'poweramp_motion.dart';

/// Clean, skin-reactive YouTube Music bidirectional sync screen.
///
/// Stores session cookies encrypted strictly on the host daemon (`AES-256-GCM`)
/// and synchronizes Liked Songs, Playlists, Listening History, and Subscribed Artists.
class YtmSyncSheet extends StatefulWidget {
  const YtmSyncSheet({super.key});

  static void show(BuildContext context) {
    Navigator.of(context).push(
      MusicMotionRoutes.slideFromRightRoute(
        const Material(
          color: Colors.transparent,
          child: YtmSyncSheet(),
        ),
      ),
    );
  }

  @override
  State<YtmSyncSheet> createState() => _YtmSyncSheetState();
}

class _YtmSyncSheetState extends State<YtmSyncSheet> {
  final _cookieCtrl = TextEditingController();
  final _authUserCtrl = TextEditingController(text: '0');

  YtmSyncStatus _status = const YtmSyncStatus();
  List<YtmLibraryArtist> _artists = const [];
  bool _loading = true;
  bool _busy = false;
  String? _bannerMessage;
  bool _bannerIsError = false;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  @override
  void dispose() {
    _cookieCtrl.dispose();
    _authUserCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    final res = await MusicRepository.instance.fetchYtmSyncStatus();
    final st = res.status;
    final artists = st.connected
        ? await MusicRepository.instance.getYtmArtists()
        : const <YtmLibraryArtist>[];
    if (!mounted) return;
    setState(() {
      _status = st;
      _artists = artists;
      _loading = false;
      if (res.error != null && res.error!.isNotEmpty) {
        _bannerMessage = res.error;
        _bannerIsError = true;
      }
    });
  }

  Future<void> _signInWithGoogle() async {
    if (_busy) return;
    final result = await GoogleLoginWebView.show(context);
    if (!mounted || result == null) return;
    _authUserCtrl.text = result.authUser;
    await _connectWithCookies(
      cookies: result.cookies,
      authUser: result.authUser,
      fromWebView: true,
    );
  }

  Future<void> _connect() async {
    final raw = _cookieCtrl.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _bannerMessage = 'Paste your YouTube Music Cookie header or headers_auth.json first.';
        _bannerIsError = true;
      });
      return;
    }
    await _connectWithCookies(
      cookies: raw,
      authUser: _authUserCtrl.text.trim().isEmpty ? '0' : _authUserCtrl.text.trim(),
      fromWebView: false,
    );
  }

  Future<void> _connectWithCookies({
    required String cookies,
    required String authUser,
    required bool fromWebView,
  }) async {
    setState(() {
      _busy = true;
      _bannerMessage = null;
    });
    final res = await MusicRepository.instance.connectYtm(
      cookies: cookies,
      authUser: authUser.isEmpty ? '0' : authUser,
    );
    if (!mounted) return;
    if (res.status != null) {
      if (!fromWebView) {
        _cookieCtrl.clear();
      }
      final connectedStatus = res.status!;
      setState(() {
        _status = connectedStatus;
        _bannerIsError = false;
        _bannerMessage = 'Connected as ${connectedStatus.accountLabel}. Syncing your library...';
      });
      final syncRes = await MusicRepository.instance.triggerYtmSync();
      if (!mounted) return;
      if (syncRes.error != null) {
        setState(() {
          if (syncRes.status != null) _status = syncRes.status!;
          _busy = false;
          _bannerIsError = true;
          _bannerMessage = 'Connected, but initial sync failed: ${syncRes.error}';
        });
      } else {
        final st = syncRes.status ?? await MusicRepository.instance.getYtmSyncStatus();
        final artists = await MusicRepository.instance.getYtmArtists();
        if (!mounted) return;
        setState(() {
          _status = st;
          _artists = artists;
          _busy = false;
          _bannerIsError = false;
          _bannerMessage =
              'Connected as ${st.accountLabel}. Synced ${st.playlistsSynced} playlists, ${st.likedSynced} likes, ${st.historySynced} history items, ${st.artistsSynced} artists.';
        });
      }
    } else {
      setState(() {
        _busy = false;
        _bannerIsError = true;
        _bannerMessage = res.error ?? 'Connection failed';
      });
    }
  }

  Future<void> _syncNow() async {
    setState(() {
      _busy = true;
      _bannerMessage = null;
    });
    final res = await MusicRepository.instance.triggerYtmSync();
    if (!mounted) return;
    if (res.error != null) {
      setState(() {
        if (res.status != null) _status = res.status!;
        _busy = false;
        _bannerIsError = true;
        _bannerMessage = res.error;
      });
    } else {
      final st = res.status ?? await MusicRepository.instance.getYtmSyncStatus();
      final artists = await MusicRepository.instance.getYtmArtists();
      if (!mounted) return;
      setState(() {
        _status = st;
        _artists = artists;
        _busy = false;
        _bannerIsError = false;
        _bannerMessage =
            'Synced ${st.playlistsSynced} playlists, ${st.likedSynced} likes, ${st.historySynced} history items, ${st.artistsSynced} artists.';
      });
    }
  }

  Future<void> _toggleSetting({bool? syncEnabled, bool? historyPush}) async {
    final updated = await MusicRepository.instance.updateYtmSyncSettings(
      syncEnabled: syncEnabled,
      historyPushEnabled: historyPush,
    );
    if (!mounted || updated == null) return;
    setState(() => _status = updated);
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    final st = await MusicRepository.instance.disconnectYtm();
    if (!mounted) return;
    setState(() {
      _status = st ?? const YtmSyncStatus();
      _artists = const [];
      _busy = false;
      _bannerIsError = false;
      _bannerMessage = 'Disconnected YouTube Music account. Your local LifeOS data was kept intact.';
    });
  }

  Future<void> _importTakeoutFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      String? content;
      if (file.bytes != null) {
        content = utf8.decode(file.bytes!, allowMalformed: true);
      } else if (file.path != null && file.path!.isNotEmpty) {
        content = await File(file.path!).readAsString();
      }
      if (content == null || content.trim().isEmpty) return;

      setState(() {
        _busy = true;
        _bannerMessage = null;
      });
      final res = await MusicRepository.instance.importYtmTakeoutJson(content);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (res.error != null) {
          _bannerIsError = true;
          _bannerMessage = res.error;
        } else {
          _bannerIsError = false;
          _bannerMessage =
              'Imported ${res.imported} YouTube Music history entries (${res.skipped} non-music entries skipped).';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _bannerIsError = true;
        _bannerMessage = 'Takeout import failed: $e';
      });
    }
  }

  String _formatLastSync(int ms) {
    if (ms <= 0) return 'Never synced yet';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final onAccent = LifeTokens.contrastOn(skin.accent);

    return Material(
      color: skin.bg0,
      child: SafeArea(
        child: Column(
          children: [
            Container(
              height: 52,
              padding: const EdgeInsets.symmetric(horizontal: LifeTokens.s8),
              decoration: BoxDecoration(
                color: skin.bg0,
                border: Border(
                  bottom: BorderSide(color: skin.fg.withValues(alpha: 0.08)),
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: Icon(Icons.arrow_back_rounded, color: skin.fg),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: LifeTokens.s4),
                  Expanded(
                    child: Text(
                      'Google Account',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: Icon(Icons.refresh_rounded, color: skin.textMuted),
                    onPressed: _busy ? null : _refreshStatus,
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? Center(child: CircularProgressIndicator(color: skin.accent))
                  : ListView(
                      padding: const EdgeInsets.all(LifeTokens.s16),
                      children: [
                        _buildStatusCard(skin),
                        if (_bannerMessage != null) ...[
                          const SizedBox(height: LifeTokens.s12),
                          Container(
                            padding: const EdgeInsets.all(LifeTokens.s12),
                            decoration: BoxDecoration(
                              color: (_bannerIsError ? skin.red : skin.green)
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(LifeTokens.r12),
                              border: Border.all(
                                color: (_bannerIsError ? skin.red : skin.green)
                                    .withValues(alpha: 0.35),
                              ),
                            ),
                            child: Text(
                              _bannerMessage!,
                              style: TextStyle(color: skin.fg, fontSize: 13),
                            ),
                          ),
                        ],
                        const SizedBox(height: LifeTokens.s16),
                        if (_status.connected) ...[
                          _buildConnectedControls(skin, onAccent),
                          const SizedBox(height: LifeTokens.s16),
                          if (_artists.isNotEmpty) ...[
                            _buildArtistsPreviewCard(skin),
                            const SizedBox(height: LifeTokens.s16),
                          ],
                        ],
                        _buildConnectCard(skin, onAccent),
                        const SizedBox(height: LifeTokens.s16),
                        _buildTakeoutCard(skin),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(AppSkin skin) {
    final bool ok = _status.connected && _status.authValid;
    final bool expired = _status.connected && !_status.authValid;
    final badgeColor = ok ? skin.green : (expired ? skin.orange : skin.textMuted);
    final headline = ok
        ? (_status.accountLabel.isNotEmpty
            ? 'Connected: ${_status.accountLabel}'
            : 'Connected to YouTube Music')
        : (expired ? 'Session Expired — Reconnect' : 'Not Connected');

    return Container(
      padding: const EdgeInsets.all(LifeTokens.s16),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(LifeTokens.r16),
        border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: badgeColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: LifeTokens.s8),
              Expanded(
                child: Text(
                  headline,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: LifeTokens.s8),
          Text(
            _status.connected
                ? 'Active for both YouTube & YouTube Music · Last sync: ${_formatLastSync(_status.lastSyncAt)}'
                : 'Connect one Google account to unlock YouTube feeds, subscriptions, playlists, likes, and listening history across both YouTube & YouTube Music.',
            style: TextStyle(color: skin.textMuted, fontSize: 12.5),
          ),
          if (_status.connected) ...[
            const SizedBox(height: LifeTokens.s12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _statChip(skin, 'Playlists', _status.playlistsSynced),
                _statChip(skin, 'Likes', _status.likedSynced),
                _statChip(skin, 'History', _status.historySynced),
                _statChip(skin, 'Artists', _status.artistsSynced),
                if (_status.outboxPending > 0)
                  _statChip(skin, 'Pending Push', _status.outboxPending),
              ],
            ),
          ],
          if (_status.lastError.isNotEmpty) ...[
            const SizedBox(height: LifeTokens.s8),
            Text(
              _status.lastError,
              style: TextStyle(color: skin.red, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statChip(AppSkin skin, String label, int count) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: skin.bg2,
        borderRadius: BorderRadius.circular(LifeTokens.r8),
      ),
      child: Text(
        '$label: $count',
        style: TextStyle(
          color: skin.fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildConnectedControls(AppSkin skin, Color onAccent) {
    return Container(
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(LifeTokens.r16),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        children: [
          SwitchListTile(
            title: Text(
              'Auto-Sync Library & Playlists',
              style: TextStyle(color: skin.fg, fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              'Sync likes, playlists & recent history every 30 minutes',
              style: TextStyle(color: skin.textMuted, fontSize: 12),
            ),
            value: _status.syncEnabled,
            activeThumbColor: skin.accent,
            onChanged: _busy ? null : (v) => _toggleSetting(syncEnabled: v),
          ),
          Divider(height: 1, color: skin.fg.withValues(alpha: 0.08)),
          SwitchListTile(
            title: Text(
              'Send Listening History to YouTube Music',
              style: TextStyle(color: skin.fg, fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              'Tracks played >= 30s update your official YouTube Music history & mixes',
              style: TextStyle(color: skin.textMuted, fontSize: 12),
            ),
            value: _status.historyPushEnabled,
            activeThumbColor: skin.accent,
            onChanged: _busy ? null : (v) => _toggleSetting(historyPush: v),
          ),
          Padding(
            padding: const EdgeInsets.all(LifeTokens.s12),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _syncNow,
                    style: FilledButton.styleFrom(
                      backgroundColor: skin.accent,
                      foregroundColor: onAccent,
                    ),
                    icon: _busy
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: onAccent,
                            ),
                          )
                        : const Icon(Icons.sync_rounded, size: 18),
                    label: const Text('Sync Now'),
                  ),
                ),
                const SizedBox(width: LifeTokens.s8),
                OutlinedButton(
                  onPressed: _busy ? null : _disconnect,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: skin.red,
                    side: BorderSide(color: skin.red.withValues(alpha: 0.5)),
                  ),
                  child: const Text('Disconnect'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectCard(AppSkin skin, Color onAccent) {
    final bool hasWebView = GoogleLoginWebView.isSupportedPlatform;

    final manualForm = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '1. Open music.youtube.com signed in on desktop browser.\n'
          '2. Open DevTools -> Network -> click any /browse request -> copy Request Headers (Cookie) or headers_auth.json.\n'
          '3. Paste below. Stored encrypted (AES-256-GCM) only on your LifeOS server.',
          style: TextStyle(color: skin.textMuted, fontSize: 12, height: 1.4),
        ),
        const SizedBox(height: LifeTokens.s12),
        TextField(
          controller: _cookieCtrl,
          maxLines: 3,
          style: TextStyle(color: skin.fg, fontSize: 12.5),
          decoration: InputDecoration(
            hintText: 'Paste Cookie header or headers_auth.json...',
            hintStyle: TextStyle(color: skin.textMuted),
            filled: true,
            fillColor: skin.bg0,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(LifeTokens.r12),
              borderSide: BorderSide(color: skin.fg.withValues(alpha: 0.14)),
            ),
          ),
        ),
        const SizedBox(height: LifeTokens.s8),
        Row(
          children: [
            SizedBox(
              width: 110,
              child: TextField(
                controller: _authUserCtrl,
                style: TextStyle(color: skin.fg, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'AuthUser',
                  labelStyle: TextStyle(color: skin.textMuted, fontSize: 12),
                  filled: true,
                  fillColor: skin.bg0,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(LifeTokens.r12),
                  ),
                ),
              ),
            ),
            const SizedBox(width: LifeTokens.s12),
            Expanded(
              child: FilledButton.icon(
                onPressed: _busy ? null : _connect,
                style: FilledButton.styleFrom(
                  backgroundColor: skin.accent,
                  foregroundColor: onAccent,
                  minimumSize: const Size(0, 44),
                ),
                icon: const Icon(Icons.link_rounded, size: 18),
                label: Text(_status.connected ? 'Update Session' : 'Connect Account'),
              ),
            ),
          ],
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(LifeTokens.s16),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(LifeTokens.r16),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _status.connected ? 'Update / Reconnect Session' : 'Connect Google / YouTube Music',
            style: TextStyle(color: skin.fg, fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: LifeTokens.s8),
          if (hasWebView) ...[
            Text(
              'Sign in directly inside LifeOS (${GoogleLoginWebView.engineLabel}). '
              'Session cookies are captured automatically and stored encrypted (AES-256-GCM) '
              'on your server for both YouTube & YouTube Music.',
              style: TextStyle(color: skin.textMuted, fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: LifeTokens.s12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _signInWithGoogle,
                style: FilledButton.styleFrom(
                  backgroundColor: skin.accent,
                  foregroundColor: onAccent,
                  minimumSize: const Size(0, 46),
                ),
                icon: _busy
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: onAccent,
                        ),
                      )
                    : const Icon(Icons.login_rounded, size: 20),
                label: Text(
                  _status.connected ? 'Reconnect with Google' : 'Sign in with Google',
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const SizedBox(height: LifeTokens.s12),
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: LifeTokens.s8),
                initiallyExpanded: false,
                iconColor: skin.textMuted,
                collapsedIconColor: skin.textMuted,
                title: Text(
                  'Manual Cookie / headers_auth.json (Advanced)',
                  style: TextStyle(
                    color: skin.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                children: [manualForm],
              ),
            ),
          ] else ...[
            Text(
              'In-app WebView login is available on the Android and Windows apps. '
              'Paste your Cookie header or headers_auth.json below to connect from this device.',
              style: TextStyle(color: skin.textMuted, fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: LifeTokens.s12),
            manualForm,
          ],
        ],
      ),
    );
  }

  Widget _buildTakeoutCard(AppSkin skin) {
    return Container(
      padding: const EdgeInsets.all(LifeTokens.s16),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(LifeTokens.r16),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: skin.blue.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(LifeTokens.r12),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.upload_file_rounded, color: skin.blue, size: 22),
          ),
          const SizedBox(width: LifeTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Import Google Takeout History',
                  style: TextStyle(color: skin.fg, fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  'One-time bulk import from watch-history.json for older listening history',
                  style: TextStyle(color: skin.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: LifeTokens.s8),
          OutlinedButton(
            onPressed: _busy ? null : _importTakeoutFile,
            child: const Text('Import'),
          ),
        ],
      ),
    );
  }

  Widget _buildArtistsPreviewCard(AppSkin skin) {
    final preview = _artists.take(12).toList();
    return Container(
      padding: const EdgeInsets.all(LifeTokens.s16),
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: BorderRadius.circular(LifeTokens.r16),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Subscribed Artists (${_artists.length})',
            style: TextStyle(
              color: skin.fg,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: LifeTokens.s8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final artist in preview)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: skin.bg2,
                    borderRadius: BorderRadius.circular(LifeTokens.r12),
                  ),
                  child: Text(
                    artist.name,
                    style: TextStyle(
                      color: skin.fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (_artists.length > preview.length)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: skin.bg2,
                    borderRadius: BorderRadius.circular(LifeTokens.r12),
                  ),
                  child: Text(
                    '+${_artists.length - preview.length} more',
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
