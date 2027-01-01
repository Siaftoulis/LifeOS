import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart' as win;

import '../../../theme/app_skin_manager.dart';
import '../../../theme/life_tokens.dart';
import 'google_login_webview.dart';

const MethodChannel _androidCookieChannel =
    MethodChannel('com.lifeos.app/cookies');
const String _webView2DownloadUrl =
    'https://go.microsoft.com/fwlink/p/?LinkId=2124703';

bool get isGoogleLoginWebViewSupported =>
    Platform.isAndroid || Platform.isWindows;

String get googleLoginWebViewEngineLabel {
  if (Platform.isAndroid) return 'Android System WebView';
  if (Platform.isWindows) return 'Microsoft Edge WebView2';
  return 'Unsupported Platform';
}

Future<GoogleLoginResult?> showGoogleLoginWebView(BuildContext context) {
  final bgColor = context.skin.bg0;
  return Navigator.of(context).push<GoogleLoginResult>(
    MaterialPageRoute<GoogleLoginResult>(
      fullscreenDialog: true,
      builder: (_) {
        if (Platform.isAndroid) {
          return _AndroidGoogleLoginScreen(backgroundColor: bgColor);
        }
        if (Platform.isWindows) {
          return _WindowsGoogleLoginScreen(backgroundColor: bgColor);
        }
        return const _UnsupportedGoogleLoginScreen();
      },
    ),
  );
}

class _UnsupportedGoogleLoginScreen extends StatelessWidget {
  const _UnsupportedGoogleLoginScreen();

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return Scaffold(
      backgroundColor: skin.bg0,
      appBar: AppBar(
        backgroundColor: skin.bg0,
        foregroundColor: skin.fg,
        title: const Text('Sign in with Google'),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(LifeTokens.s24),
          child: Text(
            'Embedded Google Sign-In is currently supported on Android and Windows. '
            'Please use the manual Cookie header / headers_auth.json option instead.',
            textAlign: TextAlign.center,
            style: TextStyle(color: skin.textMuted, fontSize: 14),
          ),
        ),
      ),
    );
  }
}

class _AndroidGoogleLoginScreen extends StatefulWidget {
  const _AndroidGoogleLoginScreen({required this.backgroundColor});

  final Color backgroundColor;

  @override
  State<_AndroidGoogleLoginScreen> createState() =>
      _AndroidGoogleLoginScreenState();
}

class _AndroidGoogleLoginScreenState extends State<_AndroidGoogleLoginScreen> {
  late final WebViewController _controller;
  late final AndroidWebViewCookieManager _cookieManager;

  int _progress = 0;
  bool _capturing = false;
  bool _completed = false;
  String _currentUrl = GoogleLoginCookieHelper.signInUrl;
  String _authUser = '0';
  String? _statusHint;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _cookieManager = AndroidWebViewCookieManager(
      const PlatformWebViewCookieManagerCreationParams(),
    );

    final params = AndroidWebViewControllerCreationParams();
    final controller = WebViewController.fromPlatformCreationParams(params);
    _controller = controller;

