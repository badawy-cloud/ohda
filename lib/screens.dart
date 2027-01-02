import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'core/constants/app_constants.dart';
import 'core/utils/arabic_search.dart';
import 'core/utils/money.dart';
import 'models.dart';
import 'store.dart';
import 'features/help/usage_guide_screen.dart';
import 'features/my_stock/product_edit_sheet.dart';
import 'features/shop_invoices/shop_invoices_screen.dart';
import 'shared_widgets/app_widgets.dart';
import 'update_ui.dart';
import 'widgets.dart';

// ================= الدخول =================
class AuthScreen extends StatefulWidget {
  final AppController c;
  const AuthScreen({super.key, required this.c});
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final email = TextEditingController();
  final password = TextEditingController();
  bool busy = false;
  bool isSignUp = false;
  bool showPassword = false;

  Future<void> _submit() async {
    if (email.text.trim().isEmpty || password.text.isEmpty) {
      showMsg(context, 'اكتب الإيميل والباسورد', error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    final err = isSignUp
        ? await widget.c.signUp(email.text, password.text)
        : await widget.c.signIn(email.text, password.text);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) showMsg(context, err, error: true);
  }

  Future<void> _google() async {
    if (busy) return;
    setState(() => busy = true);
    final err = await widget.c.signInWithGoogle();
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) showMsg(context, err, error: true);
  }

  Future<void> _forgot() async {
    if (busy) return;
    setState(() => busy = true);
    final err = await widget.c.resetPassword(email.text);
    if (!mounted) return;
    setState(() => busy = false);
    showMsg(context, err ?? 'بعتنا رابط تغيير الباسورد على إيميلك',
        error: err != null);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                      child: Image.asset('assets/logo.png',
                          width: 120,
                          height: 120,
                          errorBuilder: (_, __, ___) =>
                              const Icon(Icons.broken_image_outlined))),
                  const SizedBox(height: 12),
                  Text('عهدة',
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .displaySmall
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const Text(
                      'عربية المندوب وحساب المورد في مكان واحد، من غير كراسة سجلات',
                      textAlign: TextAlign.center),
                  const SizedBox(height: 28),
                  BusyOutlinedButton(
                    busy: busy,
                    onPressed: _google,
                    icon: const CircleAvatar(
                      radius: 13,
                      backgroundColor: Colors.white,
                      child: Text('G',
                          style: TextStyle(
                              color: Color(0xFF4285F4),
                              fontWeight: FontWeight.bold)),
                    ),
                    label: Text(busy ? 'جارٍ التأكيد…' : 'متابعة بحساب جوجل'),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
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
                    decoration: const InputDecoration(
                        labelText: 'الإيميل',
                        prefixIcon: Icon(Icons.mail_outline)),
                  ),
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
                  ),
                  if (!isSignUp)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton(
                          onPressed: busy ? null : _forgot,
                          child: const Text('نسيت الباسورد؟')),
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
                  ),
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
                        builder: (_) => UpdateSettingsPage(c: widget.c),
                      ),
                    ),
                    icon: const Icon(Icons.system_update_outlined),
                    label:
                        Text('التحديثات • ${widget.c.currentAppVersion.full}'),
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

// ================= إنشاء/انضمام نشاط =================
class OnboardingScreen extends StatefulWidget {
  final AppController c;
  const OnboardingScreen({super.key, required this.c});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final name = TextEditingController();
  final bizName = TextEditingController();
  final code = TextEditingController();
  bool busy = false;

  Future<void> _run(Future<String?> Function() fn) async {
    if (name.text.trim().isEmpty) {
      showMsg(context, 'اكتب اسمك الأول', error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    final err = await fn();
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) showMsg(context, err, error: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ابدأ مع عهدة')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'اسمك')),
          const SizedBox(height: 24),
          if (!widget.c.canCreateBusiness)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                    'حسابك لسه مش مربوط بنشاط. لو المدير ضاف إيميلك كموزع، اقفل التطبيق وافتحه وهتلاقي نشاطك. أو اكتب كود الدعوة تحت.'),
              ),
            ),
          if (widget.c.canCreateBusiness)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('أنا المدير / المورد',
                        style: Theme.of(context).textTheme.titleLarge),
                    const Text(
                        'اعمل نشاطك، ضيف منتجاتك، وادعُ المندوبين بكود دعوة.'),
                    const SizedBox(height: 12),
                    TextField(
                        controller: bizName,
                        decoration: const InputDecoration(
                            labelText: 'اسم النشاط / المخزن')),
                    const SizedBox(height: 12),
                    BusyFilledButton(
                      busy: busy || widget.c.isBusy('create-business'),
                      onPressed: () => _run(() => widget.c.createBusiness(
                          bizName.text.trim(), name.text.trim())),
                      icon: const Icon(Icons.storefront_outlined),
                      label: Text(busy || widget.c.isBusy('create-business')
                          ? 'جارٍ التأكيد…'
                          : 'اعمل النشاط'),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('أنا المندوب',
                      style: Theme.of(context).textTheme.titleLarge),
                  const Text('اكتب كود الدعوة اللي المورد بعتهولك.'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: code,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(labelText: 'كود الدعوة'),
                  ),
                  const SizedBox(height: 12),
                  BusyFilledButton(
                    busy: busy || widget.c.isBusy('join-business'),
                    onPressed: () => _run(() =>
                        widget.c.joinBusiness(code.text, name.text.trim())),
                    icon: const Icon(Icons.key_outlined),
                    label: Text(busy || widget.c.isBusy('join-business')
                        ? 'جارٍ التأكيد…'
                        : 'انضم للنشاط'),
                  ),
                ],
              ),
            ),
          ),
          BusyTextButton(
              busy: widget.c.signingOut,
              onPressed: widget.c.signOut,
              icon: const Icon(Icons.logout),
              label:
                  Text(widget.c.signingOut ? 'جارٍ التأكيد…' : 'تسجيل خروج')),
        ],
      ),
    );
  }
}

// ================= الهيكل الرئيسي =================
class Shell extends StatefulWidget {
  final AppController c;
  const Shell({super.key, required this.c});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int index = 0;
  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    if (c.business == null && c.isSuperAdmin) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('عهدة — إدارة المنصة'),
          actions: [
            BusyIconButton(
                busy: c.signingOut,
                tooltip: 'تسجيل خروج',
                icon: const Icon(Icons.logout),
                onPressed: c.signOut),
          ],
        ),
        body: AdminPage(c: c),
      );
    }
    final pages = [
      HomePage(c: c),
      CarPage(c: c),
      MovementsPage(c: c),
      DailyPage(c: c),
      MorePage(c: c),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(c.business?.name ?? 'عهدة',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            Text('${c.me?.displayName ?? ''} • ${c.me?.role.label ?? ''}',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        actions: [
          if (!c.demoMode)
            Icon(
              c.pendingOps > 0 || !c.online
                  ? Icons.cloud_off_outlined
                  : Icons.cloud_done_outlined,
              color:
                  c.pendingOps > 0 || !c.online ? Colors.orange.shade800 : null,
            ),
          IconButton(
            icon: Icon(c.themeMode == ThemeMode.dark
                ? Icons.light_mode_outlined
                : Icons.dark_mode_outlined),
            onPressed: c.toggleTheme,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: c.refresh,
        child: pages[index],
      ),
      floatingActionButton: index == 0
          ? FloatingActionButton.extended(
              onPressed: () => c.isSupplier
                  ? Navigator.push(context,
                      MaterialPageRoute(builder: (_) => CreateLoadPage(c: c)))
                  : Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => RecordMovementPage(c: c))),
              icon: Icon(c.isSupplier
                  ? Icons.add_box_outlined
                  : Icons.shopping_bag_outlined),
              label: Text(c.isSupplier ? 'تحميل جديد' : 'سجّل بيع'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: [
          const NavigationDestination(
              icon: Icon(Icons.home_outlined), label: 'الرئيسية'),
          NavigationDestination(
              icon: const Icon(Icons.local_shipping_outlined),
              label: c.isSupplier ? 'المندوبون' : 'عربيتي'),
          const NavigationDestination(
              icon: Icon(Icons.receipt_long_outlined), label: 'الحركات'),
          const NavigationDestination(
              icon: Icon(Icons.calendar_month_outlined), label: 'اليومية'),
          const NavigationDestination(
              icon: Icon(Icons.more_horiz), label: 'المزيد'),
        ],
      ),
    );
  }
}

// ================= الرئيسية =================
class HomePage extends StatelessWidget {
  final AppController c;
  const HomePage({super.key, required this.c});

  @override
  Widget build(BuildContext context) {
    if (c.isSupplier) return _supplierHome(context);
    return _repHome(context);
  }

  Widget _repHome(BuildContext context) {
    final repId = c.me!.userId;
    final totals = c.dayTotals(repId, cairoNow());
    final pending = c.pendingLoadsFor(repId);
    final balances = c.balancesFor(repId);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (pending.isNotEmpty) ...[
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('فيه تحميل مستني تأكيدك',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const Text('مش هيتحسب في عهدتك إلا لما تأكد الاستلام.'),
                  for (final l in pending)
                    LoadTile(c: c, load: l, showRep: false),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.25,
          children: [
            StatCard(
                label: 'باع النهارده (قطعة)',
                value: fmtQty(totals['sold']!),
                icon: Icons.shopping_bag_outlined),
            StatCard(
                label: 'باقي في العربية',
                value: fmtQty(totals['remaining']!),
                icon: Icons.local_shipping_outlined),
            StatCard(
                label: 'نقدي النهارده',
                value: fmtMoney((totals['cash_piasters'] ?? 0).toInt()),
                icon: Icons.payments_outlined),
            StatCard(
                label: 'آجل النهارده',
                value: fmtMoney((totals['credit_piasters'] ?? 0).toInt()),
                icon: Icons.schedule_outlined,
                color: Colors.orange.shade800),
          ],
        ),
        const SectionTitle('اللي في عربيتك دلوقتي'),
        if (balances.isEmpty)
          const EmptyState(
              icon: Icons.local_shipping_outlined,
              title: 'العربية فاضية',
              subtitle: 'لما المورد يحمّلك وتأكد الاستلام، البضاعة هتظهر هنا.')
        else
          for (final e in balances.entries)
            Card(
              child: ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(e.key.name),
                trailing: Text('${fmtQty(e.value)} ${e.key.unit}',
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
            ),
      ],
    );
  }

  Widget _supplierHome(BuildContext context) {
    final today = cairoNow();
    var sold = 0, cash = 0, credit = 0;
    for (final r in c.reps) {
      final t = c.dayTotals(r.userId, today);
      sold += (t['sold'] ?? 0).toInt();
      cash += (t['cash_piasters'] ?? 0).toInt();
      credit += (t['credit_piasters'] ?? 0).toInt();
    }
    final pendingAll =
        c.loads.where((l) => l.status == LoadStatus.pending).toList();
    final pendingClosings =
        c.closings.where((x) => x.status == ClosingStatus.submitted).length;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.25,
          children: [
            StatCard(
                label: 'اتباع النهارده (قطعة)',
                value: fmtQty(sold),
                icon: Icons.shopping_bag_outlined),
            StatCard(
                label: 'مندوبين',
                value: '${c.reps.length}',
                icon: Icons.people_outline),
            StatCard(
                label: 'نقدي النهارده',
                value: fmtMoney(cash),
                icon: Icons.payments_outlined),
            StatCard(
                label: 'آجل النهارده',
                value: fmtMoney(credit),
                icon: Icons.schedule_outlined,
                color: Colors.orange.shade800),
          ],
        ),
        if (pendingClosings > 0)
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: ListTile(
              leading: const Icon(Icons.fact_check_outlined),
              title: Text('فيه $pendingClosings إقفال مستني مراجعتك'),
              subtitle:
                  const Text('افتح تبويب الإقفال للاعتماد أو الإرجاع بملاحظة'),
            ),
          ),
        const SectionTitle('تحميلات مستنية تأكيد المندوب'),
        if (pendingAll.isEmpty)
          const EmptyState(
              icon: Icons.done_all,
              title: 'مفيش تحميلات معلّقة',
              subtitle: 'كل التحميلات اتأكد استلامها.')
        else
          for (final l in pendingAll) LoadTile(c: c, load: l, showRep: true),
        const SectionTitle('المندوبون والعربيات'),
        if (c.reps.isEmpty)
          EmptyState(
              icon: Icons.people_outline,
              title: 'لسه مفيش مندوبين',
              subtitle:
                  'ابعت كود الدعوة ${c.business?.inviteCode ?? ''} للمندوب عشان ينضم.')
        else
          for (final r in c.reps) RepSummaryTile(c: c, rep: r),
      ],
    );
  }
}

