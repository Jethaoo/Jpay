import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/d1_jpay_repository.dart';
import 'package:jpay/services/jpay_auth_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'clears the session on 401 and reuses the exact draft after a lost reply',
    () async {
      final auth = _FakeTokenProvider();
      final payloads = <String>[];
      final tokens = <String?>[];
      final repository = D1JpayRepository(
        auth,
        Uri.parse('https://staging.example.test'),
        httpClient: MockClient((request) async {
          tokens.add(request.headers['authorization']);
          if (request.url.path == '/v1/profile') {
            if (request.headers['authorization'] == 'Bearer initial-token') {
              return _json({'error': 'Please sign in again'}, 401);
            }
            return _json({'id': 'user', 'display_name': 'Staging'});
          }
          expect(request.method, 'POST');
          expect(request.url.path, '/v1/groups/group/expenses/expense');
          payloads.add(request.body);
          if (payloads.length == 1) {
            throw http.ClientException('Response connection dropped');
          }
          return _json({'id': 'expense', 'revision': 1}, 201);
        }),
      );
      addTearDown(repository.dispose);
      await expectLater(
        repository.getProfile(),
        throwsA(isA<JpayApiException>()),
      );
      expect(auth.unauthorizedCalls, 1);
      expect(auth.accessToken, isNull);
      auth.token = 'valid-token';
      expect((await repository.getProfile()).displayName, 'Staging');
      expect(tokens.take(2), ['Bearer initial-token', 'Bearer valid-token']);
      expect(
        await repository.createExpense(
          'group',
          const ExpenseDraft(
            id: 'expense',
            title: 'Receipt',
            shares: [
              ExpenseShareDraft(friendName: 'Friend', baseAmount: 12.25),
            ],
          ),
        ),
        'expense',
      );
      expect(payloads, hasLength(2));
      expect(payloads.first, payloads.last);
      final encoded = jsonDecode(payloads.first) as Map<String, dynamic>;
      expect(encoded['requestId'], isA<String>());
      expect(encoded['shares'].single['baseAmount'], '12.25');
    },
  );

  test('an expired session signs out instead of failing every call', () async {
    final auth = _FakeTokenProvider(token: null);
    var requests = 0;
    final repository = D1JpayRepository(
      auth,
      Uri.parse('https://staging.example.test'),
      httpClient: MockClient((request) async {
        requests++;
        return _json({'id': 'user', 'display_name': 'Staging'});
      }),
    );
    addTearDown(repository.dispose);
    await expectLater(
      repository.getProfile(),
      throwsA(isA<JpayApiException>()),
    );
    expect(auth.unauthorizedCalls, 1);
    expect(requests, 0);
  });

  test('shares a group stream and refreshes after a write or resume', () async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final auth = _FakeTokenProvider(token: 'valid-token');
    var name = 'Before';
    var reads = 0;
    final repository = D1JpayRepository(
      auth,
      Uri.parse('https://staging.example.test'),
      pollInterval: const Duration(days: 1),
      httpClient: MockClient((request) async {
        if (request.method == 'PATCH') {
          name = 'After write';
          return _json({'updated': true});
        }
        reads++;
        expect(request.url.path, '/v1/groups');
        return _json([
          {'id': 'group', 'name': name, 'created_at': '2026-12-04T00:00:00Z'},
        ]);
      }),
    );
    addTearDown(repository.dispose);
    final groups = repository.watchGroups();
    expect(identical(groups, repository.watchGroups()), true);
    final received = StreamIterator(groups);
    addTearDown(received.cancel);
    expect(await received.moveNext().timeout(const Duration(seconds: 2)), true);
    expect(received.current.single.name, 'Before');
    await repository.renameGroup('group', 'After write');
    expect(await received.moveNext().timeout(const Duration(seconds: 2)), true);
    expect(received.current.single.name, 'After write');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    name = 'Changed from another device';
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await received.moveNext().timeout(const Duration(seconds: 2)), true);
    expect(received.current.single.name, 'Changed from another device');
    expect(reads, 3);
  });

  test('a read right after a write gets fresh data, not the cache', () async {
    final auth = _FakeTokenProvider(token: 'valid-token');
    var paid = false;
    final repository = D1JpayRepository(
      auth,
      Uri.parse('https://staging.example.test'),
      pollInterval: const Duration(days: 1),
      httpClient: MockClient((request) async {
        if (request.method == 'POST') {
          paid = true;
          return _json({'applied': true});
        }
        return _json([
          {
            'id': 'share',
            'expense_id': 'expense',
            'friend_id': 'friend',
            'friend_name': 'Ahmad',
            'description': '',
            'base_amount': 10,
            'tax_amount': 0,
            'service_amount': 0,
            'amount': 10,
            'paid': paid,
            'paid_at': paid ? '2026-12-18T00:00:00Z' : null,
          },
        ]);
      }),
    );
    addTearDown(repository.dispose);
    // A screen reads the shares and leaves; the list stays cached for 5 s.
    final before = await repository.watchExpenseShares('expense').first;
    expect(before.single.paid, false);

    await repository.markExpenseSharePaid('share');

    final after = await repository
        .watchExpenseShares('expense')
        .first
        .timeout(const Duration(seconds: 2));
    expect(after.single.paid, true);
  });
}

http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json'},
);

class _FakeTokenProvider implements JpayTokenProvider {
  String? token;
  int unauthorizedCalls = 0;

  _FakeTokenProvider({this.token = 'initial-token'});

  @override
  String? get accessToken => token;

  @override
  Future<void> onUnauthorized() async {
    unauthorizedCalls++;
    token = null;
  }
}
