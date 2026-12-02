import 'package:tally/core/icons.dart';
import 'package:tally/core/supabase_client.dart';
import 'package:tally/core/theme.dart';
import 'package:tally/features/groups/providers/groups_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  // Must match Supabase Auth → "Email OTP Length" (dashboard setting).
  static const _codeLength = 8;

  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  bool _loading = false;
  bool _codeSent = false;

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  // Step 1: email the user a one-time code.
  Future<void> _sendCode() async {
    final email = _emailController.text.trim();
    if (email.isEmpty) return;

    setState(() => _loading = true);
    try {
      await supabase.auth.signInWithOtp(email: email);
      if (mounted) setState(() => _codeSent = true);
    } on Exception catch (e) {
      if (mounted) _showError(ScaffoldMessenger.of(context), e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Step 2: exchange the code for a session. On success the auth state
  // change fires and the router redirects to /groups automatically.
  Future<void> _verifyCode() async {
    final email = _emailController.text.trim();
    final code = _codeController.text.trim();
    if (code.isEmpty) return;

    setState(() => _loading = true);
    try {
      await supabase.auth.verifyOTP(
        email: email,
        token: code,
        type: OtpType.email,
      );
    } on Exception catch (e) {
      if (mounted) _showError(ScaffoldMessenger.of(context), e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Anonymous sign-in plus server-seeded sample groups, so someone trying the
  // app (a recruiter, say) sees it full without handing over an email.
  Future<void> _tryDemo() async {
    // Grab both before awaiting: signing in redirects to /groups and unmounts
    // this screen, but the root messenger and the provider container live on.
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);

    setState(() => _loading = true);
    try {
      await supabase.auth.signInAnonymously();
      await supabase.rpc('seed_demo');
      // The groups list fetched the moment the redirect fired, before the
      // seed finished; refetch so the sample groups show up.
      container
        ..invalidate(groupsProvider)
        ..invalidate(groupSummariesProvider);
    } on Exception catch (e) {
      _showError(messenger, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showError(ScaffoldMessengerState messenger, Exception e) {
    final message = switch (e) {
      AuthException(:final message) => message,
      PostgrestException(:final message) => message,
      _ => 'Something went wrong. Check your connection and try again.',
    };
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Space.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Image.asset(
                      'assets/brand/logo.png',
                      width: 88,
                      height: 88,
                      semanticLabel: 'Tally logo',
                    ),
                  ),
                  const SizedBox(height: Space.xl),
                  Text(
                    'Tally',
                    style: theme.textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: Space.sm),
                  Text(
                    'Shared expenses for roommates, couples and trips. '
                    'See who owes whom and settle up in a tap.',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: Space.xxl + Space.lg),
                  if (_codeSent) ..._codeStep(theme) else ..._emailStep(theme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _emailStep(ThemeData theme) {
    return [
      TextField(
        controller: _emailController,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.email],
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _sendCode(),
        decoration: const InputDecoration(
          labelText: 'Email address',
          prefixIcon: Icon(AppIcons.email),
        ),
      ),
      const SizedBox(height: Space.lg),
      FilledButton(
        onPressed: _loading ? null : _sendCode,
        child: _loading ? const _ButtonSpinner() : const Text('Email me a code'),
      ),
      const SizedBox(height: Space.xl),
      Row(
        children: [
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
            child: Text(
              'or',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
      const SizedBox(height: Space.xl),
      OutlinedButton.icon(
        onPressed: _loading ? null : _tryDemo,
        icon: const Icon(AppIcons.demo),
        label: const Text('Try the demo'),
      ),
      const SizedBox(height: Space.sm),
      Text(
        'Opens a sample account with two groups. No email needed.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
        textAlign: TextAlign.center,
      ),
    ];
  }

  List<Widget> _codeStep(ThemeData theme) {
    return [
      Text(
        'Enter the $_codeLength-digit code we emailed to '
        '${_emailController.text.trim()}.',
        style: theme.textTheme.bodyLarge,
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: Space.xl),
      TextField(
        controller: _codeController,
        keyboardType: TextInputType.number,
        autofillHints: const [AutofillHints.oneTimeCode],
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _verifyCode(),
        autofocus: true,
        maxLength: _codeLength,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineSmall?.copyWith(
          letterSpacing: 6,
          fontFeatures: kTabularFigures,
        ),
        decoration: InputDecoration(
          counterText: '',
          hintText: '•' * _codeLength,
        ),
      ),
      const SizedBox(height: Space.lg),
      FilledButton(
        onPressed: _loading ? null : _verifyCode,
        child: _loading ? const _ButtonSpinner() : const Text('Verify & log in'),
      ),
      const SizedBox(height: Space.sm),
      TextButton(
        onPressed: _loading
            ? null
            : () => setState(() {
                  _codeSent = false;
                  _codeController.clear();
                }),
        child: const Text('Use a different email'),
      ),
    ];
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 20,
      width: 20,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
  }
}
