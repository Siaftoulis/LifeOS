import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'api_client.dart';
import 'database/preferences_service.dart';
import 'oauth_browser.dart';

class UserProfile {
  final String id;
  final String username;
  final String email;
  final String role;
  final String displayName;
  final String status;
  final String avatarAsset;
  final String frame;
  final String nameStyle;
  final bool mustChangePassword;

  UserProfile({
    required this.id,
    required this.username,
    this.email = '',
    required this.role,
    required this.displayName,
    required this.status,
    required this.avatarAsset,
    this.frame = 'none',
    this.nameStyle = 'default',
    this.mustChangePassword = false,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] ?? '',
      username: json['username'] ?? '',
      email: json['email'] ?? '',
      role: json['role'] ?? 'USER',
      displayName: json['display_name'] ?? '',
      status: json['status'] ?? '',
      avatarAsset: json['avatar_asset'] ?? '',
      frame: json['frame'] ?? 'none',
      nameStyle: json['name_style'] ?? 'default',
      mustChangePassword: json['must_change_password'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'username': username,
    'email': email,
    'role': role,
    'display_name': displayName,
    'status': status,
    'avatar_asset': avatarAsset,
    'frame': frame,
    'name_style': nameStyle,
    'must_change_password': mustChangePassword,
  };
}

class AuthService {
  static final AuthService _instance = AuthService._internal();
  static AuthService get instance => _instance;

  AuthService._internal();

  final ValueNotifier<UserProfile?> currentUser = ValueNotifier(null);
  String? _token;
  String? _refreshToken;

  static bool get isLocalhost {
    if (!kIsWeb) return false;
    final host = Uri.base.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '0.0.0.0' || host == '';
  }

  bool get isAuthenticated => currentUser.value != null;
  bool get isAdmin => currentUser.value?.role == 'ADMIN';
  String? get token => _token;

  Future<void> initSession() async {
    if (kIsWeb) {
      // Clear any legacy localStorage token and validate the HttpOnly session cookie.
      oauthReadToken();
      final ok = await validateSession(allowCookie: true);
      if (ok && ApiClient.hasInstance) {
        ApiClient.instance.onLoginSuccess();
      }
    } else {
      if (PreferencesService.rememberMe.value) {
        final token = PreferencesService.authToken.value;
        final refresh = PreferencesService.refreshToken.value;
        final userJson = PreferencesService.userProfileJson.value;
        if ((token.isNotEmpty || refresh.isNotEmpty) && userJson.isNotEmpty) {
          _refreshToken = refresh.isNotEmpty ? refresh : null;
          if (token.isNotEmpty) {
            restoreSession(token, userJson);
          } else if (ApiClient.hasInstance) {
            final refreshed = await renewToken();
            if (refreshed) {
              try {
                currentUser.value ??= UserProfile.fromJson(jsonDecode(userJson));
              } catch (_) {}
              ApiClient.instance.onLoginSuccess();
            }
          }
        }
      }
    }
  }

