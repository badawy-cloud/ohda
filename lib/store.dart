import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/constants/app_constants.dart';
import 'core/network/rpc_gateway.dart';
import 'core/services/crash_reporting.dart';
import 'core/services/notification_service.dart';
import 'core/services/sale_sound_service.dart';
import 'core/services/sync_service.dart';
import 'core/utils/arabic_search.dart';
import 'data/local_db/app_database.dart';
import 'data/models/catalog.dart';
import 'data/models/customer.dart';
import 'data/models/operations.dart';
import 'data/models/orders.dart';
import 'data/models/sync_op.dart';
import 'data/repositories/ohda_repository.dart';
import 'models.dart';
import 'update_installer.dart';
import 'updates.dart';

part 'store_ops.dart';

// مفاتيح عامة للعميل (publishable) — آمنة مع RLS، وليست أسرارًا.
// يمكن تجاوزها عند البناء بـ --dart-define.
const supabaseUrl = String.fromEnvironment('SUPABASE_URL',
    defaultValue: 'https://eobjjkjxxkgsjmankesz.supabase.co');
const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_BUc3xjVK4Q8Qer2C0-P0kg_q9bOxhqh');
bool get supabaseConfigured =>
    supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;
const oauthRedirect = 'ohda://login-callback';
const demoEnabled = bool.fromEnvironment('OHDA_DEMO');

String newId() {
  final r = Random.secure();
  String hex(int n) =>
      List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
  return '${hex(8)}-${hex(4)}-4${hex(3)}-${hex(4)}-${hex(12)}';
}

class AppController extends ChangeNotifier {
  AppController({AppDatabase? database, SyncService? syncService})
      : db = database ?? AppDatabase.open() {
    sync = syncService ?? SyncService(db: db);
  }

  bool loading = true;

  /// جلب/إعادة حساب من الداتابيز شغال: skeleton يظهر وأزرار الإرسال
  /// تتقفل، لكن التصفح متاح والتطبيق مش مقفول كله.
  bool fetching = false;
  int _fetchDepth = 0;

  /// عمليات إرسال شغالة حاليًا (منع double-submit لكل عملية).
  final Set<String> busyOps = {};

  /// قفل أزرار البيع/التأكيد/الإرسال/التعديل أثناء جلب حرج.
  bool get actionsLocked => fetching;
  bool isBusy(String key) => busyOps.contains(key);
  bool isBusyPrefix(String prefix) =>
      busyOps.any((key) => key.startsWith(prefix));
  bool signingOut = false;

  /// Optimistic UI: التنفيذ المحلي يظهر فورًا، والتأكيد من السيرفر
  /// يكمل في الخلفية. المفتاح يقفل تكرار نفس الزر/العنصر.
  final Map<String, String> pendingConfirmations = {};
  final Map<String, Future<void>> pendingConfirmationFutures = {};
  String? optimisticRejection;
  DateTime? optimisticRejectionAt;

  bool isPendingConfirmation(String key) =>
      pendingConfirmations.containsKey(key);
  String? pendingConfirmationLabel(String key) => pendingConfirmations[key];

  void dismissOptimisticRejection() {
    optimisticRejection = null;
    optimisticRejectionAt = null;
    notifyListeners();
  }

  bool beginAction(String key, String label) {
    if (busyOps.contains(key)) return false;
    busyOps.add(key);
    pendingConfirmations[key] = label;
    notifyListeners();
    return true;
  }

  void endAction(String key) {
    busyOps.remove(key);
    pendingConfirmations.remove(key);
    notifyListeners();
  }

  /// يطبّق [apply] محليًا فورًا ويرجع من غير انتظار السيرفر.
  /// [confirm] يشتغل في الخلفية؛ لو رجع خطأ أو رمى، [rollback]
  /// يرجّع الحالة ويظهر سبب الرفض من غير فقدان إدخال المستخدم.
  String? runOptimistic({
    required String key,
    required String label,
    required void Function() apply,
    required void Function() rollback,
    required Future<String?> Function() confirm,
  }) {
    if (!beginAction(key, label)) return 'جارٍ التأكيد… استنى لحظة';
    try {
      apply();
    } catch (_) {
      endAction(key);
      return 'ما قدرناش نطبّق العملية على الجهاز';
    }
    notifyListeners();
    final future = () async {
      String? err;
      try {
        err = await confirm().timeout(const Duration(seconds: 25),
            onTimeout: () => 'السيرفر أخد وقت طويل، العملية لسه محتاجة تأكيد');
      } on PostgrestException catch (e) {
        err = e.message;
      } catch (_) {
        err = 'السيرفر ما أكّدش العملية، راجع الاتصال وحاول تاني';
      }
      if (err != null) {
        rollback();
        optimisticRejection = '$label اترفض: $err';
        optimisticRejectionAt = DateTime.now();
      }
      busyOps.remove(key);
      pendingConfirmations.remove(key);
      pendingConfirmationFutures.remove(key);
      notifyListeners();
    }();
    pendingConfirmationFutures[key] = future;
    unawaited(future);
    return null;
  }

  String? error;
  bool demoMode = false;
  bool signedIn = false;
  bool online = true;
  int pendingOps = 0;
  ThemeMode themeMode = ThemeMode.system;

  Business? business;
  Member? me;
  List<Member> members = [];
  List<Product> products = [];
  List<LoadOrder> loads = [];
  List<Movement> movements = [];
  List<DayClosing> closings = [];
  List<Invoice> invoices = [];
  List<Customer> customers = [];
  List<ProductUnit> productUnits = [];
  List<CustomerOrder> orders = [];
  List<DeliveryOrder> deliveryOrders = [];
  List<Expense> expenses = [];
  List<StockAlert> stockAlerts = [];
  List<RouteVisit> routeVisits = [];
  List<LedgerEntry> ledger = [];
  bool newBackendReady = false;

  /// اختصارات ذكية: آخر عميل/صنف اشتغلت معاهم على الجهاز ده.
  String? lastCustomerId;
  String? lastProductId;
  Customer? get lastCustomer {
    for (final c in customers) {
      if (c.id == lastCustomerId) return c;
    }
    return null;
  }

  Product? get lastProduct {
    for (final p in activeProducts) {
      if (p.id == lastProductId) return p;
    }
    return null;
  }

  Future<void> rememberRecent({String? customerId, String? productId}) async {
    if (customerId != null) lastCustomerId = customerId;
    if (productId != null) lastProductId = productId;
    final prefs = await SharedPreferences.getInstance();
    if (customerId != null) {
      await prefs.setString('ohda_last_customer_id', customerId);
    }
    if (productId != null) {
      await prefs.setString('ohda_last_product_id', productId);
    }
    notifyListeners();
  }

  /// قاعدة drift المحلية + خدمة المزامنة (تُحقن في الاختبارات).
  final AppDatabase db;
  late final SyncService sync;
  Timer? _syncReloadTimer;
  Timer? _cacheSnapshotTimer;

  SupabaseClient? _sb;
  RealtimeChannel? _channel;
  String? _channelBizId;
  Timer? _reloadTimer;

  bool get isSupplier => me?.role == Role.supplier;

  /// مدير أو سوبر (توصيل، أسعار وحدات، تعديل دين، دفتر).
  void refreshUi() => notifyListeners();

  bool get isManager => isSupplier || isSuperAdmin;

  /// مدير النشاط فقط — صرف عهدة، دعوة مندوب، اعتماد/إرجاع تقفيل.
  /// السوبر لا يقوم بها.
  bool get isManagerOnly => isSupplier;

  /// دور المندوب الفعلي في النشاط — البيع/التحصيل/التسليم له فقط.
  bool get isRepRole => me?.role == Role.rep;

  /// موقوف مرفوض: عضو موقوف أو نشاط موقوف (السوبر لا يُحجب).
  bool get isSuspended =>
      !isSuperAdmin &&
      signedIn &&
      business != null &&
      (me?.active == false || business!.active == false);
  bool isSuperAdmin = false;
  bool canCreateBusiness = false;
  String? currentEmail;
  List<Map<String, dynamic>> pendingRepInvites = [];
  StreamSubscription<AuthState>? _authSub;
  Map<String, dynamic>? adminOverview;
  List<Map<String, dynamic>> auditEntries = [];

  // ---------- التحديثات والباتشات ----------
  AppVersion currentAppVersion = const AppVersion(0, 3, 0, build: 3);
  AppReleaseInfo? latestRelease;
  UpdateDecision updateDecision = UpdateDecision.none;
  bool updateChecking = false;
  String? updateError;
  String? updateWarning;
  String updateSource = 'none';
  DateTime? lastUpdateCheck;
  bool updateDownloading = false;
  double? updateDownloadProgress;
  int updateDownloadedBytes = 0;
  int? updateDownloadTotalBytes;
  String? downloadedUpdatePath;
  String? updateInstallError;
  int dismissedUpdateBuild = 0;
  PatchSnapshot patchSnapshot = const PatchSnapshot();
  bool patchChecking = false;
  String? patchError;

  /// تجربة تحديث واحدة: فحص سريع + كامل معًا، ونتيجة واحدة للمستخدم.
  bool unifiedUpdateChecking = false;
  String? unifiedUpdateError;
  bool get hasNewerFullUpdate =>
      latestRelease != null && latestRelease!.version > currentAppVersion;
  bool get updateBusy =>
      unifiedUpdateChecking ||
      updateChecking ||
      patchChecking ||
      updateDownloading ||
      patchSnapshot.status == PatchStatus.downloading;
  List<AppReleaseInfo> appReleases = [];
  final UpdateInstaller _updateInstaller = UpdateInstaller();
  final PatchUpdater _patchUpdater = ShorebirdPatchUpdater();
  DownloadCancellation? _downloadCancellation;

  bool get hasOptionalUpdate =>
      updateDecision == UpdateDecision.optional &&
      latestRelease != null &&
      latestRelease!.version.build != dismissedUpdateBuild;
  bool get hasForcedUpdate => updateDecision == UpdateDecision.forced;
  List<Member> get reps => members.where((m) => m.role == Role.rep).toList();
  List<Product> get activeProducts => products.where((p) => p.active).toList();

  Product? productById(String id) {
    for (final p in products) {
      if (p.id == id) return p;
    }
    return null;
  }

  String memberName(String id) {
    for (final m in members) {
      if (m.userId == id) return m.displayName;
    }
    return 'مندوب';
  }

  // ---------- الرصيد ----------
  int balance(String repId, String productId) {
    var total = 0;
    for (final l in loads) {
      if (l.repId != repId || l.status != LoadStatus.confirmed) continue;
      for (final i in l.items) {
        if (i.productId == productId) total += i.quantity;
      }
    }
    for (final m in movements) {
      if (m.repId != repId || m.productId != productId) continue;
      if (m.note?.contains('[اترفضت:') ?? false) continue;
      total += _movementEffect(m);
    }
    return total;
  }

  int _movementEffect(Movement m) {
    if (m.type == MovementType.reversal) {
      // كمية الحركة العكسية هي دلتا المخزون الموقّعة (نفس اتفاق السيرفر)
      return m.quantity;
    }
    return (m.type.balanceSign * m.quantity).round();
  }


  /// المحجوز من عهدة العربية بسبب طلبات لسه ما اتزامنتش، بالقطعة
  /// لكل صنف. الطلب المعلّق ممكن يكون إنشاء جديد (مالوش حركة بيع
  /// لسه، فكل كميته محجوزة) أو تعديل/إلغاء لطلب اتزامن قبل كده
  /// وحركته خصمت الكمية القديمة من الرصيد أصلًا — حجز كميته
  /// الحالية كاملة فوق الحركة كان بيخصم البيع مرتين وبيخفي قطع
  /// لسه في العربية لحد ما المزامنة تخلص. المحجوز الصح =
  /// الكمية الحالية (صفر لو ملغي) − اللي حركة البيع خصمته فعلًا،
  /// وبيبقى سالب لما التعديل يقلّل الكمية أو الإلغاء يرجّعها.
  Map<String, int> pendingOrderReserved(String repId, {DateTime? dayEnd}) {
    final reversedIds = movements
        .where((m) =>
            m.type == MovementType.reversal &&
            m.reversesId != null &&
            !m.isSyncRejected)
        .map((m) => m.reversesId!)
        .toSet();
    // صافي اللي خصمته حركات بيع كل طلب لكل صنف.
    final deducted = <String, Map<String, int>>{};
    for (final m in movements) {
      if (m.orderId == null ||
          m.type != MovementType.sale ||
          m.isSyncRejected ||
          reversedIds.contains(m.id)) {
        continue;
      }
      if (dayEnd != null && m.createdAt.isAfter(dayEnd)) continue;
      final byProduct = deducted.putIfAbsent(m.orderId!, () => {});
      byProduct[m.productId] = (byProduct[m.productId] ?? 0) + m.quantity;
    }
    final out = <String, int>{};
    for (final o in orders) {
      if (o.repId != repId || !o.pendingSync) continue;
      if (dayEnd != null && o.createdAt.isAfter(dayEnd)) continue;
      final desired = <String, int>{};
      if (!o.isCancelled) {
        for (final i in o.items) {
          desired[i.productId] = (desired[i.productId] ?? 0) + i.baseQuantity;
        }
      }
      final already = deducted[o.id] ?? const <String, int>{};
      for (final productId in {...desired.keys, ...already.keys}) {
        final reserved =
            (desired[productId] ?? 0) - (already[productId] ?? 0);
        if (reserved != 0) {
          out[productId] = (out[productId] ?? 0) + reserved;
        }
      }
    }
    return out;
  }

  /// رصيد العربية في نهاية يوم معين (للسجل اليومي).
  int balanceAt(String repId, String productId, DateTime dayEnd) {
    var total = 0;
    for (final l in loads) {
      if (l.repId != repId || l.status != LoadStatus.confirmed) continue;
      if (l.confirmedAt != null && l.confirmedAt!.isAfter(dayEnd)) continue;
      for (final i in l.items) {
        if (i.productId == productId) total += i.quantity;
      }
    }
    for (final m in movements) {
      if (m.repId != repId || m.productId != productId) continue;
      if (m.isSyncRejected) continue;
      if (m.createdAt.isAfter(dayEnd)) continue;
      total += _movementEffect(m);
    }
    // طلب معلّق: إنشاء جديد مالوش حركة بيع لسه فكميته تتخصم هنا،
    // وتعديل/إلغاء طلب متزامن حركته محسوبة فوق فبيتخصم الفرق بس
    // (pendingOrderReserved) — وإلا «باقي آخر اليوم» يختلف عن
    // اللي في العربية فعلًا بمقدار التعديل المعلّق.
    total -= pendingOrderReserved(repId, dayEnd: dayEnd)[productId] ?? 0;
    return total;
  }

  // حركة عكسية اترفضت في المزامنة ما تلغيش الأصلية: السيرفر
  // رفض الإلغاء نفسه، فالأصلية لسه حقيقية في الكاش والمخزون.
  bool isReversed(Movement m) => movements.any((x) =>
      x.type == MovementType.reversal &&
      x.reversesId == m.id &&
      !x.isSyncRejected);

  Map<Product, int> balancesFor(String repId) {
    final available = availablePiecesMap(repId);
    final out = <Product, int>{};
    // الصنف الموقوف لسه في عهدة المندوب لو فيه رصيد: إيقافه يمنع
    // بيعه بس، مش يخفيه من العربية والتقفيل — وإلا العهدة تختفي
    // من كل الشاشات وهي لسه معاه فعليًا.
    for (final p in products) {
      final b = available[p.id] ?? 0;
      if (b != 0) out[p] = b;
    }
    return out;
  }

