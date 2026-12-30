import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'auth_service.dart';
import 'core/local_discovery_service.dart';
import 'database/database.dart' show SyncQueueData;
import 'database/sync_outbox.dart';
import 'sync_queue_file.dart';

class ApiHttpException implements Exception {
  final int statusCode;
  final String message;

  const ApiHttpException(this.statusCode, this.message);

  @override
  String toString() => message;
}

// ponytail: package:http works on io + web (BrowserClient auto-selected), so
// one code path instead of a transport split. On web the app is served by the
// daemon itself → same-origin requests.
class ApiClient {
  String baseUrl;
  String daemonUrl;
  final http.Client _http = http.Client();
  final ValueNotifier<int> queueLengthNotifier = ValueNotifier<int>(0);
  final ValueNotifier<String> connectionStatusNotifier = ValueNotifier<String>('LOCAL WI-FI 🏠');
  static ApiClient? _instance;

  // THE single sync engine: an outbox. Every write that fails goes into the
  // Drift `sync_queue` table (see SyncOutbox) and is retried every 15s. Writes
  // issued before the outbox is attached wait in `_pendingMutations`.
  SyncOutbox? _outbox;
  final List<Map<String, dynamic>> _pendingMutations = [];
  Timer? _flushTimer;

  /// Called after a successful login. Releases the outbox hold, so old rows may
  /// be trimmed again and the queue drains on the next replay.
  void onLoginSuccess() => _outbox?.setHoldDrops(false);

  ApiClient._internal(String base, String daemon)
      : baseUrl = _normalizeUrl(base),
        daemonUrl = _normalizeUrl(daemon) {
    _evaluateConnectionStatus(daemonUrl);
  }
  factory ApiClient({String? baseUrl, String? daemonUrl}) {
    if (_instance == null) {
      _instance = ApiClient._internal(baseUrl!, daemonUrl!);
    } else if (baseUrl != null && daemonUrl != null) {
      _instance!.updateUrls(baseUrl, daemonUrl);
    }
    return _instance!;
  }
  static ApiClient get instance => _instance!;
  static bool get hasInstance => _instance != null;

