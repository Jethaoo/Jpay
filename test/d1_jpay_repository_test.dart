import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/d1_jpay_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'refreshes credentials and reuses the exact draft after a lost reply',
    () async {
      final auth = await _auth();
      addTearDown(auth.dispose);
      final payloads = <String>[];
      final tokens = <String?>[];
      final repository = D1JpayRepository(
        auth,
        Uri.parse('https://staging.example.test'),
        httpClient: MockClient((request) async {
          tokens.add(request.headers['authorization']);
          if (request.url.path == '/v1/profile') {
            if (request.headers['authorization'] == 'Bearer initial') {
              return _json({'error': 'Invalid session'}, 401);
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
      expect((await repository.getProfile()).displayName, 'Staging');
      expect(tokens.take(2), ['Bearer initial', 'Bearer refreshed']);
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

  test('shares a group stream and refreshes after a write or resume', () async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final auth = await _auth();
    addTearDown(auth.dispose);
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
}

http.Response _json(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json'},
);

Future<SupabaseClient> _auth() async {
  final client = SupabaseClient(
    'https://auth.example.test',
    'publishable-test',
    httpClient: MockClient((request) async {
      final refresh =
          request.url.queryParameters['grant_type'] == 'refresh_token';
      return _json({
        'access_token': refresh ? 'refreshed' : 'initial',
        'refresh_token': 'fixture',
        'token_type': 'bearer',
        'expires_in': 3600,
        'user': {
          'id': 'user',
          'aud': 'authenticated',
          'created_at': '2026-12-04T00:00:00Z',
        },
      });
    }),
  );
  await client.auth.signInWithPassword(
    email: 'fixture@example.test',
    password: 'fixture',
  );
  return client;
}
