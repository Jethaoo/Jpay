import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jpay/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // testWidgets, not test: it absorbs google_fonts' failed font download,
  // which otherwise fails whichever test is running when it lands.
  testWidgets('uses the lightweight iOS-style transition on Android', (
    tester,
  ) async {
    final transitionBuilder =
        AppTheme.dark.pageTransitionsTheme.builders[TargetPlatform.android];

    expect(transitionBuilder, isA<CupertinoPageTransitionsBuilder>());
  });

  testWidgets('light mode builds with a light colour scheme', (tester) async {
    // The app passes both themes to MaterialApp on every build. A dark
    // scheme in the light theme tripped ThemeData's brightness assert,
    // which crashed debug builds at launch.
    addTearDown(() => AppPalette.darkMode = true);
    AppPalette.darkMode = false;
    late ColorScheme scheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeMode.light,
        home: Builder(
          builder: (context) {
            scheme = Theme.of(context).colorScheme;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(scheme.brightness, Brightness.light);
    expect(scheme.onPrimary, const Color(0xFFFFFFFF));
  });
}