  static String _normalizeUrl(String url) {
    if (kIsWeb) {
      final isHttp = Uri.base.scheme == 'http' || Uri.base.scheme == 'https';
      if (isHttp && Uri.base.origin.isNotEmpty) {
        final origin = Uri.base.origin;
        final baseIsDevServer = (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1') &&
            Uri.base.port != 50051;

        if (baseIsDevServer) {
          if (url.isEmpty) return 'http://localhost:50051';
          if (url.contains(':50051')) return url;
          if (url.contains('localhost') || url.contains('127.0.0.1') || url.contains('0.0.0.0')) {
            return 'http://localhost:50051';
          }
        } else {
          if (url.isEmpty ||
              url.contains('localhost') ||
              url.contains('127.0.0.1') ||
              url.contains('0.0.0.0')) {
            return origin;
          }
          final parsed = Uri.tryParse(url);
          if (parsed != null && Uri.base.host != parsed.host) {
            final isPrivate = parsed.host.startsWith('192.168.') ||
                parsed.host.startsWith('10.') ||
                parsed.host.startsWith('172.16.') ||
                parsed.host.endsWith('.local');
            if (isPrivate) {
              return origin;
            }
          }
        }
      }
      if (Uri.base.scheme == 'https' && url.startsWith('http://')) {
        return url.replaceFirst('http://', 'https://');
      }
    }
    return url;
  }

  void _evaluateConnectionStatus(String url) {
    if (url.contains('100.64') || url.contains('100.115') || url.contains('lifeos-daemon')) {
      connectionStatusNotifier.value = 'HEADSCALE MESH 🌐';
    } else if (url.contains('192.168.') || url.contains('10.0.2') || url.contains('localhost')) {
      connectionStatusNotifier.value = 'LOCAL WI-FI 🏠';
    } else {
      connectionStatusNotifier.value = 'REMOTE CLOUD ☁️';
    }
  }

  void updateUrls(String base, String daemon) {
    baseUrl = _normalizeUrl(base);
    daemonUrl = _normalizeUrl(daemon);
    _evaluateConnectionStatus(daemonUrl);
    debugPrint('ApiClient: Updated URLs base=$baseUrl daemon=$daemonUrl');
  }

  /// Attaches the outbox that holds the durable queue, imports any leftover
  /// temp-file queue from older builds, then starts the retry loop.
  /// Call once, after the database is open.
  Future<void> initQueue(SyncOutbox outbox) async {
    _outbox = outbox;
    await _migrateLegacyQueueFile();
    if (_pendingMutations.isNotEmpty) {
      final pending = List<Map<String, dynamic>>.from(_pendingMutations);
      _pendingMutations.clear();
      for (final item in pending) {
        await _enqueue(item['endpoint'] as String, Map<String, dynamic>.from(item['payload'] as Map));
      }
    }
    await _refreshQueueLength();
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(const Duration(seconds: 15), (_) => _flushQueue());
  }

  /// One-time import of the old `${systemTemp}/sync_queue.json` file.
  Future<void> _migrateLegacyQueueFile() async {
    if (kIsWeb) return;
    try {
      final f = syncQueueFile();
      if (f == null || !await f.exists()) return;
      final decoded = jsonDecode(await f.readAsString()) as List;
      for (final item in decoded) {
        final m = Map<String, dynamic>.from(item as Map);
        await _enqueue(m['endpoint'] as String, Map<String, dynamic>.from(m['payload'] as Map));
      }
      await f.delete();
      debugPrint('Local-First Engine: imported ${decoded.length} queued requests from the old temp file.');
    } catch (_) {
      debugPrint('Local-First Engine: no legacy queue file to import.');
    }
  }

  Future<void> _enqueue(String endpoint, Map<String, dynamic> body) async {
    final outbox = _outbox;
    if (outbox == null) {
      _pendingMutations.add({'endpoint': endpoint, 'payload': body});
      queueLengthNotifier.value = _pendingMutations.length;
      return;
    }
    await outbox.enqueue(endpoint, body);
    await _refreshQueueLength();
    debugPrint('Local-First Engine: Request buffered. Queue length: ${queueLengthNotifier.value}');
  }

  Future<void> _refreshQueueLength() async {
    final outbox = _outbox;
    if (outbox == null) {
      queueLengthNotifier.value = _pendingMutations.length;
      return;
    }
    try {
      queueLengthNotifier.value = await outbox.count();
    } catch (_) {
      queueLengthNotifier.value = 0;
    }
  }

  static Future<String> discoverBaseUrl() => _discover('/api/v1/ping');

  static Future<String> discoverDaemonUrl() => _discover('/api/v1/ping');

  static Future<String> _discover(String probePath) async {
    if (kIsWeb) {
      if (Uri.base.scheme == 'http' || Uri.base.scheme == 'https') {
        return Uri.base.origin;
      }
      return 'http://localhost:50051';
    }
    final dynamicUrls = LocalDiscoveryService.instance.peersNotifier.value
        .map((p) => 'http://${p.address}:50051')
        .toList();
    final urls = [
      ...dynamicUrls,
      'http://localhost:50051',
      'http://192.168.1.3:50051',
      'https://pds-laptop-old.husky-forel.ts.net',
      'http://100.115.141.4:50051',
      'http://100.115.84.43:50051',
      'http://lifeos-daemon:50051',
      'http://192.168.1.47:50051',
      'http://192.168.1.43:50051',
      'http://100.64.0.1:50051',
      'http://10.0.2.2:50051',
    ];
    final comp = Completer<String>();
    int fails = 0;
    for (final url in urls) {
      http
          .get(Uri.parse('$url$probePath'), headers: {'Accept': 'application/json'})
          .timeout(const Duration(milliseconds: 650))
          .then((res) {
            if ((res.statusCode == 200 || res.statusCode == 204) && !comp.isCompleted) {
              comp.complete(url);
            } else {
              throw Exception('Non-200 probe status');
            }
          })
          .catchError((_) {
            fails++;
            if (fails >= urls.length && !comp.isCompleted) {
              comp.complete('https://pds-laptop-old.husky-forel.ts.net');
            }
            return null;
          });
    }
    return comp.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => 'https://pds-laptop-old.husky-forel.ts.net',
    );
  }

