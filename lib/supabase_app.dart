import 'dart:async';

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'backend/backend_config.dart';
import 'backend/jpay_repository.dart';
import 'network_status.dart';
import 'services/jpay_auth_service.dart';
import 'supabase_home_screen.dart';
import 'widgets/app_ui.dart';

Future<void> runJpay() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    if (!BackendConfig.hasD1ApiUrl) {
      throw StateError('Jpay requires JPAY_D1_API_URL.');
    }
    final authService = CloudflareJpayAuthService(
      Uri.parse(BackendConfig.d1ApiUrl),
    );
    await authService.restoreSession();
    await ThemeController.load();
    runApp(SupabaseJpayApp(authService: authService));
  } catch (error) {
    runApp(_BackendStartupErrorApp(message: error.toString()));
  }
}

class _BackendStartupErrorApp extends StatelessWidget {
  final String message;

  const _BackendStartupErrorApp({required this.message});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Jpay',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: Scaffold(
        body: SafeArea(
          child: AppErrorState(
            message: message.replaceFirst('Bad state: ', ''),
          ),
        ),
      ),
    );
  }
}

class SupabaseJpayApp extends StatelessWidget {
  final JpayAuthService authService;
  final JpayRepository? repository;

  const SupabaseJpayApp({
    super.key,
    required this.authService,
    this.repository,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.mode,
      builder: (context, mode, _) {
        final platformDark =
            MediaQuery.platformBrightnessOf(context) == Brightness.dark;
        final wasDark = AppPalette.darkMode;
        AppPalette.darkMode = switch (mode) {
          ThemeMode.dark => true,
          ThemeMode.light => false,
          ThemeMode.system => platformDark,
        };
        if (wasDark != AppPalette.darkMode) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => rebuildAllForPalette(),
          );
        }
        return MaterialApp(
          title: 'Jpay',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: mode,
          builder: (context, child) =>
              ConnectivityBannerHost(child: child ?? const SizedBox.shrink()),
          home: SupabaseAuthGate(
            authService: authService,
            repository: repository,
          ),
        );
      },
    );
  }
}

class SupabaseAuthGate extends StatefulWidget {
  final JpayAuthService authService;
  final JpayRepository? repository;

  const SupabaseAuthGate({
    super.key,
    required this.authService,
    this.repository,
  });

  @override
  State<SupabaseAuthGate> createState() => _SupabaseAuthGateState();
}

class _SupabaseAuthGateState extends State<SupabaseAuthGate> {
  StreamSubscription<JpayAuthState>? _subscription;
  late bool _hasSession;

  @override
  void initState() {
    super.initState();
    _hasSession = widget.authService.hasActiveSession;
    _subscription = widget.authService.onAuthStateChange.listen((state) {
      if (!mounted) return;
      setState(() => _hasSession = state.hasSession);
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_hasSession) {
      return SupabaseHomeScreen(
        authService: widget.authService,
        repository: widget.repository,
      );
    }
    return SupabaseLoginScreen(authService: widget.authService);
  }
}

class SupabaseLoginScreen extends StatefulWidget {
  final JpayAuthService authService;

  const SupabaseLoginScreen({super.key, required this.authService});

  @override
  State<SupabaseLoginScreen> createState() => _SupabaseLoginScreenState();
}

class _SupabaseLoginScreenState extends State<SupabaseLoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;
  bool _obscurePassword = true;
  String? _emailError;
  String? _passwordError;
  String? _formError;

  JpayAuthService get _authService => widget.authService;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  bool _validate() {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    setState(() {
      _emailError = email.isEmpty
          ? 'Enter your email address.'
          : (!email.contains('@') ? 'Enter a valid email address.' : null);
      _passwordError = password.isEmpty
          ? 'Enter your password.'
          : (password.length < 12
                ? 'Passwords are at least 12 characters.'
                : null);
      _formError = null;
    });
    return _emailError == null && _passwordError == null;
  }

