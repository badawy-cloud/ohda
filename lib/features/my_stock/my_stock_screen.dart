/// العهدة: عربيات المناديب فقط + زر تحميل عربية.
/// الأصناف والوحدات مكانها إدارة النشاط، مش هنا.
/// للمندوب: اللي في عربيته + تأكيد استلام التحميل + تنبيه نقص للمدير.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../screens.dart' show CreateLoadPage;
import '../../shared_widgets/app_widgets.dart';

class MyStockScreen extends ConsumerWidget {
  const MyStockScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final repId = c.me?.userId ?? '';
    final pendingLoads =
        c.isManagerOnly ? const <LoadOrder>[] : c.pendingLoadsFor(repId);
    final repBalances = c.isManager
        ? {for (final rep in c.reps) rep.userId: c.balancesFor(rep.userId)}
        : const <String, Map<Product, int>>{};
    final totalPieces =
        repBalances.values.expand((m) => m.values).fold(0, (sum, v) => sum + v);
    final pendingForReps = c.isManager
        ? c.reps
            .fold(0, (sum, rep) => sum + c.pendingLoadsFor(rep.userId).length)
        : 0;

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          if (c.fetching) ...[
            const FetchingSkeleton(label: 'بنحسب عهدتك…'),
            const SizedBox(height: 12),
          ],
          if (pendingLoads.isNotEmpty) ...[
            const SectionHeader(title: 'تحميلات بانتظار تأكيدك'),
            for (final load in pendingLoads)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                          load.items
                              .map((i) =>
                                  '${c.productById(i.productId)?.name ?? ''} × ${fmtQty2(i.quantity)}')
                              .join('، '),
                          style: Theme.of(context).textTheme.titleMedium),
                      if (load.note != null) Text(load.note!),
                      const SizedBox(height: 12),
                      BusyFilledButton(
                        busy: c.isBusy('load-confirm-${load.id}'),
                        onPressed: () async {
                          final err = await c.confirmLoad(load);
                          if (context.mounted) {
                            showAppMsg(context, err ?? 'استلمت التحميل ✅',
                                error: err != null);
                          }
                        },
                        icon: const Icon(Icons.check_circle_outline),
                        label: Text(c.isBusy('load-confirm-${load.id}')
                            ? 'جارٍ التأكيد…'
                            : 'أكّد الاستلام'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          SectionHeader(
            title: c.isManager ? 'عربيات المناديب' : 'اللي في عربيتك',
            action: c.isManagerOnly
                ? FilledButton.tonalIcon(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => CreateLoadPage(c: c))),
                    icon: const Icon(Icons.add_box_outlined, size: 18),
                    label: const Text('تحميل عربية'),
                  )
                : null,
          ),
          if (c.isManager) ...[
            Wrap(spacing: 8, runSpacing: 8, children: [
              Chip(
                avatar: const Icon(Icons.local_shipping_outlined, size: 18),
                label: Text('${c.reps.length} مندوب'),
              ),
              Chip(
                avatar: const Icon(Icons.inventory_2_outlined, size: 18),
                label: Text('في العربيات ${fmtQty2(totalPieces)} قطعة'),
              ),
              if (pendingForReps > 0)
                Chip(
                  avatar: const Icon(Icons.hourglass_top_outlined,
                      size: 18, color: AppColors.amber),
                  label: Text('$pendingForReps تحميل بانتظار تأكيد المندوب'),
                ),
            ]),
            const SizedBox(height: 12),
            if (c.reps.isEmpty)
              const EmptyView(
                  icon: Icons.local_shipping_outlined,
                  title: 'لسه مفيش مناديب',
                  subtitle: 'لما تضيف مندوب هتظهر عربيته وعهدته هنا.')
            else
              for (var i = 0; i < c.reps.length; i++) ...[
                _RepCarCard(
                  repName: c.reps[i].displayName,
                  balances: repBalances[c.reps[i].userId] ?? const {},
                  pendingLoads: c.pendingLoadsFor(c.reps[i].userId).length,
                ).staggerIn(i),
                const SizedBox(height: 10),
              ],
          ] else if (c.activeProducts.isEmpty)
            const EmptyView(
                icon: Icons.local_shipping_outlined,
                title: 'العربية فاضية',
                subtitle: 'لما المدير يحمّلك هتظهر عهدتك هنا.')
          else
            for (var i = 0; i < c.activeProducts.length; i++) ...[
              _StockTile(product: c.activeProducts[i], repId: repId)
                  .staggerIn(i),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

/// كرت عربية مندوب عند المدير: الاسم وإجمالي القطع ومحتوى العربية.
class _RepCarCard extends StatelessWidget {
  final String repName;
  final Map<Product, int> balances;
  final int pendingLoads;
  const _RepCarCard({
    required this.repName,
    required this.balances,
    required this.pendingLoads,
  });

  @override
  Widget build(BuildContext context) {
    final total = balances.values.fold(0, (sum, v) => sum + v);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: AppColors.navy.withValues(alpha: 0.08),
                  child: const Icon(Icons.local_shipping_outlined,
                      size: 22, color: AppColors.navy),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(repName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium),
                      Text(
                          balances.isEmpty
                              ? 'العربية فاضية'
                              : '${balances.length} صنف في العربية',
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsetsDirectional.fromSTEB(10, 5, 10, 5),
                  decoration: BoxDecoration(
                    color: (total > 0 ? AppColors.amber : AppColors.muted)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text('${fmtQty2(total)} قطعة',
                      style: TextStyle(
                          color: total > 0 ? AppColors.amber : AppColors.muted,
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5)),
                ),
              ],
            ),
            if (pendingLoads > 0) ...[
              const SizedBox(height: 10),
              Row(children: [
                const Icon(Icons.hourglass_top_outlined,
                    size: 18, color: AppColors.amber),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                      '$pendingLoads تحميل بانتظار تأكيد المندوب — لسه ما دخلش العهدة'),
                ),
              ]),
            ],
            if (balances.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in balances.entries)
                    Chip(
                        label: Text('${e.key.name}: ${fmtQty2(e.value)} قطعة')),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StockTile extends ConsumerWidget {
  final Product product;
  final String repId;
  const _StockTile({required this.product, required this.repId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final balance = c.balance(repId, product.id);
    final available = c.availablePieces(repId, product.id);
    final units = c.unitsFor(product);
    final low = available <= 2;
    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 12, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${product.displayCode} • ${product.name}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final u in units)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                              '${fmtQty2(u.piecesPerUnit == 0 ? 0 : available ~/ u.piecesPerUnit)} ${u.unitName} كاملة'),
                        ),
                    ],
                  ),
                  if (balance != available)
                    Text(
                        'منها ${fmtQty2(balance - available)} قطعة محجوزة بطلبات لسه ما اتزامنتش',
                        style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            Column(
              children: [
                AnimatedCounter(
                  value: available,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(color: low ? AppColors.amber : AppColors.navy),
                ),
                Text('قطعة', style: Theme.of(context).textTheme.bodySmall),
                BusyIconButton(
                  busy: c.isBusy('stock-alert-create-${product.id}'),
                  tooltip: 'تنبيه نقص للمدير',
                  icon: Icon(Icons.notification_important_outlined,
                      color: low ? AppColors.amber : AppColors.muted),
                  onPressed: () async {
                    final err = await c.createStockAlert(
                      product: product,
                      quantityLeftPieces: available,
                      note: '${product.name} قرب يخلص',
                    );
                    if (context.mounted) {
                      showAppMsg(context, err ?? 'اتبعت تنبيه النقص للمدير',
                          error: err != null);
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