  Map<String, String> get _headers {
    final headers = <String, String>{'Content-Type': 'application/json'};
    final token = AuthService.instance.token;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  Map<String, String> get transferHeaders {
    final headers = <String, String>{};
    final token = AuthService.instance.token;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  /// A 4xx (except 401/408/429) means the daemon will refuse the call every
  /// time. Such a write must not enter the queue: it would never leave it.
  static bool _isPermanentFailure(int status) =>
      status >= 400 && status < 500 && status != 401 && status != 408 && status != 429;

  Future<Map<String, dynamic>> post(String endpoint, Map<String, dynamic> body) async {
    try {
      final res = await _http.post(Uri.parse('$daemonUrl$endpoint'), headers: _headers, body: jsonEncode(body)).timeout(const Duration(seconds: 2));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (res.body.isEmpty) return {};
        return jsonDecode(res.body) as Map<String, dynamic>;
      }
      if (_isPermanentFailure(res.statusCode)) {
        debugPrint(
          'SyncOutbox: $endpoint rejected with status ${res.statusCode}. Not queued: '
          'the same call would fail again on every retry.',
        );
        return {};
      }
    } catch (_) {
      // Network error or timeout: keep the write and retry later.
    }
    await _enqueue(endpoint, body);
    return {};
  }

  @visibleForTesting
  static bool isUpstreamAuthError(Map<String, String> headers, String body) {
    final scope = headers.entries
        .firstWhere(
          (e) => e.key.toLowerCase() == 'x-auth-scope',
          orElse: () => const MapEntry('', ''),
        )
        .value
        .toLowerCase();
    if (scope == 'upstream') return true;
    final trimmed = body.trim();
    if (trimmed.isNotEmpty && trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          final code = decoded['code']?.toString() ?? '';
          if (code == 'ytm_auth_invalid') return true;
          final err = decoded['error']?.toString().toLowerCase() ?? '';
          if (err.contains('youtube music') || err.contains('innertube')) {
            return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  /// Runs a protected daemon request and retries once after refreshing the
  /// short-lived 1-hour JWT if the daemon responds with a LifeOS 401 (never
  /// consuming the refresh token for upstream Google/YouTube Music rejections).
  Future<http.Response> _sendWithAutoRefresh(
    String endpoint,
    Future<http.Response> Function() send,
  ) async {
    var res = await send();
    final isAuthEndpoint = endpoint.startsWith('/api/v1/auth/login') ||
        endpoint.startsWith('/api/v1/auth/refresh') ||
        endpoint.startsWith('/api/v1/auth/logout') ||
        endpoint.startsWith('/api/v1/auth/register');
    if (res.statusCode == 401 &&
        !isAuthEndpoint &&
        !isUpstreamAuthError(res.headers, res.body)) {
      if (await AuthService.instance.renewToken()) {
        res = await send();
      }
    }
    return res;
  }

  Future<dynamic> postDaemon(String endpoint, Map<String, dynamic> body) async {
    final encoded = jsonEncode(body);
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .post(Uri.parse('$daemonUrl$endpoint'), headers: _headers, body: encoded)
          .timeout(const Duration(seconds: 5)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'POST $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  Future<dynamic> putDaemon(String endpoint, Map<String, dynamic> body) async {
    final encoded = jsonEncode(body);
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .put(Uri.parse('$daemonUrl$endpoint'), headers: _headers, body: encoded)
          .timeout(const Duration(seconds: 5)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'PUT $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  Future<dynamic> patchDaemon(String endpoint, Map<String, dynamic> body) async {
    final encoded = jsonEncode(body);
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .patch(Uri.parse('$daemonUrl$endpoint'), headers: _headers, body: encoded)
          .timeout(const Duration(seconds: 5)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'PATCH $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  Future<dynamic> getDaemon(String endpoint) async {
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .get(Uri.parse('$daemonUrl$endpoint'), headers: _headers)
          .timeout(const Duration(seconds: 5)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'GET $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  Future<dynamic> deleteDaemon(String endpoint) async {
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .delete(Uri.parse('$daemonUrl$endpoint'), headers: _headers)
          .timeout(const Duration(seconds: 5)),
    );
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (res.body.isNotEmpty) {
        try {
          return jsonDecode(res.body);
        } catch (_) {}
      }
      return {'status': 'deleted'};
    }
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'Delete failed with status: ${res.statusCode}',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  @visibleForTesting
  static String extractErrorMessage(
    String fallback,
    String body, {
    int? statusCode,
    Map<String, String>? headers,
  }) {
    final trimmed = body.trim();
    if (trimmed.isNotEmpty && trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map && decoded['error'] != null) {
          final msg = decoded['error'].toString().trim();
          if (msg.isNotEmpty) return msg;
        }
      } catch (_) {}
    }
    final isLifeosAuthHeader = headers != null &&
        headers.entries.any(
          (e) =>
              e.key.toLowerCase() == 'x-lifeos-auth-error' &&
              e.value.trim().isNotEmpty,
        );
    if (statusCode == 401 &&
        (isLifeosAuthHeader ||
            trimmed.toLowerCase().contains('invalid token') ||
            trimmed.toLowerCase().contains('session revoked'))) {
      final detail = trimmed.isNotEmpty && trimmed.length <= 80 && !trimmed.startsWith('<')
          ? ' ($trimmed)'
          : '';
      return 'LifeOS session expired$detail. Please sign out and sign back in to LifeOS.';
    }
    if (trimmed.isNotEmpty && trimmed.length <= 160 && !trimmed.startsWith('<')) {
      return '$fallback: $trimmed';
    }
    return fallback;
  }

  // Slow daemon calls (NewPipe bridge spawn + extraction can take ~30s).
  Future<dynamic> postDaemonSlow(String endpoint, Map<String, dynamic> body) async {
    final encoded = jsonEncode(body);
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .post(Uri.parse('$daemonUrl$endpoint'), headers: _headers, body: encoded)
          .timeout(const Duration(seconds: 120)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'POST $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  Future<dynamic> getDaemonSlow(String endpoint) async {
    final res = await _sendWithAutoRefresh(
      endpoint,
      () => _http
          .get(Uri.parse('$daemonUrl$endpoint'), headers: _headers)
          .timeout(const Duration(seconds: 120)),
    );
    if (res.statusCode == 200) return jsonDecode(res.body);
    throw ApiHttpException(
      res.statusCode,
      extractErrorMessage(
        'GET $endpoint failed (${res.statusCode})',
        res.body,
        statusCode: res.statusCode,
        headers: res.headers,
      ),
    );
  }

  /// Sends one queued row. Returns the status code, or null when the daemon
  /// could not be reached at all.
  Future<int?> _sendRow(SyncQueueData row) async {
    try {
      final res = await _http
          .post(Uri.parse('$daemonUrl${row.targetTable}'), headers: _headers, body: row.newValue ?? '{}')
          .timeout(const Duration(seconds: 2));
      return res.statusCode;
    } catch (_) {
      return null;
    }
  }

  /// One replay pass, oldest first. Stops at the first row that must wait, so
  /// the order of the writes is kept.
  Future<void> _flushQueue() async {
    final outbox = _outbox;
    if (outbox == null) return;
    List<SyncQueueData> rows;
    try {
      rows = await outbox.pending();
    } catch (_) {
      return;
    }
    for (final row in rows) {
      var status = await _sendRow(row);
      // A refused token may just be stale: ask for a saved one and retry once.
      if (status == 401 && await AuthService.instance.renewToken()) {
        status = await _sendRow(row);
      }
      if (status == null) {
        // The daemon is down. Keep the row, the order, and try again in 15s.
        debugPrint('SyncOutbox: replay stopped at ${row.targetTable} (${row.id}): daemon unreachable. Will retry in 15s.');
        break;
      }
      if (status >= 200 && status < 300) {
        // The token works: allow dropping old rows again.
        outbox.setHoldDrops(false);
        await outbox.remove(row.id);
        continue;
      }
      if (status == 401) {
        // No usable token. Keep every row and pause the size limits, so no write
        // is lost before the next login. The hold flag says it once, not every 15s.
        if (!outbox.holdDrops) {
          outbox.setHoldDrops(true);
          debugPrint(
            'SyncOutbox: the daemon refused the login token (401) and no newer token is saved. '
            'Replay is paused with ${rows.length} write(s) kept safe and no writes dropped '
            'until the next login. The daemon has no token-refresh endpoint and its JWTs last '
            '30 days, so only a new login can fix it.',
          );
        }
        break;
      }
      if (_isPermanentFailure(status)) {
        // Drop this one row and go on, so one bad write cannot block the rest.
        await outbox.reject(row, status);
        continue;
      }
      // 5xx / 408 / 429: temporary. Stop here to keep the order.
      debugPrint('SyncOutbox: replay stopped at ${row.targetTable} (${row.id}): status $status. Will retry in 15s.');
      break;
    }
    await _refreshQueueLength();
  }
}
