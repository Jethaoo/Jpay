import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/app_theme.dart';
import 'package:jpay/backend/backend_models.dart';
import 'package:jpay/backend/jpay_repository.dart';
import 'package:jpay/services/jpay_auth_service.dart';
import 'package:jpay/supabase_app.dart';

class _FakeAuthService implements JpayAuthService {
  final controller = StreamController<JpayAuthState>.broadcast();
  bool activeSession = false;
  String? signedInEmail;
  String? setupEmail;
  String? setupCode;
  bool signedOut = false;

  @override
  bool get hasActiveSession => activeSession;

  @override
  String? get accessToken => activeSession ? 'fake-token' : null;

  @override
  String? get currentEmail => activeSession ? 'person@example.com' : null;

  @override
  Stream<JpayAuthState> get onAuthStateChange => controller.stream;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<void> signIn({required String email, required String password}) async {
    signedInEmail = email;
    activeSession = true;
    controller.add(
      const JpayAuthState(
        event: JpayAuthEvent.sessionChanged,
        hasSession: true,
      ),
    );
  }

  @override
  Future<void> setPassword({
    required String email,
    required String password,
    required String code,
  }) async {
    setupEmail = email;
    setupCode = code;
    activeSession = true;
    controller.add(
      const JpayAuthState(
        event: JpayAuthEvent.sessionChanged,
        hasSession: true,
      ),
    );
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
    activeSession = false;
    controller.add(
      const JpayAuthState(event: JpayAuthEvent.signedOut, hasSession: false),
    );
  }

  @override
  Future<void> onUnauthorized() => signOut();

  Future<void> dispose() => controller.close();
}

void main() {
  testWidgets('login screen shows sign-in and setup code entry', (
    tester,
  ) async {
    final auth = _FakeAuthService();
    addTearDown(auth.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: SupabaseLoginScreen(authService: auth),
      ),
    );

    expect(find.text('Jpay'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Email'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Password'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Log In'), findsOneWidget);
    expect(find.text('Have a setup code?'), findsOneWidget);
    expect(find.text('Your Jpay account signs in securely.'), findsOneWidget);
    expect(find.textContaining('Cloudflare'), findsNothing);
  });

  testWidgets('setup code sheet sets a password and signs in', (tester) async {
    final auth = _FakeAuthService();
    addTearDown(auth.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: SupabaseLoginScreen(authService: auth),
      ),
    );

    await tester.tap(find.text('Have a setup code?'));
    await tester.pumpAndSettle();
    expect(find.text('Set your password'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Email').last,
      'person@example.com',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Setup code'),
      'a' * 64,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'New password'),
      'long-enough-password',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      'long-enough-password',
    );
    await tester.tap(find.text('Set password and sign in'));
    await tester.pumpAndSettle();

    expect(auth.setupEmail, 'person@example.com');
    expect(auth.setupCode, 'a' * 64);
    expect(auth.activeSession, isTrue);
  });

  testWidgets('auth gate switches between login and home on session change', (
    tester,
  ) async {
    final auth = _FakeAuthService();
    addTearDown(auth.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: SupabaseAuthGate(
          authService: auth,
          repository: _FakeRepository(),
        ),
      ),
    );
    expect(find.text('Log In'), findsOneWidget);

    await auth.signIn(email: 'person@example.com', password: 'long-password');
    await tester.pumpAndSettle();
    expect(find.text('Log In'), findsNothing);
    expect(find.text('Scan receipt'), findsWidgets);
  });
}

class _FakeRepository extends Fake implements JpayRepository {
  @override
  Stream<List<GroupRecord>> watchGroups() => Stream.value(const []);

  @override
  Future<ProfileRecord> getProfile() async =>
      const ProfileRecord(id: 'user-1', displayName: 'Tester', photoPath: null);

  @override
  Future<String?> createProfilePictureUrl(String? path) async => null;
}
