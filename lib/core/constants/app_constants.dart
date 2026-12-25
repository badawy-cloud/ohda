/// ثوابت «عهدة» — ألوان ومسافات وحدود شاشات موحّدة.
/// Navy هو الأساسي، Emerald للفلوس فقط، Amber للتنبيه.
library;

import 'package:flutter/material.dart';

abstract final class AppColors {
  static const bg = Color(0xFFF7F8FA);
  static const card = Colors.white;
  static const border = Color(0xFFE8ECF2);
  static const navy = Color(0xFF0F2A4A);
  static const navyDeep = Color(0xFF0A1E36);
  static const emerald = Color(0xFF0F766E); // فلوس فقط
  static const amber = Color(0xFFD97706); // تنبيه فقط
  static const muted = Color(0xFF64748B);
  static const danger = Color(0xFFB42318);
  static const darkBg = Color(0xFF0B1220);
  static const darkCard = Color(0xFF131C2E);
  static const darkBorder = Color(0xFF24314A);
}

abstract final class AppSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;

  static double pagePadding(double width) => width < 360
      ? 12
      : width < 600
          ? 16
          : width < 900
              ? 24
              : 32;

  static const maxContentWidth = 1100.0;
  static const maxFormWidth = 560.0;
  static const minTouch = 48.0;
}

abstract final class Breakpoints {
  static const smallPhone = 360.0;
  static const largePhone = 600.0;
  static const tablet = 900.0;
}

/// أنواع عمليات طابور المزامنة.
abstract final class SyncOpTypes {
  static const customer = 'customer';
  static const order = 'order';
  static const orderCancel = 'order_cancel';
  static const orderEdit = 'order_edit';
  static const collection = 'collection';
  static const debtAdjust = 'debt_adjust';
  static const noPurchase = 'no_purchase';
  static const expense = 'expense';
  static const delivery = 'delivery';
  static const deliveryCreate = 'delivery_create';
  static const stockAlert = 'stock_alert';
  static const invoice = 'invoice';
  static const invoiceSettle = 'invoice_settle';
  static const movement = 'movement';
  static const custody = 'custody';
  static const custodyConfirm = 'custody_confirm';
  static const closing = 'closing';

  static const labels = {
    customer: 'عميل جديد',
    order: 'طلب عميل',
    orderCancel: 'إلغاء طلب',
    orderEdit: 'تعديل فاتورة',
    collection: 'تحصيل آجل',
    debtAdjust: 'رصيد/تعديل دين',
    noPurchase: 'زيارة بدون شراء',
    expense: 'مصروف',
    delivery: 'تسليم توصيل',
    deliveryCreate: 'إنشاء طلب توصيل',
    stockAlert: 'تنبيه نقص مخزون',
    invoice: 'فاتورة محل',
    invoiceSettle: 'تسوية فاتورة محل',
    movement: 'حركة عهدة',
    custody: 'صرف عهدة',
    custodyConfirm: 'تأكيد استلام عهدة',
    closing: 'تقفل اليوم',
  };
}

/// طرق الدفع — قيم السيرفر: cash/credit/transfer/partial.
abstract final class PaymentTypes {
  static const cash = 'cash';
  static const transfer = 'transfer';
  static const credit = 'credit'; // آجل
  static const partial = 'partial'; // جزئي

  static const labels = {
    cash: 'كاش',
    transfer: 'تحويل',
    credit: 'آجل',
    partial: 'جزئي',
  };

  /// نوع الدفع المستنتج من المدفوع مقابل الإجمالي (قروش).
  /// [channel] كاش أو تحويل لما يكون الدفع كامل/جزئي.
  static String derive({
    required int totalPiasters,
    required int paidPiasters,
    String channel = cash,
  }) {
    if (paidPiasters <= 0) return credit;
    if (paidPiasters >= totalPiasters) return channel;
    return partial;
  }
}

abstract final class ExpenseCategories {
  static const fuel = 'fuel';
  static const toll = 'toll';
  static const maintenance = 'maintenance';
  static const other = 'other';
  static const labels = {
    fuel: 'بنزين',
    toll: 'كارتة',
    maintenance: 'صيانة',
    other: 'أخرى',
  };
}

const noPurchaseReasons = [
  'عنده بضاعة كفاية',
  'المحل مقفول',
  'السعر مش مناسب',
  'طلب تأجيل الزيارة',
  'سبب تاني',
];

/// قنوات إشعارات Android — لكل نوع صوت واهتزاز مميز.
abstract final class NotificationChannels {
  static const delivery = 'ohda_delivery';
  static const custody = 'ohda_custody';
  static const closing = 'ohda_closing';
  static const stock = 'ohda_stock';
  static const sync = 'ohda_sync';
  static const all = [delivery, custody, closing, stock, sync];

  static String forType(String? type) => switch (type) {
        'delivery' ||
        'delivery_order' ||
        'delivery_new' ||
        'delivery_cancelled' =>
          delivery,
        'custody' || 'custody_issued' || 'load' || 'load_confirmed' => custody,
        'order_edited' ||
        'closing' ||
        'day_closing' ||
        'closing_approved' ||
        'closing_returned' =>
          closing,
        'stock' || 'stock_alert' => stock,
        _ => sync, // sync_rejected وغيرها
      };
}