  List<LoadOrder> pendingLoadsFor(String repId) => loads
      .where((l) => l.repId == repId && l.status == LoadStatus.pending)
      .toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  /// إجماليات يوم عمل قاهري [day] (حقوله تاريخ القاهرة):
  /// كميات بالقطعة وفلوس قروش.
  /// كاش التقفيل = المحصّل − المصاريف.
  Map<String, num> dayTotals(String repId, DateTime day) {
    var loaded = 0, sold = 0, custRet = 0, supRet = 0, damaged = 0;
    var cash = 0, transfer = 0, credit = 0, collected = 0;
    for (final l in loads) {
      if (l.repId == repId &&
          l.status == LoadStatus.confirmed &&
          l.confirmedAt != null &&
          onCairoDay(l.confirmedAt!, day)) {
        loaded += l.totalQty;
      }
    }
    // الحركة الملغاة بحركة عكسية ما تدخلش إجماليات اليوم، زي
    // ملخص الرئيسية — وإلا التقفيل يطلب كاش المندوب ما عادش معاه.
    final reversedIds = movements
        .where((m) =>
            m.type == MovementType.reversal &&
            m.reversesId != null &&
            !m.isSyncRejected)
        .map((m) => m.reversesId!)
        .toSet();
    for (final m in movements) {
      if (m.repId != repId || !onCairoDay(m.createdAt, day)) continue;
      if (reversedIds.contains(m.id)) continue;
      if (m.note?.contains('[اترفضت:') ?? false) continue;
      // حركات مولّدة من طلب/توصيل تُحسب من الطلب نفسه — لا ازدواج
      if (m.orderId != null || m.deliveryOrderId != null) continue;
      switch (m.type) {
        case MovementType.sale:
          sold += m.quantity;
          if (m.paymentType == 'credit') {
            credit += m.totalPiastersCalc;
          } else if (m.paymentType == 'transfer') {
            transfer += m.totalPiastersCalc;
          } else {
            cash += m.totalPiastersCalc;
          }
        case MovementType.customerReturn:
          custRet += m.quantity;
        case MovementType.supplierReturn:
          supRet += m.quantity;
        case MovementType.damaged:
          damaged += m.quantity;
        case MovementType.collection:
          collected += m.totalPiastersCalc;
          if (m.paymentType == 'transfer') {
            transfer += m.totalPiastersCalc;
          } else {
            cash += m.totalPiastersCalc;
          }
        default:
          break;
      }
    }
    // طلبات/توصيل اليوم (المبيعات الميدانية) فوق الحركات القديمة.
    // syncError وحده لا يستبعد الطلب: رفض تعديل/إلغاء بيرجّع الفاتورة
    // completed على السيرفر وبيعلّمها بالسبب بس، فهي لسه بيع حقيقي
    // يدخل التقفيل زي ملخص الرئيسية — المستبعد هو الملغي فعلًا
    // (ومنهم إنشاء اترفض فاتعلّم cancelled).
    for (final o in orders) {
      if (o.repId != repId || !onCairoDay(o.createdAt, day) || o.isCancelled) {
        continue;
      }
      sold += o.items.fold(0, (sum, i) => sum + i.baseQuantity);
      if ((o.paidMethod ?? 'cash') == 'transfer') {
        transfer += o.cashCollectedPiasters;
      } else {
        cash += o.cashCollectedPiasters;
      }
      credit += o.debtAddedPiasters;
      collected += o.oldDebtCollectedPiasters;
    }
    for (final d in deliveryOrders) {
      if (d.repId != repId ||
          d.deliveredAt == null ||
          !onCairoDay(d.deliveredAt!, day)) {
        continue;
      }
      if ((d.paidMethod ?? 'cash') == 'transfer') {
        transfer += d.paidPiasters;
      } else {
        cash += d.paidPiasters;
      }
      credit += d.remainingPiasters;
    }
    // فواتير المحل المسوّاة تدخل كاش/تحويل/آجل اليوم زي حساب
    // السيرفر في التقفيل (ohda_closing_summary) — من غيرها شاشة
    // التقفيل كانت بتطلب من المندوب كاش أقل من اللي المدير شايفه،
    // وملخص الرئيسية بيحسبها والتقفيل لأ.
    for (final inv in invoices) {
      // التسوية تتحسب بيوم التحصيل مش يوم الفاتورة: فاتورة من يوم
      // تقفيله اتعتمد واتحصّلت النهارده كاشها مع المندوب النهارده،
      // ولو اتحسبت بيوم الفاتورة كانت هتبقى مستحيلة التسوية أصلًا
      // (التقفيل المعتمد ما بيترجعش) وكاشها ما يدخلش أي تقفيل.
      final settledOnDay = inv.settledAt != null
          ? onCairoDay(inv.settledAt!, day)
          : sameDay(inv.date, day);
      if (inv.repId != repId ||
          !inv.isSettled ||
          inv.status == InvoiceStatus.cancelled ||
          inv.status == InvoiceStatus.rejected ||
          !settledOnDay) {
        continue;
      }
      if (inv.paidMethod == 'transfer') {
        transfer += inv.paidPiasters;
      } else {
        cash += inv.paidPiasters;
      }
      credit += inv.remainingPiasters;
    }
    final expensesTotal = expenses
        .where((e) =>
            e.repId == repId &&
            sameDay(e.expenseDate, day) &&
            e.status != 'rejected')
        .fold(0, (sum, e) => sum + e.amountPiasters);
    final remaining = balancesFor(repId).values.fold(0, (s, v) => s + v);
    return {
      'loaded': loaded,
      'sold': sold,
      'customer_return': custRet,
      'supplier_return': supRet,
      'damaged': damaged,
      'remaining': remaining,
      'cash_piasters': cash,
      'transfer_piasters': transfer,
      'credit_piasters': credit,
      'collected_piasters': collected,
      'expenses_piasters': expensesTotal,
      'closing_cash_piasters': cash - expensesTotal,
      // توافق قراءة قديمة (جنيهات) للتقارير السابقة
      'cash': cash / 100,
      'credit': credit / 100,
      'collected': collected / 100,
    };
  }

