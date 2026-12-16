import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

enum JpayAuthEvent { sessionChanged, signedOut }

class JpayAuthState {
  final JpayAuthEvent event;
  final bool hasSession;

  const JpayAuthState({required this.event, required this.hasSession});
}

class JpayAuthException implements Exception {
  final int? status;
  final String message;

  const JpayAuthException(this.message, {this.status});

  @override
  String toString() => message;
}

/// Supplies the bearer token the D1 repository sends to the Worker.
abstract interface class JpayTokenProvider {
  String? get accessToken;

  /// Called when the Worker rejects the current token with a 401, so the
  /// session can be cleared and the user returned to the login screen.
  Future<void> onUnauthorized();
}

abstract interface class JpayAuthService implements JpayTokenProvider {
  Stream<JpayAuthState> get onAuthStateChange;

  bool get hasActiveSession;

  String? get currentEmail;

  /// Loads any stored session and validates it against the Worker.
  /// A stored session is only cleared on an explicit 401 or expiry;
  /// transport failures keep it so the app still opens offline.
  Future<void> restoreSession();

  Future<void> signIn({required String email, required String password});

  /// First-time password setup (or reset) using the one-time setup code
  /// issued for the account. Signs the user in on success.
  Future<void> setPassword({
    required String email,
    required String password,
    required String code,
  });

  Future<void> signOut();
}

/// Persists the Cloudflare session token between app launches.
abstract interface class AuthSessionStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class SecureAuthSessionStore implements AuthSessionStore {
  static const _key = 'jpay_cloudflare_session';
  final FlutterSecureStorage _storage;

  const SecureAuthSessionStore([this._storage = const FlutterSecureStorage()]);

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

class CloudflareJpayAuthService implements JpayAuthService {
  final Uri _origin;
  final http.Client _http;
  final bool _ownsClient;
  final AuthSessionStore _store;
  final _controller = StreamController<JpayAuthState>.broadcast();

  String? _token;
  String? _email;
  DateTime? _expires;

  CloudflareJpayAuthService(
    this._origin, {
    http.Client? httpClient,
    AuthSessionStore store = const SecureAuthSessionStore(),
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _store = store {
    if (_origin.scheme != 'https' ||
        _origin.host.isEmpty ||
        _origin.userInfo.isNotEmpty ||
        _origin.hasQuery ||
        _origin.hasFragment ||
        !['', '/'].contains(_origin.path)) {
      throw ArgumentError('JPAY_D1_API_URL must be an HTTPS origin.');
    }
  }

  @override
  Stream<JpayAuthState> get onAuthStateChange => _controller.stream;

  @override
  bool get hasActiveSession =>
      _token != null && (_expires == null || _expires!.isAfter(DateTime.now()));

  @override
  String? get accessToken => hasActiveSession ? _token : null;

  @override
  String? get currentEmail => hasActiveSession ? _email : null;

  @override
  Future<void> restoreSession() async {
    String? stored;
    try {
      stored = await _store.read();
    } catch (_) {
      return;
    }
    if (stored == null || stored.isEmpty) return;
    try {
      final decoded = jsonDecode(stored) as Map<String, dynamic>;
      _token = decoded['token'] as String?;
      _email = decoded['email'] as String?;
      final expires = decoded['expires'];
      _expires = expires is num
          ? DateTime.fromMillisecondsSinceEpoch(expires.toInt())
          : null;
    } catch (_) {
      await _clearSession(emit: false);
      return;
    }
    if (!hasActiveSession) {
      await _clearSession(emit: false);
      return;
    }
    try {
      final response = await _send('GET', 'auth/session', authorized: true);
      if (response.statusCode == 401) {
        await _clearSession(emit: false);
        return;
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final body = _decode(response);
        if (body['email'] is String) _email = body['email'] as String;
      }
    } catch (_) {
      // Offline or Worker unreachable: keep the stored session.
    }
  }

  @override
  Future<void> signIn({required String email, required String password}) =>
      _authenticate('auth/sign-in', {'email': email, 'password': password});

  @override
  Future<void> setPassword({
    required String email,
    required String password,
    required String code,
  }) => _authenticate('auth/set-password', {
    'email': email,
    'password': password,
    'code': code.trim().toLowerCase(),
  });

  Future<void> _authenticate(String path, Map<String, Object?> body) async {
    final response = await _send('POST', path, body: body);
    final decoded = _decode(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw JpayAuthException(
        decoded['error'] is String
            ? decoded['error'] as String
            : 'Sign-in failed. Please try again.',
        status: response.statusCode,
      );
    }
    final token = decoded['token'];
    if (token is! String || token.isEmpty) {
      throw const JpayAuthException('Sign-in failed. Please try again.');
    }
    _token = token;
    _email = decoded['email'] is String ? decoded['email'] as String : null;
    final expires = decoded['expires'];
    _expires = expires is num
        ? DateTime.fromMillisecondsSinceEpoch(expires.toInt())
        : null;
    try {
      await _store.write(
        jsonEncode({'token': _token, 'email': _email, 'expires': expires}),
      );
    } catch (_) {
      // Session still works for this launch even if persistence fails.
    }
    _controller.add(
      const JpayAuthState(
        event: JpayAuthEvent.sessionChanged,
        hasSession: true,
      ),
    );
  }

  @override
  Future<void> signOut() async {
    if (_token != null) {
      try {
        await _send('POST', 'auth/sign-out', authorized: true);
      } catch (_) {
        // Local sign-out still proceeds if the Worker is unreachable.
      }
    }
    await _clearSession();
  }

  @override
  Future<void> onUnauthorized() => _clearSession();

  Future<void> _clearSession({bool emit = true}) async {
    _token = null;
    _email = null;
    _expires = null;
    try {
      await _store.clear();
    } catch (_) {}
    if (emit) {
      _controller.add(
        const JpayAuthState(event: JpayAuthEvent.signedOut, hasSession: false),
      );
    }
  }

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool authorized = false,
  }) {
    final request = http.Request(method, _origin.replace(path: '/v1/$path'))
      ..followRedirects = false;
    if (authorized && _token != null) {
      request.headers['Authorization'] = 'Bearer $_token';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    return (() async {
      return http.Response.fromStream(await _http.send(request));
    })().timeout(const Duration(seconds: 15));
  }

  Map<String, dynamic> _decode(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      return decoded is Map<String, dynamic> ? decoded : const {};
    } on FormatException {
      return const {};
    }
  }

  void dispose() {
    _controller.close();
    if (_ownsClient) _http.close();
  }
}
