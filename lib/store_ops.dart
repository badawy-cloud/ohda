part of 'store.dart';

/// عمليات المبيعات الميدانية داخل AppController:
/// عملاء/وحدات/طلبات/توصيل/مصاريف/تنبيهات/ledger + ربط SyncService.
/// قواعد ملزمة: فلوس قروش، مخزون بالقطعة، دستة=12، لا خصومات،
/// تحصيل لا يتجاوز الدين، توصيل منفصل لا يخصم عهدة، عميل المندوب
/// صاحبه فقط، رصيد افتتاحي أي حد مع ledger، إلغاء نفس اليوم قبل
/// التقفيل، مصاريف تتخصم من كاش التقفيل، موقوف مرفوض.
extension OhdaOps on AppController {
  // ---------- ربط المزامنة ----------
  void _wireSync() {
    sync.setExecutor((op) async {
      if (demoMode) return;
      final sb = _sb;
      // حارس أخير: عملية صاحب تاني ما تتنفذش تحت الجلسة دي أبدًا.
      final owner = op.payload[SyncService.ownerKey]?.toString();
      if (owner != null &&
          owner.isNotEmpty &&
          owner != sb?.auth.currentUser?.id) {
        throw StateError('العملية دي بتاعة حساب تاني — مستنية صاحبه يرجع');
      }
      if (sb == null || business == null) {
        throw StateError('لسه مش مربوط بنشاط');
      }
      if (isSuspended) {
        throw StateError('الحساب موقوف مؤقتًا — الطابور واقف لحد التفعيل');
      }
      await RpcGateway(sb).execute(op);
      online = true;
      _syncReloadTimer?.cancel();
      _syncReloadTimer = Timer(const Duration(milliseconds: 900), () {
        if (!demoMode && business != null) _loadFromSupabase();
      });
    });
    sync.setImageExecutor((op) async {
      if (demoMode) return;
      final sb = _sb;
      // حارس أخير زي العمليات: صورة صاحب تاني ما تترفعش تحت الجلسة دي.
      final owner = op.ownerUserId;
      if (owner != null &&
          owner.isNotEmpty &&
          owner != sb?.auth.currentUser?.id) {
        throw StateError('الصورة دي بتاعة حساب تاني — مستنية صاحبه يرجع');
      }
      if (sb == null) throw StateError('لسه مش مربوط');
      final bytes = await File(op.localPath).readAsBytes();
      try {
        await sb.storage.from('invoices').uploadBinary(
              op.storagePath,
              bytes,
              fileOptions:
                  const FileOptions(contentType: 'image/jpeg', upsert: true),
            );
      } on StorageException catch (e) {
        // 413 = الصورة أكبر من حد الباكت: رفض دائم، إعادة المحاولة
        // مش هتصغّرها — من غير تصنيفها كانت بتقفل طابور الصور كله.
        if (e.statusCode == '403' ||
            e.statusCode == '400' ||
            e.statusCode == '413') {
          throw SyncRejectedException('رفع الصورة اترفض: ${e.message}');
        }
        rethrow;
      }
      // ربط الصورة بالمصروف بعد رفعها (الفاتورة مربوطة من الأول بمسارها)
      if (op.kind == 'expense' && op.linkedOpId != null) {
        try {
          await sb
              .from('expenses')
              .update({'image_path': op.storagePath}).eq('id', op.linkedOpId!);
        } catch (_) {
          // المصروف نفسه لسه في الطابور؛ المسار محفوظ في حمولته أصلًا
        }
        expenses = expenses
            .map((e) => e.clientOpId == op.linkedOpId
                ? e.copyWith(imagePath: op.storagePath, imagePending: false)
                : e)
            .toList();
        refreshUi();
      }
    });
    sync.onRejected = _onSyncRejected;
    sync.onRetry = _onSyncRetry;
    sync.onImageRejected = _onImageRejected;
    sync.addListener(() {
      pendingOps = sync.state.pendingCount;
      online = sync.state.online;
      refreshUi();
    });
    unawaited(sync.start());
  }

  /// رفض نهائي لرفع صورة: المسار المحفوظ بيشاور على ملف ما وصلش
  /// التخزين أصلًا، فلو فضل هيظهر زر صورة مكسور على طول والمدير
  /// يفتكر إن الإيصال/صورة الفاتورة موجودة. نمسحه من الحالة
  /// المحلية ومن العملية المعلّقة (لو لسه ما اتبعتتش) ومن صف
  /// السيرفر (لو اتزامنت)، ونبلّغ صاحب الجهاز إن الصورة ما
  /// اترفعتش بدل ما تضيع بصمت.
  void _onImageRejected(ImageOp op, Object error) {
    final linked = op.linkedOpId;
    if (linked == null) return;
    if (op.kind == 'expense') {
      expenses = expenses
          .map((e) => e.clientOpId == linked
              ? e.copyWith(imagePending: false, clearImagePath: true)
              : e)
          .toList();
    } else if (op.kind == 'invoice') {
      invoices = invoices
          .map((i) => i.clientOpId == linked || i.id == linked
              ? i.copyWith(clearImagePath: true)
              : i)
          .toList();
    } else {
      return;
    }
    sync.updatePendingPayload(linked, {'image_path': null});
    _cacheSnapshot();
    refreshUi();
    final label = op.kind == 'expense' ? 'صورة إيصال المصروف' : 'صورة فاتورة المحل';
    unawaited(NotificationService.instance.showLocal(
      type: 'sync',
      title: 'صورة ما اترفعتش',
      body: '$label اترفض رفعها نهائيًا — البيانات نفسها محفوظة من غير صورة.',
    ));
    unawaited(_clearRejectedImageOnServer(op));
  }

