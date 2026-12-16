import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jpay/services/jpay_auth_service.dart';

class _MemoryStore implements AuthSessionStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async => this.value = value;

  @override
  Future<void> clear() async => value = null;
}

http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json'},
);

int _futureExpiry() =>
    DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch;

void main() {
  test('sign-in stores the Cloudflare session token', () async {
    final store = _MemoryStore();
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: store,
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/auth/sign-in');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['email'], 'person@example.com');
        return _json({
          'token': 'a' * 64,
          'expires': _futureExpiry(),
          'id': 'user-1',
          'email': 'person@example.com',
        });
      }),
    );
    addTearDown(service.dispose);

    await service.signIn(
      email: 'person@example.com',
      password: 'long-enough-password',
    );

    expect(service.hasActiveSession, isTrue);
    expect(service.accessToken, 'a' * 64);
    expect(service.currentEmail, 'person@example.com');
    expect(store.value, contains('a' * 64));
  });

  test('sign-in surfaces the Worker error message', () async {
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: _MemoryStore(),
      httpClient: MockClient(
        (_) async => _json({'error': 'Email or password is incorrect'}, 401),
      ),
    );
    addTearDown(service.dispose);

    await expectLater(
      service.signIn(email: 'person@example.com', password: 'wrong-password'),
      throwsA(
        isA<JpayAuthException>().having(
          (e) => e.message,
          'message',
          'Email or password is incorrect',
        ),
      ),
    );
    expect(service.hasActiveSession, isFalse);
  });

  test('restoreSession validates the stored token', () async {
    final store = _MemoryStore()
      ..value = jsonEncode({
        'token': 'b' * 64,
        'email': 'person@example.com',
        'expires': _futureExpiry(),
      });
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: store,
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/auth/session');
        expect(request.headers['authorization'], 'Bearer ${'b' * 64}');
        return _json({'id': 'user-1', 'email': 'person@example.com'});
      }),
    );
    addTearDown(service.dispose);

    await service.restoreSession();
    expect(service.hasActiveSession, isTrue);
    expect(service.currentEmail, 'person@example.com');
  });

  test('restoreSession clears a rejected stored token', () async {
    final store = _MemoryStore()
      ..value = jsonEncode({
        'token': 'c' * 64,
        'email': 'person@example.com',
        'expires': _futureExpiry(),
      });
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: store,
      httpClient: MockClient(
        (_) async => _json({'error': 'Please sign in again'}, 401),
      ),
    );
    addTearDown(service.dispose);

    await service.restoreSession();
    expect(service.hasActiveSession, isFalse);
    expect(store.value, isNull);
  });

  test('set-password sends the setup code and signs in', () async {
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: _MemoryStore(),
      httpClient: MockClient((request) async {
        expect(request.url.path, '/v1/auth/set-password');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['code'], 'd' * 64);
        return _json({
          'token': 'e' * 64,
          'expires': _futureExpiry(),
          'id': 'user-1',
          'email': 'person@example.com',
        });
      }),
    );
    addTearDown(service.dispose);

    await service.setPassword(
      email: 'person@example.com',
      password: 'long-enough-password',
      code: 'D' * 64,
    );
    expect(service.hasActiveSession, isTrue);
  });

  test('sign-out calls the Worker and clears the stored session', () async {
    final store = _MemoryStore();
    var signOutCalled = false;
    final service = CloudflareJpayAuthService(
      Uri.parse('https://api.example.test'),
      store: store,
      httpClient: MockClient((request) async {
        if (request.url.path == '/v1/auth/sign-out') {
          signOutCalled = true;
          return _json({'signedOut': true});
        }
        return _json({
          'token': 'f' * 64,
          'expires': _futureExpiry(),
          'id': 'user-1',
          'email': 'person@example.com',
        });
      }),
    );
    addTearDown(service.dispose);

    await service.signIn(
      email: 'person@example.com',
      password: 'long-enough-password',
    );
    await service.signOut();

    expect(signOutCalled, isTrue);
    expect(service.hasActiveSession, isFalse);
    expect(store.value, isNull);
  });
}
