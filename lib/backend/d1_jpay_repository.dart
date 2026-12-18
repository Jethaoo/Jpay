import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'backend_models.dart';
import 'date_serialization.dart';
import '../services/jpay_auth_service.dart';
import 'jpay_repository.dart';

class JpayApiException implements Exception {
  final int status;
  final String message;

  const JpayApiException(this.status, this.message);

  @override
  String toString() => message;
}

class D1JpayRepository
    implements JpayRepository, GroupScopedExpenseShares, CachedRepository {
  final JpayTokenProvider _auth;
  final Uri _origin;
  final http.Client _http;
  final bool _ownsClient;
  final Duration _pollInterval;
  final _queries = <String, _LiveQuery<dynamic>>{};
  late final AppLifecycleListener _lifecycle;
  Timer? _poll;
  bool _foreground = true;
  static const _uuid = Uuid();

  D1JpayRepository(
    this._auth,
    this._origin, {
    http.Client? httpClient,
    Duration pollInterval = const Duration(seconds: 30),
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _pollInterval = pollInterval {
    if (_origin.scheme != 'https' ||
        _origin.host.isEmpty ||
        _origin.userInfo.isNotEmpty ||
        _origin.hasQuery ||
        _origin.hasFragment ||
        !['', '/'].contains(_origin.path)) {
      throw ArgumentError('JPAY_D1_API_URL must be an HTTPS origin.');
    }
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChange);
  }

  void _onLifecycleChange(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _schedulePoll();
    if (_foreground) _refreshQueries();
  }

  void _schedulePoll() {
    final active = _queries.values.any((query) => query.active);
    if (_foreground && active) {
      _poll ??= Timer.periodic(_pollInterval, (_) => _refreshQueries());
    } else {
      _poll?.cancel();
      _poll = null;
    }
  }

  void _refreshQueries() {
    for (final query in _queries.values.toList()) {
      query.refresh();
    }
  }

  @override
  void invalidateCache() => _invalidateQueries();

  /// After this phone saves something, every cached list may be out of
  /// date: new readers wait for a fresh load instead of the cached copy.
  void _invalidateQueries() {
    for (final query in _queries.values.toList()) {
      query.invalidate();
    }
  }

  void dispose() {
    _lifecycle.dispose();
    _poll?.cancel();
    for (final query in _queries.values.toList()) {
      query.close();
    }
    _queries.clear();
    if (_ownsClient) _http.close();
  }

  Stream<List<T>> _watch<T>(
    String path,
    T Function(Map<String, dynamic>) decode,
  ) {
    final existing = _queries[path];
    if (existing != null) return (existing as _LiveQuery<T>).stream;
    late final _LiveQuery<T> query;
    query = _LiveQuery(
      () async => _list(await _request('GET', path), decode),
      onActivity: _schedulePoll,
      onIdle: () {
        if (identical(_queries[path], query)) _queries.remove(path);
        _schedulePoll();
      },
    );
    _queries[path] = query;
    return query.stream;
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
    Uint8List? bytes,
    String? mime,
    bool retryTransport = false,
  }) async {
    Future<http.Response> send(String token) async {
      final request = http.Request(method, _origin.replace(path: '/v1/$path'))
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer $token';
      if (bytes != null) {
        request.headers['Content-Type'] = mime!;
        request.bodyBytes = bytes;
      }
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      return (() async {
        return http.Response.fromStream(await _http.send(request));
      })().timeout(const Duration(seconds: 15));
    }

    final token = _auth.accessToken;
    if (token == null) {
      // The session expired on this phone. Treat it like a 401 from the
      // Worker so the app returns to sign-in instead of failing every call.
      await _auth.onUnauthorized();
      throw const JpayApiException(401, 'Please sign in.');
    }
    http.Response response;
    try {
      response = await send(token);
    } on TimeoutException {
      if (!retryTransport) rethrow;
      response = await send(_auth.accessToken ?? token);
    } on http.ClientException {
      if (!retryTransport) rethrow;
      response = await send(_auth.accessToken ?? token);
    }
    if (response.statusCode == 401) {
      // Cloudflare sessions are long-lived with no refresh token; a 401
      // means the session is gone, so clear it and return to login.
      await _auth.onUnauthorized();
    }
    Object? result;
    try {
      result = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw JpayApiException(
        response.statusCode,
        'Jpay data service unavailable.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = result is Map<String, dynamic> ? result['error'] : null;
      throw JpayApiException(
        response.statusCode,
        message is String ? message : 'Jpay data service unavailable.',
      );
    }
    return result;
  }

  List<T> _list<T>(dynamic rows, T Function(Map<String, dynamic>) decode) =>
      (rows as List).cast<Map<String, dynamic>>().map(decode).toList();

  Map<String, dynamic> _object(dynamic body) => body as Map<String, dynamic>;

  Future<Map<String, dynamic>> _write(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool retry = false,
  }) async {
    final result = _object(
      await _request(method, path, body: body, retryTransport: retry),
    );
    _invalidateQueries();
    return result;
  }

  @override
  Stream<List<GroupRecord>> watchGroups() =>
      _watch('groups', GroupRecord.fromJson);
  @override
  Stream<List<GroupFriendRecord>> watchFriends(String groupId) =>
      _watch('groups/$groupId/friends', GroupFriendRecord.fromJson);
  @override
  Stream<List<ExpenseRecord>> watchExpenses(String groupId) =>
      _watch('groups/$groupId/expenses', ExpenseRecord.fromJson);
  @override
  Stream<List<ExpenseCategoryRecord>> watchExpenseCategories() =>
      _watch('categories', ExpenseCategoryRecord.fromJson);
  @override
  Stream<List<ExpenseAttachmentRecord>> watchExpenseAttachments(
    String expenseId,
  ) => _watch(
    'expenses/$expenseId/attachments',
    ExpenseAttachmentRecord.fromJson,
  );
  @override
  Stream<List<ExpenseShareRecord>> watchExpenseShares(String expenseId) =>
      _watch('expenses/$expenseId/shares', ExpenseShareRecord.fromJson);
  @override
  Stream<List<ExpenseShareRecord>> watchGroupExpenseShares(String groupId) =>
      _watch('groups/$groupId/shares', ExpenseShareRecord.fromJson);
  @override
  Stream<List<ExpenseShareRecord>> watchAllExpenseShares() =>
      _watch('shares', ExpenseShareRecord.fromJson);

  @override
  Future<String> createGroup(String name) async {
    final id = _uuid.v4();
    await _write('PUT', 'groups/$id', body: {'name': name}, retry: true);
    return id;
  }

  @override
  Future<void> renameGroup(String groupId, String name) async {
    await _write('PATCH', 'groups/$groupId', body: {'name': name});
  }

  @override
  Future<void> setCirclePhoto(String groupId, String? photoPath) async {
    await _write('PATCH', 'groups/$groupId', body: {'photoPath': photoPath});
  }

  @override
  Future<String?> createCirclePhotoUrl(String groupId) async =>
      _object(await _request('GET', 'groups/$groupId/picture'))['url']
          as String?;

  @override
  Future<void> deleteGroup(String groupId) async {
    await _write('DELETE', 'groups/$groupId');
  }

  @override
  Future<GroupFriendRecord> addFriend(String groupId, String name) async =>
      GroupFriendRecord.fromJson(
        await _write(
          'POST',
          'groups/$groupId/friends',
          body: {'id': _uuid.v4(), 'name': name},
          retry: true,
        ),
      );

  @override
  Future<void> removeFriend(String friendId) async {
    await _write('DELETE', 'friends/$friendId');
  }

  Map<String, Object?> _draft(ExpenseDraft expense) => {
    'requestId': _uuid.v4(),
    'revision': expense.revision,
    'title': expense.title,
    'merchant': expense.merchant,
    'notes': expense.notes,
    'categoryId': expense.categoryId,
    'receiptTotal': expense.receiptTotal?.toStringAsFixed(2),
    'location': expense.location?.toRpcJson(),
    'attachments': expense.attachments
        .map((proof) => proof.toRpcJson())
        .toList(),
    'expenseDate': serializeTimestamptz(expense.expenseDate),
    'taxPercent': expense.taxPercent.toStringAsFixed(4),
    'servicePercent': expense.servicePercent.toStringAsFixed(4),
    'shares': expense.shares
        .map(
          (share) => {
            'id': share.shareId ?? _uuid.v4(),
            'friendId': share.friendId,
            'friendName': share.friendName,
            'description': share.description,
            'baseAmount': share.baseAmount.toStringAsFixed(2),
          },
        )
        .toList(),
  };

  @override
  Future<String> createExpense(String groupId, ExpenseDraft expense) async {
    final id = expense.id ?? _uuid.v4();
    await _write(
      'POST',
      'groups/$groupId/expenses/$id',
      body: _draft(expense),
      retry: true,
    );
    return id;
  }

  @override
  Future<void> updateExpense(String expenseId, ExpenseDraft expense) async {
    if (expense.revision == null) {
      throw const JpayApiException(409, 'Reload this expense before editing.');
    }
    await _write(
      'PUT',
      'expenses/$expenseId',
      body: _draft(expense),
      retry: true,
    );
  }

  @override
  Future<ExpenseCategoryRecord> createExpenseCategory(String name) async =>
      ExpenseCategoryRecord.fromJson(
        await _write(
          'POST',
          'categories',
          body: {'id': _uuid.v4(), 'name': name},
          retry: true,
        ),
      );

  @override
  Future<List<ExpenseRecord>> searchExpenses(
    String groupId,
    ExpenseQuery query,
  ) async => _list(
    await _request(
      'POST',
      'groups/$groupId/search',
      body: {
        'text': query.text,
        'merchant': query.merchant,
        'location': query.location,
        'categoryId': query.categoryId,
        'hasProof': query.hasProof,
        'fromDate': serializeTimestamptz(query.fromDate),
        'toDate': serializeTimestamptz(query.toDate),
        'limit': query.limit,
        'offset': query.offset,
      },
    ),
    ExpenseRecord.fromJson,
  );

  @override
  Future<String> uploadExpenseProof({
    required String expenseId,
    required String attachmentId,
    required String extension,
    required String mimeType,
    required Uint8List bytes,
  }) async =>
      _object(
            await _request(
              'POST',
              'proofs/$expenseId/upload/$attachmentId',
              bytes: bytes,
              mime: mimeType,
            ),
          )['path']
          as String;

  @override
  Future<String> createExpenseProofUrl(String path) async {
    final id = path.split('/').last.split('.').first;
    return _object(await _request('GET', 'attachments/$id/link'))['url']
        as String;
  }

  @override
  Future<void> deleteExpenseProofs(List<String> paths) async {
    if (paths.isNotEmpty) {
      await _request('POST', 'proofs/cleanup', body: {'paths': paths});
    }
  }

  @override
  Future<bool> markExpenseSharePaid(String shareId) async =>
      (await _write('POST', 'shares/$shareId/settle'))['applied'] as bool;

  @override
  Future<double> markFriendSharesPaid(
    String groupId,
    String friendName,
  ) async =>
      ((await _write(
                'POST',
                'groups/$groupId/settle',
                body: {'friendName': friendName},
              ))['amount']
              as num)
          .toDouble();

  @override
  Future<bool> deleteExpense(String expenseId) async =>
      (await _write('DELETE', 'expenses/$expenseId'))['deleted'] as bool;

  @override
  Future<ProfileRecord> getProfile() async =>
      ProfileRecord.fromJson(_object(await _request('GET', 'profile')));

  @override
  Future<void> updateProfile({
    required String displayName,
    String? photoPath,
  }) async {
    await _write(
      'PATCH',
      'profile',
      body: {
        'displayName': displayName,
        if (photoPath != null) 'photoPath': photoPath,
      },
    );
  }

  @override
  Future<String> uploadProfilePicture(Uint8List bytes) async =>
      _object(
            await _request(
              'POST',
              'avatars/${_uuid.v4()}/upload',
              bytes: bytes,
              mime: 'image/jpeg',
            ),
          )['path']
          as String;

  @override
  Future<String?> createProfilePictureUrl(String? path) async {
    if (path == null || path.isEmpty) return null;
    return _object(await _request('GET', 'profile/picture'))['url'] as String?;
  }
}

