/// مصاريف المندوب: بنزين/كارتة/صيانة/أخرى + صورة، عبر طابور المزامنة.
/// الحالة: submitted / approved / rejected.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show cairoNow, sameDay;
import '../../shared_widgets/app_widgets.dart';

const expenseStatusLabels = {
  'submitted': 'بانتظار مراجعة المدير',
  'approved': 'معتمد',
  'rejected': 'مرفوض',
  'pending': 'بانتظار مراجعة المدير',
};

const _categoryIcons = {
  ExpenseCategories.fuel: Icons.local_gas_station_outlined,
  ExpenseCategories.toll: Icons.toll_outlined,
  ExpenseCategories.maintenance: Icons.build_outlined,
  ExpenseCategories.other: Icons.receipt_outlined,
};

class ExpensesScreen extends ConsumerStatefulWidget {
  const ExpensesScreen({super.key});
  @override
  ConsumerState<ExpensesScreen> createState() => _State();
}

class _State extends ConsumerState<ExpensesScreen> {
  String category = ExpenseCategories.fuel;
  final amount = TextEditingController();
  final note = TextEditingController();
  Uint8List? imageBytes;
  bool busy = false;

  @override
  void dispose() {
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      // تصغير زي صورة فاتورة المحل: صورة كاميرا حديثة من غير تصغير
      // ممكن تعدّي حد الباكت (5MB) وتترفض نهائيًا.
      final picked = await ImagePicker().pickImage(
          source: ImageSource.camera,
          imageQuality: 70,
          maxWidth: 1600,
          maxHeight: 1600);
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      if (mounted) setState(() => imageBytes = bytes);
    } catch (_) {
      if (mounted) showAppMsg(context, 'ما قدرناش نفتح الكاميرا', error: true);
    }
  }

  Future<void> _submit() async {
    if (busy) return;
    final value = parsePiasters(amount.text);
    if (value == null || value <= 0) {
      showAppMsg(context, 'اكتب مبلغ المصروف', error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    String? err;
    try {
      err = await ref.read(appControllerProvider).submitExpense(
          category: category,
          amountPiasters: value,
          note: note.text.trim().isEmpty ? null : note.text.trim(),
          imageBytes: imageBytes,
        );
    } catch (_) {
      err = 'ما قدرناش نسجل المصروف، حاول تاني';
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      if (err == null) {
        amount.clear();
        note.clear();
        imageBytes = null;
      }
    });
    showAppMsg(
        context,
        err ??
            (ref.read(appControllerProvider).sync.state.online
                ? 'اتسجل المصروف ✅'
                : 'اتحفظ المصروف ⏳ وهيتزامن لما النت يرجع'),
        error: err != null);
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final mine = c.expenses
        .where((e) => c.isManager || e.repId == c.me?.userId)
        .toList()
      ..sort((a, b) {
        int rank(String status) => status == 'submitted' ? 0 : 1;
        final byStatus = rank(a.status).compareTo(rank(b.status));
        return byStatus != 0
            ? byStatus
            : b.createdAt.compareTo(a.createdAt);
      });
    // نفس حساب تقفيل اليوم: بتاريخ المصروف (يوم القاهرة زي ما
    // اتسجل)، والمرفوض ما يتحسبش. بتوقيت الجهاز كان الرقم بيختلف
    // عن التقفيل حوالين نص الليل على جهاز مش قاهري.
    final todayTotal = mine
        .where((e) =>
            sameDay(e.expenseDate, cairoNow()) && e.status != 'rejected')
        .fold(0, (s, e) => s + e.amountPiasters);

    return ContentWidth(
      maxWidth: AppSpacing.maxFormWidth + 160,
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          if (c.isRepRole)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('مصروف جديد',
                      style: Theme.of(context).textTheme.titleLarge),
                  Text('بيتخصم من كاش تقفيل اليوم (مش من التحويل).',
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 14),
                  LayoutBuilder(builder: (context, constraints) {
                    final cols = constraints.maxWidth < 340 ? 2 : 4;
                    return GridView.custom(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        mainAxisExtent: 64,
                      ),
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      childrenDelegate: SliverChildListDelegate([
                        for (final entry in ExpenseCategories.labels.entries)
                          Material(
                            color: category == entry.key
                                ? AppColors.navy.withValues(alpha: 0.10)
                                : Theme.of(context).cardTheme.color,
                            borderRadius: BorderRadius.circular(14),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => setState(() => category = entry.key),
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                      color: category == entry.key
                                          ? AppColors.navy
                                          : AppColors.border),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(_categoryIcons[entry.key],
                                        color: category == entry.key
                                            ? AppColors.navy
                                            : AppColors.muted),
                                    Text(entry.value,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w700)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ]),
                    );
                  }),
                  const SizedBox(height: 14),
                  TextField(
                    controller: amount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'المبلغ', suffixText: 'ج'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: note,
                    decoration:
                        const InputDecoration(labelText: 'ملاحظة (اختياري)'),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : _pickImage,
                          icon: Icon(imageBytes == null
                              ? Icons.photo_camera_outlined
                              : Icons.check_circle_outline),
                          label: Text(imageBytes == null
                              ? 'صورة الإيصال'
                              : 'اتصورت ✅ غيّرها'),
                        ),
                      ),
                      if (imageBytes != null) ...[
                        const SizedBox(width: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.memory(imageBytes!,
                              width: 54, height: 54, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 16),
                  BusyFilledButton(
                    busy: busy,
                    onPressed: _submit,
                    icon: const Icon(Icons.add_circle_outline),
                    label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل المصروف'),
                  ),
                ],
              ),
            ),
          ).staggerIn(0),
          SectionHeader(
            title: c.isManager ? 'مصاريف المناديب' : 'مصاريفك',
            action: Text('النهارده ${fmtMoney2(todayTotal)}',
                style: Theme.of(context).textTheme.bodySmall),
          ),
          if (mine.isEmpty)
            const EmptyView(
                icon: Icons.receipt_long_outlined,
                title: 'مفيش مصاريف لسه',
                subtitle: 'بنزين أو كارتة أو صيانة — سجلها من فوق.')
          else
            for (var i = 0; i < mine.length; i++) ...[
              Card(
                child: ListTile(
                  leading: Icon(_categoryIcons[mine[i].category] ??
                      Icons.receipt_outlined),
                  title: Text(
                      '${ExpenseCategories.labels[mine[i].category] ?? mine[i].category} — ${fmtMoney2(mine[i].amountPiasters)}'),
                  subtitle: Text(
                    '${c.isManager ? '${c.memberName(mine[i].repId)} • ' : ''}'
                    '${mine[i].note ?? ''} ${fmtDateShort(mine[i].createdAt)} ${fmtTime12(mine[i].createdAt)}\n'
                    '${expenseStatusLabels[mine[i].status] ?? mine[i].status}'
                    '${mine[i].pendingSync ? ' • ⏳ بانتظار المزامنة' : ' • ✅'}',
                  ),
                  isThreeLine: true,
                  trailing: Wrap(spacing: 2, children: [
                    if (mine[i].imagePath != null || mine[i].imagePending)
                      IconButton(
                        tooltip: mine[i].imagePending
                            ? 'الصورة بانتظار الرفع'
                            : 'عرض صورة الإيصال',
                        icon: const Icon(Icons.photo_library_outlined),
                        onPressed: mine[i].imagePending
                            ? null
                            : () async {
                                final url =
                                    await c.expenseImageUrl(mine[i]);
                                if (!context.mounted) return;
                                if (url == null) {
                                  showAppMsg(context,
                                      'ما قدرناش نجيب صورة الإيصال',
                                      error: true);
                                  return;
                                }
                                await showDialog<void>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('صورة الإيصال'),
                                    content: Image.network(url,
                                        errorBuilder: (_, __, ___) =>
                                            const Icon(
                                                Icons.broken_image_outlined)),
                                    actions: [
                                      TextButton(
                                          onPressed: () =>
                                              Navigator.pop(ctx),
                                          child: const Text('قفل')),
                                    ],
                                  ),
                                );
                              },
                      ),
                    if (c.isManagerOnly && mine[i].status == 'submitted') ...[
                      BusyIconButton(
                        busy: c.isBusy('expense-review-${mine[i].id}'),
                        tooltip: 'اعتماد المصروف',
                        icon: const Icon(Icons.check_circle_outline),
                        onPressed: () async {
                          final err = await c.reviewExpense(mine[i], true);
                          if (context.mounted && err != null) {
                            showAppMsg(context, err, error: true);
                          }
                        },
                      ),
                      BusyIconButton(
                        busy: c.isBusy('expense-review-${mine[i].id}'),
                        tooltip: 'رفض المصروف',
                        icon: const Icon(Icons.cancel_outlined),
                        onPressed: () async {
                          final err = await c.reviewExpense(mine[i], false);
                          if (context.mounted && err != null) {
                            showAppMsg(context, err, error: true);
                          }
                        },
                      ),
                    ],
                  ]),
                ),
              ).staggerIn(i),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}