class RepSummaryTile extends StatelessWidget {
  final AppController c;
  final Member rep;
  const RepSummaryTile({super.key, required this.c, required this.rep});
  @override
  Widget build(BuildContext context) {
    final balances = c.balancesFor(rep.userId);
    final total = balances.values.fold(0, (s, v) => s + v);
    final soldToday = c.dayTotals(rep.userId, cairoNow())['sold']!;
    return Card(
      child: ExpansionTile(
        leading: const CircleAvatar(child: Icon(Icons.person_outline)),
        title: Text(rep.displayName,
            style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(
            'باع النهارده ${fmtQty(soldToday)} • باقي في العربية ${fmtQty(total)}'),
        children: [
          if (balances.isEmpty)
            const ListTile(title: Text('العربية فاضية'))
          else
            for (final e in balances.entries)
              ListTile(
                dense: true,
                title: Text(e.key.name),
                trailing: Text('${fmtQty(e.value)} ${e.key.unit}',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16)),
              ),
        ],
      ),
    );
  }
}

class LoadTile extends StatelessWidget {
  final AppController c;
  final LoadOrder load;
  final bool showRep;
  const LoadTile(
      {super.key, required this.c, required this.load, required this.showRep});
  @override
  Widget build(BuildContext context) {
    final canConfirm = !c.isSupplier &&
        load.status == LoadStatus.pending &&
        load.repId == c.me!.userId;
    final canCancel = c.isSupplier && load.status == LoadStatus.pending;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    showRep
                        ? 'تحميل لـ${c.memberName(load.repId)}'
                        : 'تحميل جديد',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
                if (c.isBusy('load-confirm-${load.id}') ||
                    c.isBusy('load-cancel-${load.id}'))
                  const PendingConfirmationChip()
                else
                  Chip(
                      label: Text(load.status.label),
                      visualDensity: VisualDensity.compact),
              ],
            ),
            Text('${fmtDate(load.createdAt)} • ${fmtTime(load.createdAt)}',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 6),
            for (final i in load.items)
              Row(
                children: [
                  Expanded(
                      child: Text(c.productById(i.productId)?.name ?? 'منتج')),
                  Text(
                      '${fmtQty(i.quantity)} ${c.productById(i.productId)?.unit ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ],
              ),
            if (load.note != null && load.note!.isNotEmpty)
              Text('ملاحظة: ${load.note}'),
            if (canConfirm) ...[
              const SizedBox(height: 10),
              BusyFilledButton(
                busy: c.isBusy('load-confirm-${load.id}'),
                onPressed: () async {
                  final ok = await confirmDialog(
                      context,
                      'تأكيد الاستلام',
                      'متأكد إنك استلمت الكميات دي كلها في العربية؟',
                      'أيوه، استلمت');
                  if (!ok || !context.mounted) return;
                  final err = await c.confirmLoad(load);
                  if (context.mounted) {
                    showMsg(
                        context, err ?? 'اتأكد الاستلام، البضاعة بقت في عهدتك',
                        error: err != null);
                  }
                },
                icon: const Icon(Icons.check),
                label: Text(c.isBusy('load-confirm-${load.id}')
                    ? 'جارٍ التأكيد…'
                    : 'استلمت التحميل'),
              ),
            ],
            if (canCancel)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: BusyTextButton(
                  busy: c.isBusy('load-cancel-${load.id}'),
                  onPressed: () async {
                    final ok = await confirmDialog(
                        context,
                        'إلغاء التحميل',
                        'التحميل ده لسه المندوب ما أكدوش. تلغيه؟',
                        'إلغاء التحميل');
                    if (!ok || !context.mounted) return;
                    final err = await c.cancelLoad(load);
                    if (context.mounted && err != null) {
                      showMsg(context, err, error: true);
                    }
                  },
                  icon: const Icon(Icons.cancel_outlined),
                  label: Text(c.isBusy('load-cancel-${load.id}')
                      ? 'جارٍ التأكيد'
                      : 'إلغاء التحميل'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ================= العربية / المندوبون =================
class CarPage extends StatelessWidget {
  final AppController c;
  const CarPage({super.key, required this.c});
  @override
  Widget build(BuildContext context) {
    if (c.isSupplier) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SectionTitle('عربيات المندوبين'),
          if (c.reps.isEmpty)
            const EmptyState(
                icon: Icons.people_outline,
                title: 'مفيش مندوبين لسه',
                subtitle: 'ادعُ مندوب بكود الدعوة من تبويب المزيد.')
          else
            for (final r in c.reps) RepSummaryTile(c: c, rep: r),
          const SectionTitle('كل التحميلات'),
          if (c.loads.isEmpty)
            const EmptyState(
                icon: Icons.add_box_outlined,
                title: 'مفيش تحميلات',
                subtitle: 'اعمل أول تحميل من زرار «تحميل جديد».')
          else
            for (final l in c.loads) LoadTile(c: c, load: l, showRep: true),
        ],
      );
    }
    final repId = c.me!.userId;
    final balances = c.balancesFor(repId);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SectionTitle('رصيد العربية'),
        if (balances.isEmpty)
          const EmptyState(
              icon: Icons.local_shipping_outlined,
              title: 'العربية فاضية',
              subtitle: 'استنى تحميل من المورد وأكّد استلامه.')
        else
          for (final e in balances.entries)
            Card(
              child: ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(e.key.name),
                subtitle: e.key.salePricePiasters != null
                    ? Text(
                        'سعر البيع ${fmtMoney(e.key.salePricePiasters!)} / ${e.key.unit}')
                    : null,
                trailing: Text(fmtQty(e.value),
                    style: Theme.of(context)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
            ),
        const SectionTitle('تحميلاتي'),
        for (final l in c.loads.where((l) => l.repId == repId))
          LoadTile(c: c, load: l, showRep: false),
      ],
    );
  }
}

// ================= الحركات =================
class MovementsPage extends StatelessWidget {
  final AppController c;
  const MovementsPage({super.key, required this.c});
  @override
  Widget build(BuildContext context) {
    final list = c.isSupplier
        ? c.movements
        : c.movements.where((m) => m.repId == c.me!.userId).toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Expanded(child: SectionTitle('سجل الحركات')),
            // المندوب على عربيته، ومدير النشاط على عربية مندوب
            // يختاره (تسوية/مرتجع/تالف) — السوبر لوحده مالوش
            // حركة عند السيرفر فما يظهرلوش الزر.
            if (!c.isSupplier || c.isManagerOnly)
              FilledButton.tonalIcon(
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => RecordMovementPage(c: c))),
                icon: const Icon(Icons.add),
                label: const Text('حركة جديدة'),
              ),
          ],
        ),
        if (c.pendingOps > 0)
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: ListTile(
              leading: const Icon(Icons.cloud_off_outlined),
              title: Text('${c.pendingOps} حركة مستنية المزامنة'),
              subtitle: const Text('هتتبعت لوحدها أول ما النت يرجع'),
            ),
          ),
        if (list.isEmpty)
          const EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'مفيش حركات لسه',
              subtitle: 'أول بيع أو مرتجع هيظهر هنا.')
        else
          for (final m in list) MovementTile(c: c, m: m),
      ],
    );
  }
}

class MovementTile extends StatelessWidget {
  final AppController c;
  final Movement m;
  const MovementTile({super.key, required this.c, required this.m});
  @override
  Widget build(BuildContext context) {
    final p = c.productById(m.productId);
    final reversed = c.isReversed(m);
    final canReverse = !reversed &&
        !m.isSyncRejected &&
        m.type != MovementType.reversal &&
        m.orderId == null &&
        !m.pendingSync &&
        (c.isSupplier ||
            (m.repId == c.me!.userId && m.type != MovementType.adjustment));
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor:
              movementColor(context, m.type).withValues(alpha: 0.15),
          child:
              Icon(movementIcon(m.type), color: movementColor(context, m.type)),
        ),
        title: Text('${m.type.label} — ${p?.name ?? ''}',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                decoration: reversed ? TextDecoration.lineThrough : null)),
        subtitle: Text([
          if (c.isSupplier) c.memberName(m.repId),
          '${fmtDate(m.createdAt)} ${fmtTime(m.createdAt)}',
          if (m.customerName != null && m.customerName!.isNotEmpty)
            m.customerName!,
          if (m.paymentType == 'cash') 'نقدي',
          if (m.paymentType == 'credit') 'آجل',
          if (m.pendingSync) 'مستنية مزامنة',
          if (m.isSyncRejected) 'اترفضت في المزامنة — أثرها مش محسوب',
          if (c.isBusy('movement-reverse-${m.id}')) 'جارٍ التأكيد',
          if (reversed) 'ملغاة بحركة عكسية',
        ].join(' • ')),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text('${fmtQty(m.quantity)} ${p?.unit ?? ''}',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            if (m.totalPiastersCalc > 0) Text(fmtMoney(m.totalPiastersCalc)),
            if (c.isBusy('movement-reverse-${m.id}'))
              const PendingConfirmationChip(),
          ],
        ),
        onTap: canReverse && !c.isBusy('movement-reverse-${m.id}')
            ? () async {
                final ok = await confirmDialog(
                    context,
                    'إلغاء الحركة',
                    'هيتعمل حركة عكسية تلغي أثرها، والأصلية هتفضل باينة في السجل.',
                    'إلغاء الحركة');
                if (!ok || !context.mounted) return;
                final err = await c.reverseMovement(m, null);
                if (context.mounted) {
                  showMsg(context, err ?? 'اتلغت الحركة', error: err != null);
                }
              }
            : null,
      ),
    );
  }
}

// ================= تسجيل حركة =================
class RecordMovementPage extends StatefulWidget {
  final AppController c;
  const RecordMovementPage({super.key, required this.c});
  @override
  State<RecordMovementPage> createState() => _RecordMovementPageState();
}

