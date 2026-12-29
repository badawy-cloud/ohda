/// إضافة منتج (للسوبر أدمن فقط — قاعدة السيرفر الحالية) من نظرة
/// عامة الإدارة أو تبويب المنتجات، في Bottom Sheet واحد.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/money.dart';
import '../../shared_widgets/app_widgets.dart';

Future<void> showAddProductSheet(BuildContext context) async {
  final done = await showAppSheet<bool>(context, const _AddProductSheet());
  if (done == true && context.mounted) {
    showAppMsg(context, 'اتضاف المنتج');
  }
}

class _AddProductSheet extends ConsumerStatefulWidget {
  const _AddProductSheet();
  @override
  ConsumerState<_AddProductSheet> createState() => _AddProductSheetState();
}

class _AddProductSheetState extends ConsumerState<_AddProductSheet> {
  final _name = TextEditingController();
  final _unit = TextEditingController(text: 'قطعة');
  final _price = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'اكتب اسم المنتج');
      return;
    }
    final price = parseOptionalPiasters(_price.text);
    if (!price.valid) {
      setState(() => _error = 'اكتب سعر القطعة صح');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await ref.read(appControllerProvider).addProduct(
        _name.text.trim(),
        _unit.text.trim().isEmpty ? 'قطعة' : _unit.text.trim(),
        price.piasters);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) {
      setState(() => _error = err);
    } else {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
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
                  color: AppColors.navy.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.inventory_2_outlined,
                    color: AppColors.navy),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('منتج جديد',
                        style: Theme.of(context).textTheme.titleLarge),
                    Text('إنشاء الأصناف للسوبر أدمن بس',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'إغلاق',
                onPressed: _busy ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (!c.isSuperAdmin && !c.demoMode)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(14),
                child: Row(children: [
                  Icon(Icons.lock_outline, color: AppColors.amber),
                  SizedBox(width: 10),
                  Expanded(
                      child: Text(
                          'السوبر أدمن هو اللي ينشئ الصنف، والمدير يقدر يعدّل أسعاره ووحداته وتفعيله بعد كده.')),
                ]),
              ),
            )
          else ...[
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'اسم المنتج'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _unit,
              decoration:
                  const InputDecoration(labelText: 'الوحدة الأساسية (قطعة)'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _price,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'سعر القطعة', suffixText: 'ج'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
            const SizedBox(height: 18),
            BusyFilledButton(
              busy: _busy,
              onPressed: _save,
              icon: const Icon(Icons.add),
              label: const Text('ضيف المنتج'),
            ),
          ],
        ],
      ),
    );
  }
}
