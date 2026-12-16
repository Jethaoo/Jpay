import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../backend/backend_models.dart';

/// Thrown for any cloud scan failure, so callers can fall back to the
/// on-device scanner with a single catch.
class CloudReceiptScanException implements Exception {
  final String message;

  const CloudReceiptScanException(this.message);

  @override
  String toString() => message;
}

/// Image bytes ready to upload, with their MIME type.
class PreparedReceiptImage {
  final Uint8List bytes;
  final String mimeType;

  const PreparedReceiptImage(this.bytes, this.mimeType);
}

/// Calls the receipt-vision Worker (`POST /extract`), which runs a vision
/// model on the photo and returns structured receipt JSON.
class CloudReceiptScanner {
  /// Longest side sent to the model. Receipts stay legible at this size and
  /// the upload stays well under the Worker's 8 MB base64 limit.
  static const maxImageSide = 1600;
  static const jpegQuality = 85;

  /// Files at or below this size are sent unchanged, skipping the re-encode.
  static const sendAsIsBytes = 1536 * 1024;

  final Uri _endpoint;
  final String _token;
  final http.Client _http;
  final Duration _timeout;
  final Future<PreparedReceiptImage> Function(String path) _prepareImage;

  CloudReceiptScanner({
    required Uri origin,
    required String token,
    http.Client? httpClient,
    Duration timeout = const Duration(seconds: 60),
    Future<PreparedReceiptImage> Function(String path)? prepareImage,
  }) : _endpoint = origin.resolve('/extract'),
       _token = token,
       _http = httpClient ?? http.Client(),
       _timeout = timeout,
       _prepareImage = prepareImage ?? prepareReceiptImage;

  Future<ReceiptExtraction> scan(String imagePath) async {
    final PreparedReceiptImage image;
    try {
      image = await _prepareImage(imagePath);
    } catch (error) {
      throw CloudReceiptScanException('Could not prepare the image: $error');
    }

    final http.Response response;
    try {
      response = await _http
          .post(
            _endpoint,
            headers: {
              'Authorization': 'Bearer $_token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'image_base64': base64Encode(image.bytes),
              'mime_type': image.mimeType,
            }),
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw const CloudReceiptScanException('Cloud scan timed out.');
    } on SocketException {
      throw const CloudReceiptScanException('No connection to cloud scan.');
    } on http.ClientException catch (error) {
      throw CloudReceiptScanException('Cloud scan failed: ${error.message}');
    }

    if (response.statusCode != 200) {
      throw CloudReceiptScanException(
        'Cloud scan returned HTTP ${response.statusCode}.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const CloudReceiptScanException('Cloud scan returned bad JSON.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const CloudReceiptScanException('Cloud scan returned bad JSON.');
    }
    return parseResponse(decoded);
  }

  /// Maps the Worker's JSON onto the app's [ReceiptExtraction].
  @visibleForTesting
  static ReceiptExtraction parseResponse(Map<String, dynamic> json) {
    if (json['error'] != null) {
      throw CloudReceiptScanException('Cloud scan error: ${json['error']}');
    }
    final merchant = _string(json['merchant']);
    final items = <ReceiptItem>[];
    for (final raw in json['items'] as List<dynamic>? ?? const []) {
      if (raw is! Map<String, dynamic>) continue;
      final name = _string(raw['name']);
      if (name.isEmpty) continue;
      items.add(
        ReceiptItem(
          description: name,
          amount: _number(raw['amount']),
          quantity: _number(raw['qty']),
        ),
      );
    }

    final issues = (json['issues'] as List<dynamic>? ?? const [])
        .map((issue) => issue.toString())
        .toList();
    var total = _number(json['total']);
    // A receipt total of 0 is a misread, not a free meal: treat it as
    // missing so the review dialog asks for it.
    if (total != null && total <= 0) {
      total = null;
      if (!issues.contains('total missing')) issues.add('total missing');
    }

    return ReceiptExtraction(
      rawText: _summary(json, merchant, items, total),
      merchant: merchant,
      total: total,
      date: _date(json['date']),
      time: _string(json['time']).isEmpty ? null : _string(json['time']),
      currency: _string(json['currency']).isEmpty
          ? null
          : _string(json['currency']),
      items: items,
      subtotal: _number(json['subtotal']),
      tax: _number(json['tax']),
      serviceCharge: _number(json['service_charge'] ?? json['service']),
      discount: _number(json['discount']),
      rounding: _number(json['rounding']),
      paymentMethod: _string(json['payment_method']).isEmpty
          ? null
          : _string(json['payment_method']),
      script: 'cloud',
      issues: issues,
    );
  }

  static String _string(Object? value) => value is String ? value.trim() : '';

  static double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  /// The Worker returns YYYY-MM-DD. Build a local date so it never shifts a
  /// day across time zones.
  static DateTime? _date(Object? value) {
    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})$',
    ).firstMatch(_string(value));
    if (match == null) return null;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final date = DateTime(year, month, day);
    // Reject rollovers such as 2026-02-31 -> 2026-03-03.
    if (date.month != month || date.day != day) return null;
    return date;
  }

  /// Plain-text version of the result for the "Recognized receipt text" field,
  /// which is also stored as the attachment's searchable OCR text.
  static String _summary(
    Map<String, dynamic> json,
    String merchant,
    List<ReceiptItem> items,
    double? total,
  ) {
    String money(Object? value) {
      final number = _number(value);
      return number == null ? '' : number.toStringAsFixed(2);
    }

    final lines = <String>[
      if (merchant.isNotEmpty) merchant,
      [
        _string(json['date']),
        _string(json['time']),
      ].where((part) => part.isNotEmpty).join(' '),
      for (final item in items)
        '${item.description}  ${money(item.amount)}'.trimRight(),
      for (final field in ['subtotal', 'tax', 'discount', 'rounding'])
        if (_number(json[field]) != null)
          '${field.toUpperCase()}  ${money(json[field])}',
      if (total != null) 'TOTAL  ${total.toStringAsFixed(2)}',
      if (_string(json['payment_method']).isNotEmpty)
        'PAID BY  ${_string(json['payment_method'])}',
    ];
    return lines.where((line) => line.isNotEmpty).join('\n');
  }
}

/// Reads the photo and, when it is large, shrinks it to [maxImageSide] as
/// JPEG on a background isolate so the UI stays responsive.
Future<PreparedReceiptImage> prepareReceiptImage(String path) async {
  final bytes = await File(path).readAsBytes();
  final lower = path.toLowerCase();
  final isJpeg = lower.endsWith('.jpg') || lower.endsWith('.jpeg');
  if (bytes.length <= CloudReceiptScanner.sendAsIsBytes &&
      (isJpeg || lower.endsWith('.png'))) {
    return PreparedReceiptImage(bytes, isJpeg ? 'image/jpeg' : 'image/png');
  }
  final jpeg = await compute(_shrinkToJpeg, bytes);
  return PreparedReceiptImage(jpeg, 'image/jpeg');
}

Uint8List _shrinkToJpeg(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Unsupported image.');
  // Phone cameras often store the photo sideways plus an EXIF rotation flag;
  // bake it in so the model sees the receipt upright.
  var image = img.bakeOrientation(decoded);
  final longest = image.width > image.height ? image.width : image.height;
  if (longest > CloudReceiptScanner.maxImageSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: CloudReceiptScanner.maxImageSide)
        : img.copyResize(image, height: CloudReceiptScanner.maxImageSide);
  }
  return img.encodeJpg(image, quality: CloudReceiptScanner.jpegQuality);
}