class _RecordMovementPageState extends State<RecordMovementPage> {
  MovementType type = MovementType.customerReturn;
  String? selectedRepId;
  Product? product;
  double qty = 1;
  bool adjustmentDecrease = false;
  String payment = 'cash';
  final customer = TextEditingController();
  final note = TextEditingController();
  final amount = TextEditingController();
  final search = TextEditingController();
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    // مدير النشاط يسجّل على عربية مندوب نشط يختاره (التسوية
    // بتاعته أصلًا وكانت غير قابلة للوصول)، والمندوب على عربيته.
    final activeReps = c.members
        .where((m) => m.role == Role.rep && m.active)
        .toList();
    final repId = c.isManagerOnly
        ? (activeReps.any((m) => m.userId == selectedRepId)
            ? selectedRepId!
            : (activeReps.isEmpty ? c.me!.userId : activeReps.first.userId))
        : c.me!.userId;
    final q = search.text.trim();
    // المرتجع/التالف/التسوية مسموحة على صنف موقوف لسه في العربية
    // (السيرفر يمنع بيعه بس) — إخفاؤه هنا كان يقفل باب إرجاعه.
    final products = c.products
        .where((p) =>
            (p.active || c.balance(repId, p.id) != 0) && p.matches(q))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('تسجيل حركة')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (c.isManagerOnly) ...[
            if (activeReps.isEmpty)
              const EmptyState(
                  icon: Icons.people_outline,
                  title: 'مفيش مندوب نشط',
                  subtitle: 'الحركة بتتسجل على عربية مندوب نشط.')
            else
              DropdownButtonFormField<String>(
                value: repId,
                decoration: const InputDecoration(
                    labelText: 'عربية المندوب',
                    prefixIcon: Icon(Icons.local_shipping_outlined)),
                items: [
                  for (final m in activeReps)
                    DropdownMenuItem(
                        value: m.userId, child: Text(m.displayName)),
                ],
                onChanged: (v) => setState(() => selectedRepId = v),
              ),
            const SizedBox(height: 16),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in [
                MovementType.customerReturn,
                MovementType.supplierReturn,
                MovementType.damaged,
                if (c.isManagerOnly) MovementType.adjustment
              ])
                ChoiceChip(
                  label: Text(t.label),
                  selected: type == t,
                  onSelected: (_) => setState(() => type = t),
                ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
                labelText: 'دوّر بالاسم أو الكود P-001',
                prefixIcon: Icon(Icons.search)),
          ),
          const SizedBox(height: 8),
          if (products.isEmpty)
            const EmptyState(
                icon: Icons.search_off,
                title: 'مفيش منتج بالاسم ده',
                subtitle: 'جرّب كلمة تانية.')
          else
            for (final p in products)
              Card(
                color: product?.id == p.id
                    ? Theme.of(context).colorScheme.primaryContainer
                    : null,
                child: ListTile(
                  title: Text('${p.displayCode} • ${p.name}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                      // المتاح بعد البيع المعلّق، مش الرصيد الخام:
                      // حد التسجيل نفسه بيتحسب على المتاح.
                      'في العربية ${fmtQty(c.availablePieces(repId, p.id))} قطعة'
                      '${p.active ? '' : ' • موقوف — ما يتباعش'}'
                      '${p.salePricePiasters != null ? ' • ${fmtMoney(p.salePricePiasters!)}' : ''}'),
                  trailing: product?.id == p.id
                      ? const Icon(Icons.check_circle)
                      : null,
                  onTap: () => setState(() => product = p),
                ),
              ),
          if (product != null) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                const Expanded(
                    child: Text('الكمية بالقطعة',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold))),
                QtyStepper(
                    value: qty, onChanged: (v) => setState(() => qty = v)),
              ],
            ),
            if (type == MovementType.adjustment) ...[
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                      value: false,
                      label: Text('زيادة في العربية'),
                      icon: Icon(Icons.add)),
                  ButtonSegment(
                      value: true,
                      label: Text('نقصان من العربية'),
                      icon: Icon(Icons.remove)),
                ],
                selected: {adjustmentDecrease},
                onSelectionChanged: (s) =>
                    setState(() => adjustmentDecrease = s.first),
              ),
            ],
            if (type == MovementType.sale) ...[
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                      value: 'cash',
                      label: Text('نقدي'),
                      icon: Icon(Icons.payments_outlined)),
                  ButtonSegment(
                      value: 'credit',
                      label: Text('آجل'),
                      icon: Icon(Icons.schedule_outlined)),
                ],
                selected: {payment},
                onSelectionChanged: (s) => setState(() => payment = s.first),
              ),
            ],
            if (type == MovementType.collection) ...[
              const SizedBox(height: 12),
              TextField(
                controller: amount,
                keyboardType: TextInputType.number,
                decoration:
                    const InputDecoration(labelText: 'مبلغ التحصيل (جنيه)'),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
                controller: customer,
                decoration:
                    const InputDecoration(labelText: 'اسم العميل (اختياري)')),
            const SizedBox(height: 12),
            TextField(
                controller: note,
                decoration:
                    const InputDecoration(labelText: 'ملاحظة (اختياري)')),
            const SizedBox(height: 20),
            BusyFilledButton(
              busy: busy,
              onPressed: () async {
                if (busy) return;
                setState(() => busy = true);
                final err = await c.recordMovement(
                  repId: repId,
                  product: product!,
                  type: type,
                  quantity:
                      type == MovementType.adjustment && adjustmentDecrease
                          ? -qty
                          : qty,
                  paymentType: null,
                  customerName: customer.text.trim().isEmpty
                      ? null
                      : customer.text.trim(),
                  note: note.text.trim().isEmpty ? null : note.text.trim(),
                  amountPiasters: null,
                );
                if (!context.mounted) return;
                setState(() => busy = false);
                if (err != null) {
                  showMsg(context, err, error: true);
                } else {
                  showMsg(context, 'اتسجلت ${type.label}');
                  Navigator.pop(context);
                }
              },
              icon: const Icon(Icons.check),
              label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل ${type.label}'),
            ),
          ],
        ],
      ),
    );
  }
}

// ================= تحميل جديد =================
class CreateLoadPage extends StatefulWidget {
  final AppController c;
  const CreateLoadPage({super.key, required this.c});
  @override
  State<CreateLoadPage> createState() => _CreateLoadPageState();
}

class _CreateLoadPageState extends State<CreateLoadPage> {
  Member? rep;
  final Map<String, int> quantities = {}; // productId -> quantity_units
  final Map<String, String> selectedUnit = {};
  final note = TextEditingController();
  final search = TextEditingController();
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final q = search.text.trim();
    final products = c.activeProducts.where((p) => p.matches(q)).toList();
    final selected = quantities.entries.where((e) => e.value > 0).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('تحميل عربية')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('المندوب',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (c.reps.isEmpty)
            const EmptyState(
                icon: Icons.people_outline,
                title: 'مفيش مندوبين',
                subtitle: 'ادعُ مندوب الأول بكود الدعوة.')
          else
            Wrap(
              spacing: 8,
              children: [
                for (final r in c.reps)
                  ChoiceChip(
                    label: Text(r.displayName),
                    selected: rep?.userId == r.userId,
                    onSelected: (_) => setState(() => rep = r),
                  ),
              ],
            ),
          const SizedBox(height: 16),
          TextField(
            controller: search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
                labelText: 'دوّر بالاسم أو الكود P-001',
                prefixIcon: Icon(Icons.search)),
          ),
          const SizedBox(height: 8),
          if (products.isEmpty)
            const EmptyState(
                icon: Icons.inventory_2_outlined,
                title: 'مفيش منتجات',
                subtitle: 'ضيف منتجاتك من تبويب المزيد.')
          else
            for (final p in products)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text('${p.displayCode} • ${p.name}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold))),
                        QtyStepper(
                          value: (quantities[p.id] ?? 0).toDouble(),
                          onChanged: (v) =>
                              setState(() => quantities[p.id] = v.round()),
                        ),
                      ]),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final u in c.unitsFor(p))
                          ChoiceChip(
                            label:
                                Text('${u.unitName} = ${u.piecesPerUnit} قطعة'),
                            selected: (selectedUnit[p.id] ??
                                    c.unitsFor(p).first.id) ==
                                u.id,
                            onSelected: (_) =>
                                setState(() => selectedUnit[p.id] = u.id),
                          ),
                      ]),
                      if ((quantities[p.id] ?? 0) > 0)
                        Text(
                            '= ${(quantities[p.id] ?? 0) * (c.unitsFor(p).where((u) => u.id == selectedUnit[p.id]).firstOrNull ?? c.unitsFor(p).first).piecesPerUnit} قطعة في العهدة'),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: 12),
          TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)')),
          const SizedBox(height: 20),
          BusyFilledButton(
            busy: busy,
            onPressed: rep == null || selected.isEmpty
                ? null
                : () async {
                    if (busy) return;
                    setState(() => busy = true);
                    final err = await c.createLoad(
                      rep!.userId,
                      selected.map((e) {
                        final product = c.productById(e.key)!;
                        final unit = c
                                .unitsFor(product)
                                .where((u) => u.id == selectedUnit[e.key])
                                .firstOrNull ??
                            c.unitsFor(product).first;
                        return LoadItem(
                          productId: e.key,
                          quantity: e.value * unit.piecesPerUnit,
                          unitId: unit.isSynthetic ? null : unit.id,
                          unitName: unit.unitName,
                          quantityUnits: e.value,
                        );
                      }).toList(),
                      note.text.trim().isEmpty ? null : note.text.trim(),
                    );
                    if (!context.mounted) return;
                    setState(() => busy = false);
                    if (err != null) {
                      showMsg(context, err, error: true);
                    } else {
                      showMsg(context,
                          'اتبعت التحميل لـ${rep!.displayName}، مستني تأكيده');
                      Navigator.pop(context);
                    }
                  },
            icon: const Icon(Icons.local_shipping_outlined),
            label: Text(busy
                ? 'جارٍ التأكيد…'
                : selected.isEmpty
                    ? 'اختار كميات الأول'
                    : 'ابعت التحميل (${selected.length} صنف)'),
          ),
        ],
      ),
    );
  }
}

// ================= الإقفال =================
class ClosingPage extends StatelessWidget {
  final AppController c;
  const ClosingPage({super.key, required this.c});

  @override
  Widget build(BuildContext context) {
    if (c.isManager) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SectionTitle('إقفالات المندوبين'),
          if (c.closings.isEmpty)
            const EmptyState(
                icon: Icons.fact_check_outlined,
                title: 'مفيش إقفالات لسه',
                subtitle: 'لما المندوب يقفل يوميته هتظهر هنا للمراجعة.')
          else
            for (final x in c.closings) ClosingTile(c: c, closing: x),
        ],
      );
    }
    final repId = c.me!.userId;
    final totals = c.dayTotals(repId, cairoNow());
    final mine = c.closings.where((x) => x.repId == repId).toList();
    // تقفيل النهارده لو اتبعت أو اتعتمد: الزر يتعطّل ويعرض الحالة بدل
    // ما يفتح حوار ملاحظة وبعدين الإرسال يترفض. المرجّع بس يسمح
    // بإعادة الإرسال (نفس قاعدة closingSubmittedToday في المتجر).
    final todayClosing = mine
        .where((x) =>
            sameDay(x.date, cairoNow()) && x.status != ClosingStatus.returned)
        .firstOrNull;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionTitle('إقفال النهارده ${fmtDate(cairoNow())}'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _row('اتحمّل واستلمت', '${fmtQty(totals['loaded']!)} قطعة'),
                _row('اتباع', '${fmtQty(totals['sold']!)} قطعة'),
                _row('مرتجع من عملاء',
                    '${fmtQty(totals['customer_return']!)} قطعة'),
                _row('مرتجع للمورد',
                    '${fmtQty(totals['supplier_return']!)} قطعة'),
                _row('تالف', '${fmtQty(totals['damaged']!)} قطعة'),
                const Divider(),
                _row('باقي في العربية', '${fmtQty(totals['remaining']!)} قطعة',
                    bold: true),
                _row('كاش إجمالي',
                    fmtMoney((totals['cash_piasters'] ?? 0).toInt())),
                _row('تحويل (مش بيتخصم منه مصاريف)',
                    fmtMoney((totals['transfer_piasters'] ?? 0).toInt())),
                _row('مصاريف تتخصم من الكاش',
                    fmtMoney((totals['expenses_piasters'] ?? 0).toInt())),
                _row('صافي كاش مستحق',
                    fmtMoney((totals['closing_cash_piasters'] ?? 0).toInt()),
                    bold: true),
                _row('آجل', fmtMoney((totals['credit_piasters'] ?? 0).toInt())),
                _row('تحصيل',
                    fmtMoney((totals['collected_piasters'] ?? 0).toInt())),
                if (c.sync.state.pendingCount > 0 ||
                    c.sync.rejected.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    c.sync.rejected.isNotEmpty
                        ? '⚠️ فيه ${c.sync.rejected.length} عملية مرفوضة — راجعها من السجل قبل التقفيل عشان الأرقام تبقى صح.'
                        : '⚠️ فيه ${c.sync.state.pendingCount} عملية لسه ما اتزامنتش — الأرقام دي محلية، والتقفيل الرسمي هيتحسب بعد وصولها للسيرفر.',
                    style: const TextStyle(
                        color: AppColors.amber, fontWeight: FontWeight.w700),
                  ),
                ],
                const SizedBox(height: 8),
                const Text('باقي كل صنف في العربية:',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                if (c.balancesFor(repId).isEmpty)
                  const Text('العربية فاضية')
                else
                  for (final e in c.balancesFor(repId).entries)
                    _row('${e.key.displayCode} • ${e.key.name}',
                        '${fmtQty(e.value)} قطعة'),
                const SizedBox(height: 8),
                Text(todayClosing == null
                    ? 'إرسال التقفيل يقفل يومك لحد ما المدير يرجّعه.'
                    : todayClosing.status == ClosingStatus.approved
                        ? 'تقفل النهارده اتعتمد خلاص — مفيش إرسال تاني النهارده.'
                        : 'تقفل النهارده اتبعت — اليوم مقفول لحد مراجعة المدير.'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        BusyFilledButton(
          busy: c.isBusyPrefix('closing-submit-'),
          onPressed: todayClosing != null
              ? null
              : () async {
                  final noteCtrl = TextEditingController();
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('إقفال اليومية'),
                      content: TextField(
                        controller: noteCtrl,
                        decoration: const InputDecoration(
                            labelText: 'ملاحظة / فروقات (اختياري)'),
                        maxLines: 3,
                      ),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('رجوع')),
                        FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('ابعت الإقفال')),
                      ],
                    ),
                  );
                  if (ok != true || !context.mounted) return;
                  final err = await c.submitClosing(noteCtrl.text.trim().isEmpty
                      ? null
                      : noteCtrl.text.trim());
                  if (context.mounted) {
                    showMsg(context, err ?? 'اتبعت الإقفال للمورد',
                        error: err != null);
                  }
                },
          icon: const Icon(Icons.fact_check_outlined),
          label: Text(c.isBusyPrefix('closing-submit-')
              ? 'جارٍ التأكيد…'
              : todayClosing == null
                  ? 'اقفل اليومية وابعتها للمورد'
                  : todayClosing.status == ClosingStatus.approved
                      ? 'تقفل النهارده معتمد خلاص'
                      : 'التقفيل اتبعت — بانتظار مراجعة المدير'),
        ),
        const SectionTitle('إقفالاتي اللي فاتت'),
        if (mine.isEmpty)
          const EmptyState(
              icon: Icons.history,
              title: 'مفيش إقفالات سابقة',
              subtitle: 'أول إقفال هيظهر هنا بحالته.')
        else
          for (final x in mine) ClosingTile(c: c, closing: x),
      ],
    );
  }

  Widget _row(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(value,
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.w600,
                  fontSize: 16)),
        ],
      ),
    );
  }
}