    unawaited(_initController(controller));
  }

  Future<void> _initController(WebViewController controller) async {
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(widget.backgroundColor);

    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      await _cookieManager.setAcceptThirdPartyCookies(platform, true);
      await platform.setMediaPlaybackRequiresUserGesture(true);
      final rawUa = await platform.getUserAgent();
      await platform.setUserAgent(
        GoogleLoginCookieHelper.sanitizeAndroidUserAgent(rawUa),
      );
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
        onNavigationRequest: (request) {
          final uri = Uri.tryParse(request.url);
          if (uri == null) return NavigationDecision.prevent;
          final scheme = uri.scheme.toLowerCase();
          if (scheme == 'http' || scheme == 'https' || scheme == 'about') {
            return NavigationDecision.navigate;
          }
          return NavigationDecision.prevent;
        },
        onUrlChange: (change) {
          final url = change.url;
          if (url == null || url.isEmpty) return;
          _onUrlUpdated(url);
        },
        onPageFinished: (url) {
          _onUrlUpdated(url);
          if (GoogleLoginCookieHelper.isYouTubeHost(url)) {
            unawaited(_tryCapture(manual: false));
          }
        },
        onWebResourceError: (error) {
          if (!mounted || !(error.isForMainFrame ?? false)) return;
          setState(() {
            _statusHint = 'Page load error: ${error.description}';
          });
        },
      ),
    );

    await controller.loadRequest(Uri.parse(GoogleLoginCookieHelper.signInUrl));
  }

  void _onUrlUpdated(String url) {
    _currentUrl = url;
    final detected = GoogleLoginCookieHelper.extractAuthUserFromUrl(url);
    if (detected != '0' || _authUser == '0') {
      _authUser = detected;
    }
    if (mounted) {
      setState(() {
        if (GoogleLoginCookieHelper.isYouTubeHost(url)) {
          _statusHint = 'Checking Google session cookies...';
        } else {
          _statusHint = null;
        }
      });
    }
  }

  Future<Map<String, String>> _collectCookies() async {
    try {
      await _androidCookieChannel.invokeMethod<void>('flush');
    } catch (_) {
      // Ignore if running without native activity bridge (e.g. unit test).
    }

    final collected = <GoogleCookieEntry>[];
    for (final origin in GoogleLoginCookieHelper.cookieOrigins) {
      try {
        final rawHeader = await _androidCookieChannel.invokeMethod<String>(
          'getCookieHeader',
          {'url': origin},
        );
        if (rawHeader != null && rawHeader.isNotEmpty) {
          collected.addAll(
            GoogleLoginCookieHelper.parseCookieHeader(
              rawHeader,
              domain: Uri.parse(origin).host,
            ),
          );
          continue;
        }
      } on MissingPluginException {
        // Fallback below uses plugin API when custom channel isn't registered.
      } catch (_) {}

      try {
        final list = await _cookieManager.getCookies(Uri.parse(origin));
        for (final c in list) {
          collected.add(
            GoogleCookieEntry(
              name: c.name,
              value: c.value,
              domain: c.domain,
            ),
          );
        }
      } catch (_) {}
    }

    return GoogleLoginCookieHelper.mergeCookies(collected);
  }

  Future<void> _tryCapture({required bool manual}) async {
    if (_completed || _capturing) return;
    _capturing = true;
    try {
      final merged = await _collectCookies();
      if (_completed || !mounted) return;

      if (GoogleLoginCookieHelper.hasAuthCookies(merged)) {
        _completed = true;
        _retryTimer?.cancel();
        final header = GoogleLoginCookieHelper.buildCookieHeader(merged);
        Navigator.of(context).pop(
          GoogleLoginResult(cookies: header, authUser: _authUser),
        );
        return;
      }

      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Google session cookies are not ready yet. Finish signing in '
              'until YouTube loads, then tap Done.',
            ),
          ),
        );
      } else if (GoogleLoginCookieHelper.isYouTubeHost(_currentUrl)) {
        _retryTimer?.cancel();
        _retryTimer = Timer(const Duration(milliseconds: 700), () {
          if (mounted && !_completed) {
            unawaited(_tryCapture(manual: false));
          }
        });
      }
    } finally {
      _capturing = false;
    }
  }

  Future<void> _clearCookiesAndReload() async {
    _retryTimer?.cancel();
    try {
      await _androidCookieChannel.invokeMethod<void>('clearAll');
    } catch (_) {
      await _cookieManager.clearCookies();
    }
    if (!mounted) return;
    setState(() {
      _authUser = '0';
      _statusHint = 'Cleared cookies. Sign in again.';
    });
    await _controller.loadRequest(Uri.parse(GoogleLoginCookieHelper.signInUrl));
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return Scaffold(
      backgroundColor: skin.bg0,
      appBar: AppBar(
        backgroundColor: skin.bg0,
        foregroundColor: skin.fg,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Sign in with Google',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            Text(
              _statusHint ?? 'Auto-captures session after login',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: skin.textMuted),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Clear cookies',
            icon: const Icon(Icons.delete_sweep_rounded),
            onPressed: _clearCookiesAndReload,
          ),
          IconButton(
            tooltip: 'Reload',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _controller.reload(),
          ),
          TextButton(
            onPressed: () => unawaited(_tryCapture(manual: true)),
            child: Text(
              'Done',
              style: TextStyle(
                color: skin.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
        bottom: _progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  value: _progress <= 0 ? null : _progress / 100.0,
                  minHeight: 2,
                  color: skin.accent,
                  backgroundColor: skin.fg.withValues(alpha: 0.08),
                ),
              )
            : null,
      ),
      body: SafeArea(
        top: false,
        child: WebViewWidget(controller: _controller),
      ),
    );
  }
}