  Future<void> _signIn() async {
    if (!_validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);
    try {
      await _authService.signIn(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );
    } on JpayAuthException catch (error) {
      if (!mounted) return;
      setState(() {
        _formError = NetworkStatus.isOffline.value
            ? networkAwareErrorMessage(error, action: 'sign in')
            : error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _formError = networkAwareErrorMessage(error, action: 'sign in');
      });
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _openSetup() async {
    FocusScope.of(context).unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SetPasswordSheet(
        authService: _authService,
        initialEmail: _emailController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF121820), AppPalette.background],
            stops: [0, 0.62],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 430),
                child: AutofillGroup(
                  child: Column(
                    children: [
                      Semantics(
                        image: true,
                        label: 'Jpay logo',
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.hero),
                          child: Image.asset(
                            'assets/branding/jpay_app_icon_1024.png',
                            width: 92,
                            height: 92,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(
                        'Jpay',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.8,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Welcome back · Sign in to keep expenses settled.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppPalette.secondaryLabel),
                      ),
                      const SizedBox(height: AppSpacing.xl),
                      AppSectionCard(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _emailController,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: TextInputAction.next,
                              autofillHints: const [AutofillHints.email],
                              autocorrect: false,
                              enableSuggestions: false,
                              onChanged: (_) {
                                if (_emailError != null || _formError != null) {
                                  setState(() {
                                    _emailError = null;
                                    _formError = null;
                                  });
                                }
                              },
                              decoration: InputDecoration(
                                labelText: 'Email',
                                errorText: _emailError,
                                prefixIcon: const Icon(
                                  Icons.mail_outline_rounded,
                                ),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.md),
                            TextField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              textInputAction: TextInputAction.done,
                              autofillHints: const [AutofillHints.password],
                              onSubmitted: (_) => _isLoading ? null : _signIn(),
                              onChanged: (_) {
                                if (_passwordError != null ||
                                    _formError != null) {
                                  setState(() {
                                    _passwordError = null;
                                    _formError = null;
                                  });
                                }
                              },
                              decoration: InputDecoration(
                                labelText: 'Password',
                                errorText: _passwordError,
                                prefixIcon: const Icon(
                                  Icons.lock_outline_rounded,
                                ),
                                suffixIcon: IconButton(
                                  tooltip: _obscurePassword
                                      ? 'Show password'
                                      : 'Hide password',
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                              ),
                            ),
                            if (_formError != null) ...[
                              const SizedBox(height: AppSpacing.sm),
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  _formError!,
                                  style: TextStyle(
                                    color: AppPalette.red,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: _isLoading ? null : _openSetup,
                                child: const Text('Have a setup code?'),
                              ),
                            ),
                            FilledButton(
                              onPressed: _isLoading ? null : _signIn,
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(54),
                              ),
                              child: AnimatedSwitcher(
                                duration: AppMotion.fast,
                                child: _isLoading
                                    ? const SizedBox(
                                        key: ValueKey('loading'),
                                        width: 22,
                                        height: 22,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.4,
                                        ),
                                      )
                                    : const Text(
                                        'Log In',
                                        key: ValueKey('label'),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        'Your Jpay account signs in securely.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppPalette.tertiaryLabel,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SetPasswordSheet extends StatefulWidget {
  final JpayAuthService authService;
  final String initialEmail;

  const SetPasswordSheet({
    super.key,
    required this.authService,
    this.initialEmail = '',
  });

  @override
  State<SetPasswordSheet> createState() => _SetPasswordSheetState();
}

class _SetPasswordSheetState extends State<SetPasswordSheet> {
  late final TextEditingController _emailController;
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _emailController = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final email = _emailController.text.trim();
    final code = _codeController.text.trim();
    final password = _passwordController.text;
    String? error;
    if (email.isEmpty || !email.contains('@')) {
      error = 'Enter a valid email address.';
    } else if (code.isEmpty) {
      error = 'Enter your setup code.';
    } else if (password.length < 12) {
      error = 'Use at least 12 characters.';
    } else if (_confirmController.text != password) {
      error = 'Passwords do not match.';
    }
    if (error != null) {
      setState(() => _errorText = error);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      await widget.authService.setPassword(
        email: email,
        password: password,
        code: code,
      );
      if (mounted) Navigator.pop(context);
    } on JpayAuthException catch (error) {
      if (mounted) setState(() => _errorText = error.message);
    } catch (error) {
      if (mounted) {
        setState(() {
          _errorText = networkAwareErrorMessage(
            error,
            action: 'set your password',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.xs,
          AppSpacing.lg,
          MediaQuery.viewInsetsOf(context).bottom + AppSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppSectionHeader(
                title: 'Set your password',
                subtitle:
                    'Enter the one-time setup code issued for your account, then choose a password of at least 12 characters.',
              ),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Email',
                  prefixIcon: Icon(Icons.mail_outline_rounded),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _codeController,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Setup code',
                  prefixIcon: Icon(Icons.key_outlined),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _passwordController,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'New password',
                  prefixIcon: Icon(Icons.lock_outline_rounded),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _confirmController,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _saving ? null : _save(),
                decoration: const InputDecoration(
                  labelText: 'Confirm password',
                  prefixIcon: Icon(Icons.verified_user_outlined),
                ),
              ),
              if (_errorText != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _errorText!,
                    style: TextStyle(color: AppPalette.red, fontSize: 13),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      )
                    : const Text('Set password and sign in'),
              ),
              const SizedBox(height: AppSpacing.xs),
              TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