class ClosingTile extends StatelessWidget {
  final AppController c;
  final DayClosing closing;
  const ClosingTile({super.key, required this.c, required this.closing});

  int _t(String k) => (closing.totals[k] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final canReview = c.isSupplier && closing.status == ClosingStatus.submitted;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                      '${c.memberName(closing.repId)} • ${fmtDate(closing.date)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 16)),
                ),
                if (closing.needsReapproval)
                  const Chip(
                      avatar: Icon(Icons.warning_amber_outlined, size: 16),
                      label: Text('يحتاج إعادة اعتماد'),
                      visualDensity: VisualDensity.compact),
                if (c.isBusy('closing-review-${closing.id}'))
                  const PendingConfirmationChip()
                else
                  Chip(
                      label: Text(closing.status.label),
                      visualDensity: VisualDensity.compact),
              ],
            ),
            Text('محمّل ${fmtQty(_t('loaded'))} • مباع ${fmtQty(_t('sold'))} • '
                'مرتجع ${fmtQty(_t('customer_return') + _t('supplier_return'))} • '
                'باقي ${fmtQty(_t('remaining'))}'),
            Text(
                'كاش إجمالي ${fmtMoney(_t('gross_cash_piasters'))} • مصاريف ${fmtMoney(_t('expenses_piasters'))} • صافي كاش مستحق ${fmtMoney(_t('net_cash_due_piasters'))}'),
            Text(
                'تحويل ${fmtMoney(_t('transfer_total_piasters'))} • آجل ${fmtMoney(_t('credit_total_piasters'))} • تحصيل ${fmtMoney(_t('collections_total_piasters'))}'),
            Text(
                'مبيعات كاش ${fmtMoney(_t('cash_sales_piasters'))} • مبيعات تحويل ${fmtMoney(_t('transfer_sales_piasters'))} • توصيل كاش ${fmtMoney(_t('delivery_cash_piasters'))} • توصيل تحويل ${fmtMoney(_t('delivery_transfer_piasters'))}'),
            Text(
                'تحصيل كاش ${fmtMoney(_t('collections_cash_piasters'))} • تحصيل تحويل ${fmtMoney(_t('collections_transfer_piasters'))} • مصاريف معتمدة ${fmtMoney(_t('expenses_approved_piasters'))} • مصاريف منتظرة ${fmtMoney(_t('expenses_submitted_piasters'))}'),
            if (_t('shop_invoice_cash_piasters') +
                    _t('shop_invoice_transfer_piasters') +
                    _t('shop_invoice_credit_piasters') >
                0)
              Text(
                  'فواتير محلات يدوية متسوية: كاش ${fmtMoney(_t('shop_invoice_cash_piasters'))} • تحويل ${fmtMoney(_t('shop_invoice_transfer_piasters'))} • آجل ${fmtMoney(_t('shop_invoice_credit_piasters'))} (مش من عهدة العربية)'),
            if (closing.totals['custody_snapshot'] is List) ...[
              const SizedBox(height: 8),
              const Text('باقي العربية لكل صنف:',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final raw in closing.totals['custody_snapshot'] as List)
                  if (raw is Map)
                    Chip(
                        label: Text(
                            '${raw['product_name'] ?? ''}: ${fmtQty((raw['balance_pieces'] as num?) ?? 0)} قطعة')),
              ]),
            ],
            if (closing.note != null && closing.note!.isNotEmpty)
              Text('ملاحظة المندوب: ${closing.note}'),
            if (closing.reviewNote != null && closing.reviewNote!.isNotEmpty)
              Text('ملاحظة المورد: ${closing.reviewNote}'),
            if (canReview) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: BusyFilledButton(
                      busy: c.isBusy('closing-review-${closing.id}'),
                      onPressed: () async {
                        final ok = await confirmDialog(
                            context,
                            'اعتماد التقفيل؟',
                            'صافي الكاش المستحق ${fmtMoney(_t('net_cash_due_piasters'))}، والتحويل ${fmtMoney(_t('transfer_total_piasters'))}. راجعت باقي العربية لكل صنف؟',
                            'اعتماد');
                        if (!ok || !context.mounted) return;
                        final err = await c.reviewClosing(closing, true, null);
                        if (context.mounted) {
                          showMsg(context, err ?? 'اعتمدت الإقفال',
                              error: err != null);
                        }
                      },
                      icon: const Icon(Icons.check),
                      label: Text(c.isBusy('closing-review-${closing.id}')
                          ? 'جارٍ التأكيد'
                          : 'اعتماد'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: BusyOutlinedButton(
                      busy: c.isBusy('closing-review-${closing.id}'),
                      onPressed: () async {
                        final noteCtrl = TextEditingController();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('إرجاع الإقفال'),
                            content: TextField(
                              controller: noteCtrl,
                              decoration: const InputDecoration(
                                  labelText:
                                      'سبب الإرجاع / الفرق المطلوب توضيحه'),
                              maxLines: 3,
                            ),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('رجوع')),
                              FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('إرجاع')),
                            ],
                          ),
                        );
                        if (ok != true || !context.mounted) return;
                        if (noteCtrl.text.trim().isEmpty) {
                          showMsg(context,
                              'اكتب سبب الإرجاع عشان المندوب يعرف يصلح إيه',
                              error: true);
                          return;
                        }
                        final err = await c.reviewClosing(
                            closing, false, noteCtrl.text.trim());
                        if (context.mounted) {
                          showMsg(context, err ?? 'رجّعت الإقفال للمندوب',
                              error: err != null);
                        }
                      },
                      icon: const Icon(Icons.undo),
                      label: Text(c.isBusy('closing-review-${closing.id}')
                          ? 'جارٍ التأكيد'
                          : 'إرجاع بملاحظة'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ================= المزيد =================
class MorePage extends StatelessWidget {
  final AppController c;
  const MorePage({super.key, required this.c});

  Future<void> _addProduct(BuildContext context) async {
    final name = TextEditingController();
    final unit = TextEditingController(text: 'قطعة');
    final price = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('منتج جديد'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'اسم المنتج')),
            const SizedBox(height: 10),
            TextField(
                controller: unit,
                decoration:
                    const InputDecoration(labelText: 'الوحدة الأساسية (قطعة)')),
            const SizedBox(height: 10),
            TextField(
              controller: price,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'سعر القطعة (جنيه)'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ضيف المنتج')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    if (name.text.trim().isEmpty) {
      showMsg(context, 'اكتب اسم المنتج', error: true);
      return;
    }
    final parsedPrice = parseOptionalPiasters(price.text);
    if (!parsedPrice.valid) {
      showMsg(context, 'اكتب سعر القطعة صح', error: true);
      return;
    }
    final err = await c.addProduct(
        name.text.trim(),
        unit.text.trim().isEmpty ? 'قطعة' : unit.text.trim(),
        parsedPrice.piasters);
    if (context.mounted) {
      showMsg(context, err ?? 'اتضاف المنتج', error: err != null);
    }
  }

  Future<void> _createInvite(BuildContext context) async {
    final res = await c.managerCreateInviteCode();
    if (!context.mounted) return;
    if (res.error != null || res.code == null) {
      showMsg(context, res.error ?? 'ما قدرناش نعمل كود الدعوة', error: true);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('كود دعوة مندوب'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SelectableText(res.code!,
              style:
                  const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(res.expiresAt == null
              ? 'مرة واحدة وصالح 48 ساعة'
              : 'مرة واحدة وينتهي ${fmtDate(res.expiresAt!)} ${fmtTime(res.expiresAt!)}'),
        ]),
        actions: [
          TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: res.code!));
                Navigator.pop(ctx);
                showMsg(context, 'اتنسخ كود الدعوة');
              },
              child: const Text('نسخ')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('تمام')),
        ],
      ),
    );
  }

  Future<void> _addRepByEmail(BuildContext context) async {
    final email = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة مندوب بإيميله'),
        content: TextField(
          controller: email,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          decoration: const InputDecoration(
            labelText: 'إيميل المندوب',
            helperText:
                'حتى لو لسه ما سجلش، هيرتبط بنشاطك أول ما يدخل بنفس الإيميل.',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ضيف المندوب')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final value = email.text.trim();
    if (!value.contains('@') || !value.contains('.')) {
      showMsg(context, 'اكتب إيميل صحيح', error: true);
      return;
    }
    final err = await c.managerAddRep(value);
    if (context.mounted) {
      showMsg(context, err ?? 'اتضافت دعوة المندوب — هيظهر هنا لحد ما يسجل',
          error: err != null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            leading: Image.asset('assets/logo.png',
                width: 44,
                height: 44,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.broken_image_outlined)),
            title: Text(c.business?.name ?? 'عهدة',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text('${c.me?.displayName} • ${c.me?.role.label}'),
          ),
        ),
        if (c.isSupplier) ...[
          const SectionTitle('دعوة مندوب'),
          Card(
            child: ListTile(
              leading: const Icon(Icons.key_outlined),
              title: const Text('اعمل كود دعوة جديد'),
              subtitle: const Text('للمدير فقط — مرة واحدة وصالح 48 ساعة'),
              trailing: BusyFilledButton(
                busy: c.isBusy('create-invite'),
                onPressed: () => _createInvite(context),
                icon: const Icon(Icons.add),
                label: Text(
                    c.isBusy('create-invite') ? 'جارٍ التأكيد' : 'كود جديد'),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_add_outlined),
              title: const Text('ضيف مندوب بإيميله'),
              subtitle: const Text(
                  'حتى لو لسه ما سجلش — أو استخدم كود الدعوة لو أسهل له'),
              trailing: BusyFilledButton(
                busy: c.isBusyPrefix('admin-manager_add_rep-'),
                onPressed: () => _addRepByEmail(context),
                icon: const Icon(Icons.person_add_outlined),
                label: Text(c.isBusyPrefix('admin-manager_add_rep-')
                    ? 'جارٍ التأكيد'
                    : 'بالإيميل'),
              ),
            ),
          ),
          SectionTitle('الموزعون / المناديب',
              action: BusyFilledButton(
                busy: c.isBusy('create-invite'),
                onPressed: () => _createInvite(context),
                icon: const Icon(Icons.key_outlined),
                label:
                    Text(c.isBusy('create-invite') ? 'جارٍ التأكيد' : 'دعوة'),
              )),
          if (c.reps.isEmpty && c.pendingRepInvites.isEmpty)
            const EmptyState(
                icon: Icons.local_shipping_outlined,
                title: 'مفيش موزعين لسه',
                subtitle: 'اعمل كود دعوة وابعه للمندوب.')
          else ...[
            for (final r in c.reps)
              Card(
                child: ListTile(
                  leading:
                      const CircleAvatar(child: Icon(Icons.person_outline)),
                  title: Text(r.displayName,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                      c.isBusyPrefix('admin-manager_set_rep_active-${r.userId}')
                          ? 'جارٍ التأكيد'
                          : (r.active ? 'نشط' : 'موقوف')),
                  trailing: Switch(
                    value: r.active,
                    onChanged: c.isBusyPrefix(
                            'admin-manager_set_rep_active-${r.userId}')
                        ? null
                        : (v) async {
                            final err =
                                await c.managerSetRepActive(r.userId, v);
                            if (context.mounted) {
                              showMsg(context,
                                  err ?? (v ? 'اتفعّل الموزع' : 'اتوقف الموزع'),
                                  error: err != null);
                            }
                          },
                  ),
                ),
              ),
            for (final inv in c.pendingRepInvites)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.mark_email_unread_outlined),
                  title: Text(inv['email']?.toString() ?? ''),
                  subtitle: Text(inv['pending'] == true
                      ? 'دعوة معلقة — لسه ما سجلش'
                      : 'اتفعّلت الدعوة'),
                  trailing: inv['pending'] == true
                      ? BusyIconButton(
                          busy: c.isBusyPrefix(
                              'admin-manager_cancel_rep_invite-${inv['id']}'),
                          tooltip: 'إلغاء الدعوة',
                          icon: const Icon(Icons.close),
                          onPressed: () async {
                            final err = await c
                                .managerCancelRepInvite(inv['id'].toString());
                            if (context.mounted) {
                              showMsg(context, err ?? 'اتلغت الدعوة',
                                  error: err != null);
                            }
                          },
                        )
                      : null,
                ),
              ),
          ],
          SectionTitle('المنتجات',
              action: c.isSuperAdmin
                  ? BusyFilledButton(
                      busy: c.isBusyPrefix('product-add-'),
                      onPressed: () => _addProduct(context),
                      icon: const Icon(Icons.add),
                      label: Text(c.isBusyPrefix('product-add-')
                          ? 'جارٍ التأكيد'
                          : 'منتج (سوبر)'),
                    )
                  : null),
          if (c.products.isEmpty)
            const EmptyState(
                icon: Icons.inventory_2_outlined,
                title: 'مفيش منتجات',
                subtitle: 'ضيف أول منتج عشان تقدر تحمّل العربيات.')
          else
            for (final p in c.products)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text('${p.displayCode} • ${p.name}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                      '${p.unit}${p.salePricePiasters != null ? ' • ${fmtMoney(p.salePricePiasters!)}' : ' • من غير سعر'}'),
                  trailing: c.isManager
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          BusyTextButton(
                            busy: c.isBusy('product-edit-${p.id}'),
                            onPressed: c.actionsLocked
                                ? null
                                : () async {
                                    final done =
                                        await showProductEditSheet(context, p);
                                    if (done == true && context.mounted) {
                                      showMsg(context, 'اتحفظ تعديل المنتج');
                                    }
                                  },
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: Text(c.isBusy('product-edit-${p.id}')
                                ? 'جارٍ التأكيد'
                                : 'تعديل'),
                          ),
                          Switch(
                            value: p.active,
                            onChanged: c.isBusy('product-edit-${p.id}')
                                ? null
                                : (v) async {
                                    final err = await c.setProductActive(p, v);
                                    if (context.mounted && err != null) {
                                      showMsg(context, err, error: true);
                                    }
                                  },
                          ),
                        ])
                      : null,
                ),
              ),
        ],
        if (c.isSuperAdmin) ...[
          const SectionTitle('إدارة المنصة'),
          Card(
            child: ListTile(
              leading: const Icon(Icons.admin_panel_settings_outlined),
              title: const Text('لوحة السوبر أدمن'),
              subtitle: const Text('النشاطات والمدراء والمناديب وسجل التدخلات'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => Scaffold(
                            appBar:
                                AppBar(title: const Text('لوحة السوبر أدمن')),
                            body: AdminPage(c: c),
                          ))),
            ),
          ),
        ],
        const SectionTitle('الإعدادات'),
        Card(
          child: ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: const Text('طريقة الاستخدام'),
            subtitle: const Text('خطوات بسيطة حسب دورك، مع بحث'),
            trailing: const Icon(Icons.chevron_left),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const UsageGuideScreen()),
            ),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: const Text('التحديثات'),
            subtitle:
                Text('النسخة ${c.currentAppVersion.full} • ابحث عن تحديث'),
            trailing: const Icon(Icons.chevron_left),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => UpdateSettingsPage(c: c)),
            ),
          ),
        ),
        const SectionTitle('الحساب'),
        Card(
          child: ListTile(
            leading: const Icon(Icons.logout),
            title: Text(c.signingOut ? 'جارٍ التأكيد…' : 'تسجيل خروج'),
            trailing: c.signingOut
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.4))
                : null,
            onTap: c.signingOut
                ? null
                : () async {
                    final ok = await confirmDialog(
                        context, 'تسجيل خروج', 'متأكد إنك عاوز تخرج؟', 'خروج');
                    if (ok) await c.signOut();
                  },
          ),
        ),
        const SizedBox(height: 12),
        Text(
            'عهدة ${c.currentAppVersion.full} — الكميات هي الأساس، والفلوس اختيارية لو السعر مش مدخل.',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    );
  }
}

