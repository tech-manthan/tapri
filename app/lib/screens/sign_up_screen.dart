import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../services/auth_service.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'rules_screen.dart';

/// Phone number, then the SMS code. Birth date and rules come after, on
/// [AgeGateScreen], because they need a signed-in account.
class SignUpScreen extends StatefulWidget {
  const SignUpScreen({super.key});
  @override
  State<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends State<SignUpScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  String? _normalized;
  bool _codeSent = false;
  bool _busy = false;
  String? _error;
  int _resendIn = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _startTimer(int secs) {
    _timer?.cancel();
    setState(() => _resendIn = secs);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) t.cancel();
    });
  }

  Future<void> _send() async {
    final p = normalizeIndianPhone(_phone.text);
    if (p == null) {
      setState(() => _error = 'Enter a 10-digit Indian mobile number.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final wait = await context.read<AppState>().sendCode(p);
      _normalized = p;
      _codeSent = true;
      _startTimer(wait);
    } on ApiException catch (e) {
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    if (_code.text.length != 6 || _normalized == null) {
      setState(() => _error = 'Enter the 6-digit code.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    try {
      await app.verify(_normalized!, _code.text);
      nav.popUntil((r) => r.isFirst);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(_codeSent ? 'Enter the code' : 'Your phone number', style: t.headlineMedium),
            const SizedBox(height: 8),
            Text(
              _codeSent
                  ? 'We sent a 6-digit code by SMS to $_normalized.'
                  : 'We use it only to keep Tapri safe. Nobody you chat with ever sees it.',
              style: t.bodyMedium,
            ),
            const SizedBox(height: 24),
            if (!_codeSent)
              TextField(
                key: const Key('phone'),
                controller: _phone,
                keyboardType: TextInputType.phone,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
                decoration: const InputDecoration(prefixText: '+91  ', hintText: '98765 43210'),
                onSubmitted: (_) => _send(),
              )
            else ...[
              TextField(
                key: const Key('code'),
                controller: _code,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                style: const TextStyle(fontSize: 24, letterSpacing: 8, fontWeight: FontWeight.w700),
                decoration: const InputDecoration(hintText: '······'),
                onSubmitted: (_) => _verify(),
              ),
              const SizedBox(height: 8),
              Row(children: [
                TextButton(
                  onPressed: _resendIn > 0 || _busy ? null : _send,
                  child: Text(_resendIn > 0 ? 'Resend in 0:${_resendIn.toString().padLeft(2, '0')}' : 'Resend code'),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _busy ? null : () => setState(() {
                    _codeSent = false;
                    _code.clear();
                  }),
                  child: const Text('Change number'),
                ),
              ]),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, key: const Key('error'), style: TextStyle(color: c.danger)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              key: const Key('continue'),
              onPressed: _busy ? null : (_codeSent ? _verify : _send),
              child: _busy
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                  : Text(_codeSent ? 'Verify' : 'Send code'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Date of birth (18+) and the rules. Shown right after the first sign-in.
class AgeGateScreen extends StatefulWidget {
  const AgeGateScreen({super.key});

  /// Lets widget tests answer the date picker.
  @visibleForTesting
  static Future<DateTime?> Function(BuildContext context)? pickDateForTest;

  @override
  State<AgeGateScreen> createState() => _AgeGateScreenState();
}

class _AgeGateScreenState extends State<AgeGateScreen> {
  DateTime? _dob;
  bool _rules = false;
  bool _busy = false;
  String? _error;

  Future<void> _pickDob() async {
    final now = DateTime.now();
    final override = AgeGateScreen.pickDateForTest;
    final picked = override != null ? await override(context) : await showDatePicker(
      context: context,
      initialDate: DateTime(now.year - 22, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      helpText: 'Your date of birth',
    );
    if (picked != null) setState(() => _dob = picked);
  }

  Future<void> _continue() async {
    final app = context.read<AppState>();
    final needsDob = app.me?.needsBirthDate ?? true;
    if (needsDob && _dob == null) return setState(() => _error = 'Enter your date of birth.');
    if (needsDob && ageOn(_dob!, DateTime.now()) < 18) {
      return setState(() => _error = 'Tapri is only for people 18 and over.');
    }
    if (!_rules) return setState(() => _error = 'Please agree to the community rules.');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await app.saveProfile(dateOfBirth: needsDob ? _dob : null, acceptRules: true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final needsDob = context.watch<AppState>().me?.needsBirthDate ?? true;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const TapriLogo(size: 48),
            const SizedBox(height: 24),
            Text('A couple of things first', style: t.headlineMedium),
            const SizedBox(height: 24),
            if (needsDob) ...[
              Text('Date of birth', style: t.titleMedium),
              const SizedBox(height: 4),
              Text("You can't change this later. Others never see it.", style: t.bodyMedium),
              const SizedBox(height: 8),
              Panel(
                key: const Key('dob'),
                onTap: _pickDob,
                child: Row(children: [
                  Text(
                    _dob == null ? 'Pick a date' : '${_dob!.day} / ${_dob!.month} / ${_dob!.year}',
                    style: t.bodyLarge,
                  ),
                  const Spacer(),
                  const Icon(Icons.calendar_today_outlined),
                ]),
              ),
              const SizedBox(height: 24),
            ],
            CheckboxListTile(
              key: const Key('rules'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _rules,
              onChanged: (v) => setState(() => _rules = v ?? false),
              title: const Text("I'll be kind, keep it clean and never share personal details."),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RulesScreen())),
              child: const Text('Read the community rules'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, key: const Key('error'), style: TextStyle(color: c.danger)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              key: const Key('continue'),
              onPressed: _busy ? null : _continue,
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
  }
}