class _WindowsGoogleLoginScreen extends StatefulWidget {
  const _WindowsGoogleLoginScreen({required this.backgroundColor});

  final Color backgroundColor;

  @override
  State<_WindowsGoogleLoginScreen> createState() =>
      _WindowsGoogleLoginScreenState();
}

class _WindowsGoogleLoginScreenState extends State<_WindowsGoogleLoginScreen> {
  win.WebviewController? _controller;
  StreamSubscription<String>? _urlSub;
  StreamSubscription<win.LoadingState>? _loadingSub;
  StreamSubscription<win.WebErrorStatus>? _errorSub;
  Timer? _retryTimer;

  bool _initializing = true;
  bool _runtimeMissing = false;
  bool _isLoading = true;
  bool _capturing = false;
  bool _completed = false;
  String? _errorMessage;
  String _currentUrl = GoogleLoginCookieHelper.signInUrl;
  String _authUser = '0';
  String? _statusHint;

  @override
  void initState() {
    super.initState();
    unawaited(_initWebView2());
  }

  Future<void> _initWebView2() async {
    try {
      final version = await win.WebviewController.getWebViewVersion();
      if (!mounted) return;
      if (version == null || version.trim().isEmpty) {
        setState(() {
          _initializing = false;
          _runtimeMissing = true;
        });
        return;
      }

      final controller = win.WebviewController();
      _controller = controller;
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }

      await controller.setBackgroundColor(widget.backgroundColor);
      await controller.setPopupWindowPolicy(
        win.WebviewPopupWindowPolicy.sameWindow,
      );

      _urlSub = controller.url.listen(_onUrlUpdated);
      _loadingSub = controller.loadingState.listen((state) {
        if (!mounted) return;
        setState(() {
          _isLoading = state == win.LoadingState.loading;
        });
        if (state == win.LoadingState.navigationCompleted &&
            GoogleLoginCookieHelper.isYouTubeHost(_currentUrl)) {
          unawaited(_tryCapture(manual: false));
        }
      });
      _errorSub = controller.onLoadError.listen((status) {
        if (!mounted || status == win.WebErrorStatus.operationCanceled) return;
        setState(() {
          _statusHint = 'Navigation error: ${status.name}';
        });
      });

      setState(() => _initializing = false);
      await controller.loadUrl(GoogleLoginCookieHelper.signInUrl);
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _runtimeMissing = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage = 'Could not start WebView2: $e';
      });
    }
  }

  void _onUrlUpdated(String url) {
    if (url.isEmpty) return;
    _currentUrl = url;
    final detected = GoogleLoginCookieHelper.extractAuthUserFromUrl(url);
    if (detected != '0' || _authUser == '0') {
      _authUser = detected;
    }
    if (mounted) {
      setState(() {
        if (GoogleLoginCookieHelper.isYouTubeHost(url)) {
          _statusHint = 'Checking Google session cookies...';
        } else {
          _statusHint = null;
        }
      });
    }
    if (GoogleLoginCookieHelper.isYouTubeHost(url)) {
      unawaited(_tryCapture(manual: false));
    }
  }

  Future<Map<String, String>> _collectCookies() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const {};
    }
    final collected = <GoogleCookieEntry>[];
    for (final origin in GoogleLoginCookieHelper.cookieOrigins) {
      try {
        final cookies = await controller.getCookies(origin);
        for (final c in cookies) {
          collected.add(
            GoogleCookieEntry(
              name: c.name,
              value: c.value,
              domain: c.domain.isNotEmpty ? c.domain : Uri.parse(origin).host,
            ),
          );
        }
      } catch (_) {}
    }
    return GoogleLoginCookieHelper.mergeCookies(collected);
  }

  Future<void> _tryCapture({required bool manual}) async {
    if (_completed || _capturing) return;
    _capturing = true;
    try {
      final merged = await _collectCookies();
      if (_completed || !mounted) return;

      if (GoogleLoginCookieHelper.hasAuthCookies(merged)) {
        _completed = true;
        _retryTimer?.cancel();
        final header = GoogleLoginCookieHelper.buildCookieHeader(merged);
        Navigator.of(context).pop(
          GoogleLoginResult(cookies: header, authUser: _authUser),
        );
        return;
      }

      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Google session cookies are not ready yet. Finish signing in '
              'until YouTube loads, then click Done.',
            ),
          ),
        );
      } else if (GoogleLoginCookieHelper.isYouTubeHost(_currentUrl)) {
        _retryTimer?.cancel();
        _retryTimer = Timer(const Duration(milliseconds: 700), () {
          if (mounted && !_completed) {
            unawaited(_tryCapture(manual: false));
          }
        });
      }
    } finally {
      _capturing = false;
    }
  }

  Future<void> _clearCookiesAndReload() async {
    _retryTimer?.cancel();
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      await controller.clearCookies();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _authUser = '0';
      _statusHint = 'Cleared cookies. Sign in again.';
    });
    await controller.loadUrl(GoogleLoginCookieHelper.signInUrl);
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    unawaited(_urlSub?.cancel());
    unawaited(_loadingSub?.cancel());
    unawaited(_errorSub?.cancel());
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      unawaited(controller.dispose());
    }
    unawaited(win.WebviewController.releaseFocus());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final onAccent = LifeTokens.contrastOn(skin.accent);
    final controller = _controller;

    return Scaffold(
      backgroundColor: skin.bg0,
      appBar: AppBar(
        backgroundColor: skin.bg0,
        foregroundColor: skin.fg,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Sign in with Google',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            Text(
              _runtimeMissing
                  ? 'WebView2 Runtime required'
                  : (_statusHint ?? 'Edge WebView2 · auto-captures session'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: skin.textMuted),
            ),
          ],
        ),
        actions: _runtimeMissing || _errorMessage != null
            ? null
            : [
                IconButton(
                  tooltip: 'Clear cookies',
                  icon: const Icon(Icons.delete_sweep_rounded),
                  onPressed: _clearCookiesAndReload,
                ),
                IconButton(
                  tooltip: 'Reload',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () {
                    final c = _controller;
                    if (c != null && c.value.isInitialized) {
                      unawaited(c.reload());
                    }
                  },
                ),
                TextButton(
                  onPressed: () => unawaited(_tryCapture(manual: true)),
                  child: Text(
                    'Done',
                    style: TextStyle(
                      color: skin.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
        bottom: !_initializing && !_runtimeMissing && _errorMessage == null && _isLoading
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  color: skin.accent,
                  backgroundColor: skin.fg.withValues(alpha: 0.08),
                ),
              )
            : null,
      ),
      body: _initializing
          ? Center(child: CircularProgressIndicator(color: skin.accent))
          : _runtimeMissing
              ? Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Padding(
                      padding: const EdgeInsets.all(LifeTokens.s24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.web_asset_off_rounded,
                            size: 48,
                            color: skin.orange,
                          ),
                          const SizedBox(height: LifeTokens.s16),
                          Text(
                            'Microsoft Edge WebView2 Runtime is missing',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: LifeTokens.s8),
                          Text(
                            'Install the free WebView2 Runtime to sign in directly '
                            'inside LifeOS, or go back and paste your Cookie header manually.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: 13.5,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: LifeTokens.s20),
                          Wrap(
                            spacing: 12,
                            runSpacing: 10,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: () => launchUrl(
                                  Uri.parse(_webView2DownloadUrl),
                                  mode: LaunchMode.externalApplication,
                                ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: skin.accent,
                                  foregroundColor: onAccent,
                                ),
                                icon: const Icon(Icons.download_rounded, size: 18),
                                label: const Text('Install WebView2'),
                              ),
                              OutlinedButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('Use Manual Paste'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : _errorMessage != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(LifeTokens.s24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline_rounded, size: 44, color: skin.red),
                            const SizedBox(height: LifeTokens.s12),
                            Text(
                              _errorMessage!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: skin.fg, fontSize: 13.5),
                            ),
                            const SizedBox(height: LifeTokens.s16),
                            OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: const Text('Back to Manual Paste'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : controller != null && controller.value.isInitialized
                      ? win.Webview(
                          controller,
                          permissionRequested: (url, kind, isUserInitiated) =>
                              win.WebviewPermissionDecision.deny,
                        )
                      : Center(
                          child: CircularProgressIndicator(color: skin.accent),
                        ),
    );
  }
}