// ================= السجل اليومي (يوم بيوم) =================
class DailyPage extends StatefulWidget {
  final AppController c;
  const DailyPage({super.key, required this.c});
  @override
  State<DailyPage> createState() => _DailyPageState();
}

class _DailyPageState extends State<DailyPage> {
  late DateTime day;
  String? repId;

  @override
  void initState() {
    super.initState();
    final now = cairoNow();
    day = DateTime(now.year, now.month, now.day);
  }

  String get _effectiveRepId {
    final c = widget.c;
    if (!c.isManager) return c.me!.userId;
    if (repId != null && c.reps.any((r) => r.userId == repId)) return repId!;
    return c.reps.isNotEmpty ? c.reps.first.userId : '';
  }

  String _summaryText() {
    final c = widget.c;
    final rid = _effectiveRepId;
    final t = c.dayTotals(rid, day);
    final closing = c.closings
        .where((x) => x.repId == rid && sameDay(x.date, day))
        .fold<DayClosing?>(null, (a, b) => a ?? b);
    final dayInvoices =
        c.invoicesForDay(rid, day).where((i) => i.countsInTotals).toList();
    return [
      'سجل يوم ${fmtDate(day)} — ${c.memberName(rid)}',
      'النشاط: ${c.business?.name ?? ''}',
      'اتحمّل واستلم: ${fmtQty(t['loaded']!)} قطعة',
      'اتباع: ${fmtQty(t['sold']!)} قطعة',
      'مرتجع عملاء: ${fmtQty(t['customer_return']!)} • مرتجع للمورد: ${fmtQty(t['supplier_return']!)} • تالف: ${fmtQty(t['damaged']!)}',
      'باقي في العربية آخر اليوم: ${fmtQty(_remainingAtDayEnd(rid))} قطعة',
      'نقدي: ${fmtMoney((t['cash_piasters'] ?? 0).toInt())} • آجل: ${fmtMoney((t['credit_piasters'] ?? 0).toInt())} • تحصيل: ${fmtMoney((t['collected_piasters'] ?? 0).toInt())}',
      'فواتير المحلات اليدوية: ${dayInvoices.length} فاتورة، إجمالي ${fmtMoney(dayInvoices.fold(0, (s, i) => s + i.totalPiasters))}، اتسوى مدفوع ${fmtMoney(dayInvoices.where((i) => i.isSettled).fold(0, (s, i) => s + i.paidPiasters))}، آجل بعد التسوية ${fmtMoney(dayInvoices.where((i) => i.isSettled).fold(0, (s, i) => s + i.remainingPiasters))}، لسه ما اتسوتش ${fmtMoney(dayInvoices.where((i) => i.isUnsettled).fold(0, (s, i) => s + i.totalPiasters))}',
      'الإقفال: ${closing?.status.label ?? 'لسه ما اتقفلش'}',
    ].join('\n');
  }