  Future<void> _clearRejectedImageOnServer(ImageOp op) async {
    final sb = _sb;
    final linked = op.linkedOpId;
    if (demoMode || sb == null || linked == null) return;
    // العملية المرتبطة ممكن تكون بتتبعت دلوقتي فتعديل حمولتها
    // يفشل، والصف يوصل السيرفر بالمسار المكسور بعد ما نمسحه.
    // نستنى خروجها من الطابور وبعدين نمسح من الصف نفسه.
    for (var i = 0; i < 45 && sync.isPending(linked); i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    try {
      await sb
          .from(op.kind == 'expense' ? 'expenses' : 'invoices')
          .update({'image_path': null}).eq('id', linked);
    } catch (_) {
      // فاتورة اتسوت/اتقفلت أو صلاحية اتغيرت: المسح المحلي
      // والإشعار حصلين، وزر الصورة المكسور يفضل على السيرفر بس.
    }
  }

  /// رفض دائم: نرجّع الحالة المتفائلة لصورتها الصحيحة ونظهر السبب.
  void _onSyncRejected(SyncOp op, Object error) {
    final message = error is SyncRejectedException ? error.message : '$error';
    final isConflict = error is SyncRejectedException && error.isConflict;
    switch (op.type) {
      case SyncOpTypes.delivery:
        // تعارض توصيل ملغاة: يظهر ملغيًا ولا يُسلَّم، والدين يرجع
        final deliveryId = op.payload['delivery_order_id']?.toString();
        final paid = (op.payload['paid_piasters'] as num?)?.toInt() ?? 0;
        final total = (op.payload['total_piasters'] as num?)?.toInt() ?? 0;
        deliveryOrders = deliveryOrders
            .map((d) => d.id == deliveryId
                ? d.copyWith(
                    status: isConflict ? 'cancelled' : 'pending',
                    paidPiasters: 0,
                    pendingSync: false,
                    clearDeliveredAt: true,
                    conflictError: message,
                  )
                : d)
            .toList();
        final customerId = op.payload['customer_id']?.toString();
        // الدين يرجع بس لو التسليم لسه مطبّق محليًا: إعادة
        // محاولة ما رجّعتش الحالة (أو رفض تاني من غير إعادة
        // تطبيق) ما ينفعش تخصم الدين مرة تانية.
        final wasDelivered = deliveryOrders
            .any((d) => d.id == deliveryId && d.status == 'delivered');
        if (customerId != null && wasDelivered) {
          _revertDebtOnRejection(customerId, -(total - paid));
        }
      case SyncOpTypes.deliveryCreate:
        // تسليم معلّق ورا الإنشاء المرفوض لازم يتشال معاه ويرجع
        // أثره: الطلب ما وصلش السيرفر أصلًا، فلو فضل هيتزامن على
        // طلب مش موجود فيترفض، ورفضه يرجّع الطلب «مستني» حي
        // (مش ملغي) ويفضل دينه محسوب لحد لحظة الرفض التاني.
        final rejectedDelivery = deliveryOrders
                .where((d) => d.clientOpId == op.clientOpId)
                .firstOrNull ??
            deliveryOrders.where((d) => d.id == op.clientOpId).firstOrNull;
        if (rejectedDelivery != null) {
          for (final queued in sync.pending
              .where((o) =>
                  o.type == SyncOpTypes.delivery &&
                  o.payload['delivery_order_id'] == rejectedDelivery.id)
              .toList()) {
            if (sync.removePendingNow(queued.clientOpId)) {
              final paid =
                  (queued.payload['paid_piasters'] as num?)?.toInt() ?? 0;
              final total =
                  (queued.payload['total_piasters'] as num?)?.toInt() ?? 0;
              _revertDebtOnRejection(rejectedDelivery.customerId, -(total - paid));
            }
          }
        }
        deliveryOrders = deliveryOrders
            .map((d) => d.id == rejectedDelivery?.id
                ? d.copyWith(
                    status: 'cancelled',
                    paidPiasters: 0,
                    pendingSync: false,
                    clearDeliveredAt: true,
                    conflictError: message)
                : d)
            .toList();
      case SyncOpTypes.order:
        final rejectedOrder =
            orders.where((o) => o.clientOpId == op.clientOpId).firstOrNull;
        orders = orders
            .map((o) => o.clientOpId == op.clientOpId
                ? o.copyWith(
                    status: 'cancelled', pendingSync: false, syncError: message)
                : o)
            .toList();
        if (rejectedOrder != null && !rejectedOrder.isCancelled) {
          _revertDebtOnRejection(
              rejectedOrder.customerId,
              -(rejectedOrder.debtAddedPiasters -
                  rejectedOrder.oldDebtCollectedPiasters));
        }
        // تعديل/إلغاء معلّق ورا الإنشاء المرفوض لازم يتشال معاه:
        // الطلب ما وصلش السيرفر أصلًا، فلو فضل هيتزامن على طلب
        // مش موجود فيترفض، ورفضه يرجّع نسخة ما قبل التعديل حيّة
        // (أو يفك الإلغاء) ويبوّظ دين العميل رغم رفض الإنشاء.
        if (rejectedOrder != null) {
          for (final queued in sync.pending
              .where((o) =>
                  (o.type == SyncOpTypes.orderEdit ||
                      o.type == SyncOpTypes.orderCancel) &&
                  o.payload['order_id'] == rejectedOrder.id)
              .toList()) {
            sync.removePendingNow(queued.clientOpId);
          }
        }
      case SyncOpTypes.orderEdit:
        // رفض تعديل فاتورة: نرجّع الفاتورة والدين لما قبل التعديل،
        // والسبب يظهر على الفاتورة نفسها.
        final restore = op.payload['_restore_order'];
        final delta = (op.payload['_debt_delta'] as num?)?.toInt() ?? 0;
        if (restore is Map) {
          final original =
              CustomerOrder.fromJson(Map<String, dynamic>.from(restore));
          // تعديل تاني معلّق ورا المرفوض على نفس الفاتورة: حالته
          // المحلية مطلقة (بنود ومدفوع نهائيين) فتفضل زي ما هي
          // والدين ما يتحركش، بس لقطة استرجاعه كانت حالة التعديل
          // المرفوض نفسه — لو اترفض هو كمان كان هيرجّعها حيّة
          // ويبوّظ الدين. ننقل له لقطة ما قبل المرفوض ونجمع
          // فرق الدين، فيرجع للأصل الصح لو اترفض.
          final nextEdit = sync.pending
              .where((o) =>
                  o.type == SyncOpTypes.orderEdit &&
                  o.payload['order_id'] == original.id)
              .firstOrNull;
          final chained = nextEdit != null &&
              sync.updatePendingPayload(nextEdit.clientOpId, {
                '_restore_order': restore,
                '_debt_delta': delta +
                    ((nextEdit.payload['_debt_delta'] as num?)?.toInt() ?? 0),
              });
          if (!chained) {
            // إلغاء معلّق ورا التعديل المرفوض (إنشاء الفاتورة كان
            // بيتبعت وقت الإلغاء فالإلغاء ركب الطابور ورا التعديل):
            // نرجّع نسخة السيرفر الأصلية بس تفضل ملغية، والدين ما
            // يتحركش — الإلغاء شال دين النسخة المعدّلة محليًا
            // وهيشيل دين الأصلية على السيرفر. لو رجّعناها حيّة
            // وحرّكنا الدين، واترفض الإلغاء بعدها، رفضه ما كانش
            // هيرجّع الدين (الفاتورة مش ملغية عنده) فيفضل ناقص.
            final cancelQueued = sync.pending.any((o) =>
                o.type == SyncOpTypes.orderCancel &&
                o.payload['order_id'] == original.id);
            orders = orders
                .map((o) => o.id == original.id
                    ? original.copyWith(
                        status: cancelQueued ? 'cancelled' : original.status,
                        pendingSync: cancelQueued,
                        syncError: message)
                    : o)
                .toList();
            if (!cancelQueued) {
              _revertDebtOnRejection(original.customerId, -delta);
            }
          }
        }
      case SyncOpTypes.orderCancel:
        final orderId = op.payload['order_id']?.toString();
        final cancelledOrder = orders.where((o) => o.id == orderId).firstOrNull;
        orders = orders
            .map((o) => o.id == orderId
                ? o.copyWith(
                    status: 'completed', pendingSync: false, syncError: message)
                : o)
            .toList();
        if (cancelledOrder != null && cancelledOrder.isCancelled) {
          _revertDebtOnRejection(
              cancelledOrder.customerId,
              cancelledOrder.debtAddedPiasters -
                  cancelledOrder.oldDebtCollectedPiasters);
        }
      case SyncOpTypes.expense:
        expenses = expenses
            .map((e) => e.clientOpId == op.clientOpId
                ? e.copyWith(pendingSync: false, status: 'rejected')
                : e)
            .toList();
      case SyncOpTypes.collection:
        final cid = op.payload['customer_id']?.toString();
        final amt = (op.payload['amount_piasters'] as num?)?.toInt() ?? 0;
        // الدين يرجع بس لو حركة التحصيل لسه محسوبة: رفض تاني
        // بعد إعادة محاولة ما رجّعتش الحالة كان بيزوّد الدين
        // بمبلغ التحصيل مرة تانية فوق الرجوع الأول.
        final stillCounted = movements.any((m) =>
            m.clientOpId == op.clientOpId && !m.isSyncRejected);
        if (cid != null && stillCounted) {
          _revertDebtOnRejection(cid, amt);
        }
        // حركة التحصيل المحلية وزيارتها لازم يتعلموا مرفوضين زي
        // أي حركة: من غير كده يفضلوا «مستنيين مزامنة» ويتحسب
        // مبلغهم في كاش التقفيل وملخص اليوم رغم إن السيرفر رفضه
        // والدين رجع — لحد ما تحديث ناجح يمسحهم.
        movements = movements
            .map((m) => m.clientOpId == op.clientOpId
                ? Movement(
                    id: m.id,
                    repId: m.repId,
                    productId: m.productId,
                    type: m.type,
                    quantity: m.quantity,
                    unitPricePiasters: m.unitPricePiasters,
                    totalPiasters: m.totalPiasters,
                    paymentType: m.paymentType,
                    customerName: m.customerName,
                    note: '${m.note ?? ''} [اترفضت: $message]'.trim(),
                    reversesId: m.reversesId,
                    clientOpId: m.clientOpId,
                    orderId: m.orderId,
                    customerId: m.customerId,
                    deliveryOrderId: m.deliveryOrderId,
                    createdAt: m.createdAt,
                    pendingSync: false,
                  )
                : m)
            .toList();
        routeVisits = routeVisits
            .map((v) => v.clientOpId == op.clientOpId
                ? RouteVisit(
                    id: v.id,
                    customerId: v.customerId,
                    customerName: v.customerName,
                    repId: v.repId,
                    outcome: v.outcome,
                    reason: message,
                    note: v.note,
                    clientOpId: v.clientOpId,
                    createdAt: v.createdAt,
                    pendingSync: false,
                  )
                : v)
            .toList();
      case SyncOpTypes.debtAdjust:
        // تعديل دين تاني معلّق ورا المرفوض هدفه المطلق اتحسب
        // والدين شامل فرق المرفوض، فلو فضل زي ما هو هيتزامن
        // ويرجّع الدين الوهمي على السيرفر. نرجّع فرق المرفوض
        // محليًا (وده بيحرّك هدف اللي وراه بنفس المقدار) ونشيل
        // قيده من الدفتر، وبعدين نجيب حالة السيرفر الحقيقية.
        final adjustCustomerId = op.payload['customer_id']?.toString();
        final adjustEntry = ledger
            .where((e) => e.id == 'local-${op.clientOpId}')
            .firstOrNull;
        final adjustDelta =
            (op.payload['_debt_delta'] as num?)?.toInt() ??
                adjustEntry?.amountPiasters;
        if (adjustEntry != null) {
          ledger = ledger.where((e) => e.id != adjustEntry.id).toList();
        }
        if (adjustCustomerId != null &&
            adjustDelta != null &&
            adjustDelta != 0) {
          _revertDebtOnRejection(adjustCustomerId, -adjustDelta);
        }
        if (!demoMode) unawaited(_loadFromSupabase());
      case SyncOpTypes.closing:
        closings = closings
            .map((cl) =>
                cl.clientOpId == op.clientOpId || cl.id == op.clientOpId
                    ? cl.copyWith(
                        status: ClosingStatus.returned, reviewNote: message)
                    : cl)
            .toList();
      case SyncOpTypes.movement:
        movements = movements
            .map((m) => m.clientOpId == op.clientOpId
                ? Movement(
                    id: m.id,
                    repId: m.repId,
                    productId: m.productId,
                    type: m.type,
                    quantity: m.quantity,
                    unitPricePiasters: m.unitPricePiasters,
                    totalPiasters: m.totalPiasters,
                    paymentType: m.paymentType,
                    customerName: m.customerName,
                    note: '${m.note ?? ''} [اترفضت: $message]'.trim(),
                    reversesId: m.reversesId,
                    clientOpId: m.clientOpId,
                    orderId: m.orderId,
                    customerId: m.customerId,
                    deliveryOrderId: m.deliveryOrderId,
                    createdAt: m.createdAt,
                    pendingSync: false,
                  )
                : m)
            .toList();
      case SyncOpTypes.invoice:
        // تسوية معلّقة ورا إنشاء الفاتورة المرفوض لازم تتشال معاه
        // ويرجع أثرها فورًا: الفاتورة ما وصلتش السيرفر أصلًا، فلو
        // فضلت التسوية هتتزامن على فاتورة مش موجودة فتترفض،
        // ولحد لحظة الرفض التاني الكاش محسوب في تقفيل اليوم ودين
        // العميل زايد على فاتورة مرفوضة أصلًا.
        final rejectedInvoice =
            invoices.where((i) => i.clientOpId == op.clientOpId).firstOrNull;
        if (rejectedInvoice != null && rejectedInvoice.isSettled) {
          for (final queued in sync.pending
              .where((o) =>
                  o.type == SyncOpTypes.invoiceSettle &&
                  o.payload['invoice_id'] == rejectedInvoice.id)
              .toList()) {
            sync.removePendingNow(queued.clientOpId);
          }
          if (rejectedInvoice.customerId != null) {
            _revertDebtOnRejection(
                rejectedInvoice.customerId!,
                -(rejectedInvoice.totalPiasters -
                    rejectedInvoice.paidPiasters));
          }
        }
        invoices = invoices
            .map((i) => i.clientOpId == op.clientOpId
                ? i.copyWith(
                    status: InvoiceStatus.rejected,
                    paidPiasters: 0,
                    settlementStatus: 'unsettled',
                    pendingSync: false,
                    clearPaidMethod: true,
                    clearSettledAt: true,
                    reviewNote: message)
                : i)
            .toList();
      case SyncOpTypes.invoiceSettle:
        // رفض تسوية فاتورة المحل: الفاتورة ترجع غير مسوّاة والدين
        // اللي اتزاد محليًا يتشال، وبعدين نجيب حالة السيرفر
        // الحقيقية (ممكن تكون اتلغت أو اتسوّت من المدير في النص).
        final invoiceId = op.payload['invoice_id']?.toString();
        final inv = invoices.where((i) => i.id == invoiceId).firstOrNull;
        if (inv != null && inv.isSettled) {
          invoices = invoices
              .map((i) => i.id == inv.id
                  ? i.copyWith(
                      paidPiasters: 0,
                      settlementStatus: 'unsettled',
                      pendingSync: false,
                      clearPaidMethod: true,
                      clearSettledAt: true)
                  : i)
              .toList();
          if (inv.customerId != null) {
            _revertDebtOnRejection(
                inv.customerId!, -(inv.totalPiasters - inv.paidPiasters));
          }
        }
        if (!demoMode) unawaited(_loadFromSupabase());
      case SyncOpTypes.noPurchase:
        routeVisits = routeVisits
            .map((v) => v.clientOpId == op.clientOpId
                ? RouteVisit(
                    id: v.id,
                    customerId: v.customerId,
                    customerName: v.customerName,
                    repId: v.repId,
                    outcome: v.outcome,
                    reason: message,
                    note: v.note,
                    clientOpId: v.clientOpId,
                    createdAt: v.createdAt,
                    pendingSync: false,
                  )
                : v)
            .toList();
      case SyncOpTypes.stockAlert:
        stockAlerts = stockAlerts
            .map((a) => a.clientOpId == op.clientOpId
                ? a.copyWith(pendingSync: false, status: 'rejected')
                : a)
            .toList();
      case SyncOpTypes.custody:
        unawaited(_loadFromSupabase());
      case SyncOpTypes.custodyConfirm:
        loads = loads
            .map((l) => l.id == op.payload['load_id']
                ? l.copyWith(status: LoadStatus.pending)
                : l)
            .toList();
        // الرفض ممكن يكون عشان التحميل اتلغى على السيرفر، فنجيب
        // الحالة الحقيقية بدل ما يفضل ظاهر «بانتظار التأكيد».
        unawaited(_loadFromSupabase());
      case SyncOpTypes.customer:
        // طلب معلّق ورا إنشاء العميل المرفوض لازم يتشال معاه
        // ويرجع أثره فورًا: العميل ما وصلش السيرفر أصلًا (مندوب
        // عمل عميل سريع من الفاتورة وباع له أوفلاين)، فلو فضل
        // الطلب هيتزامن على عميل مش موجود فيترفض، ولحد لحظة
        // الرفض التاني كاشه محسوب في تقفيل اليوم ودينه زايد
        // والعربية ناقصة على بيع لعميل مرفوض إنشاؤه.
        final rejectedCustomerId = op.payload['customer_id']?.toString();
        if (rejectedCustomerId != null) {
          for (final queued in sync.pending
              .where((o) =>
                  o.type == SyncOpTypes.order &&
                  o.payload['customer_id']?.toString() == rejectedCustomerId)
              .toList()) {
            if (!sync.removePendingNow(queued.clientOpId)) continue;
            final queuedOrder = orders
                .where((o) => o.clientOpId == queued.clientOpId)
                .firstOrNull;
            if (queuedOrder == null) continue;
            if (!queuedOrder.isCancelled) {
              _applyDebtDelta(
                  rejectedCustomerId,
                  -(queuedOrder.debtAddedPiasters -
                      queuedOrder.oldDebtCollectedPiasters));
            }
            orders = orders
                .map((o) => o.id == queuedOrder.id
                    ? o.copyWith(
                        status: 'cancelled',
                        pendingSync: false,
                        syncError: message)
                    : o)
                .toList();
            for (final dependent in sync.pending
                .where((o) =>
                    (o.type == SyncOpTypes.orderEdit ||
                        o.type == SyncOpTypes.orderCancel) &&
                    o.payload['order_id'] == queuedOrder.id)
                .toList()) {
              sync.removePendingNow(dependent.clientOpId);
            }
          }
          // وباقي العمليات المعلّقة على نفس العميل (تحصيل من رصيد
          // افتتاحي، تعديل دين، زيارة، فاتورة محل، طلب توصيل) نفس
          // الحكم: العميل ما وصلش السيرفر، فلو فضلت هتتزامن على
          // عميل مش موجود وتترفض، ولحد الرفض التاني كاش التحصيل
          // محسوب في التقفيل ودين العميل متغيّر على الفاضي.
          // نشيلها ونرجّع أثر كل واحدة زي ما رفضها هي كان هيرجّعه.
          for (final queued in sync.pending
              .where((o) =>
                  o.payload['customer_id']?.toString() ==
                      rejectedCustomerId &&
                  (o.type == SyncOpTypes.collection ||
                      o.type == SyncOpTypes.debtAdjust ||
                      o.type == SyncOpTypes.noPurchase ||
                      o.type == SyncOpTypes.invoice ||
                      o.type == SyncOpTypes.deliveryCreate))
              .toList()) {
            if (!sync.removePendingNow(queued.clientOpId)) continue;
            switch (queued.type) {
              case SyncOpTypes.collection:
                final amt =
                    (queued.payload['amount_piasters'] as num?)?.toInt() ?? 0;
                _applyDebtDelta(rejectedCustomerId, amt);
                movements = movements
                    .map((m) => m.clientOpId == queued.clientOpId
                        ? Movement(
                            id: m.id,
                            repId: m.repId,
                            productId: m.productId,
                            type: m.type,
                            quantity: m.quantity,
                            unitPricePiasters: m.unitPricePiasters,
                            totalPiasters: m.totalPiasters,
                            paymentType: m.paymentType,
                            customerName: m.customerName,
                            note: '${m.note ?? ''} [اترفضت: $message]'.trim(),
                            reversesId: m.reversesId,
                            clientOpId: m.clientOpId,
                            orderId: m.orderId,
                            customerId: m.customerId,
                            deliveryOrderId: m.deliveryOrderId,
                            createdAt: m.createdAt,
                            pendingSync: false,
                          )
                        : m)
                    .toList();
                routeVisits = routeVisits
                    .map((v) => v.clientOpId == queued.clientOpId
                        ? RouteVisit(
                            id: v.id,
                            customerId: v.customerId,
                            customerName: v.customerName,
                            repId: v.repId,
                            outcome: v.outcome,
                            reason: message,
                            note: v.note,
                            clientOpId: v.clientOpId,
                            createdAt: v.createdAt,
                            pendingSync: false,
                          )
                        : v)
                    .toList();
              case SyncOpTypes.debtAdjust:
                final entry = ledger
                    .where((e) => e.id == 'local-${queued.clientOpId}')
                    .firstOrNull;
                if (entry != null) {
                  _applyDebtDelta(rejectedCustomerId, -entry.amountPiasters);
                  ledger = ledger.where((e) => e.id != entry.id).toList();
                }
              case SyncOpTypes.noPurchase:
                routeVisits = routeVisits
                    .map((v) => v.clientOpId == queued.clientOpId
                        ? RouteVisit(
                            id: v.id,
                            customerId: v.customerId,
                            customerName: v.customerName,
                            repId: v.repId,
                            outcome: v.outcome,
                            reason: message,
                            note: v.note,
                            clientOpId: v.clientOpId,
                            createdAt: v.createdAt,
                            pendingSync: false,
                          )
                        : v)
                    .toList();
              case SyncOpTypes.invoice:
                final queuedInvoice = invoices
                    .where((i) => i.clientOpId == queued.clientOpId)
                    .firstOrNull;
                if (queuedInvoice != null) {
                  for (final settle in sync.pending
                      .where((o) =>
                          o.type == SyncOpTypes.invoiceSettle &&
                          o.payload['invoice_id'] == queuedInvoice.id)
                      .toList()) {
                    sync.removePendingNow(settle.clientOpId);
                  }
                  if (queuedInvoice.isSettled) {
                    _applyDebtDelta(
                        rejectedCustomerId,
                        -(queuedInvoice.totalPiasters -
                            queuedInvoice.paidPiasters));
                  }
                  invoices = invoices
                      .map((i) => i.id == queuedInvoice.id
                          ? i.copyWith(
                              status: InvoiceStatus.rejected,
                              paidPiasters: 0,
                              settlementStatus: 'unsettled',
                              pendingSync: false,
                              clearPaidMethod: true,
                              clearSettledAt: true,
                              reviewNote: message)
                          : i)
                      .toList();
                }
              case SyncOpTypes.deliveryCreate:
                final queuedDelivery = deliveryOrders
                    .where((d) => d.clientOpId == queued.clientOpId)
                    .firstOrNull;
                if (queuedDelivery != null) {
                  for (final deliver in sync.pending
                      .where((o) =>
                          o.type == SyncOpTypes.delivery &&
                          o.payload['delivery_order_id'] == queuedDelivery.id)
                      .toList()) {
                    if (sync.removePendingNow(deliver.clientOpId)) {
                      final paid =
                          (deliver.payload['paid_piasters'] as num?)?.toInt() ??
                              0;
                      final total =
                          (deliver.payload['total_piasters'] as num?)
                                  ?.toInt() ??
                              0;
                      _applyDebtDelta(
                          rejectedCustomerId, -(total - paid));
                    }
                  }
                  deliveryOrders = deliveryOrders
                      .map((d) => d.id == queuedDelivery.id
                          ? d.copyWith(
                              status: 'cancelled',
                              paidPiasters: 0,
                              pendingSync: false,
                              clearDeliveredAt: true,
                              conflictError: message)
                          : d)
                      .toList();
                }
            }
          }
          // الرصيد الافتتاحي نفسه كان جوه عملية الإنشاء المرفوضة،
          // فدين عميل ما وصلش السيرفر لازم يتصفّر مش يفضل ظاهر.
          final rejectedCustomer = customerById(rejectedCustomerId);
          if (rejectedCustomer != null &&
              rejectedCustomer.currentDebtPiasters != 0) {
            _applyDebtDelta(
                rejectedCustomerId, -rejectedCustomer.currentDebtPiasters);
          }
        }
        customers = customers
            .map((c) => c.id == op.payload['customer_id']
                ? c.copyWith(pendingSync: false, syncError: message)
                : c)
            .toList();
    }
    error = 'عملية اترفضت في المزامنة: $message';
    _cacheSnapshot();
    refreshUi();
  }

  /// إعادة محاولة عملية مرفوضة: نرجّع الحالة المتفائلة فورًا زي
  /// ما كانت قبل الرفض، بدل ما تفضل مرفوضة/ملغية وإجمالياتها
  /// بره الحساب لحد ما المزامنة تنجح وإعادة التحميل توصل —
  /// المستخدم صحّح السبب وضغط إعادة محاولة، فالعملية رجعت
  /// للطابور وشكلها لازم يرجع معاها وإلا ممكن يعيد إدخالها
  /// فيتضاعف أثرها. كل حالة محروسة بعلامة الرجوع بتاعة الرفض
  /// (حالة مرفوضة/ملغية بسبب، حركة معلّمة) فلو الحالة اتغيّرت
  /// بعد الرفض (اتسوت الفاتورة من جديد مثلًا) ما نلمسهاش، ولو
  /// اترفضت تاني الرجوع في _onSyncRejected يحصل مرة واحدة.
  /// تعديل الفاتورة وصرف العهدة ما لهمش إعادة تطبيق محلية:
  /// لقطة ما قبل التعديل هي اللي محفوظة مش النسخة المعدّلة،
  /// والعهدة بتتظبط بإعادة تحميل السيرفر — دول يفضلوا على
  /// حالهم لحد نجاح المزامنة.
  void _onSyncRetry(SyncOp op) {
    int p(String key) => (op.payload[key] as num?)?.toInt() ?? 0;
    String? s(String key) => op.payload[key]?.toString();
    Movement unreject(Movement m) => Movement(
          id: m.id,
          repId: m.repId,
          productId: m.productId,
          type: m.type,
          quantity: m.quantity,
          unitPricePiasters: m.unitPricePiasters,
          totalPiasters: m.totalPiasters,
          paymentType: m.paymentType,
          customerName: m.customerName,
          note: m.note?.split(' [اترفضت:').first.trim(),
          reversesId: m.reversesId,
          clientOpId: m.clientOpId,
          orderId: m.orderId,
          customerId: m.customerId,
          deliveryOrderId: m.deliveryOrderId,
          createdAt: m.createdAt,
          pendingSync: true,
        );
    switch (op.type) {
      case SyncOpTypes.delivery:
        final d = deliveryOrders
            .where((x) => x.id == s('delivery_order_id'))
            .firstOrNull;
        if (d != null && d.status != 'delivered' && d.conflictError != null) {
          deliveryOrders = deliveryOrders
              .map((x) => x.id == d.id
                  ? x.copyWith(
                      status: 'delivered',
                      paidPiasters: p('paid_piasters'),
                      paymentType: s('payment_type'),
                      paidMethod: s('paid_method'),
                      clearPaidMethod: p('paid_piasters') == 0,
                      deliveredAt: DateTime.now(),
                      pendingSync: true,
                      clearConflictError: true,
                    )
                  : x)
              .toList();
          if (s('customer_id') != null) {
            _applyDebtDelta(
                s('customer_id')!, p('total_piasters') - p('paid_piasters'));
          }
        }
      case SyncOpTypes.deliveryCreate:
        deliveryOrders = deliveryOrders
            .map((d) => (d.clientOpId == op.clientOpId ||
                        d.id == op.clientOpId) &&
                    d.isCancelled &&
                    d.conflictError != null
                ? d.copyWith(
                    status: 'pending',
                    pendingSync: true,
                    clearConflictError: true)
                : d)
            .toList();
      case SyncOpTypes.order:
        final o =
            orders.where((x) => x.clientOpId == op.clientOpId).firstOrNull;
        if (o != null && o.isCancelled && o.syncError != null) {
          orders = orders
              .map((x) => x.id == o.id
                  ? x.copyWith(
                      status: 'completed',
                      pendingSync: true,
                      clearSyncError: true)
                  : x)
              .toList();
          _applyDebtDelta(
              o.customerId, o.debtAddedPiasters - o.oldDebtCollectedPiasters);
        }
      case SyncOpTypes.orderCancel:
        final o = orders.where((x) => x.id == s('order_id')).firstOrNull;
        if (o != null && !o.isCancelled) {
          orders = orders
              .map((x) => x.id == o.id
                  ? x.copyWith(
                      status: 'cancelled',
                      pendingSync: true,
                      clearSyncError: true)
                  : x)
              .toList();
          _applyDebtDelta(
              o.customerId, -(o.debtAddedPiasters - o.oldDebtCollectedPiasters));
        }
      case SyncOpTypes.expense:
        expenses = expenses
            .map((e) => e.clientOpId == op.clientOpId && e.status == 'rejected'
                ? e.copyWith(pendingSync: true, status: 'submitted')
                : e)
            .toList();
      case SyncOpTypes.collection:
        final m =
            movements.where((x) => x.clientOpId == op.clientOpId).firstOrNull;
        final cid = s('customer_id');
        final amt = p('amount_piasters');
        // لو الدين الحالي أقل من التحصيل فإعادة المحاولة هتترفض
        // تاني غالبًا؛ نسيبها مرجوعة بدل ما نخصم دين مش موجود
        // ورفضها التاني يرجّع مبلغ فوق الصفر.
        if (m != null &&
            m.isSyncRejected &&
            cid != null &&
            (customerById(cid)?.currentDebtPiasters ?? 0) >= amt) {
          movements = movements
              .map((x) => x.clientOpId == op.clientOpId ? unreject(x) : x)
              .toList();
          routeVisits = routeVisits
              .map((v) => v.clientOpId == op.clientOpId
                  ? RouteVisit(
                      id: v.id,
                      customerId: v.customerId,
                      customerName: v.customerName,
                      repId: v.repId,
                      outcome: v.outcome,
                      note: v.note,
                      clientOpId: v.clientOpId,
                      createdAt: v.createdAt,
                      pendingSync: true,
                    )
                  : v)
              .toList();
          _applyDebtDelta(cid, -amt);
        }
      case SyncOpTypes.debtAdjust:
        final cid = s('customer_id');
        final delta = (op.payload['_debt_delta'] as num?)?.toInt();
        final entryExists =
            ledger.any((e) => e.id == 'local-${op.clientOpId}');
        if (cid != null && delta != null && !entryExists) {
          _applyDebtDelta(cid, delta);
          if (isManager) {
            ledger = [
              LedgerEntry(
                id: 'local-${op.clientOpId}',
                customerId: cid,
                customerName: s('customer_name') ?? '',
                type: 'adjustment',
                amountPiasters: delta,
                balanceAfterPiasters:
                    customerById(cid)?.currentDebtPiasters,
                note: s('note'),
                createdBy: me?.userId,
                clientOpId: op.clientOpId,
                createdAt: DateTime.now(),
              ),
              ...ledger,
            ];
          }
        }
      case SyncOpTypes.closing:
        closings = closings
            .map((cl) => (cl.clientOpId == op.clientOpId ||
                        cl.id == op.clientOpId) &&
                    cl.status == ClosingStatus.returned
                ? cl.copyWith(
                    status: ClosingStatus.submitted, clearReviewNote: true)
                : cl)
            .toList();
      case SyncOpTypes.movement:
        movements = movements
            .map((m) => m.clientOpId == op.clientOpId && m.isSyncRejected
                ? unreject(m)
                : m)
            .toList();
      case SyncOpTypes.invoice:
        // التسوية المعلّقة ورا الإنشاء اتشالت وقت الرفض وما
        // ترجعش مع إعادة المحاولة؛ الفاتورة ترجع غير مسوّاة
        // والمستخدم يحوّلها تاني بعد ما إنشاؤها يتزامن.
        invoices = invoices
            .map((i) => i.clientOpId == op.clientOpId &&
                    i.status == InvoiceStatus.rejected
                ? i.copyWith(
                    status: InvoiceStatus.pending,
                    pendingSync: true,
                    clearReviewNote: true)
                : i)
            .toList();
      case SyncOpTypes.invoiceSettle:
        final inv = invoices.where((i) => i.id == s('invoice_id')).firstOrNull;
        if (inv != null &&
            inv.isUnsettled &&
            inv.status != InvoiceStatus.cancelled &&
            inv.status != InvoiceStatus.rejected) {
          final paid = p('paid_piasters');
          invoices = invoices
              .map((i) => i.id == inv.id
                  ? i.copyWith(
                      paidPiasters: paid,
                      paidMethod: paid > 0 ? s('paid_method') : null,
                      clearPaidMethod: paid == 0,
                      settlementStatus: 'settled',
                      settledAt: DateTime.now(),
                      pendingSync: true)
                  : i)
              .toList();
          if (inv.customerId != null) {
            _applyDebtDelta(inv.customerId!, inv.totalPiasters - paid);
          }
        }
      case SyncOpTypes.noPurchase:
        routeVisits = routeVisits
            .map((v) => v.clientOpId == op.clientOpId && !v.pendingSync
                ? RouteVisit(
                    id: v.id,
                    customerId: v.customerId,
                    customerName: v.customerName,
                    repId: v.repId,
                    outcome: v.outcome,
                    note: v.note,
                    clientOpId: v.clientOpId,
                    createdAt: v.createdAt,
                    pendingSync: true,
                  )
                : v)
            .toList();
      case SyncOpTypes.stockAlert:
        stockAlerts = stockAlerts
            .map((a) => a.clientOpId == op.clientOpId && a.status == 'rejected'
                ? a.copyWith(pendingSync: true, status: 'open')
                : a)
            .toList();
      case SyncOpTypes.custodyConfirm:
        loads = loads
            .map((l) => l.id == s('load_id') && l.status == LoadStatus.pending
                ? l.copyWith(status: LoadStatus.confirmed)
                : l)
            .toList();
      case SyncOpTypes.customer:
        final cust =
            customers.where((c) => c.id == s('customer_id')).firstOrNull;
        if (cust != null && cust.syncError != null) {
          customers = customers
              .map((c) => c.id == cust.id
                  ? c.copyWith(pendingSync: true, clearSyncError: true)
                  : c)
              .toList();
          // الرصيد الافتتاحي اتصفّر وقت الرفض، يرجع مع إعادة
          // المحاولة زي ما كان جوه عملية الإنشاء.
          final opening = p('opening_balance_piasters');
          if (opening > 0) _applyDebtDelta(cust.id, opening);
        }
    }
    _cacheSnapshot();
    refreshUi();
  }

  /// ترحيل طوابير SharedPreferences القديمة إلى drift مرة واحدة.
  Future<void> _migrateLegacyQueues() async {
    final prefs = await SharedPreferences.getInstance();
    final rawMovements = prefs.getString('ohda_queue_v1');
    if (rawMovements != null) {
      try {
        for (final e in jsonDecode(rawMovements) as List) {
          final params = Map<String, dynamic>.from(e as Map);
          refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
          await sync.enqueue(
            type: SyncOpTypes.movement,
            payload: params,
            clientOpId: params['p_client_op_id']?.toString(),
          );
        }
      } catch (_) {}
      await prefs.remove('ohda_queue_v1');
    }
    final rawInvoices = prefs.getString('ohda_invoice_queue_v1');
    if (rawInvoices != null) {
      try {
        for (final e in jsonDecode(rawInvoices) as List) {
          final item = Map<String, dynamic>.from(e as Map);
          final inv = Invoice.fromJson(item);
          final b64 = item['image_base64'] as String?;
          String? imagePath;
          if (b64 != null && business != null) {
            imagePath = '${business!.id}/${inv.repId}/${inv.id}.jpg';
            refreshUi(); // Optimistic
            await sync.enqueueImage(
              kind: 'invoice',
              storagePath: imagePath,
              bytes: base64Decode(b64),
              linkedOpId: inv.clientOpId,
            );
          }
          refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
          await sync.enqueue(
            type: SyncOpTypes.invoice,
            clientOpId: inv.clientOpId,
            payload: {
              'business_id': business?.id,
              'rep_id': inv.repId,
              'invoice_date': inv.date.toIso8601String().substring(0, 10),
              'shop_name': inv.shopName,
              'invoice_number': inv.invoiceNumber,
              'total_piasters': inv.totalPiasters,
              'paid_piasters': inv.paidPiasters,
              'note': inv.note,
              'image_path': imagePath,
            },
          );
        }
      } catch (_) {}
      await prefs.remove('ohda_invoice_queue_v1');
    }
  }

  // ---------- تحميل + كاش drift ----------
  Future<void> _loadNewData(String bizId) async {
    final snap =
        await OhdaRepository(_sb!).fetchAll(bizId, includeLedger: isManager);
    newBackendReady = snap.backendReady;
    if (!snap.backendReady &&
        (customers.isNotEmpty || orders.isNotEmpty || expenses.isNotEmpty)) {
      // جلب جزئي فاشل ما يمسحش بيانات سليمة ولا يكتب فوق الكاش.
      return;
    }
    _applySnapshot(snap);
    _cacheSnapshot();
  }

  void _applySnapshot(OhdaSnapshot snap) {
    final pendingIds = sync.pending.map((o) => o.clientOpId).toSet();
    final pendingCustomerIds = sync.pending
        .map((o) => o.payload['customer_id']?.toString())
        .whereType<String>()
        .toSet();
    // تسوية فاتورة محل معلّقة زوّدت دين عميلها محليًا: عمليات
    // قديمة في الطابور مافيهاش customer_id، فنجيب العميل من
    // الفاتورة المحلية نفسها وإلا الدين يرجع لرقم السيرفر قبل
    // ما التسوية تتزامن وبعدين يقفز تاني.
    final pendingSettleIds = sync.pending
        .where((o) => o.type == SyncOpTypes.invoiceSettle)
        .map((o) => o.payload['invoice_id']?.toString())
        .whereType<String>()
        .toSet();
    for (final inv in invoices) {
      if (pendingSettleIds.contains(inv.id) && inv.customerId != null) {
        pendingCustomerIds.add(inv.customerId!);
      }
    }

    final localDebt = {for (final c in customers) c.id: c.currentDebtPiasters};
    final serverCustomerIds = snap.customers.map((c) => c.id).toSet();
    customers = [
      // عملاء محليين لسه في الطابور وما وصلوش السيرفر
      ...customers.where((c) =>
          c.pendingSync &&
          pendingCustomerIds.contains(c.id) &&
          !serverCustomerIds.contains(c.id)),
      ...snap.customers.map((c) =>
          pendingCustomerIds.contains(c.id) && localDebt[c.id] != null
              ? c.copyWith(currentDebtPiasters: localDebt[c.id])
              : c),
    ]..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
    productUnits = snap.productUnits;

    List<T> merge<T>(List<T> server, List<T> local, String? Function(T) opId,
        bool Function(T) isPending, String Function(T) idOf) {
      final serverOps = server.map(opId).whereType<String>().toSet();
      final keptLocal = local
          .where((e) =>
              isPending(e) &&
              opId(e) != null &&
              pendingIds.contains(opId(e)) &&
              !serverOps.contains(opId(e)))
          .toList();
      // تحديث على صف موجود أصلًا على السيرفر (تنبيه نقص اتحدّثت
      // كميته وعمليته لسه في الطابور): النسخة المحلية المعلّقة
      // هي الأحدث، وصف السيرفر بنفس المعرّف ما يظهرش جنبها
      // بالبيانات القديمة.
      final keptIds = keptLocal.map(idOf).toSet();
      return [
        ...keptLocal,
        ...server.where((e) => !keptIds.contains(idOf(e))),
      ];
    }

    final pendingOrderIds = sync.pending
        .map((o) => o.payload['order_id']?.toString())
        .whereType<String>()
        .toSet();
    final localOrders = {for (final o in orders) o.id: o};
    orders = [
      // الإنشاء المحلي id بتاعه هو opId، وصف السيرفر بمعرّف تاني
      // وبيحمل نفس client_op_id: لو التحديث وصل والعملية لسه
      // بتتبعت، المحلي ما يظهرش جنب صف السيرفر وإلا الكاش
      // والعهدة يتحسبوا مرتين.
      ...orders.where((o) =>
          o.pendingSync &&
          o.clientOpId != null &&
          pendingIds.contains(o.clientOpId) &&
          !snap.orders
              .any((n) => n.id == o.id || n.clientOpId == o.clientOpId)),
      ...snap.orders.map((n) {
        final local = localOrders[n.id];
        if (local != null &&
            local.pendingSync &&
            pendingOrderIds.contains(n.id)) {
          return local;
        }
        return n;
      }),
    ];
    expenses = merge(snap.expenses, expenses, (e) => e.clientOpId,
        (e) => e.pendingSync, (e) => e.id);
    stockAlerts = merge(snap.stockAlerts, stockAlerts, (a) => a.clientOpId,
        (a) => a.pendingSync, (a) => a.id);
    routeVisits = merge(snap.routeVisits, routeVisits, (v) => v.clientOpId,
        (v) => v.pendingSync, (v) => v.id);

    // توصيل: النسخة المحلية (تسليم معلّق) تتقدم، لكن لو السيرفر لغاه
    // التعارض يظهر ملغيًا ولا يُسلَّم.
    final localDelivery = {for (final d in deliveryOrders) d.id: d};
    deliveryOrders = [
      // نفس منطق طلبات البيع: صف السيرفر بمعرّف تاني ونفس
      // client_op_id، فالمحلي المعلّق ما يتكررش جنبه.
      ...deliveryOrders.where((d) =>
          d.pendingSync &&
          d.clientOpId != null &&
          pendingIds.contains(d.clientOpId) &&
          !snap.deliveryOrders
              .any((s) => s.id == d.id || s.clientOpId == d.clientOpId)),
      ...snap.deliveryOrders.map((d) {
        final local = localDelivery[d.id];
        if (local == null || !local.pendingSync) return d;
        if (d.isCancelled) {
          return d.copyWith(
              conflictError: 'اتلغى من المدير قبل ما التسليم يتزامن');
        }
        return local;
      }),
    ];
    if (isManager) {
      // قيد تعديل دين لسه في الطابور: الدين نفسه محفوظ محليًا
      // (pendingCustomerIds)، فقيده في السجل ما يختفيش مع أي
      // تحديث قبل المزامنة، ولما صف السيرفر يوصل بنفس
      // client_op_id المحلي ما يظهرش جنبه مرة تانية. قيود
      // قديمة id بتاعها local-<opId> من غير clientOpId.
      final serverLedgerOps =
          snap.ledger.map((e) => e.clientOpId).whereType<String>().toSet();
      String? ledgerOpId(LedgerEntry e) =>
          e.clientOpId ??
          (e.id.startsWith('local-') ? e.id.substring(6) : null);
      ledger = [
        ...ledger.where((e) {
          final opId = ledgerOpId(e);
          return opId != null &&
              pendingIds.contains(opId) &&
              !serverLedgerOps.contains(opId);
        }),
        ...snap.ledger,
      ];
    }
  }

  void _cacheSnapshot() {
    if (demoMode) return;
    // اللقطة كبيرة وكانت تنافس كتابة طابور المزامنة على drift،
    // فإضافة عميل/بيع تبان محليًا والزر يفضل مستني. نجمّع الكتابات
    // ونكتبها بعد هدوء قصير في الخلفية.
    _cacheSnapshotTimer?.cancel();
    _cacheSnapshotTimer =
        Timer(const Duration(milliseconds: 800), _writeCacheSnapshot);
  }

  void _writeCacheSnapshot() {
    // بعد الخروج/انتهاء الجلسة ما نرجّعش كاش الحساب اللي مشي.
    if (demoMode || !signedIn) return;
    unawaited(db.putCache(CacheKeys.catalog, {
      'user_id': me?.userId ?? _sb?.auth.currentUser?.id,
      'products': products.map((p) => p.toJson()).toList(),
      'product_units': productUnits.map((u) => u.toJson()).toList(),
    }));
    unawaited(db.putCache(
        CacheKeys.customers, customers.map((c) => c.toJson()).toList()));
    unawaited(db.putCache(CacheKeys.snapshot, {
      'user_id': me?.userId ?? _sb?.auth.currentUser?.id,
      'business': business?.toJson(),
      'me': me?.toJson(),
      'members': members.map((m) => m.toJson()).toList(),
      'loads': loads.map((l) => l.toJson()).toList(),
      'movements': movements.map((m) => m.toJson()).toList(),
      'closings': closings.map((c) => c.toJson()).toList(),
      'invoices': invoices.map((i) => i.toJson()).toList(),
      'orders': orders.map((o) => o.toJson()).toList(),
      'delivery_orders': deliveryOrders.map((d) => d.toJson()).toList(),
      'expenses': expenses.map((e) => e.toJson()).toList(),
      'stock_alerts': stockAlerts.map((a) => a.toJson()).toList(),
      'route_visits': routeVisits.map((v) => v.toJson()).toList(),
      'is_super_admin': isSuperAdmin,
      'can_create_business': canCreateBusiness,
      'email': currentEmail,
    }));
    if (signedIn && me != null) {
      unawaited(db.putCache(CacheKeys.session, {
        'user_id': me!.userId,
        'email': currentEmail,
        'business_id': business?.id,
        'saved_at': DateTime.now().toIso8601String(),
      }));
    }
  }

  /// استرجاع الكاش عند فتح التطبيق دون اتصال — جلسة محفوظة أوفلاين.
  Future<void> _restoreCache() async {
    try {
      // الكاش لصاحبه بس: لو الجلسة الحالية لحساب تاني (أو مفيش
      // صاحب معروف للكاش اللي فاضل بعد خروج قديم) نمسحه وما نعرضوش.
      final uid = _sb?.auth.currentUser?.id;
      final sessionCache =
          await db.getCache<Map<String, dynamic>>(CacheKeys.session);
      final snapOwner =
          await db.getCache<Map<String, dynamic>>(CacheKeys.snapshot);
      final owner = sessionCache?['user_id']?.toString() ??
          snapOwner?['user_id']?.toString();
      if (uid == null || owner == null || owner != uid) {
        // كاش قديم من غير صاحب بس جلسته/لقطته موجودة بنفس الإيميل
        // يفضل شغال أوفلاين لصاحبه؛ غير كده يتمسح.
        final legacyEmail = snapOwner?['email']?.toString();
        final mineLegacy = owner == null &&
            legacyEmail != null &&
            legacyEmail == _sb?.auth.currentUser?.email;
        if (!mineLegacy) {
          await db.deleteCache(CacheKeys.session);
          await db.deleteCache(CacheKeys.snapshot);
          await db.deleteCache(CacheKeys.customers);
          await db.deleteCache(CacheKeys.catalog);
          return;
        }
      }
      final catalog =
          await db.getCache<Map<String, dynamic>>(CacheKeys.catalog);
      if (catalog != null) {
        products = ((catalog['products'] as List?) ?? const [])
            .map((e) => Product.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        productUnits = ((catalog['product_units'] as List?) ?? const [])
            .map((e) =>
                ProductUnit.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      final cachedCustomers =
          await db.getCache<List<dynamic>>(CacheKeys.customers);
      if (cachedCustomers != null) {
        customers = cachedCustomers
            .map((e) => Customer.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
      final snap = await db.getCache<Map<String, dynamic>>(CacheKeys.snapshot);
      if (snap != null) {
        List<T> parse<T>(String key, T Function(Map<String, dynamic>) f) =>
            ((snap[key] as List?) ?? const [])
                .map((e) => f(Map<String, dynamic>.from(e as Map)))
                .toList();
        if (snap['business'] != null) {
          business = Business.fromJson(
              Map<String, dynamic>.from(snap['business'] as Map));
        }
        if (snap['me'] != null) {
          me = Member.fromJson(Map<String, dynamic>.from(snap['me'] as Map));
        }
        members = parse('members', Member.fromJson);
        loads = parse('loads', LoadOrder.fromJson);
        movements = parse('movements', Movement.fromJson);
        closings = parse('closings', DayClosing.fromJson);
        invoices = parse('invoices', Invoice.fromJson);
        orders = parse('orders', CustomerOrder.fromJson);
        deliveryOrders = parse('delivery_orders', DeliveryOrder.fromJson);
        expenses = parse('expenses', Expense.fromJson);
        stockAlerts = parse('stock_alerts', StockAlert.fromJson);
        routeVisits = parse('route_visits', RouteVisit.fromJson);
        isSuperAdmin = snap['is_super_admin'] == true;
        canCreateBusiness = snap['can_create_business'] == true;
        currentEmail = snap['email'] as String? ?? currentEmail;
        if (business != null) newBackendReady = true;
      }
    } catch (e, st) {
      await Crash.recordError(e, st, reason: 'restore_cache');
    }
  }

  // ---------- استعلامات للشاشات ----------
  Customer? customerById(String id) {
    for (final c in customers) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// وحدات صنف مرتبة كرتونة/دستة/قطعة؛ الافتراضي وحدة القطعة.
  List<ProductUnit> unitsFor(Product p) {
    final units = productUnits
        .where((u) => u.productId == p.id && u.active)
        .toList()
      ..sort((a, b) => b.piecesPerUnit.compareTo(a.piecesPerUnit));
    return units.isEmpty ? [ProductUnit.baseOf(p)] : units;
  }

  /// عميل المندوب صاحبه فقط؛ المدير/السوبر يشوفوا الكل.
  List<Customer> get routeCustomers {
    final list = customers.where((c) => c.active).where((c) {
      if (isManager) return true;
      return c.belongsTo(me?.userId ?? '');
    }).toList()
      ..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
    return list;
  }

  List<DeliveryOrder> openDeliveriesFor(String repId) => deliveryOrders
      .where((d) => d.isOpen && (isManager || d.repId == repId))
      .toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  /// قطع محجوزة بطلبات لسه ما اتزامنتش (التوصيل لا يخصم عهدة
  /// أصلًا). تعديل/إلغاء طلب متزامن بيحجز الفرق بس، مش كميته
  /// كاملة فوق حركة البيع اللي خصمتها أصلًا.
  int reservedPieces(String repId, String productId) =>
      pendingOrderReserved(repId)[productId] ?? 0;

  /// المتاح فعليًا بالقطعة (رصيد − محجوز معلّق)، لا ينزل تحت صفر.
  int availablePieces(String repId, String productId) {
    final v =
        balance(repId, productId).round() - reservedPieces(repId, productId);
    return v < 0 ? 0 : v;
  }

  /// كل الأرصدة المتاحة في مرور واحد، بدل مسح التحميلات والحركات
  /// والطلبات لكل صنف أثناء بناء شاشة البيع.
  Map<String, int> availablePiecesMap(String repId) {
    final out = <String, int>{};
    void add(String productId, int delta) =>
        out[productId] = (out[productId] ?? 0) + delta;
    for (final l in loads) {
      if (l.repId != repId || l.status != LoadStatus.confirmed) continue;
      for (final i in l.items) {
        add(i.productId, i.quantity);
      }
    }
    for (final m in movements) {
      if (m.repId == repId && !(m.note?.contains('[اترفضت:') ?? false)) {
        add(m.productId, _movementEffect(m));
      }
    }
    pendingOrderReserved(repId).forEach((productId, reserved) {
      add(productId, -reserved);
    });
    out.updateAll((_, v) => v < 0 ? 0 : v);
    return out;
  }

  bool visitedToday(String customerId) =>
      routeVisits.any((v) =>
          v.customerId == customerId &&
          sameCairoDay(v.createdAt, DateTime.now())) ||
      orders.any((o) =>
          o.customerId == customerId &&
          sameCairoDay(o.createdAt, DateTime.now()));

  bool closingSubmittedToday(String repId) => closings.any((c) =>
      c.repId == repId &&
      sameDay(c.date, cairoNow()) &&
      c.status != ClosingStatus.returned);

  /// ملخص النهارده بالقروش لعدادات الرئيسية والتقفيل.
  Map<String, int> todaySummary(String repId) {
    final today = cairoNow();
    var sales = 0, collected = 0, expensesTotal = 0, debtAdded = 0;
    var cashCollected = 0, transferCollected = 0;
    var ordersCount = 0, visitsCount = 0;
    for (final o in orders) {
      if (!sameCairoDay(o.createdAt, DateTime.now()) || o.isCancelled) continue;
      if (!isManager && o.repId != repId) continue;
      ordersCount++;
      sales += o.totalPiasters;
      collected += o.cashCollectedPiasters;
      if ((o.paidMethod ?? 'cash') == 'transfer') {
        transferCollected += o.cashCollectedPiasters;
      } else {
        cashCollected += o.cashCollectedPiasters;
      }
      debtAdded += o.debtAddedPiasters;
    }
    for (final d in deliveryOrders) {
      if (d.deliveredAt == null ||
          !sameCairoDay(d.deliveredAt!, DateTime.now())) continue;
      if (!isManager && d.repId != repId) continue;
      sales += d.totalPiasters;
      collected += d.paidPiasters;
      if ((d.paidMethod ?? 'cash') == 'transfer') {
        transferCollected += d.paidPiasters;
      } else {
        cashCollected += d.paidPiasters;
      }
      debtAdded += d.remainingPiasters;
    }
    for (final inv in invoices) {
      if (!inv.isSettled ||
          inv.status == InvoiceStatus.cancelled ||
          inv.status == InvoiceStatus.rejected) {
        continue;
      }
      // بيوم التحصيل زي dayTotals وتقفيل السيرفر، مش يوم الفاتورة.
      final settledToday = inv.settledAt != null
          ? sameCairoDay(inv.settledAt!, DateTime.now())
          : sameDay(inv.date, today);
      if (!settledToday) continue;
      if (!isManager && inv.repId != repId) continue;
      sales += inv.totalPiasters;
      collected += inv.paidPiasters;
      debtAdded += inv.remainingPiasters;
      if (inv.paidMethod == 'transfer') {
        transferCollected += inv.paidPiasters;
      } else {
        cashCollected += inv.paidPiasters;
      }
    }
    final reversedIds = movements
        .where((m) =>
            m.type == MovementType.reversal &&
            m.reversesId != null &&
            !m.isSyncRejected)
        .map((m) => m.reversesId!)
        .toSet();
    for (final m in movements) {
      if (m.type != MovementType.collection ||
          !sameCairoDay(m.createdAt, DateTime.now()) ||
          m.reversesId != null ||
          m.orderId != null ||
          m.deliveryOrderId != null ||
          reversedIds.contains(m.id) ||
          (m.note?.contains('[اترفضت:') ?? false)) {
        continue;
      }
      if (!isManager && m.repId != repId) continue;
      final amount = m.totalPiastersCalc.abs();
      collected += amount;
      if (m.paymentType == 'transfer') {
        transferCollected += amount;
      } else {
        cashCollected += amount;
      }
    }
    for (final e in expenses) {
      if (!sameDay(e.expenseDate, today)) continue;
      if (!isManager && e.repId != repId) continue;
      if (e.status != 'rejected') expensesTotal += e.amountPiasters;
    }
    for (final v in routeVisits) {
      if (sameCairoDay(v.createdAt, DateTime.now()) &&
          (isManager || v.repId == repId)) {
        visitsCount++;
      }
    }
    return {
      'sales': sales,
      'collected': collected,
      'expenses': expensesTotal,
      'debt_added': debtAdded,
      'cash_collected': cashCollected,
      'transfer_collected': transferCollected,
      // المصاريف من الكاش فقط، لا من التحويل
      'closing_cash': cashCollected - expensesTotal,
      'orders': ordersCount,
      'visits': visitsCount,
      'open_deliveries': openDeliveriesFor(repId).length,
    };
  }

  /// تعليم حركة تحصيل وزيارتها مرفوضين: من غير كده يفضلوا
  /// «مستنيين مزامنة» ويتحسب مبلغهم في كاش التقفيل وملخص اليوم
  /// رغم إن السيرفر رفضه والدين رجع.
  void _markCollectionOpRejected(String clientOpId, String message) {
    movements = movements
        .map((m) => m.clientOpId == clientOpId
            ? Movement(
                id: m.id,
                repId: m.repId,
                productId: m.productId,
                type: m.type,
                quantity: m.quantity,
                unitPricePiasters: m.unitPricePiasters,
                totalPiasters: m.totalPiasters,
                paymentType: m.paymentType,
                customerName: m.customerName,
                note: '${m.note ?? ''} [اترفضت: $message]'.trim(),
                reversesId: m.reversesId,
                clientOpId: m.clientOpId,
                orderId: m.orderId,
                customerId: m.customerId,
                deliveryOrderId: m.deliveryOrderId,
                createdAt: m.createdAt,
                pendingSync: false,
              )
            : m)
        .toList();
    routeVisits = routeVisits
        .map((v) => v.clientOpId == clientOpId
            ? RouteVisit(
                id: v.id,
                customerId: v.customerId,
                customerName: v.customerName,
                repId: v.repId,
                outcome: v.outcome,
                reason: message,
                note: v.note,
                clientOpId: v.clientOpId,
                createdAt: v.createdAt,
                pendingSync: false,
              )
            : v)
        .toList();
  }

  void _applyDebtDelta(String customerId, int deltaPiasters) {
    customers = customers
        .map((c) => c.id == customerId
            ? c.copyWith(
                currentDebtPiasters:
                    (c.currentDebtPiasters + deltaPiasters).clamp(0, 1 << 62))
            : c)
        .toList();
  }


  /// رجوع أثر دين بسبب رفض مزامنة: تعديل الدين المعلّق ورا العملية
  /// المرفوضة هدفه رقم مطلق اتحسب والدين شامل أثرها، فلو فضل زي ما
  /// هو هيتزامن بعد الرفض ويرجّع الدين الوهمي على السيرفر (مثلًا
  /// تسوية فاتورة اتلغت وبعدها تعديل دين أوفلاين). نحرّك هدفه بنفس
  /// مقدار الرجوع فيفضل فرق التعديل اللي المدير قصده زي ما هو.
  /// أثر عملية معلّقة على دين عميل بعينه، عشان نرجّع الدين لما
  /// كان عليه عند موضع العملية دي في الطابور.
  int _pendingDebtDelta(SyncOp op, String customerId) {
    int p(String key) => (op.payload[key] as num?)?.toInt() ?? 0;
    final mine = op.payload['customer_id']?.toString() == customerId;
    switch (op.type) {
      case SyncOpTypes.collection:
        return mine ? -p('amount_piasters') : 0;
      case SyncOpTypes.order:
        if (!mine) return 0;
        final queuedOrder =
            orders.where((o) => o.clientOpId == op.clientOpId).firstOrNull;
        return queuedOrder != null
            ? queuedOrder.debtAddedPiasters -
                queuedOrder.oldDebtCollectedPiasters
            : p('total_piasters') -
                p('paid_piasters') -
                p('old_debt_collection_piasters');
      case SyncOpTypes.orderEdit:
      case SyncOpTypes.debtAdjust:
        return mine ? p('_debt_delta') : 0;
      case SyncOpTypes.orderCancel:
        if (!mine) return 0;
        final cancelled = orders
            .where((o) => o.id == op.payload['order_id']?.toString())
            .firstOrNull;
        return cancelled == null
            ? 0
            : -(cancelled.debtAddedPiasters -
                cancelled.oldDebtCollectedPiasters);
      case SyncOpTypes.delivery:
        return mine ? p('total_piasters') - p('paid_piasters') : 0;
      case SyncOpTypes.invoiceSettle:
        if (!mine) return 0;
        final inv = invoices
            .where((i) => i.id == op.payload['invoice_id']?.toString())
            .firstOrNull;
        return inv == null ? 0 : inv.totalPiasters - p('paid_piasters');
      default:
        return 0;
    }
  }

  /// الدين المحلي زي ما كان قبل عملية معلّقة بعينها: الدين الحالي
  /// ناقص أثرها وأثر كل اللي بعدها في الطابور.
  int _debtBeforePending(SyncOp target, String customerId) {
    var debt = customerById(customerId)?.currentDebtPiasters ?? 0;
    var seen = false;
    for (final op in sync.pending) {
      if (op.clientOpId == target.clientOpId) seen = true;
      if (seen) debt -= _pendingDebtDelta(op, customerId);
    }
    return debt;
  }

  void _revertDebtOnRejection(String customerId, int deltaPiasters) {
    // تحصيل معلّق ورا العملية المرفوضة ممكن يكون اتحصّل من
    // الدين الوهمي نفسه (فاتورة آجلة أوفلاين وبعدها تحصيل
    // دينها، والإنشاء اترفض): التحصيل ده هيتزامن على دين سيرفر
    // أقل منه فيترفض، ورفضه يرجّع مبلغه كامل فوق الصفر فيبقى
    // دين وهمي على العميل وكاشه محسوب في التقفيل لحد الرفض
    // التاني. الحكم عند موضع كل تحصيل في الطابور مش بالدين
    // النهائي: بيع آجل بعد التحصيل كان بيخبي الوهمي (الدين
    // النهائي شكله سليم) فيفضل التحصيل الغلط عايش وكاشه محسوب
    // والدين ناقص بقيمة البيع الجديد. نشيل التحصيلات المعلّقة
    // الزايدة عن الدين الحقيقي عند موضعها (الأحدث الأول)
    // ونرجّع أثرها، ونفس الحكم لطلب معلّق حصّل دين قديم أكبر
    // من الدين الحقيقي عند موضعه.
    if (deltaPiasters < 0) {
      for (final queued in sync.pending.reversed
          .where((o) =>
              o.type == SyncOpTypes.collection &&
              o.payload['customer_id']?.toString() == customerId)
          .toList()) {
        final amt =
            (queued.payload['amount_piasters'] as num?)?.toInt() ?? 0;
        final realBefore = _debtBeforePending(queued, customerId) +
            deltaPiasters;
        if (amt <= (realBefore < 0 ? 0 : realBefore)) continue;
        if (!sync.removePendingNow(queued.clientOpId)) continue;
        _markCollectionOpRejected(
            queued.clientOpId, 'اتحصّل من دين عملية اترفضت في المزامنة');
        _revertDebtOnRejection(customerId, amt);
      }
      for (final queued in sync.pending.reversed
          .where((o) =>
              o.type == SyncOpTypes.order &&
              o.payload['customer_id']?.toString() == customerId)
          .toList()) {
        final queuedOrder = orders
            .where((o) => o.clientOpId == queued.clientOpId)
            .firstOrNull;
        if (queuedOrder == null || queuedOrder.isCancelled) continue;
        final net = queuedOrder.debtAddedPiasters -
            queuedOrder.oldDebtCollectedPiasters;
        if (net >= 0) continue;
        final realBefore = _debtBeforePending(queued, customerId) +
            deltaPiasters;
        if (queuedOrder.oldDebtCollectedPiasters <=
            (realBefore < 0 ? 0 : realBefore)) {
          continue;
        }
        if (!sync.removePendingNow(queued.clientOpId)) continue;
        orders = orders
            .map((o) => o.id == queuedOrder.id
                ? o.copyWith(
                    status: 'cancelled',
                    pendingSync: false,
                    syncError: 'حصّل دين عملية اترفضت في المزامنة')
                : o)
            .toList();
        for (final dependent in sync.pending
            .where((o) =>
                (o.type == SyncOpTypes.orderEdit ||
                    o.type == SyncOpTypes.orderCancel) &&
                o.payload['order_id'] == queuedOrder.id)
            .toList()) {
          sync.removePendingNow(dependent.clientOpId);
        }
        _revertDebtOnRejection(customerId, -net);
      }
      // ونفس الحكم لتعديل فاتورة معلّق حصّل «دين قديم» من الدين
      // الوهمي: التعديل هيتزامن على دين سيرفر أقل من تحصيله
      // فيترفض، ورفضه يرجّع فرقه كامل فوق الصفر (الرجوع هنا
      // اتاكل في clamp الصفر) فيبقى دين وهمي وكاش التعديل محسوب
      // في التقفيل لحد الرفض التاني. نشيل التعديل ونرجّع الفاتورة
      // لنسخة السيرفر فورًا؛ المستخدم يعدّل تاني بالأرقام الصح.
      for (final queued in sync.pending.reversed
          .where((o) =>
              o.type == SyncOpTypes.orderEdit &&
              o.payload['customer_id']?.toString() == customerId)
          .toList()) {
        final oldColl =
            (queued.payload['old_debt_collection_piasters'] as num?)
                    ?.toInt() ??
                0;
        if (oldColl <= 0) continue;
        final restore = queued.payload['_restore_order'];
        if (restore is! Map) continue;
        final original =
            CustomerOrder.fromJson(Map<String, dynamic>.from(restore));
        final restoreNet =
            original.debtAddedPiasters - original.oldDebtCollectedPiasters;
        // الدين الحقيقي قبل الفاتورة المعدّلة عند موضع التعديل:
        // الحالي قبل التعديل ناقص أثر الفاتورة نفسها وناقص الوهمي.
        final realExcl = _debtBeforePending(queued, customerId) +
            deltaPiasters -
            restoreNet;
        if (oldColl <= (realExcl < 0 ? 0 : realExcl)) continue;
        final pos =
            sync.pending.indexWhere((o) => o.clientOpId == queued.clientOpId);
        if (pos < 0) continue;
        final after = sync.pending.skip(pos + 1).toList();
        final editDelta =
            (queued.payload['_debt_delta'] as num?)?.toInt() ?? 0;
        if (!sync.removePendingNow(queued.clientOpId)) continue;
        // تعديل تاني معلّق وراه على نفس الفاتورة: حالته المحلية
        // مطلقة فتفضل، بس لقطة استرجاعه تنتقل لنسخة السيرفر
        // وفرق الدين يتجمع — زي رفض التعديل نفسه بالظبط.
        final nextEdit = after
            .where((o) =>
                o.type == SyncOpTypes.orderEdit &&
                o.payload['order_id'] == original.id)
            .firstOrNull;
        final chained = nextEdit != null &&
            sync.updatePendingPayload(nextEdit.clientOpId, {
              '_restore_order': restore,
              '_debt_delta': editDelta +
                  ((nextEdit.payload['_debt_delta'] as num?)?.toInt() ?? 0),
            });
        if (chained) continue;
        final cancelQueued = after.any((o) =>
            o.type == SyncOpTypes.orderCancel &&
            o.payload['order_id'] == original.id);
        orders = orders
            .map((o) => o.id == original.id
                ? original.copyWith(
                    status: cancelQueued ? 'cancelled' : original.status,
                    pendingSync: cancelQueued,
                    syncError: 'حصّل دين عملية اترفضت في المزامنة')
                : o)
            .toList();
        if (!cancelQueued) {
          _revertDebtOnRejection(customerId, -editDelta);
        }
      }
    }
    _applyDebtDelta(customerId, deltaPiasters);
    if (deltaPiasters == 0) return;
    for (final queued in sync.pending
        .where((o) =>
            o.type == SyncOpTypes.debtAdjust &&
            o.payload['customer_id']?.toString() == customerId)
        .toList()) {
      final target =
          (queued.payload['new_debt_piasters'] as num?)?.toInt() ?? 0;
      final corrected = (target + deltaPiasters).clamp(0, 1 << 62);
      if (!sync.updatePendingPayload(
          queued.clientOpId, {'new_debt_piasters': corrected})) {
        continue;
      }
      ledger = ledger
          .map((e) => e.id == 'local-${queued.clientOpId}'
              ? LedgerEntry(
                  id: e.id,
                  customerId: e.customerId,
                  customerName: e.customerName,
                  type: e.type,
                  amountPiasters: e.amountPiasters +
                      (corrected - target - deltaPiasters),
                  balanceAfterPiasters: corrected,
                  note: e.note,
                  createdBy: e.createdBy,
                  clientOpId: e.clientOpId,
                  createdAt: e.createdAt,
                )
              : e)
          .toList();
    }
  }

  Future<void> _afterLocalOp() async {
    if (demoMode) unawaited(_saveDemo());
    _cacheSnapshot();
    refreshUi();
  }

  String? get _suspendedError =>
      isSuspended ? 'الحساب موقوف — العمليات مرفوضة، كلم المدير' : null;

  /// إرسال التقفيل يقفل يوم المندوب لحد إرجاع المدير.
  String? get _dayLockedError {
    final repId = me?.userId;
    if (repId == null || isManagerOnly) return null;
    return closingSubmittedToday(repId)
        ? 'اليوم اتقفل خلاص — لازم المدير يرجّع التقفيل الأول'
        : null;
  }

  String? get _repOpBlocked => _suspendedError ?? _dayLockedError;

  // ---------- عمليات المندوب (offline-first عبر الطابور) ----------

  /// بنود البيع ضد الكتالوج الحالي، مش نسخة الشاشة: السيرفر يسعّر
  /// بنفسه من الوحدة الحالية ولا يقبل سعرًا من التطبيق، فصنف اتغيّر
  /// سعره أو معامل تحويله أو اتوقف بعد اختيار البند كان بيتسجل
  /// محليًا بإجمالي ومدفوع ودين على السعر القديم، وبعدين المزامنة
  /// ترفضه أو يطلع إجماليه مختلف عن اللي اتقبض. الرفض هنا قبل
  /// التسجيل المحلي يخلي المندوب يختار الصنف تاني بالسعر الحالي.
  String? _validateOrderItems(List<OrderItem> items) {
    if (items.length > 200) return 'أصناف الطلب كتير زيادة (200 بالكتير)';
    for (final item in items) {
      final product = productById(item.productId);
      if (product == null) {
        return 'صنف من الطلب مش موجود دلوقتي، حدّث الصفحة واختاره تاني';
      }
      if (!product.active) return 'الصنف ${product.name} موقوف، ما يتباعش';
      if (item.quantity <= 0 || item.quantity > 1000000000) {
        return 'كمية ${product.name} لازم تكون أكبر من صفر';
      }
      final unit = item.productUnitId == null
          ? null
          : productUnits.where((u) => u.id == item.productUnitId).firstOrNull;
      if (unit == null || unit.productId != product.id || !unit.active) {
        return 'وحدة ${product.name} مش متاحة دلوقتي، حدّث الصفحة واختارها تاني';
      }
      if (item.piecesPerUnit != unit.piecesPerUnit) {
        return 'وحدة ${product.name} اتغيّرت، حدّث الصفحة واختار الكمية تاني';
      }
      if (item.unitPricePiasters != unit.pricePiasters) {
        return 'سعر ${product.name} اتغيّر وبقى ${fmtMoney(unit.pricePiasters)} '
            'لـ${unit.unitName} — حدّث الصفحة واختاره تاني بالسعر الحالي';
      }
    }
    return null;
  }

  /// طلب عميل: يتحقق من عهدة العربية بالقطعة، يطبّق محليًا فورًا،
  /// ويُحفظ في الطابور. المدفوع من إجمالي الطلب فقط، وتحصيل الدين
  /// القديم منفصل ولا يتجاوز الدين. لا خصومات.
  Future<String?> submitCustomerOrder({
    required Customer customer,
    required List<OrderItem> items,
    required String paymentChannel, // cash | transfer
    required int paidPiasters,
    int oldDebtCollectionPiasters = 0,
    String? note,
  }) async {
    if (_repOpBlocked != null) return _repOpBlocked;
    if (items.isEmpty) return 'اختار صنف واحد على الأقل';
    // العميل الحالي من القائمة، مش نسخة الشاشة: عميل اتمسح أو اتوقف
    // بعد فتح الشاشة ما يتعملوش طلب، وحد تحصيل الدين القديم من
    // الدين الحالي مش القديم (تحصيل حصل في النص يقلّله).
    final currentCustomer = customerById(customer.id);
    if (currentCustomer == null) {
      return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    if (!currentCustomer.active) return 'العميل موقوف، ما ينفعش طلب جديد';
    // عميل اتنقل لمندوب تاني بعد فتح الشاشة: السيرفر بيرفض البيع
    // (customer_not_assigned) فمن غير الحارس ده الطلب بيتسجل
    // محليًا بكاشه ودينه وعهدته وبعدين يرجع عند رفض المزامنة.
    if (currentCustomer.assignedRepId != me?.userId) {
      return 'العميل ده مش مسند ليك دلوقتي';
    }
    customer = currentCustomer;
    final itemsError = _validateOrderItems(items);
    if (itemsError != null) return itemsError;
    final total = items.fold(0, (s, i) => s + i.lineTotalPiasters);
    if (paidPiasters < 0 || oldDebtCollectionPiasters < 0) {
      return 'المبالغ ما ينفعش تكون سالبة';
    }
    if (paidPiasters > total) {
      return 'المدفوع لا يزيد عن إجمالي الطلب ${fmtMoney(total)}';
    }
    if (oldDebtCollectionPiasters > customer.currentDebtPiasters) {
      return 'تحصيل الآجل القديم أكبر من الدين الحالي '
          '${fmtMoney(customer.currentDebtPiasters)}';
    }
    final repId = me!.userId;
    final neededByProduct = <String, int>{};
    for (final item in items) {
      neededByProduct[item.productId] =
          (neededByProduct[item.productId] ?? 0) + item.baseQuantity;
    }
    for (final entry in neededByProduct.entries) {
      final available = availablePieces(repId, entry.key);
      if (entry.value > available) {
        final p = productById(entry.key);
        return 'المتاح من ${p?.name ?? 'الصنف'} في العربية '
            '$available قطعة بس';
      }
    }
    final paymentType = PaymentTypes.derive(
        totalPiasters: total,
        paidPiasters: paidPiasters,
        channel: paymentChannel);
    final opId = SyncService.newClientOpId();
    final order = CustomerOrder(
      id: opId, // id الطلب = client_op_id عند السيرفر
      customerId: customer.id,
      customerName: customer.name,
      repId: repId,
      items: items,
      totalPiasters: total,
      paidPiasters: paidPiasters,
      paymentType: paymentType,
      paidMethod: paidPiasters > 0 ? paymentChannel : null,
      oldDebtCollectedPiasters: oldDebtCollectionPiasters,
      note: note,
      clientOpId: opId,
      createdAt: DateTime.now(),
      pendingSync: !demoMode,
    );
    orders = [order, ...orders];
    _applyDebtDelta(
        customer.id, total - paidPiasters - oldDebtCollectionPiasters);
    routeVisits = [
      RouteVisit(
        id: 'local-visit-$opId',
        customerId: customer.id,
        customerName: customer.name,
        repId: repId,
        outcome: 'purchased',
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
      ),
      ...routeVisits,
    ];
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.order,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'customer_id': customer.id,
        'customer_name': customer.name,
        'items': items.map((i) => i.toJson()).toList(),
        'payment_type': paymentType,
        'paid_piasters': paidPiasters,
        'paid_method': paidPiasters > 0 ? paymentChannel : null,
        'old_debt_collection_piasters': oldDebtCollectionPiasters,
        'total_piasters': total,
        'note': note,
      },
    );
    Crash.breadcrumb('order_created', data: {'items': items.length});
    unawaited(rememberRecent(
        customerId: customer.id,
        productId: items.isEmpty ? null : items.first.productId));
    // صوت بيع مميز عند نجاح الحفظ محليًا (يحترم الكتم والصامت)
    unawaited(SaleSoundService.instance.playSale());
    await _afterLocalOp();
    return null;
  }

  /// مهلة تعديل المندوب لفاتورته: 10 دقائق من إنشائها.
  static const orderEditWindow = Duration(minutes: 10);

  /// المتبقي من مهلة التعديل للمندوب (null للمدير/السوبر: أي وقت).
  Duration? orderEditRemaining(CustomerOrder order) {
    if (isManager) return null;
    final left =
        order.createdAt.add(orderEditWindow).difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// تعديل فاتورة: المندوب صاحبها خلال 10 دقائق، المدير/السوبر أي وقت.
  /// السيرفر هو الحكم النهائي ورفضه يظهر ويرجع الحالة.
  bool canEditOrder(CustomerOrder order) {
    if (order.isCancelled || isSuspended) return false;
    if (isManager) return true;
    if (order.repId != me?.userId) return false;
    if (closingSubmittedToday(order.repId)) return false;
    return DateTime.now().isBefore(order.createdAt.add(orderEditWindow));
  }

  Future<String?> editCustomerOrder({
    required CustomerOrder order,
    required List<OrderItem> items,
    required String paymentChannel,
    required int paidPiasters,
    int oldDebtCollectionPiasters = 0,
    String? note,
  }) async {
    if (_suspendedError != null) return _suspendedError;
    // الشاشة ممكن تكون ماسكة نسخة قديمة (اتلغت/اتعدلت بعد ما فتحت):
    // التعديل يشتغل على الحالة الحالية بس، عشان الدين ما يتطبقش مرتين
    // وطلب ملغي ما يرجعش للحياة.
    final currentOrder = orders.where((o) => o.id == order.id).firstOrNull;
    if (currentOrder == null)
      return 'الطلب ده مش موجود دلوقتي — حدّث وحاول تاني';
    order = currentOrder;
    if (!canEditOrder(order)) {
      return isManager
          ? 'الفاتورة دي ما ينفعش تتعدل'
          : 'مهلة تعديل الفاتورة (10 دقائق) خلصت — المدير يقدر يعدلها أي وقت';
    }
    if (note == null || note.trim().isEmpty) {
      return 'اكتب سبب تعديل الفاتورة (إلزامي)';
    }
    if (items.isEmpty) return 'اختار صنف واحد على الأقل';
    final itemsError = _validateOrderItems(items);
    if (itemsError != null) return itemsError;
    final total = items.fold(0, (sum, i) => sum + i.lineTotalPiasters);
    if (paidPiasters < 0 || oldDebtCollectionPiasters < 0) {
      return 'المبالغ ما ينفعش تكون سالبة';
    }
    if (paidPiasters > total) {
      return 'المدفوع لا يزيد عن إجمالي الطلب ${fmtMoney(total)}';
    }
    final customer = customerById(order.customerId);
    // الدين قبل الفاتورة = الحالي - أثرها؛ التحصيل القديم الجديد ما يزيدش عنه
    final debtBefore = (customer?.currentDebtPiasters ?? 0) -
        (order.debtAddedPiasters - order.oldDebtCollectedPiasters);
    if (oldDebtCollectionPiasters > debtBefore) {
      return 'تحصيل الآجل القديم أكبر من الدين قبل الفاتورة '
          '${fmtMoney(debtBefore < 0 ? 0 : debtBefore)}';
    }
    final neededByProduct = <String, int>{};
    for (final item in items) {
      neededByProduct[item.productId] =
          (neededByProduct[item.productId] ?? 0) + item.baseQuantity;
    }
    final oldByProduct = <String, int>{};
    for (final item in order.items) {
      oldByProduct[item.productId] =
          (oldByProduct[item.productId] ?? 0) + item.baseQuantity;
    }
    for (final entry in neededByProduct.entries) {
      final extra = entry.value - (oldByProduct[entry.key] ?? 0);
      if (extra > 0) {
        final available = availablePieces(order.repId, entry.key);
        if (extra > available) {
          final p = productById(entry.key);
          return 'الزيادة من ${p?.name ?? 'الصنف'} أكبر من المتاح في العربية '
              '$available قطعة';
        }
      }
    }
    final paymentType = PaymentTypes.derive(
        totalPiasters: total,
        paidPiasters: paidPiasters,
        channel: paymentChannel);
    final oldDelta = order.debtAddedPiasters - order.oldDebtCollectedPiasters;
    final newDelta = (total - paidPiasters) - oldDebtCollectionPiasters;
    if (customer != null &&
        customer.currentDebtPiasters - oldDelta + newDelta < 0) {
      return 'التعديل هيخلي دين العميل سالب — راجع التحصيلات بعد الفاتورة';
    }
    final edited = order.copyWith(
      items: items,
      totalPiasters: total,
      paidPiasters: paidPiasters,
      paymentType: paymentType,
      paidMethod: paidPiasters > 0 ? paymentChannel : null,
      clearPaidMethod: paidPiasters == 0,
      oldDebtCollectedPiasters: oldDebtCollectionPiasters,
      note: note.trim(),
      pendingSync: !demoMode,
      clearSyncError: true,
    );
    orders = orders.map((o) => o.id == order.id ? edited : o).toList();
    _applyDebtDelta(order.customerId, newDelta - oldDelta);
    if (!demoMode) {
      refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
      sync.enqueueNow(
        type: SyncOpTypes.orderEdit,
        payload: {
          'business_id': business?.id,
          'order_id': order.id,
          'customer_id': order.customerId,
          'items': items.map((i) => i.toJson()).toList(),
          'payment_type': paymentType,
          'paid_piasters': paidPiasters,
          'paid_method': paidPiasters > 0 ? paymentChannel : null,
          'old_debt_collection_piasters': oldDebtCollectionPiasters,
          'total_piasters': total,
          'note': note.trim(),
          // لقطة استرجاع عند رفض السيرفر (لا تُرسل للسيرفر)
          '_restore_order': order.toJson(),
          '_debt_delta': newDelta - oldDelta,
        },
      );
    }
    Crash.breadcrumb('order_edited', data: {'items': items.length});
    await _afterLocalOp();
    return null;
  }

  /// إلغاء طلب نفس اليوم قبل التقفيل فقط.
  /// معلّق: يتشال من الطابور ويرجع الدين/العهدة. متزامن: عملية
  /// cancel_customer_order في الطابور (رفضها يظهر ويرجع الطلب).
  Future<String?> cancelCustomerOrder(CustomerOrder order,
      {String? note}) async {
    if (!beginAction('order-cancel-${order.id}', 'إلغاء الطلب')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      return await _cancelCustomerOrderInner(order, note: note);
    } finally {
      endAction('order-cancel-${order.id}');
    }
  }

  Future<String?> _cancelCustomerOrderInner(CustomerOrder order,
      {String? note}) async {
    if (_repOpBlocked != null) return _repOpBlocked;
    // نسخة الشاشة ممكن تكون قبل إلغاء/تعديل حصل بعدها: الإلغاء على
    // الحالة الحالية بس، عشان خصم الدين ما يتكررش.
    final currentOrder = orders.where((o) => o.id == order.id).firstOrNull;
    if (currentOrder == null)
      return 'الطلب ده مش موجود دلوقتي — حدّث وحاول تاني';
    order = currentOrder;
    if (order.isCancelled) return 'الطلب ملغي أصلًا';
    if (!sameCairoDay(order.createdAt, DateTime.now())) {
      return 'الإلغاء في نفس اليوم بس';
    }
    if (closingSubmittedToday(order.repId)) {
      return 'اليوم اتقفل خلاص — لازم المدير يرجّع التقفيل الأول';
    }
    // طلب متزامن وله تعديلات لسه في الطابور: لو الإلغاء اتبعت
    // وراها واترفض التعديل، رفضه كان يرجّع نسخة ما قبل التعديل
    // حيّة فوق الملغي ويبوّظ الدين. نشيل التعديلات المعلّقة
    // ونرجّع الطلب والدين لنسخة السيرفر الأصلية، وبعدين الإلغاء
    // يشتغل عليها هي بس. (إنشاء لسه في الطابور له مساره تحت.)
    if (!demoMode &&
        !(order.clientOpId != null && sync.isPending(order.clientOpId!))) {
      final queuedEdits = sync.pending
          .where((o) =>
              o.type == SyncOpTypes.orderEdit &&
              o.payload['order_id'] == order.id)
          .toList();
      final restore = queuedEdits.firstOrNull?.payload['_restore_order'];
      if (queuedEdits.isNotEmpty && restore is Map) {
        if (queuedEdits.any((o) => sync.isInFlight(o.clientOpId))) {
          return 'تعديل الفاتورة بيتبعت دلوقتي — استنى لحظة وحاول تاني';
        }
        var debtDelta = 0;
        for (final op in queuedEdits) {
          debtDelta += (op.payload['_debt_delta'] as num?)?.toInt() ?? 0;
          sync.removePendingNow(op.clientOpId);
        }
        final original =
            CustomerOrder.fromJson(Map<String, dynamic>.from(restore));
        orders = orders.map((o) => o.id == order.id ? original : o).toList();
        _applyDebtDelta(order.customerId, -debtDelta);
        order = original;
      }
    }
    // إلغاء طلب دينه اتحصّل بعده: يرفض لو الدين هيبقى سالب
    final customer = customerById(order.customerId);
    if (customer != null &&
        customer.currentDebtPiasters -
                order.debtAddedPiasters +
                order.oldDebtCollectedPiasters <
            0) {
      return 'ما ينفعش تلغي الطلب: دين العميل اتحصّل بعد الطلب '
          'والإلغاء هيخلي الدين سالب';
    }
    if (order.pendingSync && order.clientOpId != null) {
      // Optimistic: الإلغاء يظهر محليًا قبل لمس طابور المزامنة.
      orders = orders
          .map((o) => o.id == order.id
              ? o.copyWith(status: 'cancelled', pendingSync: true)
              : o)
          .toList();
      _applyDebtDelta(order.customerId,
          -(order.debtAddedPiasters - order.oldDebtCollectedPiasters));
      refreshUi();
      final removed = sync.removePendingNow(order.clientOpId!);
      if (removed) {
        // تعديلات الطلب المعلّقة ورا إنشائه لازم تتشال معاه: لو
        // فضلت، تتزامن على طلب ما وصلش السيرفر أصلًا فتترفض،
        // ورفضها يرجّع نسخة ما قبل التعديل حيّة (غير ملغية)
        // ويبوّظ دين العميل رغم إن المندوب لغى الطلب.
        for (final op in sync.pending
            .where((o) =>
                o.type == SyncOpTypes.orderEdit &&
                o.payload['order_id'] == order.id)
            .toList()) {
          sync.removePendingNow(op.clientOpId);
        }
        orders = orders
            .map((o) => o.id == order.id
                ? o.copyWith(status: 'cancelled', pendingSync: false)
                : o)
            .toList();
        await _afterLocalOp();
        return null;
      }
      // لو العملية اتبعتت خلاص، كمّل بعملية إلغاء في الطابور من غير
      // تطبيق الدين مرة تانية.
      sync.enqueueNow(
        type: SyncOpTypes.orderCancel,
        payload: {
          'business_id': business?.id,
          'order_id': order.id,
          'customer_id': order.customerId,
          'note': note,
        },
      );
      await _afterLocalOp();
      return null;
    }
    if (demoMode) {
      orders = orders
          .map((o) => o.id == order.id ? o.copyWith(status: 'cancelled') : o)
          .toList();
      _applyDebtDelta(order.customerId,
          -(order.debtAddedPiasters - order.oldDebtCollectedPiasters));
      await _afterLocalOp();
      return null;
    }
    orders = orders
        .map((o) => o.id == order.id
            ? o.copyWith(status: 'cancelled', pendingSync: true)
            : o)
        .toList();
    _applyDebtDelta(order.customerId,
        -(order.debtAddedPiasters - order.oldDebtCollectedPiasters));
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.orderCancel,
      payload: {
        'business_id': business?.id,
        'order_id': order.id,
        'customer_id': order.customerId,
        'note': note,
      },
    );
    await _afterLocalOp();
    return null;
  }

  /// تحصيل آجل مستقل — لا يتجاوز الدين أبدًا.
  Future<String?> collectCustomerDebt({
    required Customer customer,
    required int amountPiasters,
    String paymentType = PaymentTypes.cash,
    String? note,
  }) async {
    if (!isRepRole && !demoMode) return 'التحصيل للمندوب المسؤول عن العميل بس';
    if (_repOpBlocked != null) return _repOpBlocked;
    if (amountPiasters <= 0) return 'اكتب مبلغ التحصيل';
    // حد الدين من الحالة الحالية مش نسخة الشاشة، عشان تحصيل حصل
    // بعد فتح الشاشة ما يخليش تحصيل تاني يعدّي الدين.
    final currentCustomer = customerById(customer.id);
    if (currentCustomer == null)
      return 'العميل ده مش موجود دلوقتي — حدّث وحاول تاني';
    // عميل اتنقل لمندوب تاني بعد فتح الشاشة: السيرفر بيرفض
    // التحصيل (customer_not_assigned) فمن غير الحارس ده الدين
    // بينقص والكاش يدخل التقفيل محليًا وبعدين يرجعوا عند رفض
    // المزامنة بعد ما المندوب حصّل فعلًا.
    if (currentCustomer.assignedRepId != me?.userId) {
      return 'العميل ده مش مسند ليك دلوقتي';
    }
    customer = currentCustomer;
    if (amountPiasters > customer.currentDebtPiasters) {
      return 'التحصيل أكبر من الدين الحالي '
          '${fmtMoney(customer.currentDebtPiasters)}';
    }
    final opId = SyncService.newClientOpId();
    _applyDebtDelta(customer.id, -amountPiasters);
    movements = [
      Movement(
        id: opId,
        repId: me!.userId,
        productId: '',
        type: MovementType.collection,
        quantity: 0,
        totalPiasters: amountPiasters,
        paymentType: paymentType,
        customerName: customer.name,
        customerId: customer.id,
        note: note,
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
      ),
      ...movements,
    ];
    routeVisits = [
      RouteVisit(
        id: 'local-visit-$opId',
        customerId: customer.id,
        customerName: customer.name,
        repId: me!.userId,
        outcome: 'collected',
        note: 'تحصيل ${fmtMoney(amountPiasters)}',
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
      ),
      ...routeVisits,
    ];
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.collection,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'customer_id': customer.id,
        'customer_name': customer.name,
        'amount_piasters': amountPiasters,
        'payment_type': paymentType,
        'note': note,
      },
    );
    unawaited(rememberRecent(customerId: customer.id));
    await _afterLocalOp();
    return null;
  }

  Future<String?> recordNoPurchase({
    required Customer customer,
    required String reason,
    String? note,
  }) async {
    if (!isRepRole && !demoMode) return 'تسجيل الزيارة للمندوب بس';
    if (_repOpBlocked != null) return _repOpBlocked;
    if (reason.trim().isEmpty) return 'اختار سبب عدم الشراء';
    if (reason.trim().length > 500) return 'سبب عدم الشراء طويل زيادة';
    // العميل الحالي من القائمة، مش نسخة الشاشة: عميل اتمسح أو
    // اتنقل لمندوب تاني بعد فتح الشاشة كان بيتسجل محليًا وبعدين
    // السيرفر يرفضه عند المزامنة (record_no_purchase).
    final current = customerById(customer.id);
    if (current == null) {
      return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    if (current.assignedRepId != me!.userId) {
      return 'العميل ده مش مسند ليك دلوقتي';
    }
    customer = current;
    final opId = SyncService.newClientOpId();
    routeVisits = [
      RouteVisit(
        id: 'local-visit-$opId',
        customerId: customer.id,
        customerName: customer.name,
        repId: me!.userId,
        outcome: 'no_purchase',
        reason: reason,
        note: note,
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
      ),
      ...routeVisits,
    ];
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.noPurchase,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'customer_id': customer.id,
        'customer_name': customer.name,
        'reason': reason,
        'note': note,
      },
    );
    await _afterLocalOp();
    return null;
  }

  /// المدير/السوبر ينشئ طلب توصيل منفصل (لا يخصم عهدة) ويعيّن مندوبًا.
  /// عبر طابور المزامنة بـ client_op_id (idempotent) — يشتغل أوفلاين،
  /// وعميل غير مسند يُسند لمندوب التوصيل عند السيرفر؛ مسند لغيره يرفض.
  /// بند بسعر خاص ([OrderItem.customUnitPricePiasters]) يخص الطلب ده
  /// بس: يتحفظ في حمولة الطابور وبند التوصيل عند السيرفر، وسعر
  /// المنتج الأساسي لا يتغيّر. التحقق هنا مرآة لحدود السيرفر حتى لا
  /// يُرفض طلب أوفلاين عند المزامنة؛ السيرفر هو الحارس الحقيقي.
  Future<String?> createDeliveryOrder({
    required Customer customer,
    required String repId,
    required List<OrderItem> items,
    String? note,
  }) async {
    if (_suspendedError != null) return _suspendedError;
    if (!isManager) return 'إنشاء طلبات التوصيل للمدير أو السوبر بس';
    if (items.isEmpty) return 'اختار صنف واحد على الأقل';
    if (items.length > 200) return 'أصناف الطلب كتير زيادة (200 بالكتير)';
    final seenLines = <String>{};
    for (final item in items) {
      if (item.quantity <= 0 || item.quantity > 1000000) {
        return 'كمية ${item.productName} لازم تكون بين 1 و1,000,000';
      }
      if (item.unitPricePiasters < 0 ||
          item.unitPricePiasters > maxDeliveryUnitPricePiasters) {
        return 'سعر ${item.productName} خارج الحد المسموح';
      }
      final custom = item.customUnitPricePiasters;
      if (custom != null &&
          (custom < 0 ||
              custom > maxDeliveryUnitPricePiasters ||
              custom != item.unitPricePiasters)) {
        return 'سعر الطلب الخاص بـ${item.productName} غير صحيح';
      }
      if ((item.baseUnitPricePiasters ?? 0) < 0) {
        return 'السعر الأساسي لـ${item.productName} غير صحيح';
      }
      if (!seenLines.add('${item.productId}|${item.productUnitId}')) {
        return 'الصنف ${item.productName} مكرر بنفس الوحدة في الطلب';
      }
      // البند ضد الكتالوج الحالي، مش نسخة الشاشة: السيرفر يرفض
      // صنفًا/وحدة اتوقفوا أو اتمسحوا ومعامل تحويل اتغيّر، وبلا سعر
      // خاص يسعّر من الوحدة الحالية — فبند قديم كان بيظهر للمندوب
      // بإجمالي وبعدين المزامنة ترفضه أو تغيّر إجماليه. السعر الخاص
      // بالطلب مستثنى: السيرفر يثبّته كما هو مهما اتغيّر الأساسي.
      final product = productById(item.productId);
      if (product == null) {
        return 'صنف من الطلب مش موجود دلوقتي، حدّث الصفحة واختاره تاني';
      }
      if (!product.active) return 'الصنف ${product.name} موقوف، ما يتباعش';
      final unit = item.productUnitId == null
          ? null
          : productUnits.where((u) => u.id == item.productUnitId).firstOrNull;
      if (unit == null || unit.productId != product.id || !unit.active) {
        return 'وحدة ${product.name} مش متاحة دلوقتي، حدّث الصفحة واختارها تاني';
      }
      if (item.piecesPerUnit != unit.piecesPerUnit ||
          item.quantity * unit.piecesPerUnit > 2147483647) {
        return 'وحدة ${product.name} اتغيّرت، حدّث الصفحة واختار الكمية تاني';
      }
      if (item.customUnitPricePiasters == null &&
          item.unitPricePiasters != unit.pricePiasters) {
        return 'سعر ${product.name} اتغيّر وبقى ${fmtMoney(unit.pricePiasters)} '
            'لـ${unit.unitName} — حدّث الصفحة واختاره تاني بالسعر الحالي';
      }
    }
    // الحالة الحالية من القوائم، مش نسخة الشاشة: مندوب اتشال من
    // النشاط ما يعدّيش، وعميل اتمسح/اتوقف/اتغيّر إسناده بعد فتح
    // الشاشة ما يتعملوش توصيل لمندوب غير صاحبه الحالي.
    final currentCustomer = customerById(customer.id);
    if (currentCustomer == null) {
      return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    if (!currentCustomer.active) return 'العميل موقوف، ما ينفعش توصيل جديد';
    customer = currentCustomer;
    final rep = members.where((m) => m.userId == repId).firstOrNull;
    if (rep == null || rep.role != Role.rep || !rep.active) {
      return 'المندوب المختار مش مندوب نشط في النشاط';
    }
    if (customer.assignedRepId != null && customer.assignedRepId != repId) {
      return 'العميل مسند لمندوب تاني (${memberName(customer.assignedRepId!)}) — '
          'التوصيل لازم يكون لمندوبه';
    }
    final total = items.fold(0, (s, i) => s + i.lineTotalPiasters);
    final opId = SyncService.newClientOpId();
    deliveryOrders = [
      DeliveryOrder(
        id: opId,
        customerId: customer.id,
        customerName: customer.name,
        repId: repId,
        items: items,
        totalPiasters: total,
        status: 'pending',
        note: note,
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
      ),
      ...deliveryOrders,
    ];
    if (customer.assignedRepId == null) {
      customers = customers
          .map((cu) =>
              cu.id == customer.id ? cu.copyWith(assignedRepId: repId) : cu)
          .toList();
    }
    if (!demoMode) {
      refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
      sync.enqueueNow(
        type: SyncOpTypes.deliveryCreate,
        clientOpId: opId,
        payload: {
          'business_id': business?.id,
          'customer_id': customer.id,
          'customer_name': customer.name,
          'rep_id': repId,
          'items': items.map((i) => i.toJson()).toList(),
          'total_piasters': total,
          'note': note,
        },
      );
    }
    await _afterLocalOp();
    return null;
  }

  Future<String?> cancelDeliveryOrder(DeliveryOrder order) async {
    if (!isManager) return 'إلغاء التوصيل للمدير أو السوبر بس';
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: طلب اتسلّم
    // خلاص ما يرجعش ملغي محليًا، والملغي أصلًا إلغاؤه تاني نجاح.
    final current = deliveryOrders.where((d) => d.id == order.id).firstOrNull;
    if (current == null) return 'الطلب ده مش موجود خلاص — حدّث الصفحة';
    if (current.isCancelled) return null;
    if (!current.isOpen) return 'الطلب اتسلّم خلاص — ما يتلغيش';
    if (demoMode) {
      deliveryOrders = deliveryOrders
          .map((d) => d.id == order.id ? d.copyWith(status: 'cancelled') : d)
          .toList();
      await _afterLocalOp();
      return null;
    }
    // طلب لسه ما وصلش السيرفر (إنشاؤه معلّق في الطابور): الإلغاء
    // المباشر على السيرفر بيحدّث صفر صف وينجح شكليًا، وبعدين عملية
    // الإنشاء تتزامن فيرجع الطلب حي للمندوب رغم إلغائه. نشيل عملية
    // الإنشاء من الطابور بدل كده فما يوصلش السيرفر أصلًا.
    if (current.pendingSync &&
        current.clientOpId != null &&
        sync.isPending(current.clientOpId!)) {
      if (!sync.removePendingNow(current.clientOpId!)) {
        return 'طلب التوصيل بيتبعت دلوقتي — استنى لحظة وحاول تاني';
      }
      deliveryOrders = deliveryOrders
          .map((d) => d.id == order.id
              ? d.copyWith(status: 'cancelled', pendingSync: false)
              : d)
          .toList();
      await _afterLocalOp();
      return null;
    }
    final oldOrders = deliveryOrders;
    return runOptimistic(
      key: 'delivery-cancel-${order.id}',
      label: 'إلغاء طلب التوصيل',
      apply: () => deliveryOrders = deliveryOrders
          .map((d) => d.id == order.id ? d.copyWith(status: 'cancelled') : d)
          .toList(),
      rollback: () => deliveryOrders = oldOrders,
      confirm: () async {
        try {
          await OhdaRepository(_sb!).cancelDeliveryOrder(order.id);
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نلغي طلب التوصيل';
        }
      },
    );
  }

  /// تسليم توصيل منفصل — لا يخصم عهدة العربية ولا يعمل حركة مخزون.
  /// لو اتلغى من المدير وهو معلّق: التعارض يظهر ولا يُسلَّم.
  Future<String?> deliverDeliveryOrder({
    required DeliveryOrder order,
    required String paymentChannel,
    required int paidPiasters,
    String? note,
  }) async {
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تسليم تاني
    // بنفس النسخة ما يزوّدش دين العميل مرة تانية ولا يبعت عملية مكررة،
    // وطلب اتلغى بعد فتح الشاشة ما يتسلّمش.
    final current = deliveryOrders.where((d) => d.id == order.id).firstOrNull;
    if (current == null) return 'الطلب ده مش موجود خلاص — حدّث الصفحة';
    if (!demoMode && (!isRepRole || current.repId != me?.userId)) {
      return 'تسليم الطلب للمندوب المعيّن له بس';
    }
    if (_repOpBlocked != null) return _repOpBlocked;
    if (current.isCancelled) {
      return 'طلب التوصيل ده اتلغى من المدير — ما يتسلّمش';
    }
    if (!current.isOpen) return 'الطلب ده اتسلّم أصلًا';
    if (paidPiasters < 0) return 'المبلغ ما ينفعش يكون سالب';
    if (paidPiasters > current.totalPiasters) {
      return 'المدفوع لا يزيد عن إجمالي الطلب ${fmtMoney(current.totalPiasters)}';
    }
    final paymentType = PaymentTypes.derive(
        totalPiasters: current.totalPiasters,
        paidPiasters: paidPiasters,
        channel: paymentChannel);
    final opId = SyncService.newClientOpId();
    deliveryOrders = deliveryOrders
        .map((d) => d.id == order.id
            ? d.copyWith(
                status: 'delivered',
                paidPiasters: paidPiasters,
                paymentType: paymentType,
                paidMethod: paidPiasters > 0 ? paymentChannel : null,
                clearPaidMethod: paidPiasters == 0,
                deliveredAt: DateTime.now(),
                pendingSync: !demoMode,
                clientOpId: opId,
              )
            : d)
        .toList();
    _applyDebtDelta(current.customerId, current.totalPiasters - paidPiasters);
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.delivery,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'delivery_order_id': current.id,
        'customer_id': current.customerId,
        'customer_name': current.customerName,
        'payment_type': paymentType,
        'paid_piasters': paidPiasters,
        'paid_method': paidPiasters > 0 ? paymentChannel : null,
        'total_piasters': current.totalPiasters,
        'note': note,
      },
    );
    await _afterLocalOp();
    return null;
  }

  /// مصروف يومي — يتخصم من كاش التقفيل. الصورة طابور منفصل.
  Future<String?> submitExpense({
    required String category,
    required int amountPiasters,
    String? note,
    Uint8List? imageBytes,
  }) async {
    if (!isRepRole && !demoMode) return 'مصاريف العربية للمندوب بس';
    if (_repOpBlocked != null) return _repOpBlocked;
    if (!ExpenseCategories.labels.containsKey(category)) {
      return 'اختار نوع المصروف صح';
    }
    if (amountPiasters <= 0) return 'اكتب مبلغ المصروف';
    final opId = SyncService.newClientOpId();
    final today = cairoNow();
    final imagePath = imageBytes != null && !demoMode && business != null
        ? '${business!.id}/expenses/$opId.jpg'
        : null;
    expenses = [
      Expense(
        id: opId,
        repId: me!.userId,
        category: category,
        amountPiasters: amountPiasters,
        note: note,
        imagePath: imagePath,
        expenseDate: today,
        status: 'submitted',
        clientOpId: opId,
        createdAt: DateTime.now(),
        pendingSync: !demoMode,
        imagePending: imageBytes != null && !demoMode,
      ),
      ...expenses,
    ];
    // Optimistic: المصروف نفسه يظهر قبل طابور الصورة وطابور العملية.
    refreshUi();
    if (imageBytes != null && imagePath != null) {
      sync.enqueueImageNow(
        kind: 'expense',
        storagePath: imagePath,
        bytes: imageBytes,
        linkedOpId: opId,
      );
    }
    sync.enqueueNow(
      type: SyncOpTypes.expense,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'category': category,
        'amount_piasters': amountPiasters,
        'note': note,
        'image_path': imagePath,
        'expense_date': today.toIso8601String().substring(0, 10),
      },
    );
    await _afterLocalOp();
    return null;
  }

  Future<String?> createStockAlert({
    required Product product,
    required int quantityLeftPieces,
    String? note,
  }) async {
    if (!beginAction('stock-alert-create-${product.id}', 'تنبيه نقص للمدير')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      return await _createStockAlertInner(
          product: product, quantityLeftPieces: quantityLeftPieces, note: note);
    } finally {
      endAction('stock-alert-create-${product.id}');
    }
  }

  Future<String?> _createStockAlertInner({
    required Product product,
    required int quantityLeftPieces,
    String? note,
  }) async {
    if (!isRepRole && !demoMode) return 'تنبيه النقص للمندوب بس';
    if (_repOpBlocked != null) return _repOpBlocked;
    if (quantityLeftPieces < 0 || quantityLeftPieces > 1000000) {
      return 'الكمية المتبقية لازم تكون صفر أو أكتر';
    }
    // الصنف الحالي من القائمة، مش نسخة الشاشة: صنف اتمسح بعد فتح
    // الشاشة كان بيتسجل تنبيهه محليًا والسيرفر يرفضه عند المزامنة.
    final current = productById(product.id);
    if (current == null) {
      return 'الصنف مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    product = current;
    final opId = SyncService.newClientOpId();
    // السيرفر بيحدّث التنبيه المفتوح أو اللي المدير شافه
    // (acknowledged) بدل ما يعمل واحد جديد، فالمحلي يعمل زيه.
    final existingOpen = stockAlerts.where((a) =>
        a.repId == me!.userId &&
        a.productId == product.id &&
        (a.status == 'open' || a.status == 'acknowledged'));
    final alert = StockAlert(
      id: existingOpen.isNotEmpty ? existingOpen.first.id : 'local-$opId',
      repId: me!.userId,
      productId: product.id,
      productName: product.name,
      unitName: 'قطعة',
      quantityLeftPieces: quantityLeftPieces,
      note: note,
      status: existingOpen.isNotEmpty ? existingOpen.first.status : 'open',
      clientOpId: opId,
      createdAt: DateTime.now(),
      pendingSync: !demoMode,
    );
    stockAlerts = existingOpen.isNotEmpty
        ? stockAlerts.map((a) => a.id == alert.id ? alert : a).toList()
        : [alert, ...stockAlerts];
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.stockAlert,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'product_id': product.id,
        'product_name': product.name,
        'unit_name': 'قطعة',
        'quantity_left_pieces': quantityLeftPieces,
        'note': note,
      },
    );
    await _afterLocalOp();
    return null;
  }

