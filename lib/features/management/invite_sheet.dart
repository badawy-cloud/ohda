/// دعوة مندوب واحدة من مكانين (نظرة عامة / الفريق): Bottom Sheet
/// واحد فيه طريقتان — كود مرة واحدة صالح 48 ساعة، أو إيميل المندوب.
/// الإنشاء لمدير النشاط فقط (نفس قاعدة السيرفر الحالية).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../shared_widgets/app_widgets.dart';

Future<void> showInviteRepSheet(BuildContext context) {
  return showAppSheet<void>(context, const _InviteRepSheet());
}

class _InviteRepSheet extends ConsumerStatefulWidget {
  const _InviteRepSheet();
  @override
  ConsumerState<_InviteRepSheet> createState() => _InviteRepSheetState();
}

class _InviteRepSheetState extends ConsumerState<_InviteRepSheet> {
  final _email = TextEditingController();
  String? _code;
  DateTime? _expiresAt;
  String? _error;
  bool _creatingCode = false;
  bool _addingEmail = false;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _createCode() async {
    if (_creatingCode) return;
    setState(() {
      _creatingCode = true;
      _error = null;
    });
    final res = await ref.read(appControllerProvider).managerCreateInviteCode();
    if (!mounted) return;
    setState(() {
      _creatingCode = false;
      _code = res.code;
      _expiresAt = res.expiresAt;
      _error =
          res.error ?? (res.code == null ? 'ما قدرناش نعمل كود الدعوة' : null);
    });
  }

  Future<void> _addByEmail() async {
    if (_addingEmail) return;
    final value = _email.text.trim();
    if (!value.contains('@') || !value.contains('.')) {
      setState(() => _error = 'اكتب إيميل صحيح');
      return;
    }
    setState(() {
      _addingEmail = true;
      _error = null;
    });
    final err = await ref.read(appControllerProvider).managerAddRep(value);
    if (!mounted) return;
    setState(() => _addingEmail = false);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.pop(context);
    showAppMsg(context, 'اتضافت دعوة المندوب — هيظهر في الفريق لحد ما يسجل');
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final canInvite = c.isManagerOnly || c.demoMode;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: AppColors.amber.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.person_add_outlined,
                    color: AppColors.amber),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('دعوة مندوب',
                        style: Theme.of(context).textTheme.titleLarge),
                    Text('اختار الطريقة الأسهل له',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'إغلاق',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (!canInvite)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(14),
                child: Row(children: [
                  Icon(Icons.lock_outline, color: AppColors.amber),
                  SizedBox(width: 10),
                  Expanded(
                      child: Text(
                          'دعوة المناديب لمدير النشاط بس. اطلب من المدير يبعتلك الدعوة أو يضيف المندوب.')),
                ]),
              ),
            )
          else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const Icon(Icons.key_outlined, color: AppColors.navy),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('كود دعوة',
                                style: Theme.of(context).textTheme.titleMedium),
                            Text('مرة واحدة وصالح 48 ساعة',
                                style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ]),
                    if (_code != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: AppColors.navy.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(children: [
                          Expanded(
                            child: SelectableText(_code!,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                    fontSize: 22, fontWeight: FontWeight.w800)),
                          ),
                          IconButton(
                            tooltip: 'نسخ الكود',
                            icon: const Icon(Icons.copy_outlined),
                            onPressed: () async {
                              await Clipboard.setData(
                                  ClipboardData(text: _code!));
                              if (context.mounted) {
                                showAppMsg(context, 'اتنسخ كود الدعوة');
                              }
                            },
                          ),
                        ]),
                      ),
                      const SizedBox(height: 6),
                      Text(
                          _expiresAt == null
                              ? 'ابعت الكود للمندوب قبل ما يخلص.'
                              : 'ينتهي ${fmtDateShort(_expiresAt!)} ${fmtTime12(_expiresAt!)}',
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                    const SizedBox(height: 12),
                    BusyFilledButton(
                      busy: _creatingCode || c.isBusy('create-invite'),
                      onPressed: _createCode,
                      icon: const Icon(Icons.key_outlined),
                      label: Text(_code == null ? 'اعمل كود جديد' : 'كود تاني'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const Icon(Icons.mail_outline, color: AppColors.navy),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('بالإيميل',
                                style: Theme.of(context).textTheme.titleMedium),
                            Text(
                                'حتى لو لسه ما سجلش، هيرتبط بنشاطك أول ما يدخل بنفس الإيميل.',
                                style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'إيميل المندوب',
                        prefixIcon: Icon(Icons.mail_outline),
                      ),
                    ),
                    const SizedBox(height: 12),
                    BusyOutlinedButton(
                      busy: _addingEmail ||
                          c.isBusyPrefix('admin-manager_add_rep-'),
                      onPressed: _addByEmail,
                      icon: const Icon(Icons.person_add_outlined),
                      label: const Text('ضيف المندوب بالإيميل'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: AppColors.danger.withValues(alpha: 0.2)),
              ),
              child: Row(children: [
                const Icon(Icons.error_outline, color: AppColors.danger),
                const SizedBox(width: 10),
                Expanded(child: Text(_error!)),
              ]),
            ),
          ],
        ],
      ),
    );
  }
}