class _LiveQuery<T> {
  final Future<List<T>> Function() load;
  final void Function() onActivity;
  final void Function() onIdle;
  late final Stream<List<T>> stream;
  final _listeners = <MultiStreamController<List<T>>>{};

  /// Listeners that already have data; they keep it if a reload fails.
  final _served = <MultiStreamController<List<T>>>{};
  List<T>? _latest;

  /// Set by a write. While stale, new listeners get no cached copy, only
  /// the result of a load that started after the write ([_generation]).
  bool _stale = false;
  int _generation = 0;
  Timer? _idle;
  bool _loading = false;
  bool _pending = false;
  bool _closed = false;

  _LiveQuery(this.load, {required this.onActivity, required this.onIdle}) {
    stream = Stream.multi((listener) {
      if (_closed) {
        listener.closeSync();
        return;
      }
      final wasInactive = !active;
      _idle?.cancel();
      _listeners.add(listener);
      final latest = _latest;
      if (latest != null && !_stale) {
        listener.addSync(latest);
        _served.add(listener);
      }
      listener.onCancel = () {
        _listeners.remove(listener);
        _served.remove(listener);
        onActivity();
        if (!active && !_closed) {
          _idle = Timer(const Duration(seconds: 5), () {
            if (!active) onIdle();
          });
        }
      };
      if (wasInactive) {
        onActivity();
        refresh();
      }
    }, isBroadcast: true);
  }