  /// تعديل دين بعد الإنشاء — مدير/سوبر فقط، قيد ledger.
  /// الرصيد الافتتاحي أي حد يدخله وقت إنشاء العميل فقط.
  Future<String?> adjustCustomerDebt({
    required Customer customer,
    required int newDebtPiasters,
    String? note,
  }) async {
    if (_suspendedError != null) return _suspendedError;
    if (!isManager) return 'تعديل الدين بعد الإنشاء للمدير أو السوبر بس';
    if (newDebtPiasters < 0) return 'الدين ما ينفعش يكون سالب';
    // الدين الحالي من القائمة، مش نسخة قديمة مع الشاشة: تحصيل أو بيع
    // وصل بعد ما الشاشة فتحت ما يبوّظش حساب الفرق ولا الرصيد المحلي.
    final current = customers.where((e) => e.id == customer.id).firstOrNull;
    if (current == null) {
      return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    customer = current;
    final delta = newDebtPiasters - customer.currentDebtPiasters;
    if (delta == 0) return 'الدين زي ما هو أصلًا';
    final opId = SyncService.newClientOpId();
    _applyDebtDelta(customer.id, delta);
    if (isManager) {
      ledger = [
        LedgerEntry(
          id: 'local-$opId',
          customerId: customer.id,
          customerName: customer.name,
          type: 'adjustment',
          amountPiasters: delta,
          balanceAfterPiasters: newDebtPiasters,
          note: note,
          createdBy: me?.userId,
          clientOpId: opId,
          createdAt: DateTime.now(),
        ),
        ...ledger,
      ];
    }
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.debtAdjust,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'customer_id': customer.id,
        'customer_name': customer.name,
        'new_debt_piasters': newDebtPiasters,
        '_debt_delta': delta,
        'note': note ?? 'رصيد افتتاحي',
      },
    );
    await _afterLocalOp();
    return null;
  }

  // ---------- عملاء ووحدات ----------
  /// إنشاء عميل (أي عضو؛ العميل للمندوب صاحبه) + رصيد افتتاحي اختياري
  /// كعملية ledger منفصلة بعد إنشاء العميل في نفس ترتيب الطابور.
  Future<String?> saveCustomer(Customer customer,
      {int openingDebtPiasters = 0}) async {
    if (_suspendedError != null) return _suspendedError;
    if (customer.name.trim().isEmpty) return 'اكتب اسم العميل';
    if (!demoMode && business == null) return 'لسه مش مربوط بنشاط';
    if (openingDebtPiasters < 0) return 'الرصيد الافتتاحي ما ينفعش يكون سالب';
    final isNew = customer.id.isEmpty;
    String? currentAssignedRepId;
    if (!isNew) {
      // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: عميل
      // اتمسح بعد ما الشاشة فتحت كان بيتحفظ «نجاح» وهو مش موجود
      // (تحديث السيرفر على صفر صف ما بيغلطش)، وتعديل الاسم كان
      // بيرجّع الدين لرقمه القديم لو تحصيل أو بيع وصل في النص،
      // والمندوب كان بيرجّع إسناد/تفعيل غيّره المدير لأنهما مش
      // قابلين للتعديل من شاشته أصلًا.
      final current = customers.where((e) => e.id == customer.id).firstOrNull;
      if (current == null) {
        return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
      }
      currentAssignedRepId = current.assignedRepId;
      customer = Customer(
        id: current.id,
        businessId: current.businessId,
        name: customer.name,
        phone: customer.phone,
        whatsapp: customer.whatsapp,
        address: customer.address,
        currentDebtPiasters: current.currentDebtPiasters,
        routeOrder: customer.routeOrder,
        assignedRepId:
            isManager ? customer.assignedRepId : current.assignedRepId,
        createdBy: current.createdBy,
        active: isManager ? customer.active : current.active,
        latitude: current.latitude,
        longitude: current.longitude,
        pendingSync: current.pendingSync,
        syncError: current.syncError,
      );
    }
    // إسناد جديد أو متغيّر لازم يكون لمندوب نشط موجود دلوقتي:
    // قائمة المندوبين فيها الموقوفين، وإسناد عميل جديد لموقوف كان
    // بيتحفظ محليًا وبعدين السيرفر يرفضه في المزامنة فيضيع العميل
    // ودينه الافتتاحي، وتغيير إسناد موجود لموقوف/متشال كان بيعدّي
    // لعميل محدش يقدر يشتغل عليه. تعديل الاسم من غير تغيير الإسناد
    // يعدّي حتى لو المندوب الحالي اتوقف بعد كده. والمندوب ما يسندش
    // عميله الجديد لحد تاني (قاعدة السيرفر).
    final assignedRepId = customer.assignedRepId;
    if (assignedRepId != null &&
        (isNew || assignedRepId != currentAssignedRepId)) {
      if (!isManager) {
        if (assignedRepId != me?.userId) {
          return 'العميل اللي تضيفه بيتسند ليك إنت';
        }
      } else {
        final rep = members.where((m) => m.userId == assignedRepId).firstOrNull;
        if (rep == null || rep.role != Role.rep || !rep.active) {
          return 'المندوب المسند إليه مش مندوب نشط في النشاط';
        }
      }
    }
    if (demoMode) {
      final saved = isNew
          ? Customer(
              id: 'c-${newId().substring(0, 8)}',
              businessId: business?.id ?? 'demo-biz',
              name: customer.name,
              phone: customer.phone,
              whatsapp: customer.whatsapp,
              address: customer.address,
              routeOrder: customer.routeOrder,
              assignedRepId:
                  customer.assignedRepId ?? (isManager ? null : me?.userId),
              createdBy: me?.userId,
              active: customer.active,
            )
          : customer;
      final i = customers.indexWhere((c) => c.id == saved.id);
      customers = (i >= 0
          ? (List<Customer>.of(customers)..[i] = saved)
          : [...customers, saved])
        ..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
      if (openingDebtPiasters > 0) {
        customers = customers
            .map((c) => c.id == saved.id
                ? c.copyWith(currentDebtPiasters: openingDebtPiasters)
                : c)
            .toList();
        ledger = [
          LedgerEntry(
              id: 'lg-${newId().substring(0, 8)}',
              customerId: saved.id,
              customerName: saved.name,
              type: 'opening_balance',
              amountPiasters: openingDebtPiasters,
              balanceAfterPiasters: openingDebtPiasters,
              note: 'رصيد افتتاحي',
              createdBy: me?.userId,
              createdAt: DateTime.now()),
          ...ledger,
        ];
      }
      await _afterLocalOp();
      return null;
    }
    if (!isNew &&
        sync.pending.any((o) =>
            o.type == SyncOpTypes.customer && o.clientOpId == customer.id)) {
      // العميل نفسه لسه ما وصلش السيرفر وإنشاؤه في الطابور:
      // التحديث المباشر كان بيحدّث صفر صف وينجح شكليًا، وبعدين
      // عملية الإنشاء تتزامن بالبيانات القديمة فيرجع الاسم/الرقم
      // القديم ويضيع التعديل بصمت. نعدّل عملية الإنشاء نفسها.
      if (!customer.active) {
        return 'العميل لسه ما اتزامنش — استنى المزامنة تخلص وبعدين وقّفه';
      }
      final edited = customer.copyWith(name: customer.name.trim());
      if (!sync.updatePendingPayload(customer.id, {
        'name': edited.name,
        'phone': edited.phone,
        'whatsapp': edited.whatsapp,
        'address': edited.address,
        'route_order': edited.routeOrder,
        'assigned_rep_id': edited.assignedRepId,
      })) {
        return 'العميل بيتبعت دلوقتي — استنى لحظة وحاول تاني';
      }
      customers = customers.map((c) => c.id == edited.id ? edited : c).toList()
        ..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
      await _afterLocalOp();
      return null;
    }
    if (!isNew) {
      // تعديل موجود: يظهر محليًا فورًا، والسيرفر يؤكد في الخلفية.
      final oldCustomers = customers;
      return runOptimistic(
        key: 'customer-edit-${customer.id}',
        label: 'تعديل العميل',
        apply: () {
          customers = customers
              .map((c) => c.id == customer.id ? customer : c)
              .toList()
            ..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
        },
        rollback: () => customers = oldCustomers,
        confirm: () async {
          try {
            await OhdaRepository(_sb!).updateCustomer(customer);
            await _loadFromSupabase();
            return null;
          } on PostgrestException catch (e) {
            return e.message;
          } catch (_) {
            return 'تعديل العميل محتاج اتصال';
          }
        },
      );
    }
    final customerId = SyncService.newClientOpId();
    final saved = Customer(
      id: customerId,
      businessId: business!.id,
      name: customer.name.trim(),
      phone: customer.phone,
      whatsapp: customer.whatsapp,
      address: customer.address,
      currentDebtPiasters: openingDebtPiasters,
      routeOrder: customer.routeOrder,
      assignedRepId: customer.assignedRepId ??
          (isManagerOnly || isSuperAdmin ? customer.assignedRepId : me?.userId),
      createdBy: me?.userId,
      active: true,
      pendingSync: true,
    );
    customers = [...customers, saved]
      ..sort((a, b) => a.routeOrder.compareTo(b.routeOrder));
    refreshUi(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.customer,
      clientOpId: customerId,
      payload: {
        'customer_id': customerId,
        'business_id': business!.id,
        'name': saved.name,
        'phone': saved.phone,
        'whatsapp': saved.whatsapp,
        'address': saved.address,
        'route_order': saved.routeOrder,
        'assigned_rep_id': saved.assignedRepId,
        'opening_balance_piasters': openingDebtPiasters,
        'created_by': me?.userId,
      },
    );
    await _afterLocalOp();
    return null;
  }

  /// وحدة/سعر صنف — مدير/سوبر فقط. كرتونة conversion لكل صنف، دستة=12.
  Future<String?> saveProductUnit(ProductUnit unit) async {
    if (!isManager) return 'أسعار ووحدات الأصناف للمدير بس';
    // صنف اتمسح بعد فتح الشاشة ما تتسجلش وحدته محليًا على الفاضي.
    if (!products.any((p) => p.id == unit.productId)) {
      return 'الصنف مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    final normalized = unit.copyWith(
        piecesPerUnit:
            ProductUnit.normalizePieces(unit.unitName, unit.piecesPerUnit));
    if (normalized.unitName == 'كرتونة' && normalized.piecesPerUnit < 2) {
      return 'اكتب الكرتونة فيها كام قطعة';
    }
    if (normalized.pricePiasters < 0) return 'السعر ما ينفعش يكون سالب';
    if (demoMode) {
      final withId = normalized.isSynthetic || normalized.id.isEmpty
          ? ProductUnit(
              id: 'u-${newId().substring(0, 8)}',
              productId: normalized.productId,
              unitName: normalized.unitName,
              piecesPerUnit: normalized.piecesPerUnit,
              pricePiasters: normalized.pricePiasters,
              active: normalized.active,
            )
          : normalized;
      final i = productUnits.indexWhere((u) => u.id == withId.id);
      productUnits = i >= 0
          ? (List<ProductUnit>.of(productUnits)..[i] = withId)
          : [...productUnits, withId];
      await _afterLocalOp();
      return null;
    }
    final oldUnits = productUnits;
    final localUnit = normalized.isSynthetic || normalized.id.isEmpty
        ? ProductUnit(
            id: 'pending-${newId()}',
            productId: normalized.productId,
            unitName: normalized.unitName,
            piecesPerUnit: normalized.piecesPerUnit,
            pricePiasters: normalized.pricePiasters,
            active: normalized.active,
            unitKind: normalized.unitKind,
            piecesPerCarton: normalized.piecesPerCarton,
            dozensPerCarton: normalized.dozensPerCarton,
          )
        : normalized;
    return runOptimistic(
      key: 'product-unit-${normalized.productId}-${normalized.unitKind}',
      label: 'حفظ وحدة المنتج',
      apply: () {
        final i = productUnits.indexWhere((u) =>
            u.productId == localUnit.productId &&
            u.unitKind == localUnit.unitKind);
        productUnits = i >= 0
            ? (List<ProductUnit>.of(productUnits)..[i] = localUnit)
            : [...productUnits, localUnit];
      },
      rollback: () => productUnits = oldUnits,
      confirm: () async {
        try {
          await OhdaRepository(_sb!)
              .upsertProductUnit(business!.id, normalized);
          await _loadFromSupabase();
          return null;
        } on PostgrestException catch (e) {
          return e.message;
        } catch (_) {
          return 'حفظ الوحدة محتاج اتصال';
        }
      },
    );
  }

  Future<String?> reviewExpense(Expense expense, bool approve) async {
    if (!isManagerOnly && !demoMode) return 'مراجعة المصاريف لمدير النشاط بس';
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: مصروف
    // اتعتمد بعد فتح الشاشة كان بيترفض محليًا (والعكس) لحد ما
    // السيرفر يرفض ويرجّعه، رغم إن المراجعة مرة واحدة بس.
    final current = expenses.where((e) => e.id == expense.id).firstOrNull;
    if (current == null) {
      return 'المصروف ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    if (current.status == (approve ? 'approved' : 'rejected')) return null;
    if (current.status != 'submitted') {
      return current.status == 'approved'
          ? 'المصروف معتمد خلاص ومينفعش يترفض'
          : 'المصروف مرفوض خلاص ومينفعش يتعتمد';
    }
    expense = current;
    if (demoMode) {
      expenses = expenses
          .map((e) => e.id == expense.id
              ? e.copyWith(status: approve ? 'approved' : 'rejected')
              : e)
          .toList();
      await _afterLocalOp();
      return null;
    }
    final oldExpenses = expenses;
    return runOptimistic(
      key: 'expense-review-${expense.id}',
      label: approve ? 'اعتماد المصروف' : 'رفض المصروف',
      apply: () => expenses = expenses
          .map((e) => e.id == expense.id
              ? e.copyWith(status: approve ? 'approved' : 'rejected')
              : e)
          .toList(),
      rollback: () => expenses = oldExpenses,
      confirm: () async {
        try {
          await OhdaRepository(_sb!).reviewExpense(expense.id, approve);
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نراجع المصروف';
        }
      },
    );
  }

  Future<String?> setStockAlertStatus(StockAlert alert, String status) async {
    if (!isManagerOnly && !demoMode) return 'تنبيهات المخزون لمدير النشاط بس';
    if (!const {'open', 'acknowledged', 'resolved'}.contains(status)) {
      return 'حالة التنبيه مش معروفة';
    }
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تنبيه
    // اتحل بعد فتح الشاشة كان بيرجع «مفتوح» محليًا لحد ما السيرفر
    // يرفض، وحالة التنبيه ما بترجعش لورا أصلًا.
    final current = stockAlerts.where((a) => a.id == alert.id).firstOrNull;
    if (current == null) {
      return 'التنبيه ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    if (current.status == status) return null;
    if (current.status == 'resolved') {
      return 'التنبيه اتحل خلاص ومينفعش يرجع لورا';
    }
    if (current.status == 'acknowledged' && status == 'open') {
      return 'التنبيه اتقرأ خلاص ومينفعش يرجع مفتوح';
    }
    alert = current;
    if (demoMode) {
      stockAlerts = stockAlerts
          .map((a) => a.id == alert.id
              ? StockAlert(
                  id: a.id,
                  repId: a.repId,
                  productId: a.productId,
                  productName: a.productName,
                  unitName: a.unitName,
                  quantityLeftPieces: a.quantityLeftPieces,
                  note: a.note,
                  status: status,
                  clientOpId: a.clientOpId,
                  createdAt: a.createdAt)
              : a)
          .toList();
      await _afterLocalOp();
      return null;
    }
    final oldAlerts = stockAlerts;
    StockAlert withStatus(StockAlert a) => StockAlert(
        id: a.id,
        repId: a.repId,
        productId: a.productId,
        productName: a.productName,
        unitName: a.unitName,
        quantityLeftPieces: a.quantityLeftPieces,
        note: a.note,
        status: status,
        clientOpId: a.clientOpId,
        createdAt: a.createdAt);
    return runOptimistic(
      key: 'stock-alert-${alert.id}',
      label: 'تحديث تنبيه النقص',
      apply: () => stockAlerts =
          stockAlerts.map((a) => a.id == alert.id ? withStatus(a) : a).toList(),
      rollback: () => stockAlerts = oldAlerts,
      confirm: () async {
        try {
          await OhdaRepository(_sb!).setStockAlertStatus(alert.id, status);
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نحدّث التنبيه';
        }
      },
    );
  }

  // ---------- بيانات تجريبية (قطع + قروش) ----------
  void _seedDemoNew() {
    final now = DateTime.now();
    // زي _seedDemo: بيانات «النهارده» بيوم القاهرة ما تعدّيش نص
    // الليل لليوم اللي قبله مهما كانت منطقة الجهاز.
    final cairo = cairoNow();
    DateTime todayAgo(Duration ago) {
      final t = now.subtract(ago);
      if (onCairoDay(t, cairo)) return t;
      final minutesSinceMidnight = cairo.hour * 60 + cairo.minute;
      return now.subtract(Duration(minutes: minutesSinceMidnight ~/ 2));
    }

    customers = const [
      Customer(
          id: 'c1',
          businessId: 'demo-biz',
          name: 'سوبر ماركت السلام',
          phone: '01012345678',
          whatsapp: '01012345678',
          address: 'شارع الجمهورية، وسط البلد',
          currentDebtPiasters: 85000,
          routeOrder: 1,
          assignedRepId: 'demo-rep',
          createdBy: 'demo-rep'),
      Customer(
          id: 'c2',
          businessId: 'demo-biz',
          name: 'كشك الحاج علي',
          phone: '01123456789',
          address: 'ميدان المحطة',
          currentDebtPiasters: 142000,
          routeOrder: 2,
          assignedRepId: 'demo-rep',
          createdBy: 'demo-rep'),
      Customer(
          id: 'c3',
          businessId: 'demo-biz',
          name: 'محل النور',
          phone: '01234567890',
          address: 'شارع البحر',
          routeOrder: 3,
          assignedRepId: 'demo-rep',
          createdBy: 'demo-rep'),
      Customer(
          id: 'c4',
          businessId: 'demo-biz',
          name: 'سوبر ماركت الأمل',
          phone: '01555667788',
          address: 'حي الجامعة',
          currentDebtPiasters: 30000,
          routeOrder: 4,
          assignedRepId: 'demo-rep2',
          createdBy: 'demo-rep2'),
    ];
    // كرتونة المياه 24 قطعة، العصير 12، الشيبس 24، البسكويت علبة=1، كانز 24
    productUnits = const [
      ProductUnit(
          id: 'u1',
          productId: 'p1',
          unitName: 'كرتونة',
          piecesPerUnit: 24,
          pricePiasters: 9500),
      ProductUnit(
          id: 'u2',
          productId: 'p1',
          unitName: 'دستة',
          piecesPerUnit: 12,
          pricePiasters: 5000),
      ProductUnit(
          id: 'u3',
          productId: 'p1',
          unitName: 'قطعة',
          piecesPerUnit: 1,
          pricePiasters: 500),
      ProductUnit(
          id: 'u4',
          productId: 'p2',
          unitName: 'كرتونة',
          piecesPerUnit: 12,
          pricePiasters: 24000),
      ProductUnit(
          id: 'u5',
          productId: 'p2',
          unitName: 'قطعة',
          piecesPerUnit: 1,
          pricePiasters: 2200),
      ProductUnit(
          id: 'u6',
          productId: 'p3',
          unitName: 'كرتونة',
          piecesPerUnit: 24,
          pricePiasters: 18000),
      ProductUnit(
          id: 'u7',
          productId: 'p3',
          unitName: 'دستة',
          piecesPerUnit: 12,
          pricePiasters: 9500),
      ProductUnit(
          id: 'u8',
          productId: 'p4',
          unitName: 'علبة',
          piecesPerUnit: 1,
          pricePiasters: 6500),
      ProductUnit(
          id: 'u9',
          productId: 'p5',
          unitName: 'كرتونة',
          piecesPerUnit: 24,
          pricePiasters: 21000),
      ProductUnit(
          id: 'u10',
          productId: 'p5',
          unitName: 'قطعة',
          piecesPerUnit: 1,
          pricePiasters: 1000),
    ];
    orders = [
      CustomerOrder(
        id: 'o1',
        customerId: 'c1',
        customerName: 'سوبر ماركت السلام',
        repId: 'demo-rep',
        items: const [
          OrderItem(
              productId: 'p1',
              productUnitId: 'u1',
              productName: 'مياه معدنية ٦٠٠ مل',
              unitName: 'كرتونة',
              quantity: 5,
              piecesPerUnit: 24,
              unitPricePiasters: 9500),
        ],
        totalPiasters: 47500,
        paidPiasters: 47500,
        paymentType: PaymentTypes.cash,
        createdAt: todayAgo(const Duration(hours: 2)),
      ),
    ];
    deliveryOrders = [
      DeliveryOrder(
        id: 'd1',
        customerId: 'c3',
        customerName: 'محل النور',
        repId: 'demo-rep',
        items: const [
          OrderItem(
              productId: 'p3',
              productUnitId: 'u6',
              productName: 'شيبس ملح',
              unitName: 'كرتونة',
              quantity: 4,
              piecesPerUnit: 24,
              unitPricePiasters: 18000),
          OrderItem(
              productId: 'p4',
              productUnitId: 'u8',
              productName: 'بسكويت شوكولاتة',
              unitName: 'علبة',
              quantity: 6,
              piecesPerUnit: 1,
              unitPricePiasters: 6500),
        ],
        totalPiasters: 111000,
        status: 'pending',
        note: 'التسليم قبل الضهر',
        createdAt: todayAgo(const Duration(minutes: 35)),
      ),
    ];
    expenses = [
      Expense(
          id: 'e1',
          repId: 'demo-rep',
          category: ExpenseCategories.fuel,
          amountPiasters: 25000,
          note: 'بنزين خط وسط البلد',
          expenseDate: cairo,
          createdAt: todayAgo(const Duration(hours: 4))),
    ];
    stockAlerts = [
      StockAlert(
          id: 'a1',
          repId: 'demo-rep2',
          productId: 'p5',
          productName: 'مشروب غازي كانز',
          quantityLeftPieces: 18,
          note: 'الكانز قرب يخلص من العربية',
          createdAt: todayAgo(const Duration(hours: 1))),
    ];
    routeVisits = [
      RouteVisit(
          id: 'v1',
          customerId: 'c1',
          customerName: 'سوبر ماركت السلام',
          repId: 'demo-rep',
          outcome: 'purchased',
          createdAt: todayAgo(const Duration(hours: 2))),
    ];
    ledger = [
      LedgerEntry(
          id: 'lg1',
          customerId: 'c2',
          customerName: 'كشك الحاج علي',
          type: 'sale',
          amountPiasters: 192000,
          balanceAfterPiasters: 192000,
          note: 'طلب آجل',
          createdAt: now.subtract(const Duration(days: 1))),
      LedgerEntry(
          id: 'lg2',
          customerId: 'c2',
          customerName: 'كشك الحاج علي',
          type: 'collection',
          amountPiasters: -50000,
          balanceAfterPiasters: 142000,
          note: 'تحصيل كاش',
          createdAt: todayAgo(const Duration(hours: 3))),
    ];
    newBackendReady = true;
  }

  Map<String, dynamic> _demoNewJson() => {
        'customers': customers.map((c) => c.toJson()).toList(),
        'product_units': productUnits.map((u) => u.toJson()).toList(),
        'orders': orders.map((o) => o.toJson()).toList(),
        'delivery_orders': deliveryOrders.map((d) => d.toJson()).toList(),
        'expenses': expenses.map((e) => e.toJson()).toList(),
        'stock_alerts': stockAlerts.map((a) => a.toJson()).toList(),
        'route_visits': routeVisits.map((v) => v.toJson()).toList(),
        'ledger': ledger.map((l) => l.toJson()).toList(),
      };

  void _restoreDemoNew(Map<String, dynamic> j) {
    if (j['customers'] == null) {
      _seedDemoNew();
      return;
    }
    List<T> parse<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((j[key] as List?) ?? const [])
            .map((e) => f(Map<String, dynamic>.from(e as Map)))
            .toList();
    customers = parse('customers', Customer.fromJson);
    productUnits = parse('product_units', ProductUnit.fromJson);
    orders = parse('orders', CustomerOrder.fromJson);
    deliveryOrders = parse('delivery_orders', DeliveryOrder.fromJson);
    expenses = parse('expenses', Expense.fromJson);
    stockAlerts = parse('stock_alerts', StockAlert.fromJson);
    routeVisits = parse('route_visits', RouteVisit.fromJson);
    ledger = parse('ledger', LedgerEntry.fromJson);
    newBackendReady = true;
  }
}