  int _remainingAtDayEnd(String rid) {
    final end =
        day.add(const Duration(days: 1)).subtract(const Duration(seconds: 1));
    var total = 0;
    // كل الأصناف مش النشطة بس: صنف اتوقف بعد اليوم ده كان لسه
    // في العربية آخر اليوم، وحذفه ينقّص باقي اليوم في السجل.
    for (final p in widget.c.products) {
      total += widget.c.balanceAt(rid, p.id, end);
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final rid = _effectiveRepId;
    final isToday = sameDay(day, cairoNow());
    final dayLoads = c.loads
        .where((l) =>
            l.repId == rid &&
            (onCairoDay(l.createdAt, day) ||
                (l.confirmedAt != null && onCairoDay(l.confirmedAt!, day))))
        .toList();
    final dayMovements = c.movements
        .where((m) => m.repId == rid && onCairoDay(m.createdAt, day))
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final totals = rid.isEmpty ? <String, num>{} : c.dayTotals(rid, day);
    final closing = c.closings
        .where((x) => x.repId == rid && sameDay(x.date, day))
        .fold<DayClosing?>(null, (a, b) => a ?? b);
    final approved = closing?.status == ClosingStatus.approved;
    final countedInvoices =
        c.invoicesForDay(rid, day).where((i) => i.countsInTotals).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton.filledTonal(
              icon: const Icon(Icons.chevron_right),
              tooltip: 'اليوم اللي قبله',
              onPressed: () =>
                  setState(() => day = day.subtract(const Duration(days: 1))),
            ),
            Expanded(
              child: TextButton.icon(
                icon: const Icon(Icons.calendar_month_outlined),
                label: Text('${fmtDate(day)}${isToday ? ' (النهارده)' : ''}',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.bold)),
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: day,
                    firstDate: DateTime(2024),
                    lastDate: cairoNow().add(const Duration(days: 1)),
                  );
                  if (picked != null) {
                    setState(() =>
                        day = DateTime(picked.year, picked.month, picked.day));
                  }
                },
              ),
            ),
            IconButton.filledTonal(
              icon: const Icon(Icons.chevron_left),
              tooltip: 'اليوم اللي بعده',
              onPressed: isToday
                  ? null
                  : () =>
                      setState(() => day = day.add(const Duration(days: 1))),
            ),
          ],
        ),
        const Text('حد اليوم بتوقيت القاهرة', textAlign: TextAlign.center),
        if (c.isManager && c.reps.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final r in c.reps)
                ChoiceChip(
                  label: Text(r.displayName),
                  selected: rid == r.userId,
                  onSelected: (_) => setState(() => repId = r.userId),
                ),
            ],
          ),
        ],
        if (rid.isEmpty)
          const EmptyState(
              icon: Icons.people_outline,
              title: 'مفيش مناديب',
              subtitle: 'ادعُ مندوب الأول.')
        else ...[
          const SectionTitle('ملخص اليوم'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _row(
                      'اتحمّل واستلم', '${fmtQty(totals['loaded'] ?? 0)} قطعة'),
                  _row('اتباع', '${fmtQty(totals['sold'] ?? 0)} قطعة'),
                  _row('مرتجع من عملاء',
                      '${fmtQty(totals['customer_return'] ?? 0)} قطعة'),
                  _row('مرتجع للمورد',
                      '${fmtQty(totals['supplier_return'] ?? 0)} قطعة'),
                  _row('تالف', '${fmtQty(totals['damaged'] ?? 0)} قطعة'),
                  const Divider(),
                  _row('باقي في العربية آخر اليوم',
                      '${fmtQty(_remainingAtDayEnd(rid))} قطعة',
                      bold: true),
                  _row(
                      'نقدي', fmtMoney((totals['cash_piasters'] ?? 0).toInt())),
                  _row('آجل',
                      fmtMoney((totals['credit_piasters'] ?? 0).toInt())),
                  _row('تحصيل',
                      fmtMoney((totals['collected_piasters'] ?? 0).toInt())),
                  const Divider(),
                  _row('حالة الإقفال', closing?.status.label ?? 'لسه ما اتقفلش',
                      bold: true),
                  if (approved)
                    const Text(
                        'اليوم ده معتمد ومقفول — أي تصحيح بيتم بحركة تصحيحية جديدة بسببها، مش بتعديل القديم.'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.share_outlined),
                  label: const Text('مشاركة / نسخ ملخص اليوم'),
                  onPressed: () async {
                    await Clipboard.setData(
                        ClipboardData(text: _summaryText()));
                    if (context.mounted) {
                      showMsg(context, 'اتنسخ ملخص اليوم، الصقه في أي مكان');
                    }
                  },
                ),
              ),
            ],
          ),
          if (c.isRepRole && isToday && !approved) ...[
            const SizedBox(height: 10),
            BusyFilledButton(
              busy: c.isBusyPrefix('closing-submit-'),
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(c.isBusyPrefix('closing-submit-')
                  ? 'جارٍ التأكيد…'
                  : 'اقفل يومية النهارده وابعتها للمدير'),
              onPressed: () async {
                final noteCtrl = TextEditingController();
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('إقفال اليومية'),
                    content: TextField(
                      controller: noteCtrl,
                      decoration: const InputDecoration(
                          labelText: 'ملاحظة / فروقات (اختياري)'),
                      maxLines: 3,
                    ),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('رجوع')),
                      FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('ابعت الإقفال')),
                    ],
                  ),
                );
                if (ok != true || !context.mounted) return;
                final err = await c.submitClosing(
                    noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim());
                if (context.mounted) {
                  showMsg(context, err ?? 'اتبعت الإقفال للمدير',
                      error: err != null);
                }
              },
            ),
          ],
          if (closing != null) ...[
            const SectionTitle('إقفال اليوم ده'),
            ClosingTile(c: c, closing: closing),
          ],
          SectionTitle('فواتير محلات اليوم (يدوية — مش من العربية)',
              action: !c.isManager
                  ? null
                  : FilledButton.tonalIcon(
                      onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => ShopInvoiceEditorPage(
                                  c: c, repId: rid, date: day))),
                      icon: const Icon(Icons.receipt_outlined),
                      label: const Text('فاتورة'),
                    )),
          if (c.invoicesForDay(rid, day).isEmpty)
            EmptyState(
                icon: Icons.receipt_outlined,
                title: 'مفيش فواتير في اليوم ده',
                subtitle: c.isManager
                    ? 'اعمل فاتورة محل واختار المندوب اللي هيحصّلها — مش هتخصم من عهدة العربية.'
                    : 'المدير لسه ما أسندش فاتورة محل في اليوم ده — لما يعمل واحدة ويختارك هتظهر هنا للتحصيل.')
          else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  'إجمالي ${fmtMoney(countedInvoices.fold(0, (s, i) => s + i.totalPiasters))} • '
                  'اتسوى مدفوع ${fmtMoney(countedInvoices.where((i) => i.isSettled).fold(0, (s, i) => s + i.paidPiasters))} • '
                  'آجل بعد التسوية ${fmtMoney(countedInvoices.where((i) => i.isSettled).fold(0, (s, i) => s + i.remainingPiasters))} • '
                  'لسه ما اتسوتش ${fmtMoney(countedInvoices.where((i) => i.isUnsettled).fold(0, (s, i) => s + i.totalPiasters))}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
            for (final inv in c.invoicesForDay(rid, day))
              InvoiceTile(c: c, inv: inv),
          ],
          const SectionTitle('تحميلات اليوم'),
          if (dayLoads.isEmpty)
            const EmptyState(
                icon: Icons.add_box_outlined,
                title: 'مفيش تحميلات في اليوم ده',
                subtitle: '')
          else
            for (final l in dayLoads)
              LoadTile(c: c, load: l, showRep: c.isManager),
          const SectionTitle('حركات اليوم بالترتيب'),
          if (dayMovements.isEmpty)
            const EmptyState(
                icon: Icons.receipt_long_outlined,
                title: 'مفيش حركات في اليوم ده',
                subtitle: '')
          else
            for (final m in dayMovements) MovementTile(c: c, m: m),
        ],
      ],
    );
  }

  Widget _row(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(value,
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.w600,
                  fontSize: 16)),
        ],
      ),
    );
  }
}

// ================= لوحة السوبر أدمن =================
class AdminPage extends StatelessWidget {
  final AppController c;
  const AdminPage({super.key, required this.c});

