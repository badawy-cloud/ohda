/// بعد الدخول بلا نشاط: انضمام بكود دعوة (واضح ومقدَّم) أو إنشاء نشاط للمدير.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/responsive.dart';
import '../../shared_widgets/app_widgets.dart';
import 'auth_screen.dart';

class OnboardingScreen2 extends ConsumerStatefulWidget {
  const OnboardingScreen2({super.key});
  @override
  ConsumerState<OnboardingScreen2> createState() => _State();
}

class _State extends ConsumerState<OnboardingScreen2> {
  final name = TextEditingController();
  final bizName = TextEditingController();
  final code = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    readPendingInvite().then((v) {
      if (v != null && mounted) code.text = v;
    });
  }

  @override
  void dispose() {
    name.dispose();
    bizName.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() fn) async {
    if (name.text.trim().isEmpty) {
      showAppMsg(context, 'اكتب اسمك الأول', error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    final err = await fn();
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showAppMsg(context, err, error: true);
    } else {
      await savePendingInvite('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('ابدأ مع عهدة')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth,
        child: ListView(
          padding: EdgeInsets.all(context.pagePadding),
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(
                    labelText: 'اسمك', prefixIcon: Icon(Icons.person_outline))),
            const SizedBox(height: 20),
            // الانضمام بالكود أولًا لأنه طريق المندوب المعتاد
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const Icon(Icons.key_outlined, color: AppColors.navy),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text('أنا المندوب — عندي كود دعوة',
                              style: Theme.of(context).textTheme.titleLarge)),
                    ]),
                    const SizedBox(height: 6),
                    const Text(
                        'اكتب كود الدعوة اللي المدير بعتهولك — مرة واحدة وصالح 48 ساعة من إنشائه.'),
                    const SizedBox(height: 14),
                    TextField(
                      controller: code,
                      textCapitalization: TextCapitalization.characters,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w800),
                      decoration: const InputDecoration(
                          labelText: 'كود الدعوة', hintText: 'كود الدعوة'),
                    ),
                    const SizedBox(height: 14),
                    BusyFilledButton(
                      busy: busy || c.isBusy('join-business'),
                      onPressed: () => _run(
                          () => c.joinBusiness(code.text, name.text.trim())),
                      icon: const Icon(Icons.key_outlined),
                      label: Text(busy || c.isBusy('join-business')
                          ? 'جارٍ التأكيد…'
                          : 'انضم للنشاط'),
                    ),
                  ],
                ),
              ),
            ).staggerIn(0),
            const SizedBox(height: 16),
            if (c.canCreateBusiness)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('أنا المدير / المورد',
                          style: Theme.of(context).textTheme.titleLarge),
                      const Text(
                          'اعمل نشاطك، ضيف عملاءك وأصنافك، وادعُ المندوبين بكود دعوة.'),
                      const SizedBox(height: 14),
                      TextField(
                          controller: bizName,
                          decoration:
                              const InputDecoration(labelText: 'اسم النشاط')),
                      const SizedBox(height: 14),
                      BusyFilledButton(
                        busy: busy || c.isBusy('create-business'),
                        onPressed: () => _run(() => c.createBusiness(
                            bizName.text.trim(), name.text.trim())),
                        icon: const Icon(Icons.storefront_outlined),
                        label: Text(busy || c.isBusy('create-business')
                            ? 'جارٍ التأكيد…'
                            : 'اعمل النشاط'),
                      ),
                    ],
                  ),
                ),
              ).staggerIn(1)
            else
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                      'اطلب من مدير النشاط كود دعوة جديد لو الكود انتهى أو اتستخدم. إنشاء نشاط جديد متاح لحسابات المدراء.'),
                ),
              ),
            const SizedBox(height: 12),
            BusyTextButton(
                busy: c.signingOut,
                onPressed: c.signOut,
                icon: const Icon(Icons.logout),
                label: Text(c.signingOut ? 'جارٍ التأكيد…' : 'تسجيل خروج')),
          ],
        ),
      ),
    );
  }
}
