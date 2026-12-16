/// Compile-time configuration for the Cloudflare backend.
///
/// Supply the Worker origins at build or run time with:
///
/// --dart-define=JPAY_D1_API_URL=https://jpay-production.example.workers.dev
/// --dart-define=RECEIPT_API_URL=https://receipt-vision.example.workers.dev
/// --dart-define=RECEIPT_API_TOKEN=...
abstract final class BackendConfig {
  /// Jpay D1 API Worker origin. Auth and data both go through this Worker;
  /// it is required for the app to start.
  static const String d1ApiUrl = String.fromEnvironment('JPAY_D1_API_URL');

  /// Cloud receipt extractor Worker origin.
  /// Leave unset to scan receipts on the device only.
  static const String receiptApiUrl = String.fromEnvironment('RECEIPT_API_URL');

  /// Bearer token the receipt Worker expects (its APP_TOKEN secret).
  /// Pass it at build time only; never commit it.
  static const String receiptApiToken = String.fromEnvironment(
    'RECEIPT_API_TOKEN',
  );

  static bool get hasD1ApiUrl => d1ApiUrl.trim().isNotEmpty;
}