  bool get active => _listeners.isNotEmpty;

  void invalidate() {
    _stale = true;
    _generation++;
    refresh();
  }

  void refresh() {
    if (_closed || !active) return;
    if (_loading) {
      _pending = true;
      return;
    }
    unawaited(_reload());
  }

  Future<void> _reload() async {
    _loading = true;
    final generation = _generation;
    try {
      final value = await load();
      if (_closed) return;
      _latest = value;
      if (generation == _generation) _stale = false;
      for (final listener in _listeners.toList()) {
        if (!_listeners.contains(listener)) continue;
        // A load from before the latest write only updates screens that
        // already show data; new readers wait for the post-write load.
        if (_stale && !_served.contains(listener)) continue;
        listener.add(value);
        _served.add(listener);
      }
    } catch (error, stack) {
      // Screens that have data keep it; readers still waiting get the
      // error, once the load reflects the latest write.
      if (generation == _generation) {
        for (final listener in _listeners.toList()) {
          if (!_served.contains(listener)) listener.addError(error, stack);
        }
      }
    } finally {
      _loading = false;
      if (_pending) {
        _pending = false;
        refresh();
      }
    }
  }

  void close() {
    _closed = true;
    _idle?.cancel();
    for (final listener in _listeners.toList()) {
      listener.close();
    }
    _listeners.clear();
    _served.clear();
  }
}
