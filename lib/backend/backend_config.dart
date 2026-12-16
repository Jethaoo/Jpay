import 'package:supabase_flutter/supabase_flutter.dart';

/// Compile-time configuration for the Supabase backend.
///
/// Supply the public project values at build or run time with:
///
/// --dart-define=SUPABASE_URL=https://PROJECT.supabase.co
/// --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
abstract final class BackendConfig {
  static const String d1ApiUrl = String.fromEnvironment('JPAY_D1_API_URL');

  /// Cloud receipt extractor Worker origin, e.g.
  /// --dart-define=RECEIPT_API_URL=https://receipt-vision.example.workers.dev
  /// Leave unset to scan receipts on the device only.
  static const String receiptApiUrl = String.fromEnvironment('RECEIPT_API_URL');

  /// Bearer token the receipt Worker expects (its APP_TOKEN secret).
  /// Pass it at build time only; never commit it.
  static const String receiptApiToken = String.fromEnvironment(
    'RECEIPT_API_TOKEN',
  );
  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );
  static const bool enablePasswordRecovery = bool.fromEnvironment(
    'ENABLE_PASSWORD_RECOVERY',
    defaultValue: false,
  );
  static const String passwordRecoveryRedirectUrl = String.fromEnvironment(
    'PASSWORD_RECOVERY_REDIRECT_URL',
    defaultValue: 'com.example.jpay://reset-callback/',
  );

  static bool get hasSupabaseCredentials =>
      supabaseUrl.trim().isNotEmpty && supabasePublishableKey.trim().isNotEmpty;

  static bool get isSupabaseReady => hasSupabaseCredentials;

  static Future<void> initializeSupabase() async {
    if (!hasSupabaseCredentials) {
      throw StateError(
        'Jpay requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY.',
      );
    }

    await Supabase.initialize(
      url: supabaseUrl,
      publishableKey: supabasePublishableKey,
    );
  }
}
