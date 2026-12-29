/// دخول Google + Email، وكود دعوة واضح من أول شاشة:
/// المندوب يكتب invite_code هنا فيُحفظ ويُستخدم تلقائيًا بعد الدخول.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/responsive.dart';
import '../../shared_widgets/app_widgets.dart';
import '../../update_ui.dart';

const pendingInviteKey = 'ohda_pending_invite_code';

Future<String?> readPendingInvite() async {
  final prefs = await SharedPreferences.getInstance();
  final v = prefs.getString(pendingInviteKey);
  return (v == null || v.isEmpty) ? null : v;
}

Future<void> savePendingInvite(String code) async {
  final prefs = await SharedPreferences.getInstance();
  if (code.trim().isEmpty) {
    await prefs.remove(pendingInviteKey);
  } else {
    await prefs.setString(pendingInviteKey, normalizeInviteCode(code));
  }
}

class AuthScreen2 extends ConsumerStatefulWidget {
  const AuthScreen2({super.key});
  @override
  ConsumerState<AuthScreen2> createState() => _AuthScreen2State();
}

class _AuthScreen2State extends ConsumerState<AuthScreen2> {
  final email = TextEditingController();
  final password = TextEditingController();
  final invite = TextEditingController();
  bool busy = false;
  bool isSignUp = false;
  bool showPassword = false;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    invite.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (email.text.trim().isEmpty || password.text.isEmpty) {
      showAppMsg(context, 'اكتب الإيميل والباسورد', error: true);
      return;
    }
    await savePendingInvite(invite.text);
    if (busy) return;
    setState(() => busy = true);
    final c = ref.read(appControllerProvider);
    final err = isSignUp
        ? await c.signUp(email.text, password.text)
        : await c.signIn(email.text, password.text);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) showAppMsg(context, err, error: true);
  }

  Future<void> _google() async {
    await savePendingInvite(invite.text);
    if (busy) return;
    setState(() => busy = true);
    final err = await ref.read(appControllerProvider).signInWithGoogle();
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) showAppMsg(context, err, error: true);
  }

  Future<void> _forgot() async {
    if (busy) return;
    setState(() => busy = true);
    final err = await ref.read(appControllerProvider).resetPassword(email.text);
    if (!mounted) return;
    setState(() => busy = false);
    showAppMsg(context, err ?? 'بعتنا رابط تغيير الباسورد على إيميلك',
        error: err != null);
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(context.pagePadding + 8),
            child: ConstrainedBox(
              constraints:
                  const BoxConstraints(maxWidth: AppSpacing.maxFormWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                      child: Image.asset('assets/logo.png',
                          width: 104, height: 104, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined))),
                  const SizedBox(height: 10),
                  Text('عهدة',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.displaySmall),
                  Text(
                    'خط سيرك وعهدة عربيتك وحساب عملائك في مكان واحد، من غير كراسة سجلات',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 26),
                  BusyOutlinedButton(
                    busy: busy,
                    onPressed: _google,
                    icon: const CircleAvatar(
                      radius: 13,
                      backgroundColor: Colors.white,
                      child: Text('G',
                          style: TextStyle(
                              color: Color(0xFF4285F4),
                              fontWeight: FontWeight.w800)),
                    ),
                    label: Text(busy ? 'جارٍ التأكيد…' : 'متابعة بحساب جوجل'),
                  ).staggerIn(0),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Row(children: [
                      Expanded(child: Divider()),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: Text('أو بالإيميل'),
                      ),
                      Expanded(child: Divider()),
                    ]),
                  ),
                  TextField(
                    controller: email,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                        labelText: 'الإيميل',
                        prefixIcon: Icon(Icons.mail_outline)),
                  ).staggerIn(1),
                  const SizedBox(height: 12),
                  TextField(
                    controller: password,
                    obscureText: !showPassword,
                    autofillHints: const [AutofillHints.password],
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: 'الباسورد',
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: IconButton(
                        icon: Icon(showPassword
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined),
                        onPressed: () =>
                            setState(() => showPassword = !showPassword),
                      ),
                    ),
                  ).staggerIn(2),
                  const SizedBox(height: 12),
                  // كود الدعوة واضح: المندوب الجديد يكتبه قبل الدخول
                  TextField(
                    controller: invite,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'كود الدعوة (لو إنت مندوب جديد)',
                      hintText: 'مثال: NOUR-2026',
                      prefixIcon: Icon(Icons.key_outlined),
                      helperText:
                          'كود مرة واحدة صالح 48 ساعة — هنضمّك للنشاط بيه بعد الدخول',
                    ),
                  ).staggerIn(3),
                  if (!isSignUp)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: BusyTextButton(
                          busy: busy,
                          onPressed: _forgot,
                          icon: const Icon(Icons.lock_outline, size: 18),
                          label:
                              Text(busy ? 'جارٍ التأكيد…' : 'نسيت الباسورد؟')),
                    ),
                  const SizedBox(height: 8),
                  BusyFilledButton(
                    busy: busy,
                    onPressed: _submit,
                    icon: const Icon(Icons.check_circle_outline),
                    label: Text(busy
                        ? 'جارٍ التأكيد…'
                        : isSignUp
                            ? 'اعمل حساب'
                            : 'سجّل دخول'),
                  ).staggerIn(4),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() => isSignUp = !isSignUp),
                    child: Text(isSignUp
                        ? 'عندي حساب، سجّل دخول'
                        : 'لسه جديد؟ اعمل حساب'),
                  ),
                  TextButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => UpdateSettingsPage(c: c)),
                    ),
                    icon: const Icon(Icons.system_update_outlined),
                    label: Text('التحديثات • ${c.currentAppVersion.full}'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
