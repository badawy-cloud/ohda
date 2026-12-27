import 'package:flutter/material.dart';

import 'models.dart';

class StatCard extends StatelessWidget {
  final String label, value;
  final IconData icon;
  final Color? color;
  const StatCard(
      {super.key,
      required this.label,
      required this.value,
      required this.icon,
      this.color});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = color ?? cs.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: c.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: c, size: 22),
            ),
            const SizedBox(height: 8),
            Text(value,
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.bold)),
            Text(label, style: TextStyle(color: cs.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

class QtyStepper extends StatelessWidget {
  final double value;
  final ValueChanged<double> onChanged;
  final double? max;
  const QtyStepper(
      {super.key, required this.value, required this.onChanged, this.max});
  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filledTonal(
          iconSize: 28,
          onPressed: value > 0
              ? () => onChanged((value - 1).clamp(0, max ?? double.infinity))
              : null,
          icon: const Icon(Icons.remove),
        ),
        SizedBox(
          width: 64,
          child: Text(fmtQty(value),
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold)),
        ),
        IconButton.filled(
          iconSize: 28,
          onPressed: (max == null || value < max!)
              ? () => onChanged((value + 1).clamp(0, max ?? double.infinity))
              : null,
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title, subtitle;
  const EmptyState(
      {super.key,
      required this.icon,
      required this.title,
      required this.subtitle});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 56, color: cs.outline),
          const SizedBox(height: 12),
          Text(title,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant)),
        ],
      ),
    );
  }
}

Future<bool> confirmDialog(
    BuildContext context, String title, String body, String okLabel) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('رجوع')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true), child: Text(okLabel)),
      ],
    ),
  );
  return res ?? false;
}

void showMsg(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    behavior: SnackBarBehavior.floating,
  ));
}

class SectionTitle extends StatelessWidget {
  final String title;
  final Widget? action;
  const SectionTitle(this.title, {super.key, this.action});
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(title,
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold)),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

Color movementColor(BuildContext context, MovementType t) {
  final cs = Theme.of(context).colorScheme;
  return switch (t) {
    MovementType.sale => cs.primary,
    MovementType.customerReturn => Colors.teal,
    MovementType.supplierReturn => Colors.orange.shade800,
    MovementType.damaged => cs.error,
    MovementType.collection => Colors.green.shade700,
    MovementType.adjustment => cs.secondary,
    MovementType.reversal => cs.outline,
  };
}

IconData movementIcon(MovementType t) => switch (t) {
      MovementType.sale => Icons.shopping_bag_outlined,
      MovementType.customerReturn => Icons.assignment_return_outlined,
      MovementType.supplierReturn => Icons.warehouse_outlined,
      MovementType.damaged => Icons.broken_image_outlined,
      MovementType.collection => Icons.payments_outlined,
      MovementType.adjustment => Icons.tune,
      MovementType.reversal => Icons.undo,
    };