  // ---------- تهيئة ----------
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final t = prefs.getString('ohda_theme');
      themeMode = t == 'dark'
          ? ThemeMode.dark
          : t == 'light'
              ? ThemeMode.light
              : ThemeMode.system;
      dismissedUpdateBuild = prefs.getInt('ohda_dismissed_update_build') ?? 0;
      lastCustomerId = prefs.getString('ohda_last_customer_id');
      lastProductId = prefs.getString('ohda_last_product_id');
      try {
        final info = await PackageInfo.fromPlatform();
        currentAppVersion = AppVersion.parse(
          info.version,
          buildOverride: int.tryParse(info.buildNumber) ?? 0,
        );
      } catch (_) {
        // نسخة pubspec الافتراضية أعلاه تفضل موجودة لو قراءة الحزمة فشلت.
      }
      _wireSync();
      if (supabaseConfigured) {
        await Supabase.initialize(
            url: supabaseUrl, publishableKey: supabaseAnonKey);
        _sb = Supabase.instance.client;
        signedIn = _sb!.auth.currentSession != null;
        currentEmail = _sb!.auth.currentUser?.email;
        sync.setCurrentOwner(_sb!.auth.currentUser?.id);
        if (signedIn) {
          // جلسة محفوظة أوفلاين: الكاش يفتح التطبيق قبل وصول السيرفر
          await _restoreCache();
          _registerDeviceToken();
        }
        _authSub = _sb!.auth.onAuthStateChange.listen((state) async {
          signedIn = state.session != null;
          currentEmail = state.session?.user.email;
          if (!demoMode) sync.setCurrentOwner(state.session?.user.id);
          if (signedIn) {
            // حساب تاني دخل على نفس الجهاز: حالة اللي قبله تتمسح
            // قبل التحميل عشان ما تظهرش لو التحميل ما كملش.
            if (me != null && me!.userId != state.session?.user.id) {
              _clearAccountState();
            }
            await _loadFromSupabase();
          } else if (!demoMode) {
            _clearAccountState();
          }
          notifyListeners();
        });
        if (signedIn) await _loadFromSupabase();
      }
    } catch (_) {
      error = 'حصلت مشكلة أثناء فتح التطبيق، اقفله وافتحه تاني';
    } finally {
      loading = false;
      notifyListeners();
    }
    // فحص واحد عند فتح التطبيق: سريع + كامل، من غير تعطيل الدخول.
    unawaited(checkAllUpdates());
  }

  bool _disposed = false;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _authSub?.cancel();
    _reloadTimer?.cancel();
    _syncReloadTimer?.cancel();
    _cacheSnapshotTimer?.cancel();
    sync.dispose();
    super.dispose();
  }

  void _registerDeviceToken() {
    if (_sb == null || demoMode) return;
    NotificationService.instance.setRegistrar((token) => RpcGateway(_sb!)
        .registerDeviceToken(
            businessId: business?.id,
            token: token,
            platform: Platform.isAndroid ? 'android' : 'ios',
            appVersion: currentAppVersion.full));
    // كل تحميل/دخول: اطلب الإذن وسجّل التوكن من جديد، عشان جهاز
    // رفض الإذن أول مرة أو توكنه اتغير ما يفضلش من غير إشعارات.
    unawaited(NotificationService.instance.ensurePermissionAndRegister());
  }

  Future<void> toggleTheme() async {
    final previous = themeMode;
    themeMode = themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    // Optimistic: الشكل يتغير فورًا، والحفظ يكمل في الخلفية.
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'ohda_theme', themeMode == ThemeMode.dark ? 'dark' : 'light');
    } catch (_) {
      themeMode = previous;
      notifyListeners();
    }
  }

  // ---------- التحديثات الداخلية ----------

  /// فحص موحّد: التحديث الكامل الأحدث يتقدم دائمًا. التحديث السريع
  /// ينزل تلقائيًا فقط لو مفيش تحديث كامل أحدث.
  Future<void> checkAllUpdates({bool manual = false}) async {
    if (unifiedUpdateChecking) return;
    unifiedUpdateChecking = true;
    if (manual) unifiedUpdateError = null;
    notifyListeners();
    try {
      await checkForUpdates(manual: manual);
      if (hasNewerFullUpdate) {
        // لا ننزّل سريعًا على نسخة سيستبدلها تحديث كامل أحدث.
        return;
      }
      await checkPatch(autoDownload: true);
      unifiedUpdateError = updateError ?? patchError;
    } catch (e) {
      unifiedUpdateError = e.toString();
    } finally {
      unifiedUpdateChecking = false;
      notifyListeners();
    }
  }

  Future<void> checkForUpdates({bool manual = false}) async {
    if (updateChecking) return;
    if (demoMode) {
      _seedDemoUpdateState();
      notifyListeners();
      return;
    }
    updateChecking = true;
    if (manual) {
      updateError = null;
      updateWarning = null;
    }
    notifyListeners();
    try {
      final client = ReleaseMetadataClient(
        supabaseUrl: supabaseUrl,
        supabaseAnonKey: supabaseAnonKey,
      );
      final result = await client.fetchLatest();
      latestRelease = result.release;
      updateSource = result.source;
      updateWarning = result.warning;
      updateError = null;
      updateDecision =
          latestRelease?.decisionFor(currentAppVersion) ?? UpdateDecision.none;
      lastUpdateCheck = DateTime.now();
    } catch (e) {
      updateError = e is AppUpdateException ? e.message : e.toString();
      lastUpdateCheck = DateTime.now();
      // فشل الفحص لا يقفل التطبيق ولا يخفي تحديثًا إجباريًا معروفًا من قبل.
      if (latestRelease == null) updateDecision = UpdateDecision.none;
    } finally {
      updateChecking = false;
      notifyListeners();
    }
  }

  Future<void> dismissOptionalUpdate() async {
    final build = latestRelease?.version.build;
    if (build == null) return;
    dismissedUpdateBuild = build;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('ohda_dismissed_update_build', build);
    notifyListeners();
  }

  Future<String?> downloadUpdate() async {
    final release = latestRelease;
    if (release == null) return 'مفيش إصدار أحدث منشور للتحميل';
    if (release.version <= currentAppVersion) {
      return 'الإصدار المنشور مش أحدث من اللي شغال عندك، فمش هنعمل downgrade';
    }
    if (updateDownloading) return null;
    updateDownloading = true;
    updateDownloadProgress = 0;
    updateDownloadedBytes = 0;
    updateDownloadTotalBytes = release.sizeBytes;
    downloadedUpdatePath = null;
    updateInstallError = null;
    _downloadCancellation = DownloadCancellation();
    notifyListeners();
    try {
      final downloaded = await _updateInstaller.download(
        release,
        cancellation: _downloadCancellation!,
        onProgress: (received, total) {
          updateDownloadedBytes = received;
          updateDownloadTotalBytes = total;
          updateDownloadProgress =
              total == null || total <= 0 ? null : received / total;
          notifyListeners();
        },
      );
      downloadedUpdatePath = downloaded.path;
      updateDownloadProgress = 1;
      return null;
    } catch (e) {
      final message = e is AppUpdateException ? e.message : e.toString();
      updateInstallError = message;
      return message;
    } finally {
      updateDownloading = false;
      _downloadCancellation = null;
      notifyListeners();
    }
  }

  void cancelUpdateDownload() {
    _downloadCancellation?.cancel();
  }

  Future<String?> installDownloadedUpdate() async {
    final path = downloadedUpdatePath;
    if (path == null) return 'نزّل التحديث الأول وبعدين اضغط تثبيت';
    try {
      final allowed = await _updateInstaller.canRequestPackageInstalls();
      if (!allowed) {
        updateInstallError =
            'أندرويد محتاج إذن لعهدة عشان تطلب تثبيت التحديث. هنفتح الإعدادات، فعّل السماح وبعدين ارجع اضغط تثبيت.';
        notifyListeners();
        await _updateInstaller.openInstallPermissionSettings();
        return updateInstallError;
      }
      await _updateInstaller.installApk(path);
      updateInstallError = null;
      notifyListeners();
      return null;
    } catch (e) {
      final message = e is AppUpdateException ? e.message : e.toString();
      updateInstallError = message;
      notifyListeners();
      return message;
    }
  }

  Future<String?> downloadAndInstallUpdate() async {
    final downloadError = await downloadUpdate();
    if (downloadError != null) return downloadError;
    return installDownloadedUpdate();
  }

  Future<String?> openInstallPermissionSettings() async {
    try {
      await _updateInstaller.openInstallPermissionSettings();
      return null;
    } catch (e) {
      final message = e is AppUpdateException ? e.message : e.toString();
      updateInstallError = message;
      notifyListeners();
      return message;
    }
  }

  // ---------- باتشات Shorebird ----------
  Future<void> checkPatch({bool autoDownload = false}) async {
    if (patchChecking || patchSnapshot.status == PatchStatus.downloading) {
      return;
    }
    if (demoMode) {
      _seedDemoUpdateState();
      notifyListeners();
      return;
    }
    patchChecking = true;
    patchError = null;
    notifyListeners();
    try {
      if (!_patchUpdater.isAvailable) {
        patchSnapshot = const PatchSnapshot(
          status: PatchStatus.unavailable,
          message:
              'التحديث السريع مش متاح على النسخة دي؛ التحديث الكامل هيظهر هنا لو نزل.',
        );
        return;
      }
      final current = await _patchUpdater.readCurrentPatch();
      var next = await _patchUpdater.readNextPatch();
      var status = await _patchUpdater.check();
      patchSnapshot = PatchSnapshot(
        status: status,
        currentPatch: current,
        nextPatch: next,
      );
      notifyListeners();

      if (autoDownload && status == PatchStatus.outdated) {
        await downloadPatch();
      }
    } catch (e) {
      patchError = patchErrorMessage(e);
      patchSnapshot = PatchSnapshot(
        status: PatchStatus.failed,
        currentPatch: patchSnapshot.currentPatch,
        nextPatch: patchSnapshot.nextPatch,
        message: patchError,
      );
    } finally {
      patchChecking = false;
      notifyListeners();
    }
  }

  Future<String?> downloadPatch() async {
    if (demoMode) return 'التحديث السريع مش بيشتغل في الوضع التجريبي';
    if (!_patchUpdater.isAvailable) {
      return 'التحديث السريع مش متاح على النسخة دي';
    }
    final current = patchSnapshot.currentPatch;
    patchSnapshot = PatchSnapshot(
      status: PatchStatus.downloading,
      currentPatch: current,
      nextPatch: patchSnapshot.nextPatch,
    );
    patchError = null;
    notifyListeners();
    try {
      await _patchUpdater.download();
      final next = await _patchUpdater.readNextPatch();
      final status = await _patchUpdater.check();
      patchSnapshot = PatchSnapshot(
        status: status == PatchStatus.upToDate && next != current
            ? PatchStatus.restartRequired
            : status,
        currentPatch: current,
        nextPatch: next,
        message: 'التحديث السريع جاهز وهيشتغل بعد إعادة فتح التطبيق.',
      );
      notifyListeners();
      return null;
    } catch (e) {
      final message = patchErrorMessage(e);
      patchError = message;
      patchSnapshot = PatchSnapshot(
        status: PatchStatus.failed,
        currentPatch: current,
        nextPatch: patchSnapshot.nextPatch,
        message: message,
      );
      notifyListeners();
      return message;
    }
  }

  Future<String?> restartForPatch() async {
    try {
      await _updateInstaller.restartApp();
      return null;
    } catch (e) {
      return e is AppUpdateException ? e.message : e.toString();
    }
  }

  void _seedDemoUpdateState() {
    currentAppVersion = const AppVersion(0, 3, 0, build: 3);
    latestRelease = const AppReleaseInfo(
      id: 'demo-release',
      version: AppVersion(0, 3, 0, build: 3),
      minSupportedVersion: AppVersion(0, 2, 0, build: 2),
      downloadUrl:
          'https://github.com/badawy-cloud/ohda-releases/releases/download/v0.3.0/ohda.apk',
      sha256:
          '0000000000000000000000000000000000000000000000000000000000000000',
      notes: [
        ReleaseNote(
            ReleaseNoteCategory.addition, 'تحديثات داخلية وباتشات Shorebird'),
        ReleaseNote(ReleaseNoteCategory.security,
            'توقيع إنتاج ثابت وتحقق SHA-256 قبل التثبيت'),
      ],
      source: 'demo',
    );
    updateDecision = UpdateDecision.none;
    updateSource = 'demo';
    patchSnapshot = const PatchSnapshot(
      status: PatchStatus.upToDate,
      currentPatch: 1,
      nextPatch: 1,
      message: 'باتش تجريبي للعرض في الاختبارات بس.',
    );
    appReleases = [latestRelease!];
  }

  // ---------- الوضع التجريبي ----------
  Future<void> enterDemo(Role? role) async {
    if (!demoEnabled) return;
    await _enterDemo(role);
  }

  @visibleForTesting
  Future<void> enterDemoForTest(Role? role) => _enterDemo(role);

  /// للاختبارات: محاكاة رفض دائم من السيرفر لعملية مزامنة.
  void handleSyncRejectedForTest(SyncOp op, Object error) =>
      _onSyncRejected(op, error);

  /// للاختبارات: محاكاة إعادة محاولة عملية مرفوضة يدويًا.
  void handleSyncRetryForTest(SyncOp op) => _onSyncRetry(op);

  /// للاختبارات: محاكاة رفض نهائي لرفع صورة مصروف/فاتورة محل.
  void handleImageRejectedForTest(ImageOp op, Object error) =>
      _onImageRejected(op, error);

  /// للاختبارات: محاكاة وصول لقطة سيرفر ودمجها مع المحلي المعلّق.
  void applySnapshotForTest(OhdaSnapshot snap) => _applySnapshot(snap);

  Future<void> _enterDemo(Role? role) async {
    demoMode = true;
    signedIn = true;
    sync.setCurrentOwner('demo');
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ohda_demo_v1');
    if (raw != null) {
      try {
        _restoreDemo(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        _seedDemo();
      }
    } else {
      _seedDemo();
      _seedDemoNew();
    }
    if (role == null) {
      isSuperAdmin = true;
      me = const Member(
          userId: 'demo-admin',
          displayName: 'يوسف — سوبر أدمن',
          role: Role.supplier);
      _buildDemoOverview();
    } else {
      isSuperAdmin = false;
      me = members.firstWhere((m) => m.role == role);
    }
    _seedDemoUpdateState();
    await _saveDemo();
    notifyListeners();
  }

  void _buildDemoOverview() {
    adminOverview = {
      'businesses_count': 1,
      'managers_count': members.where((m) => m.role == Role.supplier).length,
      'reps_count': reps.length,
      'users_count': members.length,
      'businesses': [
        {
          'id': business!.id,
          'name': business!.name,
          'active': business!.active,
          'members_count': members.length,
        }
      ],
      'users': members
          .map((m) => {
                'id': m.userId,
                'display_name': m.displayName,
                'email': '',
                'is_super_admin': false,
                'role': m.role.db,
                'active': m.active,
                'business_id': business!.id,
              })
          .toList(),
    };
  }

  Future<void> switchDemoRole() async {
    if (!demoMode) return;
    final other = isSupplier ? Role.rep : Role.supplier;
    me = members.firstWhere((m) => m.role == other);
    notifyListeners();
  }

  void _seedDemo() {
    business = const Business(
        id: 'demo-biz', name: 'مخزن النور للتوزيع', inviteCode: 'NOUR-2026');
    members = const [
      Member(
          userId: 'demo-supplier',
          displayName: 'أحمد المورد',
          role: Role.supplier),
      Member(userId: 'demo-rep', displayName: 'محمود المندوب', role: Role.rep),
      Member(userId: 'demo-rep2', displayName: 'كريم المندوب', role: Role.rep),
    ];
    // المخزون بالقطعة وسعر القطعة بالقروش
    products = const [
      Product(
          id: 'p1',
          code: 'P-001',
          name: 'مياه معدنية ٦٠٠ مل',
          unit: 'قطعة',
          salePricePiasters: 500),
      Product(
          id: 'p2',
          code: 'P-002',
          name: 'عصير برتقال ١ لتر',
          unit: 'قطعة',
          salePricePiasters: 2200),
      Product(
          id: 'p3',
          code: 'P-003',
          name: 'شيبس ملح',
          unit: 'قطعة',
          salePricePiasters: 800),
      Product(
          id: 'p4',
          code: 'P-004',
          name: 'بسكويت شوكولاتة',
          unit: 'علبة',
          salePricePiasters: 6500),
      Product(
          id: 'p5',
          code: 'P-005',
          name: 'مشروب غازي كانز',
          unit: 'قطعة',
          salePricePiasters: 1000),
    ];
    final now = DateTime.now();
    // بيانات التجربة كلها «النهارده» بيوم القاهرة حتى لو اتفتحت
    // بعد نص الليل بقليل أو منطقة الجهاز مختلفة، وإلا أرقام
    // اليومية تختفي لأن الحركات وقعت في اليوم اللي قبله.
    final cairo = cairoNow();
    DateTime todayAgo(Duration ago) {
      final t = now.subtract(ago);
      if (onCairoDay(t, cairo)) return t;
      final minutesSinceMidnight = cairo.hour * 60 + cairo.minute;
      return now.subtract(Duration(minutes: minutesSinceMidnight ~/ 2));
    }

    loads = [
      LoadOrder(
        id: 'l1',
        repId: 'demo-rep',
        status: LoadStatus.confirmed,
        items: const [
          LoadItem(productId: 'p1', quantity: 960), // 40 كرتونة × 24
          LoadItem(productId: 'p2', quantity: 300), // 25 × 12
          LoadItem(productId: 'p3', quantity: 720), // 30 × 24
          LoadItem(productId: 'p4', quantity: 20),
        ],
        createdAt: todayAgo(const Duration(hours: 5)),
        confirmedAt: todayAgo(const Duration(hours: 5)),
      ),
      LoadOrder(
        id: 'l2',
        repId: 'demo-rep',
        status: LoadStatus.pending,
        items: const [
          LoadItem(productId: 'p5', quantity: 360),
          LoadItem(productId: 'p1', quantity: 240)
        ],
        note: 'تحميل إضافي لخط وسط البلد',
        createdAt: todayAgo(const Duration(minutes: 20)),
      ),
      LoadOrder(
        id: 'l3',
        repId: 'demo-rep2',
        status: LoadStatus.confirmed,
        items: const [
          LoadItem(productId: 'p2', quantity: 216),
          LoadItem(productId: 'p5', quantity: 528)
        ],
        createdAt: todayAgo(const Duration(hours: 4)),
        confirmedAt: todayAgo(const Duration(hours: 4)),
      ),
    ];
    movements = [
      Movement(
          id: 'm1',
          repId: 'demo-rep',
          productId: 'p1',
          type: MovementType.sale,
          quantity: 288,
          unitPricePiasters: 500,
          paymentType: 'cash',
          customerName: 'سوبر ماركت السلام',
          createdAt: todayAgo(const Duration(hours: 3))),
      Movement(
          id: 'm2',
          repId: 'demo-rep',
          productId: 'p2',
          type: MovementType.sale,
          quantity: 96,
          unitPricePiasters: 2200,
          paymentType: 'credit',
          customerName: 'كشك الحاج علي',
          createdAt: todayAgo(const Duration(hours: 2))),
      Movement(
          id: 'm3',
          repId: 'demo-rep',
          productId: 'p3',
          type: MovementType.sale,
          quantity: 240,
          unitPricePiasters: 800,
          paymentType: 'cash',
          customerName: 'محل النور',
          createdAt: todayAgo(const Duration(hours: 1))),
      Movement(
          id: 'm4',
          repId: 'demo-rep2',
          productId: 'p5',
          type: MovementType.sale,
          quantity: 216,
          unitPricePiasters: 1000,
          paymentType: 'cash',
          customerName: 'سوبر ماركت الأمل',
          createdAt: todayAgo(const Duration(hours: 2))),
    ];
    closings = [];
    invoices = [
      Invoice(
        id: 'inv1',
        repId: 'demo-rep',
        shopName: 'سوبر ماركت السلام',
        date: cairo,
        invoiceNumber: '1042',
        totalPiasters: 114000,
        paidPiasters: 114000,
        status: InvoiceStatus.approved,
        note: 'فاتورة بيع نقدي',
      ),
      Invoice(
        id: 'inv2',
        repId: 'demo-rep',
        shopName: 'كشك الحاج علي',
        date: cairo,
        invoiceNumber: '1043',
        totalPiasters: 192000,
        paidPiasters: 50000,
        note: 'باقي آجل على المحل',
      ),
    ];
  }

  void _restoreDemo(Map<String, dynamic> j) {
    _restoreDemoNew(j);
    business =
        Business.fromJson(Map<String, dynamic>.from(j['business'] as Map));
    members = (j['members'] as List)
        .map((e) => Member.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    products = (j['products'] as List)
        .map((e) => Product.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    loads = (j['loads'] as List)
        .map((e) => LoadOrder.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    movements = (j['movements'] as List)
        .map((e) => Movement.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    closings = (j['closings'] as List)
        .map((e) => DayClosing.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    invoices = ((j['invoices'] as List?) ?? const [])
        .map((e) => Invoice.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> _saveDemo() async {
    if (!demoMode) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'ohda_demo_v1',
        jsonEncode({
          'business': business?.toJson(),
          'members': members.map((m) => m.toJson()).toList(),
          'products': products.map((p) => p.toJson()).toList(),
          'loads': loads.map((l) => l.toJson()).toList(),
          'movements': movements.map((m) => m.toJson()).toList(),
          'closings': closings.map((c) => c.toJson()).toList(),
          'invoices': invoices.map((i) => i.toJson()).toList(),
          ..._demoNewJson(),
        }));
  }

  // ---------- Supabase ----------
  String _authError(Object e) {
    if (e is AuthException) {
      final m = e.message.toLowerCase();
      if (m.contains('invalid login credentials')) {
        return 'الإيميل أو الباسورد غلط';
      }
      if (m.contains('email not confirmed')) {
        return 'أكّد إيميلك من الرسالة اللي وصلتك الأول';
      }
      if (m.contains('already registered') || m.contains('already exists')) {
        return 'الإيميل ده عنده حساب أصلًا، سجّل دخول';
      }
      if (m.contains('password') && m.contains('least')) {
        return 'الباسورد قصير، خليه 6 حروف أو أكتر';
      }
      if (m.contains('provider') &&
          (m.contains('not enabled') || m.contains('unsupported'))) {
        return 'دخول Google لسه مش مفعّل في Supabase';
      }
      if (m.contains('rate limit') || m.contains('too many')) {
        return 'محاولات كتير، استنى شوية وجرّب تاني';
      }
      return e.message;
    }
    return 'حصلت مشكلة في الاتصال، جرّب تاني';
  }

  Future<String?> signInWithGoogle() async {
    try {
      await _sb!.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: kIsWeb ? null : oauthRedirect,
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
      return null;
    } catch (e) {
      return _authError(e);
    }
  }

  Future<String?> signIn(String email, String password) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح';
    try {
      await _sb!.auth
          .signInWithPassword(email: normalizeEmail(email), password: password);
      signedIn = true;
      currentEmail = _sb!.auth.currentUser?.email;
      await _loadFromSupabase();
      notifyListeners();
      return null;
    } catch (e) {
      return _authError(e);
    }
  }

  Future<String?> signUp(String email, String password) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح';
    try {
      final res = await _sb!.auth.signUp(
        email: normalizeEmail(email),
        password: password,
        emailRedirectTo: kIsWeb ? null : oauthRedirect,
      );
      if (res.session == null) {
        return 'اتعمل الحساب، أكّد إيميلك من الرسالة اللي وصلتك وبعدين سجّل دخول';
      }
      signedIn = true;
      currentEmail = _sb!.auth.currentUser?.email;
      await _loadFromSupabase();
      notifyListeners();
      return null;
    } catch (e) {
      return _authError(e);
    }
  }

  Future<String?> resetPassword(String email) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح الأول';
    try {
      await _sb!.auth.resetPasswordForEmail(
        normalizeEmail(email),
        redirectTo: kIsWeb ? null : oauthRedirect,
      );
      return null;
    } catch (e) {
      return _authError(e);
    }
  }

  /// مسح حالة الحساب من الذاكرة والكاش: خروج يدوي أو انتهاء جلسة
  /// أو دخول حساب تاني على نفس الجهاز — بيانات الحساب اللي قبله
  /// (عملاء وديون وأسعار) ما تفضلش ولا تظهر للي بعده.
  /// طابور المزامنة المعلّق ما بيتمسحش: بيضل لصاحبه بس.
  void _clearAccountState() {
    _cacheSnapshotTimer?.cancel();
    _syncReloadTimer?.cancel();
    NotificationService.instance.clearRegistrar();
    isSuperAdmin = false;
    canCreateBusiness = false;
    pendingRepInvites = [];
    adminOverview = null;
    auditEntries = [];
    appReleases = [];
    business = null;
    me = null;
    members = [];
    products = [];
    loads = [];
    movements = [];
    closings = [];
    invoices = [];
    customers = [];
    productUnits = [];
    orders = [];
    deliveryOrders = [];
    expenses = [];
    stockAlerts = [];
    routeVisits = [];
    ledger = [];
    lastCustomerId = null;
    lastProductId = null;
    unawaited(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('ohda_last_customer_id');
      await prefs.remove('ohda_last_product_id');
    }());
    _unsubscribeRealtime();
    unawaited(db.deleteCache(CacheKeys.session));
    unawaited(db.deleteCache(CacheKeys.snapshot));
    unawaited(db.deleteCache(CacheKeys.customers));
    unawaited(db.deleteCache(CacheKeys.catalog));
  }

  Future<void> signOut() async {
    if (signingOut) return;
    signingOut = true;
    notifyListeners();
    try {
      final token = NotificationService.instance.token;
      if (!demoMode && _sb != null && token != null) {
        try {
          await RpcGateway(_sb!).unregisterDeviceToken(token);
        } catch (_) {}
      }
      // العمليات المعلّقة تفضل محفوظة لصاحبها، ما تتنفذش تحت
      // أي حساب يدخل بعده على نفس الجهاز.
      sync.setCurrentOwner(null);
      if (!demoMode) await _sb?.auth.signOut();
      _unsubscribeRealtime();
      _reloadTimer?.cancel();
      _syncReloadTimer?.cancel();
      demoMode = false;
      signedIn = false;
      currentEmail = null;
      _clearAccountState();
      notifyListeners();
    } finally {
      signingOut = false;
      notifyListeners();
    }
  }

  Future<void> _loadFromSupabase() async {
    // تحديث الخلفية بعد مزامنة/ريل تايم لا يقفل الأزرار ولا يعرض
    // skeleton فوق شاشة شغالة. القفل للتحميل الأول/اليدوي فقط.
    final critical = business == null;
    if (critical) {
      _fetchDepth++;
      fetching = true;
    }
    notifyListeners();
    try {
      await _loadFromSupabaseInner();
    } finally {
      if (critical) {
        _fetchDepth--;
        if (_fetchDepth <= 0) {
          _fetchDepth = 0;
          fetching = false;
        }
      }
      notifyListeners();
    }
  }

  Future<void> _loadFromSupabaseInner() async {
    final sb = _sb!;
    final uid = sb.auth.currentUser?.id;
    if (uid == null) return;
    try {
      try {
        final access = await sb.rpc('sync_my_access');
        if (access is Map) {
          isSuperAdmin = access['is_super_admin'] == true;
          canCreateBusiness = access['can_create_business'] == true;
        }
      } catch (_) {
        // Older DB before auth-roles migration: overview check below decides.
      }
      await _checkSuperAdmin();
      final mine = await sb
          .from('business_members')
          .select()
          .eq('user_id', uid)
          .limit(1);
      if ((mine as List).isEmpty) {
        business = null;
        me = isSuperAdmin
            ? Member(userId: uid, displayName: 'سوبر أدمن', role: Role.supplier)
            : null;
        notifyListeners();
        return;
      }
      final bizId = mine.first['business_id'] as String;
      final results = await Future.wait<dynamic>([
        sb.from('businesses').select().eq('id', bizId).single(),
        sb.from('business_members').select().eq('business_id', bizId),
        sb.from('products').select().eq('business_id', bizId).order('name'),
        sb
            .from('loads')
            .select('*, load_items(*)')
            .eq('business_id', bizId)
            .order('created_at', ascending: false)
            .limit(200),
        sb
            .from('movements')
            .select()
            .eq('business_id', bizId)
            .order('created_at', ascending: false)
            .limit(500),
        sb
            .from('day_closings')
            .select()
            .eq('business_id', bizId)
            .order('closing_date', ascending: false)
            .limit(60),
        sb
            .from('invoices')
            .select()
            .eq('business_id', bizId)
            .order('invoice_date', ascending: false)
            .limit(300),
      ]);
      final nextBusiness =
          Business.fromJson(Map<String, dynamic>.from(results[0] as Map));
      if (isSupplierPending(results[1] as List, uid)) {
        try {
          final pending = await sb
              .rpc('manager_pending_reps', params: {'p_business_id': bizId});
          if (pending is List) {
            pendingRepInvites = pending
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
          }
        } catch (_) {
          pendingRepInvites = [];
        }
      } else {
        pendingRepInvites = [];
      }
      var nextMembers = (results[1] as List)
          .map((e) => Member.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      try {
        final directory = await sb
            .rpc('business_member_directory', params: {'p_business_id': bizId});
        if (directory is List && directory.isNotEmpty) {
          final byId = {
            for (final e in directory)
              if (e is Map && e['user_id'] != null)
                '${e['user_id']}': Map<String, dynamic>.from(e),
          };
          nextMembers = [
            for (final member in nextMembers)
              byId[member.userId] == null
                  ? member
                  : Member.fromJson(byId[member.userId]!),
          ];
        }
      } catch (_) {
        // Older DB before member-directory migration: roster still loads.
      }
      final nextMe = nextMembers.where((m) => m.userId == uid).firstOrNull;
      if (nextMe == null) {
        throw StateError('عضوية المستخدم مش موجودة في النشاط');
      }
      final nextProducts = (results[2] as List)
          .map((e) => Product.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final nextLoads = (results[3] as List)
          .map((e) => LoadOrder.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final nextMovements = (results[4] as List)
          .map((e) => Movement.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final nextClosings = (results[5] as List)
          .map((e) => DayClosing.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final nextInvoices = (results[6] as List)
          .map((e) => Invoice.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      // إسناد ذري: مفيش حالة business موجود وme غايب تكسر الصفحات.
      business = nextBusiness;
      members = nextMembers;
      me = nextMe;
      products = nextProducts;
      final pendingIds = sync.pending.map((o) => o.clientOpId).toSet();
      loads = [
        ...loads.where((l) =>
            pendingIds.contains(l.id) &&
            !nextLoads.any((n) => n.id == l.id || n.clientOpId == l.id)),
        ...nextLoads.map((n) {
          final local = loads.where((l) => l.id == n.id).firstOrNull;
          final confirmPending = sync.pending.any((o) =>
              o.type == SyncOpTypes.custodyConfirm &&
              o.payload['load_id'] == n.id);
          return confirmPending && local != null ? local : n;
        }),
      ];
      movements = mergeServerMovements(nextMovements);
      closings = mergeServerClosings(nextClosings);
      invoices = mergeServerInvoices(nextInvoices);
      online = true;
      error = null;
      _subscribeRealtime(bizId);
      await _loadNewData(bizId);
      _registerDeviceToken();
      await _migrateLegacyQueues();
      unawaited(sync.flush());
      unawaited(sync.flushImages());
      if (isSuspended) {
        error = 'الحساب موقوف — العمليات مرفوضة، كلم المدير';
        Crash.breadcrumb('suspended_account');
      }
    } catch (e) {
      online = false;
      error = 'مش قادر أوصل للبيانات دلوقتي';
    }
    notifyListeners();
  }

  bool isSupplierPending(List rows, String uid) => rows
      .any((e) => e is Map && e['user_id'] == uid && e['role'] == 'supplier');

  Future<void> _checkSuperAdmin() async {
    try {
      final res = await _sb!.rpc('admin_overview');
      if (res is Map) {
        isSuperAdmin = true;
        adminOverview = Map<String, dynamic>.from(res);
        final audit =
            await _sb!.rpc('admin_audit_log', params: {'p_limit': 100});
        if (audit is List) {
          auditEntries =
              audit.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
        await _loadAdminAppReleases();
      }
    } catch (_) {
      adminOverview = null;
    }
  }

  Future<String?> _adminRpc(String fn, Map<String, dynamic> params) async {
    if (demoMode) {
      _applyDemoAdmin(fn, params);
      _buildDemoOverview();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    final oldMembers = members;
    final oldBusiness = business;
    final oldPending = pendingRepInvites;
    final oldOverview = adminOverview;
    final oldAudit = auditEntries;
    return runOptimistic(
      key: 'admin-$fn-${params.values.join('-')}',
      label: 'تحديث الإدارة',
      apply: () {
        _applyDemoAdmin(fn, params);
        if (fn == 'manager_add_rep' || fn == 'admin_add_manager') {
          pendingRepInvites = [
            {
              'id': 'pending-${params['p_email']}',
              'email': params['p_email'],
              'status': 'جارٍ التأكيد',
            },
            ...pendingRepInvites,
          ];
        }
        if (fn == 'manager_cancel_rep_invite' ||
            fn == 'admin_cancel_manager_grant') {
          pendingRepInvites = pendingRepInvites
              .where((e) =>
                  e['id']?.toString() !=
                  (params['p_invite_id'] ?? params['p_grant_id'])?.toString())
              .toList();
        }
      },
      rollback: () {
        members = oldMembers;
        business = oldBusiness;
        pendingRepInvites = oldPending;
        adminOverview = oldOverview;
        auditEntries = oldAudit;
      },
      confirm: () async {
        try {
          await _sb!.rpc(fn, params: params);
          await _loadFromSupabase();
          return null;
        } on PostgrestException catch (e) {
          return e.message;
        } catch (e) {
          return '$e';
        }
      },
    );
  }

  void _applyDemoAdmin(String fn, Map<String, dynamic> p) {
    switch (fn) {
      case 'admin_promote_manager':
        members = members
            .map((m) => m.userId == p['p_user_id']
                ? m.copyWith(role: Role.supplier)
                : m)
            .toList();
      case 'admin_demote_manager':
        members = members
            .map((m) =>
                m.userId == p['p_user_id'] ? m.copyWith(role: Role.rep) : m)
            .toList();
      case 'admin_set_member_active':
      case 'manager_set_rep_active':
        members = members
            .map((m) => m.userId == p['p_user_id']
                ? m.copyWith(active: p['p_active'] as bool)
                : m)
            .toList();
      case 'admin_set_business_active':
        business = business?.copyWith(active: p['p_active'] as bool);
      case 'admin_add_manager':
      case 'admin_cancel_manager_grant':
      case 'admin_add_super_admin_email':
      case 'admin_remove_super_admin_email':
      case 'manager_add_rep':
      case 'manager_cancel_rep_invite':
        break;
      default:
        break;
    }
    auditEntries = [
      {
        'action': fn,
        'created_at': DateTime.now().toIso8601String(),
        'details': p.toString()
      },
      ...auditEntries,
    ];
  }

  Future<String?> adminPromote(String userId, String businessId) => _adminRpc(
      'admin_promote_manager',
      {'p_user_id': userId, 'p_business_id': businessId});
  Future<String?> adminDemote(String userId, String businessId) => _adminRpc(
      'admin_demote_manager',
      {'p_user_id': userId, 'p_business_id': businessId});
  Future<String?> adminSetMemberActive(
          String userId, String businessId, bool active) =>
      _adminRpc('admin_set_member_active', {
        'p_user_id': userId,
        'p_business_id': businessId,
        'p_active': active
      });
  Future<String?> adminSetBusinessActive(String businessId, bool active) =>
      _adminRpc('admin_set_business_active',
          {'p_business_id': businessId, 'p_active': active});
  Future<String?> adminSetSuperAdmin(String userId, bool grant) => _adminRpc(
      'admin_set_super_admin', {'p_user_id': userId, 'p_grant': grant});
  Future<String?> managerSetRepActive(String userId, bool active) => _adminRpc(
      'manager_set_rep_active', {'p_user_id': userId, 'p_active': active});
  Future<String?> adminAddManager(String email, String? businessId) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح';
    return _adminRpc('admin_add_manager',
        {'p_email': normalizeEmail(email), 'p_business_id': businessId});
  }

  /// عملية معلّقة في طابور المزامنة تخص العميل ده (بيع/تحصيل/فاتورة
  /// محل/تسوية/توصيل/إنشاء العميل نفسه). حذف العميل قبل ما تزامن
  /// كان بيخلي العملية تترفض عند المزامنة والفلوس/الدين يضيعوا،
  /// أو العميل يرجع يظهر بعد حذفه لو إنشاؤه لسه في الطابور.
  bool _hasPendingForCustomer(String customerId) {
    final invoiceIds = invoices
        .where((i) => i.customerId == customerId)
        .expand((i) => [i.id, i.clientOpId])
        .toSet();
    final orderIds = orders
        .where((o) => o.customerId == customerId)
        .map((o) => o.id)
        .toSet();
    final deliveryIds = deliveryOrders
        .where((d) => d.customerId == customerId)
        .map((d) => d.id)
        .toSet();
    return sync.pending.any((op) =>
        op.payload['customer_id']?.toString() == customerId ||
        invoiceIds.contains(op.payload['invoice_id']?.toString()) ||
        invoiceIds.contains(op.payload['invoice_client_op_id']?.toString()) ||
        orderIds.contains(op.payload['order_id']?.toString()) ||
        deliveryIds.contains(op.payload['delivery_order_id']?.toString()));
  }

  Future<String?> deleteCustomer(String customerId) async {
    if (business == null) return 'مفيش نشاط مختار';
    final current = customers.where((e) => e.id == customerId).firstOrNull;
    if (current == null) {
      return 'العميل ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    // نفس قاعدة السيرفر محليًا: المدير/السوبر أي عميل، المندوب
    // المسند له بس — بدل ما الحذف يروح ويرجع مرفوض برسالة خام.
    if (!isManager && !(isRepRole && current.assignedRepId == me?.userId)) {
      return 'مفيش صلاحية تمسح العميل ده';
    }
    if (current.pendingSync || _hasPendingForCustomer(customerId)) {
      return 'فيه عمليات للعميل ده لسه ما اتزامنتش — استنى المزامنة تخلص وبعدين امسحه';
    }
    if (demoMode || _sb == null) {
      customers = customers.where((e) => e.id != customerId).toList();
      notifyListeners();
      return null;
    }
    try {
      await _sb!.rpc('delete_customer', params: {
        'p_business_id': business!.id,
        'p_customer_id': customerId,
      });
      customers = customers.where((e) => e.id != customerId).toList();
      notifyListeners();
      await _loadFromSupabase();
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }

  Future<String?> managerDeleteAllCustomers() async {
    if (!isManagerOnly) return 'مسح كل العملاء للمدير بس';
    if (business == null) return 'مفيش نشاط مختار';
    // مسح الكل وفيه عمليات عملاء معلّقة كان بيضيّعها عند المزامنة
    // أو يرجّع عملاء اتمسحوا لو إنشاؤهم لسه في الطابور.
    if (customers.any((e) => e.pendingSync) ||
        sync.pending.any((op) =>
            op.payload['customer_id'] != null ||
            op.payload['invoice_id'] != null)) {
      return 'فيه عمليات عملاء لسه ما اتزامنتش — استنى المزامنة تخلص وبعدين امسح';
    }
    if (demoMode || _sb == null) {
      customers = [];
      notifyListeners();
      return null;
    }
    try {
      await _sb!.rpc('manager_delete_all_customers',
          params: {'p_business_id': business!.id});
      customers = [];
      notifyListeners();
      await _loadFromSupabase();
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }

  Future<String?> superResetCategory(String category) async {
    if (!isSuperAdmin) return 'التصفير للسوبر أدمن بس';
    if (business == null) return 'مفيش نشاط مختار';
    if (!const {'customers', 'records', 'custody', 'debts', 'expenses'}
        .contains(category)) {
      return 'قسم تصفير مش معروف';
    }
    // أي عملية معلّقة هتتزامن بعد التصفير وترجّع جزء من اللي
    // اتصفّر (فاتورة/مصروف/تحميل/دين) أو تترفض وتضيع.
    if (sync.pending.isNotEmpty) {
      return 'فيه عمليات لسه ما اتزامنتش — استنى المزامنة تخلص وبعدين صفّر';
    }
    if (demoMode || _sb == null) return null;
    try {
      await _sb!.rpc('super_reset_category', params: {
        'p_business_id': business!.id,
        'p_category': category,
      });
      await _loadFromSupabase();
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }

  Future<String?> adminCancelManagerGrant(String id) =>
      _adminRpc('admin_cancel_manager_grant', {'p_grant_id': id});
  Future<String?> adminAddSuperAdminEmail(String email) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح';
    return _adminRpc(
        'admin_add_super_admin_email', {'p_email': normalizeEmail(email)});
  }

  Future<String?> managerAddRep(String email) async {
    if (!isValidEmail(email)) return 'اكتب إيميل صحيح';
    return _adminRpc('manager_add_rep',
        {'p_business_id': business?.id, 'p_email': normalizeEmail(email)});
  }

  Future<String?> managerCancelRepInvite(String id) =>
      _adminRpc('manager_cancel_rep_invite', {'p_invite_id': id});

  Future<void> _loadAdminAppReleases() async {
    if (!isSuperAdmin || _sb == null) return;
    try {
      final rows = await _sb!
          .from('app_releases')
          .select()
          .order('build_number', ascending: false)
          .limit(30);
      appReleases = (rows as List)
          .map((e) => AppReleaseInfo.fromJson(
                Map<String, dynamic>.from(e as Map),
                source: 'supabase',
              ))
          .toList();
    } catch (_) {
      // قبل تطبيق migration التحديثات، لوحة السوبر أدمن تفضل شغالة
      // وقسم الإصدارات هيظهر فاضي بدل ما يكسر اللوحة كلها.
      appReleases = [];
    }
  }

  Future<String?> adminSaveAppRelease(AppReleaseInfo release) async {
    if (!release.hasValidDownloadUrl) {
      return 'رابط التحميل لازم يكون HTTPS صحيح';
    }
    if (!release.hasValidSha256) {
      return 'SHA-256 لازم يكون 64 حرف hex صحيح';
    }
    if (release.version.build <= 0) {
      return 'رقم البناء لازم يكون أكبر من صفر';
    }
    if (release.version.major == 0 &&
        release.version.minor == 0 &&
        release.version.patch == 0) {
      return 'رقم الإصدار لازم يكون أكبر من 0.0.0';
    }
    // أقل إصدار مدعوم أكبر من الإصدار نفسه يدخّل كل المستخدمين في
    // تحديث إجباري ما بيخلصش: حتى بعد تثبيت الإصدار ده يفضلوا أقل
    // من الحد الأدنى، فيتطلب منهم نفس التحديث تاني.
    if (release.minSupportedVersion != null &&
        release.minSupportedVersion! > release.version) {
      return 'أقل إصدار مدعوم ما ينفعش يكون أكبر من الإصدار نفسه';
    }
    if (release.sizeBytes != null && release.sizeBytes! <= 0) {
      return 'حجم الملف لازم يكون أكبر من صفر';
    }
    // تعديل إصدار اتحذف بعد فتح الشاشة كان بيبان ناجح محليًا
    // (تحديث صفر صفوف في السيرفر ما بيغلطش) وبعدين يختفي عند
    // التحديث، وتعديل إصدار لرقم إصدار تاني موجود كان بيصطدم
    // بقيد التفرد في السيرفر بعد ما يبان ناجح.
    if (release.id != null && release.id!.isNotEmpty) {
      if (!appReleases.any((r) => r.id == release.id)) {
        return 'الإصدار ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
      }
      if (appReleases.any((r) =>
          r.id != release.id &&
          r.version.version == release.version.version &&
          r.version.build == release.version.build)) {
        return 'فيه إصدار تاني بنفس الرقم والبناء خلاص';
      }
    }
    if (release.published &&
        release.downloadUrl
            .contains('github.com/badawy-cloud/ohda/releases/')) {
      return 'الرابط ده من ريبو عهدة الخاص والمستخدم العادي مش هيقدر ينزله. استخدم ريبو ohda-releases العام أو رابط Cloudflare عام.';
    }
    if (demoMode) {
      final existing = appReleases.indexWhere((r) =>
          r.id == release.id ||
          (r.version.version == release.version.version &&
              r.version.build == release.version.build));
      if (existing >= 0) {
        appReleases[existing] = release;
      } else {
        appReleases = [release, ...appReleases];
      }
      auditEntries = [
        {
          'action': 'app_release_saved_demo',
          'created_at': DateTime.now().toIso8601String(),
          'details': release.version.full,
        },
        ...auditEntries,
      ];
      notifyListeners();
      return null;
    }
    if (!isSuperAdmin || _sb == null) {
      return 'إدارة إصدارات التطبيق للسوبر أدمن بس';
    }
    final oldReleases = appReleases;
    return runOptimistic(
      key: 'app-release-${release.version.full}',
      label: 'حفظ إصدار التطبيق',
      apply: () {
        final i = appReleases.indexWhere((r) =>
            r.id == release.id ||
            (r.version.version == release.version.version &&
                r.version.build == release.version.build));
        appReleases = i >= 0
            ? (List<AppReleaseInfo>.of(appReleases)..[i] = release)
            : [release, ...appReleases];
      },
      rollback: () => appReleases = oldReleases,
      confirm: () async {
        try {
          final payload = release.toSupabaseJson();
          if (release.id != null && release.id!.isNotEmpty) {
            await _sb!
                .from('app_releases')
                .update(payload)
                .eq('id', release.id!);
          } else {
            await _sb!.from('app_releases').upsert(
                  payload,
                  onConflict: 'version,build_number',
                );
          }
          await _loadAdminAppReleases();
          await checkForUpdates(manual: true);
          return null;
        } catch (e) {
          return '$e';
        }
      },
    );
  }

  Future<String?> adminDeleteAppRelease(AppReleaseInfo release) async {
    if (demoMode) {
      appReleases = appReleases.where((r) => r.id != release.id).toList();
      notifyListeners();
      return null;
    }
    if (!isSuperAdmin || _sb == null || release.id == null) {
      return 'حذف إصدار التطبيق للسوبر أدمن بس';
    }
    final oldReleases = appReleases;
    return runOptimistic(
      key: 'app-release-delete-${release.id}',
      label: 'حذف إصدار التطبيق',
      apply: () =>
          appReleases = appReleases.where((r) => r.id != release.id).toList(),
      rollback: () => appReleases = oldReleases,
      confirm: () async {
        try {
          await _sb!.from('app_releases').delete().eq('id', release.id!);
          await _loadAdminAppReleases();
          await checkForUpdates(manual: true);
          return null;
        } catch (e) {
          return '$e';
        }
      },
    );
  }

  /// القناة مربوطة بنشاط واحد: لو النشاط اتغير (حساب تاني على نفس
  /// الجهاز أو جلسة انتهت ودخل حساب جديد) لازم فك القديمة واشتراك
  /// جديد، وإلا الحساب الجديد ما توصلهوش تحديثات لحظية خالص.
  static bool realtimeNeedsResubscribe(String? currentBizId, String bizId) =>
      currentBizId != bizId;

  void _unsubscribeRealtime() {
    _channel?.unsubscribe();
    _channel = null;
    _channelBizId = null;
    _reloadTimer?.cancel();
  }

  void _subscribeRealtime(String bizId) {
    if (_channel != null && !realtimeNeedsResubscribe(_channelBizId, bizId)) {
      return;
    }
    _unsubscribeRealtime();
    _channelBizId = bizId;
    _channel = _sb!.channel('ohda-$bizId');
    for (final table in [
      'loads',
      'movements',
      'products',
      'day_closings',
      'business_members',
      'invoices',
      'customers',
      'product_units',
      'orders',
      'delivery_orders',
      'expenses',
      'stock_alerts',
      'route_visits',
    ]) {
      _channel!.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'business_id',
            value: bizId),
        callback: (_) {
          _reloadTimer?.cancel();
          _reloadTimer =
              Timer(const Duration(milliseconds: 600), _loadFromSupabase);
        },
      );
    }
    _channel!.subscribe();
  }

  Future<void> refresh() async {
    if (demoMode) {
      notifyListeners();
      return;
    }
    await _loadFromSupabase();
  }

  // ---------- عمليات ----------
  Future<String?> createBusiness(String name, String displayName) async {
    // تحقق محلي قبل السيرفر: اسم نشاط/اسم شخص فاضي أو طويل كان
    // بيروح للسيرفر ويرجع رسالة خطأ خام مش مفهومة للمستخدم.
    final cleanName = name.trim();
    final cleanDisplay = displayName.trim();
    if (cleanName.isEmpty) return 'اكتب اسم النشاط';
    if (cleanName.length > 120) {
      return 'اسم النشاط طويل زيادة (120 حرف بالكتير)';
    }
    if (cleanDisplay.isEmpty) return 'اكتب اسمك';
    if (cleanDisplay.length > 80) return 'اسمك طويل زيادة (80 حرف بالكتير)';
    if (_sb == null) return 'سجّل دخول الأول';
    if (!beginAction('create-business', 'إنشاء النشاط')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      await _sb!.rpc('create_business',
          params: {'p_name': cleanName, 'p_display_name': cleanDisplay});
      await _loadFromSupabase();
      return business == null
          ? 'اتعمل النشاط بس البيانات ما ظهرتش، اسحب للتحديث'
          : null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (_) {
      return 'ما قدرناش نعمل النشاط، راجع الاتصال وحاول تاني';
    } finally {
      endAction('create-business');
    }
  }

  /// استبدال كود دعوة مرة واحدة صالح 48 ساعة.
  Future<String?> joinBusiness(String code, String displayName) async {
    // كود فاضي أو ناقص يترفض هنا برسالة واضحة بدل ما يروح
    // للسيرفر ويرجع «غير صحيح» من غير ما يعرف إنه ناقص أصلًا.
    final cleanCode = normalizeInviteCode(code);
    if (cleanCode.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').length < 8) {
      return 'اكتب كود الدعوة كامل زي ما المدير بعتهولك';
    }
    if (_sb == null) return 'سجّل دخول الأول';
    if (!beginAction('join-business', 'الانضمام للنشاط')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      await _sb!.rpc('redeem_invite_code', params: {
        'p_code': cleanCode,
        'p_display_name': displayName.trim(),
        'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
      });
      await _loadFromSupabase();
      return business == null
          ? 'كود الدعوة مش مظبوط أو البيانات ما ظهرتش'
          : null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return 'ما قدرناش نضمّك: تأكد من كود الدعوة';
    } finally {
      endAction('join-business');
    }
  }

  /// إنشاء كود دعوة مندوب — مدير فقط، مرة واحدة، 48 ساعة.
  /// يرجع (code, expiresAt) أو رسالة خطأ في code.
  Future<({String? code, DateTime? expiresAt, String? error})>
      managerCreateInviteCode() async {
    if (!isManagerOnly && !demoMode) {
      return (
        code: null,
        expiresAt: null,
        error: 'إنشاء الدعوة لمدير النشاط بس'
      );
    }
    if (demoMode) {
      return (
        code: 'DEMO-${newId().substring(0, 6).toUpperCase()}',
        expiresAt: DateTime.now().add(const Duration(hours: 48)),
        error: null
      );
    }
    if (!beginAction('create-invite', 'إنشاء كود الدعوة')) {
      return (code: null, expiresAt: null, error: 'جارٍ التأكيد… استنى لحظة');
    }
    try {
      final res = await _sb!.rpc('manager_create_invite_code', params: {
        'p_business_id': business!.id,
        'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
      });
      final map = Map<String, dynamic>.from(res as Map);
      return (
        code: (map['invite_code'] ?? map['code'])?.toString(),
        expiresAt:
            DateTime.tryParse(map['expires_at']?.toString() ?? '')?.toLocal(),
        error: null
      );
    } on PostgrestException catch (e) {
      return (code: null, expiresAt: null, error: e.message);
    } catch (_) {
      return (code: null, expiresAt: null, error: 'ما قدرناش نعمل كود الدعوة');
    } finally {
      endAction('create-invite');
    }
  }

  /// إنشاء صنف للسوبر فقط (super_create_product) بسعر قطعة قروش.
  Future<String?> addProduct(
      String name, String unit, int? pricePiasters) async {
    // تحقق عند حدود الحفظ نفسه، مش الشاشة بس: اسم فاضي أو سعر
    // سالب كان بيظهر محليًا وبعدين السيرفر يرفضه فيرجع المنتج.
    if (name.trim().isEmpty) return 'اكتب اسم المنتج';
    if ((pricePiasters ?? 0) < 0) return 'سعر القطعة ما ينفعش يكون سالب';
    if (demoMode) {
      products = [
        ...products,
        Product(
            id: newId(),
            code: 'P-${(products.length + 1).toString().padLeft(3, '0')}',
            name: name,
            unit: 'قطعة',
            salePricePiasters: pricePiasters)
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (!isSuperAdmin) return 'إنشاء الأصناف للسوبر أدمن بس';
    final tempId = 'pending-${newId()}';
    final oldProducts = products;
    final oldUnits = productUnits;
    return runOptimistic(
      key: 'product-add-${name.trim()}',
      label: 'إضافة المنتج',
      apply: () {
        products = [
          ...products,
          Product(
              id: tempId,
              code: 'P-${(products.length + 1).toString().padLeft(3, '0')}',
              name: name.trim(),
              unit: unit.trim().isEmpty ? 'قطعة' : unit.trim(),
              baseUnit: unit.trim().isEmpty ? 'قطعة' : unit.trim(),
              salePricePiasters: pricePiasters ?? 0),
        ]..sort((a, b) => a.name.compareTo(b.name));
        productUnits = [
          ...productUnits,
          ProductUnit(
              id: 'pending-unit-$tempId',
              productId: tempId,
              unitName: unit.trim().isEmpty ? 'قطعة' : unit.trim(),
              piecesPerUnit: 1,
              pricePiasters: pricePiasters ?? 0),
        ];
      },
      rollback: () {
        products = oldProducts;
        productUnits = oldUnits;
      },
      confirm: () async {
        try {
          await _sb!.rpc('super_create_product', params: {
            'p_business_id': business!.id,
            'p_name': name,
            'p_piece_price_piasters': pricePiasters ?? 0,
            'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await _loadFromSupabase();
          return null;
        } on PostgrestException catch (e) {
          return e.message;
        } catch (_) {
          return 'ما قدرناش نضيف المنتج';
        }
      },
    );
  }

  /// تعديل تفاصيل منتج ووحداته — مدير/سوبر فقط، ذريًا من السيرفر.
  /// لا يغيّر المخزون الحالي بالقطعة ولا الفواتير القديمة.
  Future<String?> updateProductDetails({
    required Product product,
    required String name,
    required String code,
    String? category,
    String? barcode,
    required String baseUnit,
    required bool active,
    required int piecePricePiasters,
    int? dozenPricePiasters,
    required bool dozenActive,
    int? cartonPricePiasters,
    required bool cartonActive,
    int? piecesPerCarton,
    double? dozensPerCarton,
  }) async {
    if (!isManager && !demoMode) {
      return 'تعديل الأصناف للمدير أو السوبر أدمن بس';
    }
    final cleanName = name.trim();
    final cleanCode = normalizeProductCode(code);
    final cleanCategory =
        category?.trim().isEmpty == true ? null : category?.trim();
    final cleanBarcode = barcode == null || barcode.trim().isEmpty
        ? null
        : normalizeProductCode(barcode);
    final cleanBaseUnit = baseUnit.trim().isEmpty ? 'قطعة' : baseUnit.trim();
    if (cleanName.isEmpty) return 'اكتب اسم المنتج';
    if (cleanCode.isEmpty) return 'اكتب كود المنتج';
    // المنتج الحالي من القائمة، مش نسخة الشاشة: صنف اتمسح (تصفير
    // السوبر أدمن) بعد فتح شاشة التعديل كان حفظه يرجّع وحداته
    // محليًا ويقول «اتحفظ»، وبعدين السيرفر يرفضه.
    if (!products.any((p) => p.id == product.id)) {
      return 'الصنف مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    if (piecePricePiasters < 0 ||
        (dozenActive &&
            (dozenPricePiasters == null || dozenPricePiasters < 0)) ||
        (cartonActive &&
            (cartonPricePiasters == null || cartonPricePiasters < 0))) {
      return 'اكتب أسعار الوحدات صح، والسعر ما ينفعش يكون سالب';
    }
    var pieces = piecesPerCarton;
    if (cartonActive) {
      if (pieces == null && dozensPerCarton != null) {
        final derived = dozensPerCarton * 12;
        if (derived != derived.roundToDouble()) {
          return 'عدد القطع في الكرتونة لازم يكون عدد صحيح';
        }
        pieces = derived.round();
      }
      if (pieces == null || pieces <= 0) {
        return 'حدد عدد القطع في الكرتونة';
      }
      if (dozensPerCarton != null && pieces != dozensPerCarton * 12) {
        return 'تعارض: القطع في الكرتونة لازم تساوي الدستات × 12';
      }
    }
    final duplicate = products.any((p) =>
        p.id != product.id &&
        (normalizeProductCode(p.code ?? '') == cleanCode ||
            (cleanBarcode != null &&
                normalizeProductCode(p.barcode ?? '') == cleanBarcode)));
    if (duplicate) return 'الكود أو الباركود مستخدم لمنتج تاني';

    final oldProducts = products;
    final oldProductUnits = productUnits;
    void applyLocal() {
      final saved = Product(
        id: product.id,
        name: cleanName,
        unit: cleanBaseUnit,
        code: cleanCode,
        category: cleanCategory,
        barcode: cleanBarcode,
        baseUnit: cleanBaseUnit,
        salePricePiasters: piecePricePiasters,
        active: active,
      );
      products = products.map((p) => p.id == product.id ? saved : p).toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      ProductUnit unit(String kind, String unitName, int conversion, int price,
              bool unitActive) =>
          ProductUnit(
            id: oldProductUnits
                    .where(
                        (u) => u.productId == product.id && u.unitKind == kind)
                    .firstOrNull
                    ?.id ??
                'u-${newId().substring(0, 8)}',
            productId: product.id,
            unitName: unitName,
            piecesPerUnit: conversion,
            pricePiasters: price,
            active: unitActive,
            unitKind: kind,
            piecesPerCarton: kind == 'carton' ? pieces : null,
            dozensPerCarton: kind == 'carton' ? dozensPerCarton : null,
          );
      final oldUnits = {
        for (final u in oldProductUnits.where((u) => u.productId == product.id))
          u.unitKind: u
      };
      final nextUnits = <ProductUnit>[
        unit('piece', cleanBaseUnit, 1, piecePricePiasters, true),
        if (dozenActive || oldUnits.containsKey('dozen'))
          unit(
              'dozen',
              'دستة',
              12,
              dozenPricePiasters ?? oldUnits['dozen']?.pricePiasters ?? 0,
              dozenActive),
        if (cartonActive || oldUnits.containsKey('carton'))
          unit(
              'carton',
              'كرتونة',
              pieces ?? oldUnits['carton']?.piecesPerUnit ?? 1,
              cartonPricePiasters ?? oldUnits['carton']?.pricePiasters ?? 0,
              cartonActive),
      ];
      productUnits = [
        ...productUnits.where((u) => u.productId != product.id),
        ...nextUnits,
      ];
    }

    if (demoMode) {
      applyLocal();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (business == null || _sb == null) return 'لسه مش مربوط بنشاط';
    return runOptimistic(
      key: 'product-edit-${product.id}',
      label: 'تعديل المنتج',
      apply: applyLocal,
      rollback: () {
        products = oldProducts;
        productUnits = oldProductUnits;
      },
      confirm: () async {
        try {
          final res = await OhdaRepository(_sb!).updateProductDetails(
            businessId: business!.id,
            productId: product.id,
            name: cleanName,
            code: cleanCode,
            category: cleanCategory,
            barcode: cleanBarcode,
            baseUnit: cleanBaseUnit,
            active: active,
            piecePricePiasters: piecePricePiasters,
            dozenPricePiasters: dozenPricePiasters,
            dozenActive: dozenActive,
            cartonPricePiasters: cartonPricePiasters,
            cartonActive: cartonActive,
            piecesPerCarton: pieces,
            dozensPerCarton: dozensPerCarton,
          );
          final saved = Product.fromJson(
              Map<String, dynamic>.from(res['product'] as Map));
          final savedUnits = ((res['product_units'] as List?) ?? const [])
              .map((u) =>
                  ProductUnit.fromJson(Map<String, dynamic>.from(u as Map)))
              .toList();
          products = products.map((p) => p.id == saved.id ? saved : p).toList()
            ..sort((a, b) => a.name.compareTo(b.name));
          productUnits = [
            ...productUnits.where((u) => u.productId != saved.id),
            ...savedUnits,
          ];
          notifyListeners();
          await _loadFromSupabase();
          return null;
        } on PostgrestException catch (e) {
          return e.message;
        } catch (_) {
          return 'ما قدرناش نحفظ تعديل المنتج، راجع الاتصال وحاول تاني';
        }
      },
    );
  }

  Future<String?> setProductActive(Product stale, bool active) async {
    if (!isManager && !demoMode) {
      return 'تعديل الأصناف للمدير أو السوبر أدمن بس';
    }
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تفعيل/إيقاف
    // صنف اتعدّل اسمه أو سعره بعد ما الشاشة فتحت ما يرجّعش التعديل.
    final p = products.where((e) => e.id == stale.id).firstOrNull;
    if (p == null) return 'الصنف مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    if (p.active == active) return null;
    ProductUnit? byKind(String kind) => productUnits
        .where((u) => u.productId == p.id && u.unitKind == kind)
        .firstOrNull;
    final piece = byKind('piece');
    final dozen = byKind('dozen');
    final carton = byKind('carton');
    return updateProductDetails(
      product: p,
      name: p.name,
      code: p.code ?? '',
      category: p.category,
      barcode: p.barcode,
      baseUnit: p.baseUnit ?? p.unit,
      active: active,
      piecePricePiasters: piece?.pricePiasters ?? p.salePricePiasters ?? 0,
      dozenPricePiasters: dozen?.pricePiasters,
      dozenActive: dozen?.active ?? false,
      cartonPricePiasters: carton?.pricePiasters,
      cartonActive: carton?.active ?? false,
      piecesPerCarton: carton?.piecesPerCarton ?? carton?.piecesPerUnit,
      dozensPerCarton: carton?.dozensPerCarton,
    );
  }

  /// صرف عهدة — مدير فقط، عبر الطابور (idempotent).
  /// البنود بوحداتها؛ السيرفر يحوّل لقطع ويسعّر.
  Future<String?> createLoad(
      String repId, List<LoadItem> items, String? note) async {
    if (items.isEmpty) return 'اختار منتج واحد على الأقل';
    if (items.length > 200) return 'أصناف التحميل كتير زيادة (200 بالكتير)';
    if (!isManagerOnly && !demoMode) return 'صرف العهدة لمدير النشاط بس';
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (!demoMode && business == null) return 'لسه مش مربوط بنشاط';
    // الحالة الحالية من القوائم، مش نسخة الشاشة: مندوب اتوقف أو
    // اتشال من النشاط بعد فتح الشاشة (وقائمة المندوبين أصلًا فيها
    // الموقوفين) ما يتعملوش تحميل يظهر محليًا وبعدين السيرفر يرفضه
    // في المزامنة، وصنف/وحدة اتوقفوا ما يتحمّلوش على العربية.
    final rep = members.where((m) => m.userId == repId).firstOrNull;
    if (rep == null || rep.role != Role.rep || !rep.active) {
      return 'المندوب المختار مش مندوب نشط في النشاط';
    }
    for (final item in items) {
      final product = productById(item.productId);
      if (product == null) {
        return 'صنف من التحميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
      }
      if (!product.active) return 'الصنف ${product.name} موقوف، ما يتحمّلش';
      final units = item.quantityUnits ?? item.quantity;
      if (units <= 0 || units > 1000000000 || item.quantity <= 0) {
        return 'كمية ${product.name} لازم تكون أكبر من صفر';
      }
      if (item.quantity > 2147483647) {
        return 'كمية ${product.name} كبيرة زيادة عن الحد المسموح';
      }
      final unit = item.unitId == null
          ? null
          : productUnits.where((u) => u.id == item.unitId).firstOrNull;
      if (unit == null || unit.productId != product.id || !unit.active) {
        return 'وحدة ${product.name} مش متاحة دلوقتي، حدّث الصفحة وحاول تاني';
      }
      // معامل التحويل اتغيّر بعد فتح الشاشة: القطع المحلية لازم
      // تساوي اللي السيرفر هيحسبه من الوحدة الحالية.
      if (item.quantity != units * unit.piecesPerUnit) {
        return 'وحدة ${product.name} اتغيّرت، حدّث الصفحة واختار الكمية تاني';
      }
    }
    final opId = SyncService.newClientOpId();
    loads = [
      LoadOrder(
          id: opId,
          repId: repId,
          status: LoadStatus.pending,
          items: items,
          note: note,
          createdAt: DateTime.now(),
          clientOpId: opId),
      ...loads,
    ];
    if (demoMode) {
      await _saveDemo();
      notifyListeners();
      return null;
    }
    notifyListeners(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.custody,
      clientOpId: opId,
      payload: {
        'business_id': business!.id,
        'rep_id': repId,
        'items': items
            .map((i) => {
                  'product_id': i.productId,
                  'unit_id': i.unitId,
                  'unit_name': i.unitName ?? 'قطعة',
                  'quantity': i.quantityUnits ?? i.quantity,
                  'pieces_per_unit':
                      i.quantityUnits == null || i.quantityUnits == 0
                          ? 1
                          : (i.quantity / i.quantityUnits!).round(),
                  'unit_price_piasters': 0,
                })
            .toList(),
        'note': note,
      },
    );
    _cacheSnapshot();
    notifyListeners();
    return null;
  }

  Future<String?> confirmLoad(LoadOrder load) async {
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تحميل اتلغى
    // أو اتأكد خلاص ما يرجعش يتأكد تاني ولا يدخل العهدة محليًا.
    final current = loads.where((l) => l.id == load.id).firstOrNull;
    if (current == null) {
      return 'التحميل ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    if (current.status == LoadStatus.confirmed) return null;
    if (current.status == LoadStatus.cancelled) {
      return 'التحميل ده اتلغى، فمش هيتأكد استلامه';
    }
    if (me == null || current.repId != me!.userId) {
      return 'تأكيد الاستلام للمندوب صاحب التحميل بس';
    }
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (demoMode) {
      loads = loads
          .map((l) => l.id == load.id
              ? l.copyWith(
                  status: LoadStatus.confirmed, confirmedAt: DateTime.now())
              : l)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (closingSubmittedToday(me!.userId)) {
      return 'اليوم اتقفل خلاص — لازم المدير يرجّع التقفيل الأول';
    }
    if (!beginAction('load-confirm-${load.id}', 'تأكيد استلام عهدة')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      loads = loads
          .map((l) => l.id == load.id
              ? l.copyWith(
                  status: LoadStatus.confirmed, confirmedAt: DateTime.now())
              : l)
          .toList();
      notifyListeners(); // Optimistic + offline-first عبر الطابور
      sync.enqueueNow(
        type: SyncOpTypes.custodyConfirm,
        payload: {'business_id': business?.id, 'load_id': load.id},
      );
      _cacheSnapshot();
    } finally {
      endAction('load-confirm-${load.id}');
    }
    return null;
  }

  Future<String?> cancelLoad(LoadOrder load) async {
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تحميل
    // المندوب أكّد استلامه خلاص ما يتلغيش محليًا ولا تختفي عهدته،
    // والملغي أصلًا إلغاؤه تاني نجاح من غير ما يتبعت للسيرفر.
    final current = loads.where((l) => l.id == load.id).firstOrNull;
    if (current == null) {
      return 'التحميل ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    if (current.status == LoadStatus.cancelled) return null;
    if (current.status == LoadStatus.confirmed) {
      return 'المندوب أكّد استلام التحميل ده خلاص — ما يتلغيش';
    }
    if (demoMode) {
      loads = loads
          .map((l) =>
              l.id == load.id ? l.copyWith(status: LoadStatus.cancelled) : l)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (!isManagerOnly) return 'إلغاء العهدة لمدير النشاط بس';
    // تحميل لسه ما وصلش السيرفر (صرفه معلّق في الطابور): الإلغاء
    // المباشر على السيرفر بيحدّث صفر صف وينجح شكليًا، وبعدين عملية
    // الصرف تتزامن فيرجع التحميل حي والمندوب يقدر يأكّد استلامه رغم
    // إلغائه. نشيل عملية الصرف من الطابور بدل كده.
    if (sync.pending.any((o) =>
        o.clientOpId == current.id && o.type == SyncOpTypes.custody)) {
      if (!sync.removePendingNow(current.id)) {
        return 'التحميل بيتبعت دلوقتي — استنى لحظة وحاول تاني';
      }
      loads = loads
          .map((l) =>
              l.id == load.id ? l.copyWith(status: LoadStatus.cancelled) : l)
          .toList();
      _cacheSnapshot();
      notifyListeners();
      return null;
    }
    // الصرف اتزامن وخرج من الطابور، بس التحديث اللي بيبدّل
    // المعرّف المحلي بمعرّف السيرفر لسه ما وصلش: الإلغاء المباشر
    // بالمعرّف المحلي بيحدّث صفر صف وينجح شكليًا، والتحميل يفضل
    // حي على السيرفر والمندوب يقدر يأكّد استلامه رغم إلغائه.
    if (current.clientOpId != null && current.id == current.clientOpId) {
      return 'التحميل لسه ما اتزامنش — استنى لحظة وحدّث الصفحة وبعدين الغيه';
    }
    final oldLoads = loads;
    return runOptimistic(
      key: 'load-cancel-${load.id}',
      label: 'إلغاء تحميل العهدة',
      apply: () => loads = loads
          .map((l) =>
              l.id == load.id ? l.copyWith(status: LoadStatus.cancelled) : l)
          .toList(),
      rollback: () => loads = oldLoads,
      confirm: () async {
        try {
          final updated = await _sb!
              .from('loads')
              .update({'status': 'cancelled'})
              .eq('id', load.id)
              .select('id');
          // صفر صف يعني الإلغاء ما وصلش لأي تحميل على السيرفر —
          // ما يتقالش نجح والتحميل يرجع حي بعد التحديث.
          if ((updated as List).isEmpty) {
            return 'ما قدرناش نلغي التحميل — حدّث الصفحة وحاول تاني';
          }
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نلغي التحميل';
        }
      },
    );
  }

  /// تسجيل حركة عهدة بالقطعة — offline-first عبر طابور المزامنة.
  /// [amountPiasters] للتحصيل فقط (قروش).
  Future<String?> recordMovement({
    required String repId,
    required Product product,
    required MovementType type,
    required double quantity,
    String? paymentType,
    String? customerName,
    String? note,
    int? amountPiasters,
  }) async {
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (closingSubmittedToday(repId)) {
      return 'اليوم اتقفل خلاص — لازم المدير يرجّع التقفيل الأول';
    }
    if (type == MovementType.sale || type == MovementType.collection) {
      return 'البيع والتحصيل من طلب العميل عشان الدين يتسجل صح';
    }
    // السيرفر (record_movement): التسوية لمدير النشاط بس (السوبر
    // لوحده لا)، وباقي الحركات لمدير النشاط أو المندوب صاحب
    // العربية، والمستهدف لازم يكون مندوب نشط — من غير المراية دي
    // حركة على مندوب موقوف/متشال أو على المدير نفسه كانت تتطبق
    // محليًا وبعدين ترجع عند رفض المزامنة (rep_not_active).
    if (type == MovementType.adjustment && !isManagerOnly) {
      return 'تسوية المخزون لمدير النشاط بس';
    }
    if (type != MovementType.adjustment &&
        !isManagerOnly &&
        repId != me?.userId) {
      return 'الحركة للمندوب صاحب العربية أو مدير النشاط بس';
    }
    final targetRep = members.where((m) => m.userId == repId).firstOrNull;
    if (targetRep == null || targetRep.role != Role.rep || !targetRep.active) {
      return 'المندوب المختار مش مندوب نشط في النشاط';
    }
    // التسوية موقّعة زي السيرفر: + زيادة و− نقصان، وصفر مرفوض.
    if (type == MovementType.adjustment
        ? quantity == 0
        : type != MovementType.collection && quantity <= 0) {
      return 'الكمية لازم تكون أكبر من صفر';
    }
    if (quantity != quantity.roundToDouble() &&
        type != MovementType.collection) {
      return 'المخزون بالقطعة — اكتب عدد قطع صحيح';
    }
    // كمية لا نهائية (1e999) كانت تعدّي فحص العدد الصحيح وتكسر
    // round()، والضخمة تترفض عند السيرفر بعد ما تظهر محليًا.
    if (!quantity.isFinite || quantity.abs() > 2147483647) {
      return 'الكمية كبيرة زيادة عن الحد المسموح';
    }
    // المنتج الحالي من القائمة، مش نسخة الشاشة: السيرفر بيرفض أي
    // سعر غير سعر القطعة المعتمد الحالي، فنسخة قديمة بسعر اتغيّر
    // بعد فتح الشاشة كانت تظهر محليًا وتترفض في المزامنة، ومنتج
    // اتمسح ما يتسجلش عليه حركة أصلًا.
    final currentProduct = productById(product.id);
    if (currentProduct == null) {
      return 'الصنف مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    product = currentProduct;
    // مرتجع العميل عند السيرفر ما يزيدش عن اللي اتباع من الصنف
    // للمندوب ده (بيع − مرتجع سابق). من غير الفحص ده المندوب
    // يزوّد عهدته محليًا وبعدين الحركة تترفض في المزامنة. السجل
    // المحلي آخر 500 حركة، فالفحص بس لما يكون كامل عشان ما
    // نرفضش مرتجع بيع قديم بره النافذة — السيرفر حارسه وقتها.
    if (type == MovementType.customerReturn &&
        !isManager &&
        movements.length < 500) {
      var soldNet = 0;
      final reversedIds = movements
          .where((m) =>
              m.type == MovementType.reversal &&
              m.reversesId != null &&
              !m.isSyncRejected)
          .map((m) => m.reversesId!)
          .toSet();
      for (final m in movements) {
        if (m.repId != repId || m.productId != product.id) continue;
        if (reversedIds.contains(m.id)) continue;
        if (m.note?.contains('[اترفضت:') ?? false) continue;
        if (m.type == MovementType.sale) soldNet += m.quantity;
        if (m.type == MovementType.customerReturn) soldNet -= m.quantity;
      }
      // بيع أوفلاين لسه ما اتزامنش مالوش حركة بيع لسه، فكان مرتجع
      // عميل اشترى النهارده دون اتصال بيترفض «أكبر من اللي اتباع»
      // رغم إنه اتباع فعلًا. طلب اتزامن وبيتعدّل حركته محسوبة فوق.
      final syncedOrderIds = movements
          .where((m) => m.orderId != null)
          .map((m) => m.orderId!)
          .toSet();
      for (final o in orders) {
        if (o.repId != repId ||
            !o.pendingSync ||
            o.isCancelled ||
            syncedOrderIds.contains(o.id)) {
          continue;
        }
        for (final i in o.items) {
          if (i.productId == product.id) soldNet += i.baseQuantity;
        }
      }
      if (quantity > (soldNet > 0 ? soldNet : 0)) {
        return 'مرتجع العميل أكبر من اللي اتباع من الصنف ده (${soldNet > 0 ? soldNet : 0} قطعة)';
      }
    }
    final needsStock = type == MovementType.sale ||
        type == MovementType.supplierReturn ||
        type == MovementType.damaged ||
        (type == MovementType.adjustment && quantity < 0);
    if (needsStock) {
      final available = availablePieces(repId, product.id);
      if (quantity.abs() > available) {
        return 'المتاح في العربية $available قطعة بس، ما ينفعش تسجل ${fmtQty(quantity.abs())}';
      }
    }
    final opId = SyncService.newClientOpId();
    final movement = Movement(
      id: opId,
      repId: repId,
      productId: product.id,
      type: type,
      quantity: type == MovementType.collection ? 0 : quantity.round(),
      unitPricePiasters:
          type == MovementType.collection ? null : product.salePricePiasters,
      totalPiasters: type == MovementType.collection ? amountPiasters : null,
      paymentType: paymentType,
      customerName: customerName,
      note: note,
      clientOpId: opId,
      createdAt: DateTime.now(),
      pendingSync: !demoMode,
    );
    movements = [movement, ...movements];
    if (demoMode) {
      await _saveDemo();
      notifyListeners();
      return null;
    }
    notifyListeners(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.movement,
      clientOpId: opId,
      payload: {
        'p_business_id': business!.id,
        'p_rep_id': repId,
        'p_product_id': product.id,
        'p_movement_type': type.db,
        'p_quantity_pieces':
            type == MovementType.collection ? 0 : quantity.round(),
        'p_unit_price_piasters':
            type == MovementType.collection ? null : product.salePricePiasters,
        'p_total_amount_piasters':
            type == MovementType.collection ? amountPiasters : null,
        'p_payment_type': paymentType,
        'p_customer_name': customerName,
        'p_note': note,
        'p_client_op_id': opId,
      },
    );
    _cacheSnapshot();
    notifyListeners();
    return null;
  }

  Future<String?> reverseMovement(Movement stale, String? note) async {
    // الشاشة ممكن تكون شايفة نسخة قديمة: نعيد قراءة الحركة الحالية
    // ونطبّق نفس قواعد السيرفر محليًا قبل أي تغيير متفائل.
    final m = movements.where((x) => x.id == stale.id).firstOrNull;
    if (m == null) return 'الحركة دي مش موجودة — حدّث السجل الأول';
    if (m.isSyncRejected) {
      return 'الحركة دي اترفضت في المزامنة وأثرها مش محسوب أصلًا';
    }
    if (isReversed(m)) return 'الحركة دي ملغاة أصلًا';
    if (m.type == MovementType.reversal) {
      return 'حركة العكس نفسها ما ينفعش تتلغي';
    }
    if (m.orderId != null) {
      return 'حركة الطلب بتتلغي من إلغاء الطلب نفسه';
    }
    if (m.pendingSync) return 'استنى الحركة تتزامن الأول وبعدين الغيها';
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    final ownRep = m.repId == me?.userId;
    if (!isSupplier && !(ownRep && m.type != MovementType.adjustment)) {
      return 'إلغاء الحركة دي للمدير أو صاحبها بس';
    }
    final dayClosed = closings.any((c) =>
        c.repId == m.repId &&
        sameDay(c.date, m.createdAt) &&
        c.status != ClosingStatus.returned);
    if (dayClosed) {
      return 'اليوم ده اتقفل خلاص — لازم المدير يرجّع التقفيل الأول';
    }
    final reversalQty = -m.type.balanceSign * m.quantity;
    if (m.productId.isNotEmpty &&
        reversalQty < 0 &&
        balance(m.repId, m.productId) + reversalQty < 0) {
      return 'الإلغاء هيخلي رصيد العربية بالسالب';
    }
    if (demoMode) {
      movements = [
        Movement(
            id: newId(),
            repId: m.repId,
            productId: m.productId,
            type: MovementType.reversal,
            quantity: reversalQty,
            unitPricePiasters: m.unitPricePiasters,
            note: note,
            reversesId: m.id,
            createdAt: DateTime.now()),
        ...movements,
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    final oldMovements = movements;
    return runOptimistic(
      key: 'movement-reverse-${m.id}',
      label: 'إلغاء الحركة',
      apply: () => movements = [
        Movement(
            id: 'pending-${newId()}',
            repId: m.repId,
            productId: m.productId,
            type: MovementType.reversal,
            quantity: reversalQty,
            unitPricePiasters: m.unitPricePiasters,
            note: note,
            reversesId: m.id,
            createdAt: DateTime.now(),
            pendingSync: true),
        ...movements,
      ],
      rollback: () => movements = oldMovements,
      confirm: () async {
        try {
          await _sb!.rpc('reverse_movement', params: {
            'p_movement_id': m.id,
            'p_note': note,
            'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نلغي الحركة';
        }
      },
    );
  }

  /// دمج فواتير السيرفر مع المحلي المعلّق: إنشاء لسه في الطابور
  /// يفضل ظاهر، وتسوية لسه في الطابور تفضل مسوّاة محليًا — عملية
  /// التسوية ليها opId جديد غير opId إنشاء الفاتورة، فمن غير كده
  /// أي تحديث قبل المزامنة كان بيرجّع الفاتورة غير مسوّاة،
  /// وكاشها يطلع من التقفيل، والمندوب يقدر يسوّيها تاني.
  /// دمج إقفالات السيرفر مع المحلي المعلّق: إقفال لسه في الطابور
  /// يفضل ظاهر وقافل اليوم لحد ما يتزامن أو يترفض.
  List<DayClosing> mergeServerClosings(List<DayClosing> nextClosings) {
    final pendingIds = sync.pending.map((o) => o.clientOpId).toSet();
    final keptLocal = closings
        .where((c) =>
            ((c.clientOpId != null && pendingIds.contains(c.clientOpId)) ||
                // إقفالات اتعملت قبل الإصلاح: id نفسه هو opId.
                pendingIds.contains(c.id)) &&
            !nextClosings.any(
                (n) => c.clientOpId != null && n.clientOpId == c.clientOpId))
        .toList();
    // إعادة إرسال إقفال مرجّع لسه معلّقة: السيرفر لسه شايف
    // المرجّع لنفس المندوب واليوم، فصفّه ما يظهرش جنب إعادة
    // الإرسال كإقفال تاني لليوم — المحلي المعلّق هو الأحدث.
    return [
      ...keptLocal,
      ...nextClosings.where((n) => !keptLocal.any((c) =>
          c.id == n.id || (c.repId == n.repId && sameDay(c.date, n.date)))),
    ];
  }

  /// دمج حركات السيرفر مع المحلي المعلّق: حركة لسه في الطابور
  /// تفضل ظاهرة لحد ما تتزامن، ولو صف السيرفر وصل قبل ما
  /// العملية تطلع من الطابور المحلي ما يظهرش جنبه مرة تانية.
  List<Movement> mergeServerMovements(List<Movement> nextMovements) {
    final pendingIds = sync.pending.map((o) => o.clientOpId).toSet();
    // السيرفر بيخزّن حركة التحصيل المستقل بـ client_op_id
    // مبدوء بـ «collect:» (collect_customer_debt) بينما المحلي
    // والعملية بالمعرّف الخام: من غير تطبيع البادئة صف السيرفر
    // ما يطابقش المحلي، والتحصيل يظهر ويتحسب مرتين في كاش
    // التقفيل لحد ما العملية تطلع من الطابور.
    String? bareOpId(String? opId) => opId == null
        ? null
        : opId.startsWith('collect:')
            ? opId.substring('collect:'.length)
            : opId;
    final serverOps =
        nextMovements.map((n) => bareOpId(n.clientOpId)).toSet();
    return [
      ...movements.where((m) =>
          m.pendingSync &&
          m.clientOpId != null &&
          pendingIds.contains(m.clientOpId) &&
          !serverOps.contains(bareOpId(m.clientOpId))),
      ...nextMovements,
    ];
  }

  List<Invoice> mergeServerInvoices(List<Invoice> nextInvoices) {
    final pendingIds = sync.pending.map((o) => o.clientOpId).toSet();
    final pendingSettleIds = sync.pending
        .where((o) => o.type == SyncOpTypes.invoiceSettle)
        .map((o) => o.payload['invoice_id']?.toString())
        .whereType<String>()
        .toSet();
    final localById = {for (final i in invoices) i.id: i};
    return [
      ...invoices.where((i) =>
          i.pendingSync &&
          i.clientOpId != null &&
          pendingIds.contains(i.clientOpId) &&
          !nextInvoices.any((n) => n.clientOpId == i.clientOpId)),
      ...nextInvoices.map((n) =>
          pendingSettleIds.contains(n.id) ? (localById[n.id] ?? n) : n),
    ];
  }

  List<Invoice> invoicesForDay(String repId, DateTime day) => invoices
      .where((i) =>
          i.repId == repId &&
          sameDay(i.date, day) &&
          i.status != InvoiceStatus.cancelled)
      .toList();

  /// فاتورة محل لليوم — المدير بس يعملها ويختار المندوب المسندة
  /// له (هو اللي بيحصّل ويسجّل التسوية). الصورة طابور منفصل،
  /// والعملية طابور مزامنة.
  Future<String?> submitInvoice({
    required String repId,
    required DateTime date,
    required String shopName,
    String? customerId,
    List<Map<String, dynamic>> manualItems = const [],
    String? invoiceNumber,
    required int totalPiasters,
    int paidPiasters = 0,
    String? note,
    Uint8List? imageBytes,
  }) async {
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (!isManager) {
      return 'فاتورة المحل المدير بس هو اللي يعملها ويختار المندوب';
    }
    if (shopName.trim().isEmpty) return 'اكتب اسم المحل';
    if (totalPiasters < 0 || paidPiasters < 0) {
      return 'المبالغ ما ينفعش تكون سالبة';
    }
    if (paidPiasters > totalPiasters) return 'المدفوع أكبر من إجمالي الفاتورة';
    if (customerId == null) return 'اختار العميل/المحل';
    if (totalPiasters <= 0) return 'اكتب قيمة فاتورة المحل';
    if (manualItems.isEmpty &&
        imageBytes == null &&
        (note == null || note.trim().isEmpty)) {
      return 'اكتب بنود الفاتورة أو صوّرها وحط قيمتها';
    }
    // الحالة الحالية من القوائم، مش نسخة الشاشة: عميل اتمسح/اتوقف/
    // اتغيّر إسناده أو مندوب اتوقف بعد فتح الشاشة كان بيتعمل له
    // فاتورة محلية تظهر وتتسوى، وبعدين السيرفر يرفضها في المزامنة
    // (submit_shop_invoice) فيضيع أثرها والدين اللي اتبنى عليها.
    // وتاريخ بكرة (منتقي التاريخ بيسمح بيه) وبنود مجموعها غير
    // الإجمالي كانوا بيترفضوا في المزامنة بنفس الطريقة.
    final rep = members.where((m) => m.userId == repId).firstOrNull;
    if (rep == null || rep.role != Role.rep || !rep.active) {
      return 'المندوب المختار مش مندوب نشط في النشاط';
    }
    final customer = customers.where((cu) => cu.id == customerId).firstOrNull;
    if (customer == null) {
      return 'العميل مش موجود دلوقتي، حدّث الصفحة وحاول تاني';
    }
    if (!customer.active) return 'العميل موقوف، ما ينفعش فاتورة محل جديدة';
    final today = cairoNow();
    final dayOnly = DateTime(date.year, date.month, date.day);
    if (dayOnly.isAfter(DateTime(today.year, today.month, today.day)) ||
        dayOnly.isBefore(DateTime(2020))) {
      return 'تاريخ فاتورة المحل غير صحيح';
    }
    if (manualItems.length > 100) return 'بنود فاتورة المحل كتير زيادة';
    var itemsTotal = 0;
    for (final item in manualItems) {
      final description = (item['description'] as String? ?? '').trim();
      final quantity = (item['quantity'] as num?)?.toDouble();
      final unitPrice = (item['unit_price_piasters'] as num?)?.toInt();
      if (description.isEmpty ||
          quantity == null ||
          !quantity.isFinite ||
          quantity <= 0 ||
          quantity > 1000000 ||
          unitPrice == null ||
          unitPrice < 0) {
        return 'كل بند محتاج وصف وكمية وسعر صح';
      }
      final lineTotal = (quantity * unitPrice).round();
      final statedLineTotal = (item['line_total_piasters'] as num?)?.toInt();
      if (statedLineTotal != null && statedLineTotal != lineTotal) {
        return 'مجموع البنود لازم يساوي قيمة فاتورة المحل';
      }
      itemsTotal += lineTotal;
    }
    if (manualItems.isNotEmpty && itemsTotal != totalPiasters) {
      return 'مجموع البنود لازم يساوي قيمة فاتورة المحل';
    }
    if (closings.any((c) =>
        c.repId == repId &&
        sameDay(c.date, date) &&
        c.status == ClosingStatus.approved)) {
      return 'اليوم ده تقفيله معتمد — ما ينفعش تضيف فاتورة محل عليه';
    }
    final opId = SyncService.newClientOpId();
    final inv = Invoice(
      id: opId,
      repId: repId,
      shopName: customer.name,
      customerId: customerId,
      manualItems: manualItems,
      settlementStatus: 'unsettled',
      date: date,
      invoiceNumber: invoiceNumber,
      note: note,
      clientOpId: opId,
      totalPiasters: totalPiasters,
      paidPiasters: 0,
      pendingSync: !demoMode,
      imageBytes: imageBytes,
    );
    invoices = [inv, ...invoices];
    if (demoMode) {
      await _saveDemo();
      notifyListeners();
      return null;
    }
    String? imagePath;
    if (imageBytes != null && business != null) {
      imagePath = '${business!.id}/$repId/${inv.id}.jpg';
      notifyListeners(); // Optimistic
      sync.enqueueImageNow(
        kind: 'invoice',
        storagePath: imagePath,
        bytes: imageBytes,
        linkedOpId: opId,
      );
    }
    notifyListeners(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.invoice,
      clientOpId: opId,
      payload: {
        'business_id': business?.id,
        'rep_id': repId,
        'invoice_date': date.toIso8601String().substring(0, 10),
        'shop_name': inv.shopName,
        'customer_id': customerId,
        'manual_items': manualItems,
        'invoice_number': invoiceNumber,
        'total_piasters': totalPiasters,
        'paid_piasters': 0,
        'note': note,
        'image_path': imagePath,
      },
    );
    _cacheSnapshot();
    notifyListeners();
    return null;
  }

  /// تسوية فاتورة محل مرة واحدة: كاش/تحويل/آجل/جزئي.
  /// لا تخصم من عهدة العربية؛ الباقي يزيد دين العميل محليًا فورًا.
  Future<String?> settleInvoice(
      Invoice invoice, int paidPiasters, String paidMethod) async {
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تسوية
    // تانية بنفس النسخة القديمة كانت بتزوّد دين العميل تاني
    // وبتبعت عملية مزامنة مكررة، وفاتورة اتلغت بعد فتح الشاشة
    // كانت بتتسوى رغم إلغائها.
    final inv = invoices.where((i) => i.id == invoice.id).firstOrNull;
    if (inv == null) {
      return 'فاتورة المحل دي مش موجودة خلاص — حدّث الصفحة وحاول تاني';
    }
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (!inv.isUnsettled) return 'فاتورة المحل اتسوت قبل كده';
    if (inv.status == InvoiceStatus.cancelled ||
        inv.status == InvoiceStatus.rejected) {
      return 'فاتورة المحل دي لا يمكن تسويتها';
    }
    if (paidPiasters < 0 || paidPiasters > inv.totalPiasters) {
      return 'المدفوع لازم يكون بين صفر وقيمة الفاتورة';
    }
    if (paidPiasters > 0 && paidMethod != 'cash' && paidMethod != 'transfer') {
      return 'اختار كاش أو تحويل';
    }
    if (!isManager && inv.repId != me?.userId) {
      return 'تحصيل فاتورة المحل للمندوب المسندة له أو المدير بس';
    }
    // السيرفر بيرفض تسوية في يوم تقفيله معتمد
    // (closing_already_approved): من غير الحارس ده التسوية
    // بتتطبق محليًا وتزوّد دين العميل، وبعدين ترجع عند رفض
    // المزامنة بعد ما المندوب حصّل فعلًا. الحارس على يوم
    // التحصيل (النهارده) مش يوم الفاتورة: فاتورة قديمة يومها
    // اتقفل واتعتمد تتحصّل النهارده وتدخل تقفيل النهارده.
    // التقفيل المقدّم بس أو المعتمد ومستني إعادة اعتماد
    // التسوية عليه مسموحة.
    if (closings.any((cl) =>
        cl.repId == inv.repId &&
        sameDay(cl.date, cairoNow()) &&
        cl.status == ClosingStatus.approved &&
        !cl.needsReapproval)) {
      return 'تقفيل النهارده معتمد خلاص — التسوية محتاجة المدير يعيد اعتماد تقفيل النهارده الأول';
    }
    final debt = inv.totalPiasters - paidPiasters;
    invoices = invoices
        .map((i) => i.id == inv.id
            ? i.copyWith(
                paidPiasters: paidPiasters,
                paidMethod: paidPiasters > 0 ? paidMethod : null,
                settlementStatus: 'settled',
                settledAt: DateTime.now(),
                pendingSync: !demoMode)
            : i)
        .toList();
    if (debt > 0 && inv.customerId != null) {
      customers = customers
          .map((cu) => cu.id == inv.customerId
              ? cu.copyWith(currentDebtPiasters: cu.currentDebtPiasters + debt)
              : cu)
          .toList();
    }
    notifyListeners();
    if (demoMode) {
      await _saveDemo();
      return null;
    }
    final opId = SyncService.newClientOpId();
    sync.enqueueNow(
      type: SyncOpTypes.invoiceSettle,
      clientOpId: opId,
      payload: {
        'invoice_id': inv.id,
        'invoice_client_op_id': inv.clientOpId,
        // محلي بس (البوابة ما تبعتوش): عشان دين العميل المحلي
        // يفضل محفوظ في الدمج لحد ما التسوية تتزامن.
        'customer_id': inv.customerId,
        'paid_piasters': paidPiasters,
        'paid_method': paidMethod,
        'client_created_at': cairoNow().toUtc().toIso8601String(),
      },
    );
    _cacheSnapshot();
    notifyListeners();
    return null;
  }

  /// نقل فاتورة محل لسه ما اتحصّلتش لمندوب تاني — مدير بس.
  /// أونلاين بس زي إلغاء/مراجعة الفاتورة (runOptimistic + RPC
  /// مباشر وrollback لو السيرفر رفض)، مش طابور مزامنة: النقل
  /// لازم يوصل للمندوب الجديد فورًا بإشعاره، ولو اتأجل في طابور
  /// المندوب القديم ممكن يحصّلها وهو مش صاحبها خلاص.
  Future<String?> reassignInvoice(Invoice invoice, String newRepId) async {
    final inv = invoices.where((i) => i.id == invoice.id).firstOrNull;
    if (inv == null) {
      return 'فاتورة المحل دي مش موجودة خلاص — حدّث الصفحة وحاول تاني';
    }
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (!isManager) return 'تغيير مندوب فاتورة المحل للمدير بس';
    if (inv.isSettled) {
      return 'فاتورة المحل اتحصّلت خلاص ومينفعش يتغيّر مندوبها';
    }
    if (!inv.isUnsettled ||
        inv.status == InvoiceStatus.cancelled ||
        inv.status == InvoiceStatus.rejected) {
      return 'فاتورة المحل دي لا يمكن تغيير مندوبها';
    }
    final rep = members.where((m) => m.userId == newRepId).firstOrNull;
    if (rep == null || rep.role != Role.rep || !rep.active) {
      return 'المندوب المختار مش مندوب نشط في النشاط';
    }
    if (newRepId == inv.repId) return null;
    if (inv.pendingSync) {
      return 'الفاتورة لسه ما اتزامنتش — استنى المزامنة وبعدين غيّر المندوب';
    }
    if (demoMode) {
      invoices = invoices
          .map((i) => i.id == inv.id ? i.copyWith(repId: newRepId) : i)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (!online || _sb == null) {
      return 'تغيير المندوب محتاج نت — وصّل النت وحاول تاني';
    }
    final oldInvoices = invoices;
    return runOptimistic(
      key: 'invoice-reassign-${inv.id}',
      label: 'تغيير مندوب الفاتورة',
      apply: () => invoices = invoices
          .map((i) => i.id == inv.id ? i.copyWith(repId: newRepId) : i)
          .toList(),
      rollback: () => invoices = oldInvoices,
      confirm: () async {
        try {
          await _sb!.rpc('reassign_shop_invoice', params: {
            'p_invoice_id': inv.id,
            'p_new_rep_id': newRepId,
          });
          await _loadFromSupabase();
          return null;
        } on PostgrestException catch (e) {
          return e.message;
        } catch (_) {
          return 'ما قدرناش نغيّر المندوب — راجع الاتصال وحاول تاني';
        }
      },
    );
  }

  Future<String?> reviewInvoice(
      Invoice invoice, bool approve, String? note) async {
    if (!approve && (note == null || note.trim().isEmpty)) {
      return 'اكتب سبب الرفض';
    }
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: فاتورة
    // اتلغت أو اتعتمدت بعد فتح الشاشة كانت بتتقلب محليًا لعكس
    // حالتها لحد ما السيرفر يرفض ويرجعها.
    final inv = invoices.where((i) => i.id == invoice.id).firstOrNull;
    if (inv == null) {
      return 'فاتورة المحل دي مش موجودة خلاص — حدّث الصفحة وحاول تاني';
    }
    if (inv.status == InvoiceStatus.approved && approve) return null;
    if (inv.status == InvoiceStatus.rejected && !approve) return null;
    if (inv.status == InvoiceStatus.cancelled) {
      return 'فاتورة المحل دي ملغية ومينفعش تتراجع';
    }
    if (inv.status == InvoiceStatus.approved) {
      return 'فاتورة المحل معتمدة خلاص — إلغاؤها بسبب مسجل بس';
    }
    if (inv.status != InvoiceStatus.pending) {
      return 'فاتورة المحل دي مش مستنية مراجعة';
    }
    // فاتورة إنشاؤها لسه في طابور المزامنة مش موجودة على السيرفر:
    // المراجعة المباشرة بتترفض «مش موجودة» وبعدين الإنشاء يتزامن
    // فترجع مستنية مراجعة رغم إن المدير راجعها. تستنى المزامنة.
    // ونفس الكلام لو الإنشاء اتزامن وخرج من الطابور بس التحديث
    // اللي بيبدّل المعرّف المحلي بمعرّف السيرفر لسه ما وصلش
    // (id لسه هو clientOpId): المراجعة بالمعرّف المحلي بتترفض
    // «مش موجودة» رغم إن الفاتورة موجودة على السيرفر.
    if (!demoMode &&
        inv.pendingSync &&
        inv.clientOpId != null &&
        inv.id == inv.clientOpId) {
      return 'الفاتورة لسه ما اتزامنتش — استنى المزامنة وبعدين راجعها';
    }
    if (demoMode) {
      invoices = invoices
          .map((i) => i.id == inv.id
              ? i.copyWith(
                  status:
                      approve ? InvoiceStatus.approved : InvoiceStatus.rejected,
                  reviewNote: note)
              : i)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    final oldInvoices = invoices;
    return runOptimistic(
      key: 'invoice-review-${inv.id}',
      label: approve ? 'اعتماد الفاتورة' : 'رفض الفاتورة',
      apply: () => invoices = invoices
          .map((i) => i.id == inv.id
              ? i.copyWith(
                  status:
                      approve ? InvoiceStatus.approved : InvoiceStatus.rejected,
                  reviewNote: note)
              : i)
          .toList(),
      rollback: () => invoices = oldInvoices,
      confirm: () async {
        try {
          await _sb!.rpc('review_invoice', params: {
            'p_invoice_id': inv.id,
            'p_approve': approve,
            'p_note': note
          });
          await _loadFromSupabase();
          return null;
        } catch (e) {
          return '$e';
        }
      },
    );
  }

  Future<String?> cancelInvoice(Invoice invoice, String? reason) async {
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: فاتورة
    // اتسوت بعد فتح الشاشة كانت بتتلغي محليًا وتختفي من اليوم
    // رغم إن دينها اتسجل، والسيرفر أصلًا بيرفض إلغاء المسوّاة.
    final inv = invoices.where((i) => i.id == invoice.id).firstOrNull;
    if (inv == null) {
      return 'فاتورة المحل دي مش موجودة خلاص — حدّث الصفحة وحاول تاني';
    }
    if (inv.status == InvoiceStatus.cancelled) return null;
    if (!isManager) {
      return 'إلغاء فاتورة المحل للمدير بس — كلم المدير لو فيه غلط';
    }
    if (inv.isSettled) {
      return 'فاتورة المحل اتسوت خلاص ومينفعش تتلغي';
    }
    if (inv.status == InvoiceStatus.approved &&
        (reason == null || reason.trim().isEmpty)) {
      return 'اكتب سبب إلغاء الفاتورة المعتمدة';
    }
    if (demoMode) {
      invoices = invoices
          .map((i) => i.id == inv.id
              ? i.copyWith(status: InvoiceStatus.cancelled, reviewNote: reason)
              : i)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    // فاتورة إنشاؤها لسه في طابور المزامنة مش موجودة على السيرفر:
    // الإلغاء المباشر بيترفض «مش موجودة»، وبعدين عملية الإنشاء
    // تتزامن فترجع الفاتورة حيّة للمندوب رغم إن المدير لغاها.
    // نشيل عملية الإنشاء من الطابور فما توصلش السيرفر أصلًا.
    if (inv.pendingSync &&
        inv.clientOpId != null &&
        inv.id == inv.clientOpId) {
      // الإنشاء اتزامن وخرج من الطابور بس المعرّف المحلي لسه ما
      // اتبدلش بمعرّف السيرفر: الإلغاء المباشر بيترفض «مش موجودة»
      // والفاتورة تفضل حيّة للمندوب رغم إن المدير حاول يلغيها.
      if (!sync.isPending(inv.clientOpId!)) {
        return 'الفاتورة لسه ما اتزامنتش — استنى لحظة وحدّث الصفحة وبعدين الغيها';
      }
      if (!sync.removePendingNow(inv.clientOpId!)) {
        return 'الفاتورة بتتبعت دلوقتي — استنى لحظة وحاول تاني';
      }
      invoices = invoices
          .map((i) => i.id == inv.id
              ? i.copyWith(
                  status: InvoiceStatus.cancelled,
                  reviewNote: reason,
                  pendingSync: false)
              : i)
          .toList();
      _cacheSnapshot();
      notifyListeners();
      return null;
    }
    final oldInvoices = invoices;
    return runOptimistic(
      key: 'invoice-cancel-${inv.id}',
      label: 'إلغاء الفاتورة',
      apply: () => invoices = invoices
          .map((i) => i.id == inv.id
              ? i.copyWith(status: InvoiceStatus.cancelled, reviewNote: reason)
              : i)
          .toList(),
      rollback: () => invoices = oldInvoices,
      confirm: () async {
        try {
          await _sb!.rpc('cancel_invoice',
              params: {'p_invoice_id': inv.id, 'p_reason': reason});
          await _loadFromSupabase();
          return null;
        } catch (e) {
          return '$e';
        }
      },
    );
  }

  Future<String?> invoiceImageUrl(Invoice inv) async {
    if (demoMode || inv.imagePath == null) return null;
    try {
      return await _sb!.storage
          .from('invoices')
          .createSignedUrl(inv.imagePath!, 3600);
    } catch (_) {
      return null;
    }
  }

  Future<String?> expenseImageUrl(Expense expense) async {
    if (demoMode || expense.imagePath == null) return null;
    try {
      return await _sb!.storage
          .from('invoices')
          .createSignedUrl(expense.imagePath!, 3600);
    } catch (_) {
      return null;
    }
  }

  /// إرسال تقفيل اليوم (سيرفر يحسب) — يقفل يوم المندوب فورًا
  /// لحد ما المدير يرجّعه. عبر الطابور دون اتصال.
  Future<String?> submitClosing(String? note) async {
    final repId = me?.userId;
    if (repId == null) return 'سجّل دخول الأول';
    if (!beginAction('closing-submit-$repId', 'إرسال تقفيل اليوم')) {
      return 'جارٍ التأكيد… استنى لحظة';
    }
    try {
      return await _submitClosingInner(note);
    } finally {
      endAction('closing-submit-$repId');
    }
  }

  Future<String?> _submitClosingInner(String? note) async {
    final repId = me!.userId;
    if (isSuspended) return 'الحساب موقوف — العمليات مرفوضة';
    if (closingSubmittedToday(repId)) {
      return 'التقفيل اتبعت أصلًا واليوم مقفول لحد مراجعة المدير';
    }
    final today = cairoNow();
    final totals = dayTotals(repId, today);
    final opId = SyncService.newClientOpId();
    closings = [
      DayClosing(
          id: opId,
          repId: repId,
          date: today,
          status: ClosingStatus.submitted,
          totals: totals,
          note: note,
          // من غيره الإقفال المحلي بيضيع عند أول تحديث قبل المزامنة،
          // ورفض السيرفر ما بيفكش قفل اليوم عن المندوب.
          clientOpId: opId),
      ...closings.where((c) => !(c.repId == repId && sameDay(c.date, today))),
    ];
    if (demoMode) {
      await _saveDemo();
      notifyListeners();
      return null;
    }
    notifyListeners(); // Optimistic: المحلي ظهر قبل كتابة الطابور
    sync.enqueueNow(
      type: SyncOpTypes.closing,
      clientOpId: opId,
      payload: {
        'business_id': business!.id,
        'closing_date': today.toIso8601String().substring(0, 10),
        'note': note,
      },
    );
    _cacheSnapshot();
    notifyListeners();
    return null;
  }

  Future<String?> reviewClosing(
      DayClosing c, bool approve, String? note) async {
    if (!approve && (note == null || note.trim().isEmpty)) {
      return 'اكتب سبب إرجاع التقفيل عشان المندوب يعرف يصلح إيه';
    }
    // الحالة الحالية من القائمة، مش نسخة قديمة مع الشاشة: تقفيل
    // اتعتمد بعد فتح الشاشة كان بيترجّع محليًا ويفتح اليوم للمندوب
    // لحد ما السيرفر يرفض، والمرجّع كان بيُعتمد من غير إعادة إرسال.
    final current = closings.where((x) => x.id == c.id).firstOrNull;
    if (current == null) {
      return 'التقفيل ده مش موجود خلاص — حدّث الصفحة وحاول تاني';
    }
    if (current.status == ClosingStatus.approved && approve) return null;
    if (current.status == ClosingStatus.returned && !approve) return null;
    if (current.status == ClosingStatus.approved) {
      return 'التقفيل معتمد خلاص ومينفعش يترجّع';
    }
    if (current.status != ClosingStatus.submitted) {
      return 'التقفيل مرجّع للمندوب — لازم يعيد الإرسال الأول قبل الاعتماد';
    }
    c = current;
    if (demoMode) {
      closings = closings
          .map((x) => x.id == c.id
              ? DayClosing(
                  id: x.id,
                  repId: x.repId,
                  date: x.date,
                  status:
                      approve ? ClosingStatus.approved : ClosingStatus.returned,
                  totals: x.totals,
                  note: x.note,
                  reviewNote: note)
              : x)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    if (!isManagerOnly) return 'اعتماد/إرجاع التقفيل لمدير النشاط بس';
    final oldClosings = closings;
    return runOptimistic(
      key: 'closing-review-${c.id}',
      label: approve ? 'اعتماد التقفيل' : 'إرجاع التقفيل',
      apply: () => closings = closings
          .map((x) => x.id == c.id
              ? DayClosing(
                  id: x.id,
                  repId: x.repId,
                  date: x.date,
                  status:
                      approve ? ClosingStatus.approved : ClosingStatus.returned,
                  totals: x.totals,
                  note: x.note,
                  reviewNote: note)
              : x)
          .toList(),
      rollback: () => closings = oldClosings,
      confirm: () async {
        try {
          await _sb!.rpc('manager_approve_closing', params: {
            'p_closing_id': c.id,
            'p_approve': approve,
            'p_note': note,
            'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await _loadFromSupabase();
          return null;
        } catch (_) {
          return 'ما قدرناش نراجع الإقفال';
        }
      },
    );
  }
}