  /// Fetches minimal public profiles (id, username, display_name, avatar_asset)
  /// with no hardcoded personal emails or fallback admin accounts.
  Future<List<UserProfile>> getPublicProfiles() async {
    try {
      final res = await ApiClient.instance.getDaemon('/api/v1/auth/profiles');
      if (res is List) {
        return res
            .map((item) => UserProfile.fromJson(item as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      debugPrint('Error fetching public profiles: $e');
    }
    return [];
  }

  /// Authenticates strictly against the daemon. Network errors never grant
  /// offline access or fabricate a session/role.
  Future<bool> login(String username, String password, {bool rememberMe = false}) async {
    try {
      final res = await ApiClient.instance.postDaemon('/api/v1/auth/login', {
        'username': username,
        'password': password,
        'remember_me': rememberMe,
      });

      if (res['authenticated'] == true) {
        _token = res['token'] as String?;
        _refreshToken = res['refresh_token'] as String?;
        if (res['user'] != null) {
          currentUser.value = UserProfile.fromJson(Map<String, dynamic>.from(res['user']));
        }
        if (ApiClient.hasInstance) {
          ApiClient.instance.onLoginSuccess();
        }
        if (!kIsWeb && rememberMe) {
          await PreferencesService.setRememberMe(true);
          await PreferencesService.setTokens(
            access: _token ?? '',
            refresh: _refreshToken ?? '',
          );
          await PreferencesService.setUserProfileJson(
            currentUser.value != null ? jsonEncode(currentUser.value!.toJson()) : '',
          );
        } else {
          await PreferencesService.setRememberMe(false);
          await PreferencesService.setTokens(access: '', refresh: '');
          await PreferencesService.setUserProfileJson('');
        }
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('Login error: $e');
      throw Exception('Server unreachable or login failed');
    }
  }

  Future<bool> validateSession({bool allowCookie = false}) async {
    if (!allowCookie && (_token == null || _token!.isEmpty)) return false;
    if (!ApiClient.hasInstance) {
      // Keep an already-restored remembered session if called before ApiClient bootstrap.
      return !allowCookie && currentUser.value != null && (_token?.isNotEmpty ?? false);
    }
    try {
      final res = await ApiClient.instance.getDaemon('/api/v1/auth/me');
      if (res['authenticated'] == true && res['user'] != null) {
        currentUser.value = UserProfile.fromJson(Map<String, dynamic>.from(res['user']));
        return true;
      }
      return false;
    } catch (e) {
      if (e is ApiHttpException && e.statusCode == 401) {
        debugPrint('Session validation rejected (401): ${e.message}');
        return false;
      }
      debugPrint('Session validation network check failed: $e');
      // Keep an already-authenticated remembered session offline for cached read-only data;
      // never create a new session on network error.
      if (!allowCookie && currentUser.value != null && (_token?.isNotEmpty ?? false)) {
        return true;
      }
    }
    return false;
  }

  // OAuth (web): daemon sets HttpOnly cookies and redirects back to /.
  void startOAuth(String provider) {
    oauthStart(provider, ApiClient.instance.daemonUrl);
  }

  Future<bool> tryOAuthToken() async {
    oauthReadToken();
    final ok = await validateSession(allowCookie: true);
    if (ok && ApiClient.hasInstance) {
      ApiClient.instance.onLoginSuccess();
    } else if (!ok) {
      _token = null;
    }
    return ok;
  }

  /// Rotates the short-lived access token using the HttpOnly refresh cookie (web)
  /// or persisted refresh token (native). Deduplicates concurrent refreshes so
  /// parallel 401s never invalidate a single-use rotated refresh token.
  Future<bool>? _refreshInFlight;

  Future<bool> renewToken() {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final future = _performRenewToken().whenComplete(() {
      _refreshInFlight = null;
    });
    _refreshInFlight = future;
    return future;
  }

  Future<bool> _performRenewToken() async {
    try {
      final body = <String, dynamic>{};
      if (!kIsWeb) {
        final rt = _refreshToken ?? PreferencesService.refreshToken.value;
        if (rt.isEmpty) return false;
        body['refresh_token'] = rt;
      }
      final res = await ApiClient.instance.postDaemon('/api/v1/auth/refresh', body);
      if (res is Map && res['authenticated'] == true) {
        final newAccess = res['token']?.toString() ?? '';
        final newRefresh = res['refresh_token']?.toString() ?? '';
        if (newAccess.isNotEmpty) {
          _token = newAccess;
          PreferencesService.authToken.value = newAccess;
        }
        if (newRefresh.isNotEmpty) {
          _refreshToken = newRefresh;
          PreferencesService.refreshToken.value = newRefresh;
        }
        if (!kIsWeb && PreferencesService.rememberMe.value) {
          await PreferencesService.setTokens(
            access: _token ?? '',
            refresh: _refreshToken ?? '',
          );
        }
        if (res['user'] is Map) {
          currentUser.value = UserProfile.fromJson(Map<String, dynamic>.from(res['user']));
        }
        return true;
      }
    } catch (e) {
      debugPrint('Token refresh failed: $e');
    }
    return false;
  }

  void restoreSession(String token, String userJson) {
    if (token.isEmpty) return;
    _token = token;
    if (ApiClient.hasInstance) {
      ApiClient.instance.onLoginSuccess();
    }
    if (userJson.isNotEmpty) {
      try {
        currentUser.value = UserProfile.fromJson(jsonDecode(userJson));
        validateSession();
      } catch (e) {
        debugPrint('Error restoring user session: $e');
      }
    }
  }

  Future<void> logout() async {
    try {
      final body = <String, dynamic>{};
      if (!kIsWeb && (_refreshToken?.isNotEmpty ?? false)) {
        body['refresh_token'] = _refreshToken;
      }
      await ApiClient.instance.postDaemon('/api/v1/auth/logout', body);
    } catch (_) {}

    _token = null;
    _refreshToken = null;
    currentUser.value = null;
    oauthClearToken();
    await PreferencesService.setRememberMe(false);
    await PreferencesService.setTokens(access: '', refresh: '');
    await PreferencesService.setUserProfileJson('');
  }

  Future<bool> updateProfile({
    String? newUsername,
    required String displayName,
    required String status,
    required String avatarAsset,
    String frame = 'none',
    String nameStyle = 'default',
  }) async {
    if (currentUser.value == null) return false;

    try {
      final res = await ApiClient.instance.putDaemon('/api/v1/auth/profile', {
        'new_username': newUsername ?? currentUser.value!.username,
        'display_name': displayName,
        'status': status,
        'avatar_asset': avatarAsset,
        'frame': frame,
        'name_style': nameStyle,
      });

      if (res['success'] == true) {
        if (res['token'] != null && (res['token'] as String).isNotEmpty) {
          _token = res['token'];
          if (!kIsWeb && PreferencesService.rememberMe.value) {
            await PreferencesService.setAuthToken(_token!);
          }
        }

        if (res['user'] != null) {
          currentUser.value = UserProfile.fromJson(Map<String, dynamic>.from(res['user']));
        } else {
          currentUser.value = UserProfile(
            id: currentUser.value!.id,
            username: newUsername ?? currentUser.value!.username,
            email: currentUser.value!.email,
            role: currentUser.value!.role,
            displayName: displayName,
            status: status,
            avatarAsset: avatarAsset,
            frame: frame,
            nameStyle: nameStyle,
          );
        }

        if (!kIsWeb && PreferencesService.rememberMe.value) {
          await PreferencesService.setUserProfileJson(jsonEncode(currentUser.value!.toJson()));
        }
        return true;
      }
    } catch (e) {
      debugPrint('Profile update error: $e');
      rethrow;
    }
    return false;
  }

  Future<void> sendHeartbeat() async {
    if (!isAuthenticated) return;
    try {
      await ApiClient.instance.postDaemon('/api/v1/auth/heartbeat', {});
    } catch (_) {}
  }
}