  int _count(String key) => (c.adminOverview?[key] as num?)?.toInt() ?? 0;
  List<Map<String, dynamic>> _list(String key) =>
      ((c.adminOverview?[key] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

  Future<void> _addManager(BuildContext context) async {
    final email = TextEditingController();
    String? businessId;
    final businesses = _list('businesses');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('إضافة مدير'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                  labelText: 'إيميل المدير',
                  helperText:
                      'حتى لو لسه ما سجلش، صلاحيته هتتفعّل أول ما يدخل بنفس الإيميل'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: businessId,
              decoration: const InputDecoration(labelText: 'النشاط'),
              items: [
                const DropdownMenuItem<String?>(
                    value: null, child: Text('ينشئ نشاطه بنفسه')),
                for (final b in {
                  for (final x in businesses) x['id'].toString(): x
                }.values)
                  DropdownMenuItem<String?>(
                      value: b['id'].toString(),
                      child: Text(b['name']?.toString() ?? '')),
              ],
              onChanged: (v) => setLocal(() => businessId = v),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('رجوع')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('ضيف المدير')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final err = await c.adminAddManager(email.text, businessId);
    if (context.mounted) {
      showMsg(context, err ?? 'اتضافت صلاحية المدير', error: err != null);
    }
  }

  Future<void> _addSuperAdmin(BuildContext context) async {
    final email = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة سوبر أدمن'),
        content: TextField(
          controller: email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'الإيميل'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ضيف')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final err = await c.adminAddSuperAdminEmail(email.text);
    if (context.mounted) {
      showMsg(context, err ?? 'اتضافت صلاحية السوبر أدمن', error: err != null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!c.isSuperAdmin) {
      return const EmptyState(
        icon: Icons.lock_outline,
        title: 'السوبر أدمن بس',
        subtitle: 'إدارة الأنشطة وإصدارات التطبيق للصلاحية الأعلى فقط.',
      );
    }
    final businesses = _list('businesses');
    final users = _list('users');
    final pendingManagers = _list('pending_managers');
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.25,
          children: [
            StatCard(
                label: 'نشاطات',
                value: '${_count('businesses_count')}',
                icon: Icons.storefront_outlined),
            StatCard(
                label: 'مستخدمين',
                value: '${_count('users_count')}',
                icon: Icons.people_outline),
            StatCard(
                label: 'مدراء',
                value: '${_count('managers_count')}',
                icon: Icons.warehouse_outlined),
            StatCard(
                label: 'مناديب',
                value: '${_count('reps_count')}',
                icon: Icons.local_shipping_outlined),
          ],
        ),
        SectionTitle('المديرون',
            action: BusyFilledButton(
              busy: c.isBusyPrefix('admin-admin_add_manager-'),
              onPressed: () => _addManager(context),
              icon: const Icon(Icons.person_add_outlined),
              label: Text(c.isBusyPrefix('admin-admin_add_manager-')
                  ? 'جارٍ التأكيد'
                  : 'مدير'),
            )),
        if (pendingManagers.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.warehouse_outlined),
              title: Text('ضيف مدير بإيميله'),
              subtitle: Text(
                  'يقدر ينشئ نشاطه أو يرتبط بنشاط موجود، حتى قبل ما يسجل.'),
            ),
          )
        else
          for (final g in pendingManagers)
            Card(
              child: ListTile(
                leading: const Icon(Icons.mark_email_unread_outlined),
                title: Text(g['email']?.toString() ?? ''),
                subtitle: Text(
                    '${g['business_name'] ?? 'ينشئ نشاطه بنفسه'} • ${g['pending'] == true ? 'لسه ما سجلش' : 'مفعّل'}'),
                trailing: g['pending'] == true
                    ? BusyIconButton(
                        busy: c.isBusyPrefix(
                            'admin-admin_cancel_manager_grant-${g['id']}'),
                        tooltip: 'إلغاء الدعوة',
                        icon: const Icon(Icons.close),
                        onPressed: () async {
                          final err = await c
                              .adminCancelManagerGrant(g['id'].toString());
                          if (context.mounted) {
                            showMsg(context, err ?? 'اتلغت الدعوة',
                                error: err != null);
                          }
                        },
                      )
                    : null,
              ),
            ),
        SectionTitle('السوبر أدمن',
            action: BusyOutlinedButton(
              busy: c.isBusyPrefix('admin-admin_add_super_admin_email-'),
              onPressed: () => _addSuperAdmin(context),
              icon: const Icon(Icons.admin_panel_settings_outlined),
              label: Text(c.isBusyPrefix('admin-admin_add_super_admin_email-')
                  ? 'جارٍ التأكيد'
                  : 'سوبر أدمن'),
            )),
        const SectionTitle('النشاطات'),
        if (businesses.isEmpty)
          const EmptyState(
              icon: Icons.storefront_outlined,
              title: 'مفيش نشاطات لسه',
              subtitle: '')
        else
          for (final b
              in {for (final x in businesses) x['id'].toString(): x}.values)
            Card(
              child: ListTile(
                leading: const Icon(Icons.storefront_outlined),
                title: Text(b['name']?.toString() ?? '',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(c.isBusyPrefix(
                        'admin-admin_set_business_active-${b['id']}')
                    ? '${b['members_count'] ?? ''} عضو • جارٍ التأكيد'
                    : '${b['members_count'] ?? ''} عضو • ${b['active'] == false ? 'موقوف' : 'نشط'}'),
                trailing: Switch(
                  value: b['active'] != false,
                  onChanged: c.isBusyPrefix(
                          'admin-admin_set_business_active-${b['id']}')
                      ? null
                      : (v) async {
                          final err = await c.adminSetBusinessActive(
                              b['id'].toString(), v);
                          if (context.mounted) {
                            showMsg(context,
                                err ?? (v ? 'اتفعّل النشاط' : 'اتوقف النشاط'),
                                error: err != null);
                          }
                        },
                ),
              ),
            ),
        const SectionTitle('المستخدمون والصلاحيات'),
        if (users.isEmpty)
          const EmptyState(
              icon: Icons.people_outline, title: 'مفيش مستخدمين', subtitle: '')
        else
          for (final u in users) _userTile(context, u),
        AdminReleasesSection(c: c),
        const SectionTitle('سجل التدخلات الإدارية'),
        if (c.auditEntries.isEmpty)
          const EmptyState(
              icon: Icons.history,
              title: 'مفيش تدخلات مسجلة',
              subtitle: 'كل ترقية أو إيقاف هيتسجل هنا.')
        else
          for (final a in c.auditEntries)
            Card(
              child: ListTile(
                leading: const Icon(Icons.history),
                title: Text(a['action']?.toString() ?? ''),
                subtitle:
                    Text('${a['created_at'] ?? ''}\n${a['details'] ?? ''}'),
                isThreeLine: true,
              ),
            ),
        const SectionTitle('تصفير النشاط الحالي'),
        const Card(
          child: ListTile(
            leading: Icon(Icons.warning_amber_outlined, color: Colors.red),
            title: Text('كل قسم بزر لوحده'),
            subtitle: Text(
                'مفيش زر بيصفر كله مع بعضه. كل تصفير نهائي ومفيش رجوع، وبيتأكد بكتابة كلمة التأكيد.'),
          ),
        ),
        for (final (cat, label, desc) in const [
          ('customers', 'تصفير العملاء', 'مسح كل العملاء وسجلاتهم وديونهم'),
          (
            'records',
            'تصفير السجلات والفواتير',
            'مسح الطلبات والفواتير والتقفيلات والحركات'
          ),
          (
            'custody',
            'تصفير العهدة والتحميلات',
            'مسح تحميلات العربيات وتنبيهات المخزون'
          ),
          ('debts', 'تصفير الديون', 'مسح دفتر الديون وتصفير آجل كل عميل'),
          ('expenses', 'تصفير المصاريف', 'مسح كل مصاريف المناديب'),
        ])
          Card(
            child: ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: Text(label),
              subtitle: Text(desc),
              trailing: OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                onPressed: c.business == null
                    ? null
                    : () async {
                        final ctrl = TextEditingController();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => StatefulBuilder(
                            builder: (ctx, setLocal) => AlertDialog(
                              title: Text('$label؟'),
                              content: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text('$desc نهائي ومفيش رجوع.'),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: ctrl,
                                      onChanged: (_) => setLocal(() {}),
                                      decoration: const InputDecoration(
                                          labelText: 'اكتب «صفر» للتأكيد'),
                                    ),
                                  ]),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('رجوع')),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                      backgroundColor: Colors.red),
                                  onPressed: ctrl.text.trim() == 'صفر'
                                      ? () => Navigator.pop(ctx, true)
                                      : null,
                                  child: const Text('صفّر نهائي'),
                                ),
                              ],
                            ),
                          ),
                        );
                        if (ok != true || !context.mounted) return;
                        final err = await c.superResetCategory(cat);
                        if (context.mounted) {
                          showMsg(context, err ?? 'اتصفّر القسم',
                              error: err != null);
                        }
                      },
                child: const Text('تصفير'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _userTile(BuildContext context, Map<String, dynamic> u) {
    final userId = u['id']?.toString() ?? '';
    final businessId = u['business_id']?.toString() ?? c.business?.id ?? '';
    final role = u['role']?.toString();
    final isManager = role == 'supplier';
    final isSuper = u['is_super_admin'] == true;
    final active = u['active'] != false;
    final isMe = userId == c.me?.userId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const CircleAvatar(child: Icon(Icons.person_outline)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(u['display_name']?.toString() ?? 'بدون اسم',
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text([
                        if ((u['email']?.toString() ?? '').isNotEmpty)
                          u['email'].toString(),
                        if (isSuper)
                          'سوبر أدمن'
                        else if (isManager)
                          'مدير'
                        else
                          'مندوب',
                        active ? 'نشط' : 'موقوف',
                      ].join(' • ')),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (isMe)
              const Text('ده حسابك — ما تقدرش تغيّر صلاحياته أو توقفه من هنا.',
                  style: TextStyle(fontWeight: FontWeight.w600))
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!isManager)
                    BusyFilledButton(
                      busy:
                          c.isBusyPrefix('admin-admin_promote_manager-$userId'),
                      icon: const Icon(Icons.arrow_upward),
                      label: Text(
                          c.isBusyPrefix('admin-admin_promote_manager-$userId')
                              ? 'جارٍ التأكيد'
                              : 'ارفع لمدير'),
                      onPressed: () async {
                        final err = await c.adminPromote(userId, businessId);
                        if (context.mounted) {
                          showMsg(context, err ?? 'بقى مدير',
                              error: err != null);
                        }
                      },
                    )
                  else
                    BusyOutlinedButton(
                      busy:
                          c.isBusyPrefix('admin-admin_demote_manager-$userId'),
                      icon: const Icon(Icons.arrow_downward),
                      label: Text(
                          c.isBusyPrefix('admin-admin_demote_manager-$userId')
                              ? 'جارٍ التأكيد'
                              : 'نزّل لمندوب'),
                      onPressed: () async {
                        final err = await c.adminDemote(userId, businessId);
                        if (context.mounted) {
                          showMsg(context, err ?? 'بقى مندوب',
                              error: err != null);
                        }
                      },
                    ),
                  BusyOutlinedButton(
                    busy:
                        c.isBusyPrefix('admin-admin_set_member_active-$userId'),
                    icon: Icon(active
                        ? Icons.block_outlined
                        : Icons.check_circle_outline),
                    label: Text(
                        c.isBusyPrefix('admin-admin_set_member_active-$userId')
                            ? 'جارٍ التأكيد'
                            : (active ? 'إيقاف' : 'تفعيل')),
                    onPressed: () async {
                      final err = await c.adminSetMemberActive(
                          userId, businessId, !active);
                      if (context.mounted) {
                        showMsg(context, err ?? (active ? 'اتوقف' : 'اتفعّل'),
                            error: err != null);
                      }
                    },
                  ),
                  BusyOutlinedButton(
                    busy: c.isBusyPrefix('admin-admin_set_super_admin-$userId'),
                    icon: const Icon(Icons.admin_panel_settings_outlined),
                    label: Text(
                        c.isBusyPrefix('admin-admin_set_super_admin-$userId')
                            ? 'جارٍ التأكيد'
                            : (isSuper ? 'سحب سوبر أدمن' : 'منح سوبر أدمن')),
                    onPressed: () async {
                      final ok = await confirmDialog(
                        context,
                        isSuper ? 'سحب السوبر أدمن' : 'منح السوبر أدمن',
                        'السوبر أدمن يقدر يدير كل النشاطات والصلاحيات. متأكد؟',
                        'متأكد',
                      );
                      if (!ok || !context.mounted) return;
                      final err = await c.adminSetSuperAdmin(userId, !isSuper);
                      if (context.mounted) {
                        showMsg(context, err ?? 'اتنفذت', error: err != null);
                      }
                    },
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

// ================= فواتير المحلات =================
class InvoiceTile extends StatelessWidget {
  final AppController c;
  final Invoice inv;
  const InvoiceTile({super.key, required this.c, required this.inv});

  Future<void> _openImage(BuildContext context) async {
    Widget content;
    if (inv.imageBytes != null) {
      content = Image.memory(inv.imageBytes!,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) =>
              const Icon(Icons.broken_image_outlined));
    } else {
      final url = await c.invoiceImageUrl(inv);
      if (!context.mounted) return;
      content = url == null
          ? const EmptyState(
              icon: Icons.image_not_supported_outlined,
              title: 'مفيش صورة',
              subtitle: 'الفاتورة دي من غير صورة مرفقة.')
          : Image.network(url,
              fit: BoxFit.contain,
              loadingBuilder: (_, child, p) => p == null
                  ? child
                  : const Center(child: CircularProgressIndicator()),
              errorBuilder: (_, __, ___) =>
                  const Icon(Icons.broken_image_outlined));
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: Text('فاتورة ${inv.shopName}')),
          body: Center(child: InteractiveViewer(child: content)),
        ),
      ),
    );
  }

  Future<void> _settleSheet(BuildContext context) async {
    var mode = 'cash'; // cash | transfer | credit | partial
    var partialMethod = 'cash';
    final amount = TextEditingController();
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
              16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تسوية فاتورة محل — ${inv.shopName}',
                    style: Theme.of(ctx).textTheme.titleLarge),
                Text(
                    'الإجمالي ${fmtMoney(inv.totalPiasters)} • التسوية مرة واحدة، والباقي بيزيد آجل العميل، ومفيش خصم من عهدة العربية.'),
                const SizedBox(height: 12),
                for (final (value, label) in const [
                  ('cash', 'تحصيل كاش كله'),
                  ('transfer', 'تحويل كله'),
                  ('credit', 'آجل كله'),
                  ('partial', 'جزء مدفوع والباقي آجل'),
                ])
                  RadioListTile<String>(
                    value: value,
                    groupValue: mode,
                    onChanged: (v) => setSheet(() => mode = v ?? 'cash'),
                    title: Text(label),
                  ),
                if (mode == 'partial') ...[
                  TextField(
                    controller: amount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                        labelText: 'المبلغ المدفوع (جنيه)',
                        helperText:
                            'من ${fmtMoney(inv.totalPiasters)} والباقي آجل'),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    for (final m in const ['cash', 'transfer'])
                      ChoiceChip(
                        label: Text(m == 'cash'
                            ? 'الجزء المدفوع كاش'
                            : 'الجزء المدفوع تحويل'),
                        selected: partialMethod == m,
                        onSelected: (_) => setSheet(() => partialMethod = m),
                      ),
                  ]),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('تأكيد التسوية'),
                ),
              ]),
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final paid = switch (mode) {
      'cash' || 'transfer' => inv.totalPiasters,
      'partial' => parsePiasters(amount.text) ?? -1,
      _ => 0,
    };
    if (paid < 0 || paid > inv.totalPiasters) {
      showMsg(context,
          'المبلغ المدفوع لازم يكون بين صفر و${fmtMoney(inv.totalPiasters)}',
          error: true);
      return;
    }
    final method = mode == 'partial' ? partialMethod : mode;
    final err = await c.settleInvoice(inv, paid, paid > 0 ? method : 'cash');
    if (context.mounted) {
      showMsg(context, err ?? 'اتسوت فاتورة المحل', error: err != null);
    }
  }

  Future<void> _reassignSheet(BuildContext context) async {
    final others =
        c.reps.where((r) => r.active && r.userId != inv.repId).toList();
    if (others.isEmpty) {
      showMsg(context, 'مفيش مندوب نشط تاني تنقل له الفاتورة', error: true);
      return;
    }
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تغيير المندوب'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              Text(
                  'فاتورة ${inv.shopName} مسندة لـ${c.memberName(inv.repId)} — اختار المندوب الجديد اللي هيحصّلها:'),
              for (final r in others)
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: Text(r.displayName),
                  onTap: () => Navigator.pop(ctx, r.userId),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('رجوع')),
        ],
      ),
    );
    if (chosen == null || !context.mounted) return;
    final err = await c.reassignInvoice(inv, chosen);
    if (context.mounted) {
      showMsg(
          context,
          err ??
              'اتنقلت الفاتورة لـ${c.memberName(chosen)} — هو اللي هيحصّلها',
          error: err != null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canReview = c.isSupplier && inv.status == InvoiceStatus.pending;
    // الإلغاء للمدير بس: الفاتورة هو اللي عملها وأسندها، والمندوب
    // دوره التحصيل والتسجيل بس.
    final canCancel = c.isManager &&
        !inv.isSettled &&
        (inv.status == InvoiceStatus.pending ||
            inv.status == InvoiceStatus.rejected ||
            (c.isSupplier && inv.status == InvoiceStatus.approved));
    final canSettle = inv.isUnsettled &&
        inv.status != InvoiceStatus.cancelled &&
        inv.status != InvoiceStatus.rejected &&
        (c.isManager || inv.repId == c.me?.userId);
    final canReassign = c.isManager &&
        inv.isUnsettled &&
        inv.status != InvoiceStatus.cancelled &&
        inv.status != InvoiceStatus.rejected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!c.isManager && canSettle)
              const Padding(
                padding: EdgeInsets.only(bottom: 6),
                child: Text('فاتورة محل للتحصيل',
                    style: TextStyle(
                        fontWeight: FontWeight.bold, color: AppColors.amber)),
              ),
            Row(
              children: [
                InkWell(
                  onTap: () => _openImage(context),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 64,
                      height: 64,
                      child: inv.imageBytes != null
                          ? Image.memory(inv.imageBytes!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.broken_image_outlined))
                          : Container(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              child:
                                  const Icon(Icons.receipt_outlined, size: 30),
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(inv.shopName,
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16)),
                      Text([
                        if (inv.invoiceNumber != null &&
                            inv.invoiceNumber!.isNotEmpty)
                          'رقم ${inv.invoiceNumber}',
                        'المندوب: ${c.memberName(inv.repId)}',
                        'إجمالي ${fmtMoney(inv.totalPiasters)}',
                        if (inv.isUnsettled)
                          'بانتظار التحصيل'
                        else if (inv.isSettled) ...[
                          'اتحصّلت',
                          'مدفوع ${fmtMoney(inv.paidPiasters)}${inv.paidMethod == 'transfer' ? ' تحويل' : inv.paidMethod == 'cash' ? ' كاش' : ''}',
                          'آجل ${fmtMoney(inv.remainingPiasters)}',
                        ] else ...[
                          'مدفوع ${fmtMoney(inv.paidPiasters)}',
                          'باقي ${fmtMoney(inv.remainingPiasters)}',
                        ],
                        if (inv.pendingSync) 'مستنية مزامنة',
                      ].join(' • ')),
                      if (inv.manualItems.isNotEmpty)
                        for (final it in inv.manualItems)
                          Text(
                              '• ${it['description'] ?? ''} × ${it['quantity'] ?? 1} = ${fmtMoney((it['line_total_piasters'] as num?)?.toInt() ?? 0)}'),
                      if (inv.note != null && inv.note!.isNotEmpty)
                        Text(inv.note!),
                      if (inv.reviewNote != null && inv.reviewNote!.isNotEmpty)
                        Text('ملاحظة المدير: ${inv.reviewNote}'),
                    ],
                  ),
                ),
                if (c.isBusy('invoice-review-${inv.id}') ||
                    c.isBusy('invoice-cancel-${inv.id}') ||
                    c.isBusy('invoice-reassign-${inv.id}'))
                  const PendingConfirmationChip()
                else
                  Chip(
                      label: Text(inv.status.label),
                      visualDensity: VisualDensity.compact),
              ],
            ),
            if (canSettle) ...[
              const SizedBox(height: 10),
              BusyFilledButton(
                busy: c.isBusy('invoice-settle-${inv.id}'),
                icon: const Icon(Icons.payments_outlined),
                label: Text(c.isManager
                    ? 'تسوية الفاتورة — كاش / تحويل / آجل'
                    : 'تحصيل وتسجيل — كاش/تحويل/آجل'),
                onPressed: () => _settleSheet(context),
              ),
            ],
            if (canReassign) ...[
              const SizedBox(height: 10),
              BusyOutlinedButton(
                busy: c.isBusy('invoice-reassign-${inv.id}'),
                icon: const Icon(Icons.swap_horiz_outlined),
                label: Text(c.isBusy('invoice-reassign-${inv.id}')
                    ? 'جارٍ التأكيد'
                    : 'تغيير المندوب'),
                onPressed: () => _reassignSheet(context),
              ),
            ],
            if (canReview) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: BusyFilledButton(
                      busy: c.isBusy('invoice-review-${inv.id}'),
                      icon: const Icon(Icons.check),
                      label: Text(c.isBusy('invoice-review-${inv.id}')
                          ? 'جارٍ التأكيد'
                          : 'اعتماد الفاتورة'),
                      onPressed: () async {
                        final err = await c.reviewInvoice(inv, true, null);
                        if (context.mounted) {
                          showMsg(context, err ?? 'اعتمدت الفاتورة',
                              error: err != null);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: BusyOutlinedButton(
                      busy: c.isBusy('invoice-review-${inv.id}'),
                      icon: const Icon(Icons.close),
                      label: Text(c.isBusy('invoice-review-${inv.id}')
                          ? 'جارٍ التأكيد'
                          : 'رفض بسبب'),
                      onPressed: () async {
                        final noteCtrl = TextEditingController();
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('رفض الفاتورة'),
                            content: TextField(
                              controller: noteCtrl,
                              decoration:
                                  const InputDecoration(labelText: 'سبب الرفض'),
                              maxLines: 2,
                            ),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('رجوع')),
                              FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: const Text('رفض')),
                            ],
                          ),
                        );
                        if (ok != true || !context.mounted) return;
                        final err = await c.reviewInvoice(
                            inv, false, noteCtrl.text.trim());
                        if (context.mounted) {
                          showMsg(context, err ?? 'اترفضت الفاتورة',
                              error: err != null);
                        }
                      },
                    ),
                  ),
                ],
              ),
            ],
            if (canCancel)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: BusyTextButton(
                  busy: c.isBusy('invoice-cancel-${inv.id}'),
                  onPressed: () async {
                    final reasonCtrl = TextEditingController();
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('إلغاء الفاتورة'),
                        content: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                                'الفاتورة مش هتتمسح، هتتلغي وتفضل باينة في السجل.'),
                            const SizedBox(height: 10),
                            TextField(
                              controller: reasonCtrl,
                              decoration: const InputDecoration(
                                  labelText: 'سبب الإلغاء'),
                            ),
                          ],
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('رجوع')),
                          FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('إلغاء الفاتورة')),
                        ],
                      ),
                    );
                    if (ok != true || !context.mounted) return;
                    final err =
                        await c.cancelInvoice(inv, reasonCtrl.text.trim());
                    if (context.mounted) {
                      showMsg(context, err ?? 'اتلغت الفاتورة',
                          error: err != null);
                    }
                  },
                  icon: const Icon(Icons.cancel_outlined),
                  label: Text(c.isBusy('invoice-cancel-${inv.id}')
                      ? 'جارٍ التأكيد'
                      : 'إلغاء الفاتورة'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class AddInvoicePage extends StatefulWidget {
  final AppController c;
  final String repId;
  final DateTime date;
  const AddInvoicePage(
      {super.key, required this.c, required this.repId, required this.date});
  @override
  State<AddInvoicePage> createState() => _AddInvoicePageState();
}

class _ManualItemRow {
  final desc = TextEditingController();
  final qty = TextEditingController(text: '1');
  final price = TextEditingController();
  void dispose() {
    desc.dispose();
    qty.dispose();
    price.dispose();
  }

  int get lineTotal {
    final q = parseArabicDouble(qty.text) ?? 0;
    final pr = parsePiasters(price.text) ?? 0;
    return (q * pr).round();
  }

  bool get filled => desc.text.trim().isNotEmpty && lineTotal > 0;
}

class _AddInvoicePageState extends State<AddInvoicePage> {
  final number = TextEditingController();
  final total = TextEditingController();
  final note = TextEditingController();
  final rows = <_ManualItemRow>[_ManualItemRow()];
  String? customerId;
  Uint8List? imageBytes;
  bool busy = false;

  @override
  void dispose() {
    number.dispose();
    total.dispose();
    note.dispose();
    for (final r in rows) {
      r.dispose();
    }
    super.dispose();
  }

  Future<void> _pick(ImageSource source) async {
    final file = await ImagePicker().pickImage(
        source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 72);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    setState(() => imageBytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    if (!c.isManager) {
      return Scaffold(
        appBar: AppBar(title: Text('فاتورة محل يدوية — ${fmtDate(widget.date)}')),
        body: const EmptyState(
          icon: Icons.lock_outline,
          title: 'فاتورة المحل المدير بس هو اللي يعملها ويختار المندوب',
          subtitle:
              'انت دورك تحصّل الفاتورة اللي المدير يسندها ليك وتسجّلها كاش/تحويل/آجل من قسم فواتير المحل.',
        ),
      );
    }
    final customers = c.customers.where((cu) => cu.active).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final itemsTotal = rows.fold<int>(0, (s, r) => s + r.lineTotal);
    final hasItems = rows.any((r) => r.filled);
    final totalV = hasItems ? itemsTotal : (parsePiasters(total.text) ?? 0);
    return Scaffold(
      appBar: AppBar(title: Text('فاتورة محل يدوية — ${fmtDate(widget.date)}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                  'دي فاتورة من حاجات المحل بتكتبها بإيدك — مش من عهدة العربية، ومش هتخصم منها أي حاجة. التسوية (كاش/تحويل/آجل) بتتعمل بعدين من نفس الفاتورة.',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            value: customerId,
            isExpanded: true,
            decoration: const InputDecoration(
                labelText: 'العميل / المحل *',
                prefixIcon: Icon(Icons.storefront_outlined)),
            items: [
              for (final cu in customers)
                DropdownMenuItem(value: cu.id, child: Text(cu.name)),
            ],
            onChanged: busy ? null : (v) => setState(() => customerId = v),
          ),
          if (customers.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                  'مفيش عملاء في خط السير — ضيف العميل الأول من تبويب العملاء.'),
            ),
          const SizedBox(height: 16),
          const Text('بنود الفاتورة (اكتبها بإيدك)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          for (var i = 0; i < rows.length; i++) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                flex: 4,
                child: TextField(
                  controller: rows[i].desc,
                  onChanged: (_) => setState(() {}),
                  decoration:
                      InputDecoration(labelText: 'البند ${i + 1} — الوصف'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: rows[i].qty,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'الكمية'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: rows[i].price,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration:
                      const InputDecoration(labelText: 'سعر الوحدة (ج)'),
                ),
              ),
              IconButton(
                tooltip: 'شيل البند',
                onPressed: busy || rows.length == 1
                    ? null
                    : () => setState(() => rows.removeAt(i).dispose()),
                icon: const Icon(Icons.delete_outline),
              ),
            ]),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text('إجمالي البند: ${fmtMoney(rows[i].lineTotal)}'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed:
                busy ? null : () => setState(() => rows.add(_ManualItemRow())),
            icon: const Icon(Icons.add),
            label: const Text('ضيف بند'),
          ),
          const SizedBox(height: 16),
          const Text('أو صوّر الفاتورة وحط قيمتها',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (imageBytes != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(imageBytes!,
                  height: 220,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                      const Icon(Icons.broken_image_outlined)),
            ),
            const SizedBox(height: 8),
          ],
          Row(children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: busy ? null : () => _pick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('كاميرا'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: busy ? null : () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('المعرض'),
              ),
            ),
          ]),
          if (!hasItems) ...[
            const SizedBox(height: 12),
            TextField(
              controller: total,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                  labelText: 'قيمة الفاتورة (جنيه) *',
                  helperText: 'من الصورة أو من الفاتورة المكتوبة بإيدك'),
            ),
          ],
          const SizedBox(height: 12),
          Text('إجمالي فاتورة المحل: ${fmtMoney(totalV)}',
              style:
                  const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          const SizedBox(height: 12),
          TextField(
              controller: number,
              decoration:
                  const InputDecoration(labelText: 'رقم الفاتورة (لو موجود)')),
          const SizedBox(height: 12),
          TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
              maxLines: 2),
          const SizedBox(height: 20),
          BusyFilledButton(
            busy: busy,
            onPressed: () async {
              if (busy) return;
              final customer =
                  customers.where((cu) => cu.id == customerId).firstOrNull;
              if (customer == null) {
                showMsg(context, 'اختار العميل/المحل الأول', error: true);
                return;
              }
              final items = <Map<String, dynamic>>[
                for (final r in rows)
                  if (r.filled)
                    {
                      'description': r.desc.text.trim(),
                      'quantity': parseArabicDouble(r.qty.text) ?? 1,
                      'unit_price_piasters': parsePiasters(r.price.text) ?? 0,
                      'line_total_piasters': r.lineTotal,
                    },
              ];
              setState(() => busy = true);
              final err = await c.submitInvoice(
                repId: widget.repId,
                date: widget.date,
                shopName: customer.name,
                customerId: customer.id,
                manualItems: items,
                invoiceNumber:
                    number.text.trim().isEmpty ? null : number.text.trim(),
                totalPiasters: totalV,
                note: note.text.trim().isEmpty ? null : note.text.trim(),
                imageBytes: imageBytes,
              );
              if (!context.mounted) return;
              setState(() => busy = false);
              if (err != null) {
                showMsg(context, err, error: true);
              } else {
                showMsg(context,
                    'اتضافت فاتورة المحل ليوم ${fmtDate(widget.date)} — سوّيها كاش/تحويل/آجل من نفس الفاتورة');
                Navigator.pop(context);
              }
            },
            icon: const Icon(Icons.check),
            label: Text(busy ? 'جارٍ التأكيد…' : 'ضيف فاتورة المحل لليوم ده'),
          ),
        ],
      ),
    );
  }
}
