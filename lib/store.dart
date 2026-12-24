import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'models.dart';
import 'update_installer.dart';
import 'updates.dart';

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
  bool loading = true;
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

  SupabaseClient? _sb;
  RealtimeChannel? _channel;
  Timer? _reloadTimer;

  bool get isSupplier => me?.role == Role.supplier;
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
  double balance(String repId, String productId) {
    var total = 0.0;
    for (final l in loads) {
      if (l.repId != repId || l.status != LoadStatus.confirmed) continue;
      for (final i in l.items) {
        if (i.productId == productId) total += i.quantity;
      }
    }
    for (final m in movements) {
      if (m.repId != repId || m.productId != productId) continue;
      total += _movementEffect(m);
    }
    return total;
  }

  double _movementEffect(Movement m) {
    if (m.type == MovementType.reversal) {
      // كمية الحركة العكسية هي دلتا المخزون الموقّعة (نفس اتفاق السيرفر)
      return m.quantity;
    }
    return m.type.balanceSign * m.quantity;
  }

  /// رصيد العربية في نهاية يوم معين (للسجل اليومي).
  double balanceAt(String repId, String productId, DateTime dayEnd) {
    var total = 0.0;
    for (final l in loads) {
      if (l.repId != repId || l.status != LoadStatus.confirmed) continue;
      if (l.confirmedAt != null && l.confirmedAt!.isAfter(dayEnd)) continue;
      for (final i in l.items) {
        if (i.productId == productId) total += i.quantity;
      }
    }
    for (final m in movements) {
      if (m.repId != repId || m.productId != productId) continue;
      if (m.createdAt.isAfter(dayEnd)) continue;
      total += _movementEffect(m);
    }
    return total;
  }

  bool isReversed(Movement m) => movements
      .any((x) => x.type == MovementType.reversal && x.reversesId == m.id);

  Map<Product, double> balancesFor(String repId) {
    final out = <Product, double>{};
    for (final p in activeProducts) {
      final b = balance(repId, p.id);
      if (b != 0) out[p] = b;
    }
    return out;
  }

  List<LoadOrder> pendingLoadsFor(String repId) => loads
      .where((l) => l.repId == repId && l.status == LoadStatus.pending)
      .toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  Map<String, double> dayTotals(String repId, DateTime day) {
    double loaded = 0, sold = 0, custRet = 0, supRet = 0, damaged = 0;
    double cash = 0, credit = 0, collected = 0;
    for (final l in loads) {
      if (l.repId == repId &&
          l.status == LoadStatus.confirmed &&
          l.confirmedAt != null &&
          sameDay(l.confirmedAt!, day)) {
        loaded += l.totalQty;
      }
    }
    for (final m in movements) {
      if (m.repId != repId || !sameDay(m.createdAt, day)) continue;
      switch (m.type) {
        case MovementType.sale:
          sold += m.quantity;
          if (m.paymentType == 'credit') {
            credit += m.total;
          } else {
            cash += m.total;
          }
        case MovementType.customerReturn:
          custRet += m.quantity;
        case MovementType.supplierReturn:
          supRet += m.quantity;
        case MovementType.damaged:
          damaged += m.quantity;
        case MovementType.collection:
          collected += m.total > 0 ? m.total : m.quantity;
        default:
          break;
      }
    }
    final remaining = balancesFor(repId).values.fold(0.0, (s, v) => s + v);
    return {
      'loaded': loaded,
      'sold': sold,
      'customer_return': custRet,
      'supplier_return': supRet,
      'damaged': damaged,
      'remaining': remaining,
      'cash': cash,
      'credit': credit,
      'collected': collected,
    };
  }

  // ---------- تهيئة ----------
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final t = prefs.getString('ohda_theme');
    themeMode = t == 'dark'
        ? ThemeMode.dark
        : t == 'light'
            ? ThemeMode.light
            : ThemeMode.system;
    dismissedUpdateBuild = prefs.getInt('ohda_dismissed_update_build') ?? 0;
    try {
      final info = await PackageInfo.fromPlatform();
      currentAppVersion = AppVersion.parse(
        info.version,
        buildOverride: int.tryParse(info.buildNumber) ?? 0,
      );
    } catch (_) {
      // نسخة pubspec الافتراضية أعلاه تفضل موجودة لو قراءة الحزمة فشلت.
    }
    if (supabaseConfigured) {
      await Supabase.initialize(
          url: supabaseUrl, publishableKey: supabaseAnonKey);
      _sb = Supabase.instance.client;
      signedIn = _sb!.auth.currentSession != null;
      currentEmail = _sb!.auth.currentUser?.email;
      _authSub = _sb!.auth.onAuthStateChange.listen((state) async {
        signedIn = state.session != null;
        currentEmail = state.session?.user.email;
        if (signedIn) {
          await _loadFromSupabase();
        } else {
          isSuperAdmin = false;
          canCreateBusiness = false;
          business = null;
          me = null;
        }
        notifyListeners();
      });
      if (signedIn) await _loadFromSupabase();
    }
    loading = false;
    notifyListeners();
    // فحص التحديث الكامل والباتش عند فتح التطبيق، من غير ما نعطّل الدخول.
    unawaited(checkForUpdates());
    unawaited(checkPatch(autoDownload: true));
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _reloadTimer?.cancel();
    super.dispose();
  }

  Future<void> toggleTheme() async {
    themeMode = themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'ohda_theme', themeMode == ThemeMode.dark ? 'dark' : 'light');
    notifyListeners();
  }

  // ---------- التحديثات الداخلية ----------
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
              'النسخة دي مش مبنية بـShorebird release، فالباتشات هتشتغل من أول نسخة Shorebird رسمية.',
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
    if (demoMode) return 'الباتشات مش بتشتغل في الوضع التجريبي';
    if (!_patchUpdater.isAvailable) {
      return 'النسخة دي مش مبنية بـShorebird release، فمفيش باتش يتحمّل عليها';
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
        message: 'الباتش جاهز وهيشتغل بعد إعادة فتح التطبيق.',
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

  Future<void> _enterDemo(Role? role) async {
    demoMode = true;
    signedIn = true;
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
    products = const [
      Product(
          id: 'p1', name: 'مياه معدنية ٦٠٠ مل', unit: 'كرتونة', salePrice: 95),
      Product(
          id: 'p2', name: 'عصير برتقال ١ لتر', unit: 'كرتونة', salePrice: 240),
      Product(id: 'p3', name: 'شيبس ملح', unit: 'كرتونة', salePrice: 180),
      Product(id: 'p4', name: 'بسكويت شوكولاتة', unit: 'علبة', salePrice: 65),
      Product(
          id: 'p5', name: 'مشروب غازي كانز', unit: 'كرتونة', salePrice: 210),
    ];
    final now = DateTime.now();
    loads = [
      LoadOrder(
        id: 'l1',
        repId: 'demo-rep',
        status: LoadStatus.confirmed,
        items: const [
          LoadItem(productId: 'p1', quantity: 40),
          LoadItem(productId: 'p2', quantity: 25),
          LoadItem(productId: 'p3', quantity: 30),
          LoadItem(productId: 'p4', quantity: 20),
        ],
        createdAt: now.subtract(const Duration(hours: 5)),
        confirmedAt: now.subtract(const Duration(hours: 5)),
      ),
      LoadOrder(
        id: 'l2',
        repId: 'demo-rep',
        status: LoadStatus.pending,
        items: const [
          LoadItem(productId: 'p5', quantity: 15),
          LoadItem(productId: 'p1', quantity: 10)
        ],
        note: 'تحميل إضافي لخط وسط البلد',
        createdAt: now.subtract(const Duration(minutes: 20)),
      ),
      LoadOrder(
        id: 'l3',
        repId: 'demo-rep2',
        status: LoadStatus.confirmed,
        items: const [
          LoadItem(productId: 'p2', quantity: 18),
          LoadItem(productId: 'p5', quantity: 22)
        ],
        createdAt: now.subtract(const Duration(hours: 4)),
        confirmedAt: now.subtract(const Duration(hours: 4)),
      ),
    ];
    movements = [
      Movement(
          id: 'm1',
          repId: 'demo-rep',
          productId: 'p1',
          type: MovementType.sale,
          quantity: 12,
          unitPrice: 95,
          paymentType: 'cash',
          customerName: 'سوبر ماركت السلام',
          createdAt: now.subtract(const Duration(hours: 3))),
      Movement(
          id: 'm2',
          repId: 'demo-rep',
          productId: 'p2',
          type: MovementType.sale,
          quantity: 8,
          unitPrice: 240,
          paymentType: 'credit',
          customerName: 'كشك الحاج علي',
          createdAt: now.subtract(const Duration(hours: 2))),
      Movement(
          id: 'm3',
          repId: 'demo-rep',
          productId: 'p3',
          type: MovementType.sale,
          quantity: 10,
          unitPrice: 180,
          paymentType: 'cash',
          customerName: 'محل النور',
          createdAt: now.subtract(const Duration(hours: 1))),
      Movement(
          id: 'm4',
          repId: 'demo-rep2',
          productId: 'p5',
          type: MovementType.sale,
          quantity: 9,
          unitPrice: 210,
          paymentType: 'cash',
          customerName: 'سوبر ماركت الأمل',
          createdAt: now.subtract(const Duration(hours: 2))),
    ];
    closings = [];
    invoices = [
      Invoice(
        id: 'inv1',
        repId: 'demo-rep',
        shopName: 'سوبر ماركت السلام',
        date: now,
        invoiceNumber: '1042',
        totalAmount: 1140,
        paidAmount: 1140,
        status: InvoiceStatus.approved,
        note: 'فاتورة بيع نقدي',
      ),
      Invoice(
        id: 'inv2',
        repId: 'demo-rep',
        shopName: 'كشك الحاج علي',
        date: now,
        invoiceNumber: '1043',
        totalAmount: 1920,
        paidAmount: 500,
        note: 'باقي آجل على المحل',
      ),
    ];
  }

  void _restoreDemo(Map<String, dynamic> j) {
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
    try {
      await _sb!.auth
          .signInWithPassword(email: email.trim(), password: password);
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
    try {
      final res = await _sb!.auth.signUp(
        email: email.trim(),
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
    if (email.trim().isEmpty) return 'اكتب الإيميل الأول';
    try {
      await _sb!.auth.resetPasswordForEmail(
        email.trim(),
        redirectTo: kIsWeb ? null : oauthRedirect,
      );
      return null;
    } catch (e) {
      return _authError(e);
    }
  }

  Future<void> signOut() async {
    if (!demoMode) await _sb?.auth.signOut();
    _channel?.unsubscribe();
    demoMode = false;
    signedIn = false;
    isSuperAdmin = false;
    canCreateBusiness = false;
    currentEmail = null;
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
    notifyListeners();
  }

  Future<void> _loadFromSupabase() async {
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
      business =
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
      members = (results[1] as List)
          .map((e) => Member.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      me = members.firstWhere((m) => m.userId == uid);
      products = (results[2] as List)
          .map((e) => Product.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      loads = (results[3] as List)
          .map((e) => LoadOrder.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      movements = (results[4] as List)
          .map((e) => Movement.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      closings = (results[5] as List)
          .map((e) => DayClosing.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      invoices = (results[6] as List)
          .map((e) => Invoice.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      online = true;
      error = null;
      _subscribeRealtime(bizId);
      await _flushQueue();
      await _flushInvoiceQueue();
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
    try {
      await _sb!.rpc(fn, params: params);
      await _loadFromSupabase();
      return null;
    } catch (e) {
      return 'العملية اترفضت: $e';
    }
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
  Future<String?> adminAddManager(String email, String? businessId) =>
      _adminRpc('admin_add_manager',
          {'p_email': email.trim(), 'p_business_id': businessId});
  Future<String?> adminCancelManagerGrant(String id) =>
      _adminRpc('admin_cancel_manager_grant', {'p_grant_id': id});
  Future<String?> adminAddSuperAdminEmail(String email) =>
      _adminRpc('admin_add_super_admin_email', {'p_email': email.trim()});
  Future<String?> managerAddRep(String email) => _adminRpc('manager_add_rep',
      {'p_business_id': business?.id, 'p_email': email.trim()});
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
    try {
      final payload = release.toSupabaseJson();
      if (release.id != null && release.id!.isNotEmpty) {
        await _sb!.from('app_releases').update(payload).eq('id', release.id!);
      } else {
        await _sb!.from('app_releases').upsert(
              payload,
              onConflict: 'version,build_number',
            );
      }
      await _loadAdminAppReleases();
      await checkForUpdates(manual: true);
      notifyListeners();
      return null;
    } catch (e) {
      return 'حفظ الإصدار اترفض: $e';
    }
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
    try {
      await _sb!.from('app_releases').delete().eq('id', release.id!);
      await _loadAdminAppReleases();
      await checkForUpdates(manual: true);
      notifyListeners();
      return null;
    } catch (e) {
      return 'حذف الإصدار اترفض: $e';
    }
  }

  void _subscribeRealtime(String bizId) {
    if (_channel != null) return;
    _channel = _sb!.channel('ohda-$bizId');
    for (final table in [
      'loads',
      'movements',
      'products',
      'day_closings',
      'business_members',
      'invoices'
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

  // طابور العمليات دون اتصال (بيع/مرتجع/تحصيل)
  Future<List<Map<String, dynamic>>> _queue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ohda_queue_v1');
    if (raw == null) return [];
    return (jsonDecode(raw) as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<void> _saveQueue(List<Map<String, dynamic>> q) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ohda_queue_v1', jsonEncode(q));
    pendingOps = q.length;
  }

  Future<void> _flushQueue() async {
    if (demoMode || _sb == null) return;
    final q = await _queue();
    pendingOps = q.length;
    if (q.isEmpty) return;
    final remaining = <Map<String, dynamic>>[];
    for (final op in q) {
      try {
        await _sb!.rpc('record_movement', params: op);
      } catch (_) {
        remaining.add(op);
      }
    }
    await _saveQueue(remaining);
    if (remaining.length < q.length) {
      // أعد التحميل مرة واحدة بعد نجاح المزامنة
      final bizId = business?.id;
      if (bizId != null) {
        final rows = await _sb!
            .from('movements')
            .select()
            .eq('business_id', bizId)
            .order('created_at', ascending: false)
            .limit(500);
        movements = (rows as List)
            .map((e) => Movement.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      }
    }
  }

  // ---------- عمليات ----------
  Future<String?> createBusiness(String name, String displayName) async {
    try {
      await _sb!.rpc('create_business',
          params: {'p_name': name, 'p_display_name': displayName});
      await _loadFromSupabase();
      return business == null
          ? 'اتعمل النشاط بس البيانات ما ظهرتش، اسحب للتحديث'
          : null;
    } catch (e) {
      return 'ما قدرناش نعمل النشاط: $e';
    }
  }

  Future<String?> joinBusiness(String code, String displayName) async {
    try {
      await _sb!.rpc('join_business', params: {
        'p_invite_code': code.trim().toUpperCase(),
        'p_display_name': displayName
      });
      await _loadFromSupabase();
      return business == null
          ? 'كود الدعوة مش مظبوط أو البيانات ما ظهرتش'
          : null;
    } catch (e) {
      return 'ما قدرناش نضمّك: تأكد من كود الدعوة';
    }
  }

  Future<String?> addProduct(String name, String unit, double? price) async {
    if (demoMode) {
      products = [
        ...products,
        Product(id: newId(), name: name, unit: unit, salePrice: price)
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      await _sb!.from('products').insert({
        'business_id': business!.id,
        'name': name,
        'unit': unit,
        'sale_price': price,
        'created_by': me!.userId,
      });
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نضيف المنتج';
    }
  }

  Future<String?> setProductActive(Product p, bool active) async {
    if (demoMode) {
      products = products
          .map((x) => x.id == p.id ? x.copyWith(active: active) : x)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      await _sb!.from('products').update({'active': active}).eq('id', p.id);
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نعدّل المنتج';
    }
  }

  Future<String?> createLoad(
      String repId, List<LoadItem> items, String? note) async {
    if (items.isEmpty) return 'اختار منتج واحد على الأقل';
    if (demoMode) {
      loads = [
        LoadOrder(
            id: newId(),
            repId: repId,
            status: LoadStatus.pending,
            items: items,
            note: note,
            createdAt: DateTime.now()),
        ...loads,
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      final row = await _sb!
          .from('loads')
          .insert({
            'business_id': business!.id,
            'rep_id': repId,
            'created_by': me!.userId,
            'note': note,
          })
          .select()
          .single();
      await _sb!.from('load_items').insert(items
          .map((i) => {
                'load_id': row['id'],
                'product_id': i.productId,
                'quantity': i.quantity
              })
          .toList());
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نعمل التحميل';
    }
  }

  Future<String?> confirmLoad(LoadOrder load) async {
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
    try {
      await _sb!.rpc('confirm_load', params: {'p_load_id': load.id});
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نأكد الاستلام، جرّب تاني';
    }
  }

  Future<String?> cancelLoad(LoadOrder load) async {
    if (demoMode) {
      loads = loads
          .map((l) =>
              l.id == load.id ? l.copyWith(status: LoadStatus.cancelled) : l)
          .toList();
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      await _sb!
          .from('loads')
          .update({'status': 'cancelled'}).eq('id', load.id);
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نلغي التحميل';
    }
  }

  /// تسجيل حركة. يرجّع رسالة خطأ أو null عند النجاح (أو الحفظ في الطابور).
  Future<String?> recordMovement({
    required String repId,
    required Product product,
    required MovementType type,
    required double quantity,
    String? paymentType,
    String? customerName,
    String? note,
    double? amount,
  }) async {
    if (quantity <= 0) return 'الكمية لازم تكون أكبر من صفر';
    final needsStock = type == MovementType.sale ||
        type == MovementType.supplierReturn ||
        type == MovementType.damaged;
    if (needsStock) {
      final available = balance(repId, product.id);
      if (quantity > available) {
        return 'المتاح في العربية ${fmtQty(available)} ${product.unit} بس، ما ينفعش تسجل ${fmtQty(quantity)}';
      }
    }
    final unitPrice = type == MovementType.collection
        ? (amount != null && quantity > 0 ? amount / quantity : amount)
        : product.salePrice;
    final movement = Movement(
      id: newId(),
      repId: repId,
      productId: product.id,
      type: type,
      quantity: quantity,
      unitPrice: unitPrice,
      paymentType: paymentType,
      customerName: customerName,
      note: note,
      clientOpId: newId(),
      createdAt: DateTime.now(),
    );
    if (demoMode) {
      movements = [movement, ...movements];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    final params = <String, dynamic>{
      'p_business_id': business!.id,
      'p_rep_id': repId,
      'p_product_id': product.id,
      'p_movement_type': type.db,
      'p_quantity': type == MovementType.collection ? 0 : quantity,
      'p_unit_price': type == MovementType.collection ? null : unitPrice,
      'p_total_amount': type == MovementType.collection ? amount : null,
      'p_payment_type': paymentType,
      'p_customer_name': customerName,
      'p_note': note,
      'p_client_op_id': movement.clientOpId,
    };
    try {
      await _sb!.rpc('record_movement', params: params);
      online = true;
      await _loadFromSupabase();
      return null;
    } on PostgrestException catch (e) {
      // رفض من السيرفر (رصيد/صلاحية) — لا يُحفظ في الطابور
      return e.message;
    } catch (_) {
      // دون اتصال: حفظ محلي + طابور مزامنة
      online = false;
      final queued = Movement(
        id: movement.id,
        repId: repId,
        productId: product.id,
        type: type,
        quantity: quantity,
        unitPrice: unitPrice,
        paymentType: paymentType,
        customerName: customerName,
        note: note,
        clientOpId: movement.clientOpId,
        createdAt: movement.createdAt,
        pendingSync: true,
      );
      movements = [queued, ...movements];
      final q = await _queue();
      q.add(params);
      await _saveQueue(q);
      notifyListeners();
      return null;
    }
  }

  Future<String?> reverseMovement(Movement m, String? note) async {
    if (isReversed(m)) return 'الحركة دي ملغاة أصلًا';
    if (demoMode) {
      movements = [
        Movement(
            id: newId(),
            repId: m.repId,
            productId: m.productId,
            type: MovementType.reversal,
            quantity: -m.type.balanceSign * m.quantity,
            unitPrice: m.unitPrice,
            note: note,
            reversesId: m.id,
            createdAt: DateTime.now()),
        ...movements,
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      await _sb!.rpc('reverse_movement',
          params: {'p_movement_id': m.id, 'p_note': note});
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نلغي الحركة';
    }
  }

  List<Invoice> invoicesForDay(String repId, DateTime day) => invoices
      .where((i) =>
          i.repId == repId &&
          sameDay(i.date, day) &&
          i.status != InvoiceStatus.cancelled)
      .toList();

  Future<String?> submitInvoice({
    required String repId,
    required DateTime date,
    required String shopName,
    String? invoiceNumber,
    required double totalAmount,
    required double paidAmount,
    String? note,
    Uint8List? imageBytes,
  }) async {
    if (shopName.trim().isEmpty) return 'اكتب اسم المحل';
    if (totalAmount < 0 || paidAmount < 0) return 'المبالغ ما ينفعش تكون سالبة';
    if (paidAmount > totalAmount) return 'المدفوع أكبر من إجمالي الفاتورة';
    final inv = Invoice(
      id: newId(),
      repId: repId,
      shopName: shopName.trim(),
      date: date,
      invoiceNumber: invoiceNumber,
      note: note,
      clientOpId: newId(),
      totalAmount: totalAmount,
      paidAmount: paidAmount,
      imageBytes: imageBytes,
    );
    if (demoMode) {
      invoices = [inv, ...invoices];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      String? imagePath;
      if (imageBytes != null) {
        imagePath = '${business!.id}/$repId/${inv.id}.jpg';
        await _sb!.storage.from('invoices').uploadBinary(
              imagePath,
              imageBytes,
              fileOptions:
                  const FileOptions(contentType: 'image/jpeg', upsert: false),
            );
      }
      await _sb!.rpc('submit_invoice', params: {
        'p_business_id': business!.id,
        'p_invoice_date': date.toIso8601String().substring(0, 10),
        'p_shop_name': inv.shopName,
        'p_invoice_number': invoiceNumber,
        'p_total_amount': totalAmount,
        'p_paid_amount': paidAmount,
        'p_note': note,
        'p_image_path': imagePath,
        'p_client_op_id': inv.clientOpId,
        'p_rep_id': repId,
      });
      online = true;
      await _loadFromSupabase();
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (_) {
      // دون اتصال: حفظ محلي مع الصورة ومزامنة لاحقة
      online = false;
      invoices = [inv.copyWith(pendingSync: true), ...invoices];
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('ohda_invoice_queue_v1');
      final q = raw == null
          ? <Map<String, dynamic>>[]
          : (jsonDecode(raw) as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
      q.add({
        ...inv.toJson(),
        'image_base64': imageBytes == null ? null : base64Encode(imageBytes)
      });
      await prefs.setString('ohda_invoice_queue_v1', jsonEncode(q));
      pendingOps += 1;
      notifyListeners();
      return null;
    }
  }

  Future<void> _flushInvoiceQueue() async {
    if (demoMode || _sb == null || business == null) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ohda_invoice_queue_v1');
    if (raw == null) return;
    final q = (jsonDecode(raw) as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    if (q.isEmpty) return;
    final remaining = <Map<String, dynamic>>[];
    for (final item in q) {
      try {
        final inv = Invoice.fromJson(item);
        String? imagePath;
        final b64 = item['image_base64'] as String?;
        if (b64 != null) {
          imagePath = '${business!.id}/${inv.repId}/${inv.id}.jpg';
          await _sb!.storage.from('invoices').uploadBinary(
                imagePath,
                base64Decode(b64),
                fileOptions:
                    const FileOptions(contentType: 'image/jpeg', upsert: false),
              );
        }
        await _sb!.rpc('submit_invoice', params: {
          'p_business_id': business!.id,
          'p_invoice_date': inv.date.toIso8601String().substring(0, 10),
          'p_shop_name': inv.shopName,
          'p_invoice_number': inv.invoiceNumber,
          'p_total_amount': inv.totalAmount,
          'p_paid_amount': inv.paidAmount,
          'p_note': inv.note,
          'p_image_path': imagePath,
          'p_client_op_id': inv.clientOpId,
          'p_rep_id': inv.repId,
        });
      } catch (_) {
        remaining.add(item);
      }
    }
    await prefs.setString('ohda_invoice_queue_v1', jsonEncode(remaining));
    if (remaining.length < q.length) {
      await _loadFromSupabase();
    }
  }

  Future<String?> reviewInvoice(Invoice inv, bool approve, String? note) async {
    if (!approve && (note == null || note.trim().isEmpty)) {
      return 'اكتب سبب الرفض';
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
    try {
      await _sb!.rpc('review_invoice', params: {
        'p_invoice_id': inv.id,
        'p_approve': approve,
        'p_note': note
      });
      await _loadFromSupabase();
      return null;
    } catch (e) {
      return 'ما قدرناش نراجع الفاتورة: $e';
    }
  }

  Future<String?> cancelInvoice(Invoice inv, String? reason) async {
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
    try {
      await _sb!.rpc('cancel_invoice',
          params: {'p_invoice_id': inv.id, 'p_reason': reason});
      await _loadFromSupabase();
      return null;
    } catch (e) {
      return 'ما قدرناش نلغي الفاتورة: $e';
    }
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

  Future<String?> submitClosing(String? note) async {
    final repId = me!.userId;
    final totals = dayTotals(repId, DateTime.now());
    if (demoMode) {
      closings = [
        DayClosing(
            id: newId(),
            repId: repId,
            date: DateTime.now(),
            status: ClosingStatus.submitted,
            totals: totals,
            note: note),
        ...closings.where(
            (c) => !(c.repId == repId && sameDay(c.date, DateTime.now()))),
      ];
      await _saveDemo();
      notifyListeners();
      return null;
    }
    try {
      await _sb!.rpc('submit_day_closing', params: {
        'p_business_id': business!.id,
        'p_closing_date': DateTime.now().toIso8601String().substring(0, 10),
        'p_totals': totals,
        'p_note': note,
      });
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نبعت الإقفال';
    }
  }

  Future<String?> reviewClosing(
      DayClosing c, bool approve, String? note) async {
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
    try {
      await _sb!.rpc('review_day_closing',
          params: {'p_closing_id': c.id, 'p_approve': approve, 'p_note': note});
      await _loadFromSupabase();
      return null;
    } catch (_) {
      return 'ما قدرناش نراجع الإقفال';
    }
  }
}
