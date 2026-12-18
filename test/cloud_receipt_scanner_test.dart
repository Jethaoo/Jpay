import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/services/cloud_receipt_scanner.dart';
import 'package:jpay/services/receipt_scanner.dart';

const _workerReply = {
  'merchant': 'KEDAI MAKAN JOHN DOE',
  'date': '2026-12-11',
  'time': '13:05',
  'currency': 'MYR',
  'items': [
    {'name': 'Nasi Lemak', 'qty': 1, 'amount': 8.5},
    {'name': 'Teh Tarik', 'qty': 2, 'amount': 6.4},
  ],
  'subtotal': 14.9,
  'tax': null,
  'discount': null,
  'rounding': 0.0,
  'total': 14.9,
  'payment_method': 'Cash',
  'needs_review': false,
  'issues': <String>[],
};

final _photo = PreparedReceiptImage(
  Uint8List.fromList([0xFF, 0xD8, 0xFF]),
  'image/jpeg',
);

CloudReceiptScanner _cloud(
  MockClient client, {
  Duration timeout = const Duration(seconds: 60),
}) => CloudReceiptScanner(
  origin: Uri.parse('https://receipt.example.workers.dev'),
  token: 'test-token',
  httpClient: client,
  timeout: timeout,
  prepareImage: (_) async => _photo,
);

void main() {
  group('CloudReceiptScanner.parseResponse', () {
    test('maps Worker fields onto ReceiptExtraction', () {
      final result = CloudReceiptScanner.parseResponse(
        jsonDecode(jsonEncode(_workerReply)) as Map<String, dynamic>,
      );

      expect(result.merchant, 'KEDAI MAKAN JOHN DOE');
      expect(result.total, 14.9);
      expect(result.date, DateTime(2026, 12, 11));
      expect(result.items.map((item) => item.description), [
        'Nasi Lemak',
        'Teh Tarik',
      ]);
      expect(result.items.last.amount, 6.4);
      expect(result.items.last.quantity, 2);
      expect(result.time, '13:05');
      expect(result.currency, 'MYR');
      expect(result.subtotal, 14.9);
      expect(result.tax, isNull);
      expect(result.discount, isNull);
      expect(result.rounding, 0.0);
      expect(result.paymentMethod, 'Cash');
      expect(result.itemsTotal, 14.9);
      expect(result.script, 'cloud');
      expect(result.issues, isEmpty);
      expect(result.rawText, contains('TOTAL  14.90'));
      expect(result.rawText, contains('PAID BY  Cash'));
    });

    test('treats a zero total as missing and flags it', () {
      final result = CloudReceiptScanner.parseResponse({
        ..._workerReply,
        'total': 0,
      });

      expect(result.total, isNull);
      expect(result.issues, contains('total missing'));
    });

    test('keeps Worker issues and rejects impossible dates', () {
      final result = CloudReceiptScanner.parseResponse({
        ..._workerReply,
        'date': '2026-02-31',
        'issues': ['items sum 9.00 != 14.9'],
      });

      expect(result.date, isNull);
      expect(result.issues, ['items sum 9.00 != 14.9']);
    });

    test('throws on a Worker error body', () {
      expect(
        () => CloudReceiptScanner.parseResponse({'error': 'unauthorized'}),
        throwsA(isA<CloudReceiptScanException>()),
      );
    });
  });

  group('CloudReceiptScanner.scan', () {
    test('posts the image with the bearer token to /extract', () async {
      late http.Request sent;
      final scanner = _cloud(
        MockClient((request) async {
          sent = request;
          return http.Response(jsonEncode(_workerReply), 200);
        }),
      );

      final result = await scanner.scan('receipt.jpg');

      expect(sent.method, 'POST');
      expect(
        sent.url.toString(),
        'https://receipt.example.workers.dev/extract',
      );
      expect(sent.headers['Authorization'], 'Bearer test-token');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['image_base64'], base64Encode(_photo.bytes));
      expect(body['mime_type'], 'image/jpeg');
      expect(result.total, 14.9);
    });

    test('throws CloudReceiptScanException on HTTP 401', () async {
      final scanner = _cloud(
        MockClient((_) async => http.Response('{"error":"unauthorized"}', 401)),
      );

      await expectLater(
        scanner.scan('receipt.jpg'),
        throwsA(
          isA<CloudReceiptScanException>().having(
            (error) => error.message,
            'message',
            contains('401'),
          ),
        ),
      );
    });

    test('throws CloudReceiptScanException on timeout', () async {
      final scanner = _cloud(
        MockClient((_) => Completer<http.Response>().future),
        timeout: const Duration(milliseconds: 10),
      );

      await expectLater(
        scanner.scan('receipt.jpg'),
        throwsA(isA<CloudReceiptScanException>()),
      );
    });

    test('throws CloudReceiptScanException on non-JSON body', () async {
      final scanner = _cloud(
        MockClient((_) async => http.Response('<html>oops</html>', 200)),
      );

      await expectLater(
        scanner.scan('receipt.jpg'),
        throwsA(isA<CloudReceiptScanException>()),
      );
    });
  });

  group('ReceiptScanner cloud-first fallback', () {
    const onDeviceResult = ReceiptExtraction(
      rawText: 'TOTAL 4.24',
      total: 4.24,
    );

    test('uses the cloud result when the call succeeds', () async {
      var onDeviceCalls = 0;
      final scanner = ReceiptScanner(
        cloud: _cloud(
          MockClient((_) async => http.Response(jsonEncode(_workerReply), 200)),
        ),
        onDevice: (_) async {
          onDeviceCalls++;
          return onDeviceResult;
        },
      );

      final result = await scanner.scan('receipt.jpg');

      expect(result.script, 'cloud');
      expect(onDeviceCalls, 0);
    });

    test('falls back to on-device scan and explains why', () async {
      final scanner = ReceiptScanner(
        cloud: _cloud(MockClient((_) async => http.Response('', 502))),
        onDevice: (_) async => onDeviceResult,
      );

      final result = await scanner.scan('receipt.jpg');

      expect(result.total, 4.24);
      // Plain words for people; the HTTP status goes to the debug log.
      expect(result.issues.single, contains('your phone read this receipt'));
      expect(result.issues.single, isNot(contains('HTTP')));
    });

    test('scans on device only when the cloud is not configured', () async {
      final scanner = ReceiptScanner(onDevice: (_) async => onDeviceResult);

      final result = await scanner.scan('receipt.jpg');

      expect(result.total, 4.24);
      expect(result.issues, isEmpty);
    });
  });
}
