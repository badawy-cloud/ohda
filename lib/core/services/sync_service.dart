/// خدمة المزامنة دون اتصال (offline-first):
/// - طابور drift بترتيب صارم FIFO (seq) — عملية ما تتخطاش اللي قبلها.
/// - كل عملية uuid `client_op_id` = idempotency عند السيرفر ومحليًا.
/// - خطأ عابر (شبكة/5xx): retry بـ backoff متزايد، والطابور يقف عندها.
/// - رفض دائم (قاعدة عمل/تعارض): العملية تتعلم rejected وتفضل ظاهرة
///   في السجل + إشعار محلي، والطابور يكمل للي بعدها.
/// - صور في طابور منفصل (image_queue) لا تعطّل العمليات.
library;

import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../data/local_db/app_database.dart';
import '../../data/models/sync_op.dart';
import '../constants/app_constants.dart';
import 'crash_reporting.dart';
import 'notification_service.dart';

typedef SyncExecutor = Future<void> Function(SyncOp op);
typedef ImageExecutor = Future<void> Function(ImageOp op);
typedef RejectedHandler = void Function(SyncOp op, Object error);
typedef RetryHandler = void Function(SyncOp op);
typedef ImageRejectedHandler = void Function(ImageOp op, Object error);

/// خطأ رفض دائم من السيرفر (قاعدة عمل/تعارض/صلاحية) — لا retry.
class SyncRejectedException implements Exception {
  final String message;
  final bool isConflict;
  const SyncRejectedException(this.message, {this.isConflict = false});
  @override
  String toString() => message;
}

class SyncState {
  final bool online;
  final bool syncing;
  final int pendingCount;
  final int rejectedCount;
  final int pendingImages;
  final DateTime? lastSyncedAt;
  const SyncState({
    this.online = true,
    this.syncing = false,
    this.pendingCount = 0,
    this.rejectedCount = 0,
    this.pendingImages = 0,
    this.lastSyncedAt,
  });

  SyncState copyWith(
          {bool? online,
          bool? syncing,
          int? pendingCount,
          int? rejectedCount,
          int? pendingImages,
          DateTime? lastSyncedAt}) =>
      SyncState(
        online: online ?? this.online,
        syncing: syncing ?? this.syncing,
        pendingCount: pendingCount ?? this.pendingCount,
        rejectedCount: rejectedCount ?? this.rejectedCount,
        pendingImages: pendingImages ?? this.pendingImages,
        lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      );
}

class SyncService extends ChangeNotifier {
  SyncService({
    required AppDatabase db,
    SyncExecutor? executor,
    ImageExecutor? imageExecutor,
    Stream<List<ConnectivityResult>>? connectivityStream,
    Future<bool> Function()? onlineCheck,
    bool notifyOnReject = true,
  })  : _db = db,
        _executor = executor,
        _imageExecutor = imageExecutor,
        _connectivityStream = connectivityStream,
        _onlineCheck = onlineCheck,
        _notifyOnReject = notifyOnReject;

  final AppDatabase _db;
  SyncExecutor? _executor;
  ImageExecutor? _imageExecutor;
  RejectedHandler? onRejected;
  RetryHandler? onRetry;
  ImageRejectedHandler? onImageRejected;
  final Stream<List<ConnectivityResult>>? _connectivityStream;
  final Future<bool> Function()? _onlineCheck;
  final bool _notifyOnReject;

  final List<SyncOp> _queue = []; // pending بترتيب seq
  final List<SyncOp> _rejected = [];
  final List<SyncOp> _recentSynced = [];
  final List<ImageOp> _images = [];
  SyncState _state = const SyncState();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  Timer? _retryTimer;
  Timer? _backoffTimer;
  bool _flushing = false;
  String? _inFlightOpId;
  bool _flushingImages = false;
  bool _started = false;
  bool _disposed = false;
  int _nextSeq = 1;
  final Map<String, Future<void>> _persisting = {};
  final Map<String, Future<void>> _persistingImages = {};

  /// صاحب الجلسة الحالية على الجهاز. العملية المعلّقة بتتختم بصاحبها
  /// وقت إنشائها، ومبتتنفذش ولا تظهر إلا لما صاحبها نفسه يرجع يسجل
  /// دخول — قبل كده خروج مندوب ودخول غيره على نفس التليفون كان
  /// بيبعت عمليات الأول تحت حساب التاني (بيع/تحصيل/تقفيل باسمه أو
  /// رفض يضيّعها)، رغم إن نافذة الخروج بتقول إنها محفوظة لحد رجوعه.
  /// العمليات القديمة من غير ختم (قبل التحديث ده) بتفضل قابلة
  /// للمزامنة لأي جلسة مسجلة، زي ما كانت، عشان ما تضيعش.
  static const ownerKey = '_owner_user_id';
  bool _ownerGate = false;
  String? _currentOwnerId;

  void setCurrentOwner(String? userId) {
    final changed = !_ownerGate || _currentOwnerId != userId;
    _ownerGate = true;
    _currentOwnerId = userId;
    if (!changed) return;
    _publish();
    if (userId != null) {
      unawaited(flush());
      unawaited(flushImages());
    }
  }

  bool _isMine(SyncOp op) {
    if (!_ownerGate) return true;
    final owner = op.payload[ownerKey]?.toString();
    if (owner == null || owner.isEmpty) return _currentOwnerId != null;
    return owner == _currentOwnerId;
  }

  bool _imageIsMine(ImageOp image) {
    if (!_ownerGate) return true;
    if (_currentOwnerId == null) return false;
    // الختم المباشر هو الحكم: قبل كده الملكية كانت بتتستنتج من
    // العملية المرتبطة، فلو العملية خرجت من الذاكرة (اتزامنت من
    // زمان وعدّت حد الـ30، أو اترفضت واتمسحت) الصورة بقت «بتاعة
    // أي حد مسجل» وتترفع تحت حساب مندوب تاني على نفس التليفون —
    // ولو نشاطه مختلف الرفع يترفض 403 والصورة تضيع على صاحبها.
    final owner = image.ownerUserId;
    if (owner != null && owner.isNotEmpty) return owner == _currentOwnerId;
    // صور قديمة من غير ختم (قبل التحديث ده): الاستنتاج القديم
    // عشان ما تضيعش.
    final linked = [..._queue, ..._rejected, ..._recentSynced]
        .where((o) => o.clientOpId == image.linkedOpId)
        .firstOrNull;
    return linked == null || _isMine(linked);
  }

  SyncState get state => _state;
  List<SyncOp> get pending =>
      List.unmodifiable(_queue.where(_isMine));
  List<SyncOp> get rejected =>
      List.unmodifiable(_rejected.where(_isMine));
  List<SyncOp> get recentSynced =>
      List.unmodifiable(_recentSynced.where(_isMine));
  List<ImageOp> get pendingImages =>
      List.unmodifiable(_images.where(_imageIsMine));
  bool get isOnline => _state.online;

  static String newClientOpId() => const Uuid().v4();

  void setExecutor(SyncExecutor executor) => _executor = executor;
  void setImageExecutor(ImageExecutor executor) => _imageExecutor = executor;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    await _loadPersisted();
    try {
      final stream =
          _connectivityStream ?? Connectivity().onConnectivityChanged;
      _sub = stream.listen((results) {
        final online = results.any((r) => r != ConnectivityResult.none);
        _setOnline(online);
        if (online) {
          unawaited(flush());
          unawaited(flushImages());
        }
      }, onError: (_) {});
    } catch (_) {
      // منصة بلا connectivity (اختبارات) — المؤقّت يكفي.
    }
    if (_onlineCheck != null) {
      try {
        _setOnline(await _onlineCheck());
      } catch (_) {}
    }
    _retryTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (_queue.isNotEmpty) unawaited(flush());
      if (_images.isNotEmpty) unawaited(flushImages());
    });
    unawaited(flush());
    unawaited(flushImages());
  }

  Future<void> _loadPersisted() async {
    try {
      final ops = await _db.loadSyncOps();
      _queue
        ..clear()
        ..addAll(ops.where((o) => o.status == SyncStatus.pending));
      _rejected
        ..clear()
        ..addAll(ops.where((o) => o.status == SyncStatus.rejected));
      _images
        ..clear()
        ..addAll((await _db.loadImageOps())
            .where((o) => o.status == SyncStatus.pending));
      final synced = await _db.getCache<List<dynamic>>(CacheKeys.recentSynced);
      if (synced != null) {
        _recentSynced
          ..clear()
          ..addAll(synced.map(
              (e) => SyncOp.fromJson(Map<String, dynamic>.from(e as Map))));
      }
      final maxSeq = [..._queue, ..._rejected]
          .fold(0, (m, o) => o.seq > m ? o.seq : m);
      if (maxSeq >= _nextSeq) _nextSeq = maxSeq + 1;
    } catch (e, st) {
      await Crash.recordError(e, st, reason: 'sync_load_persisted');
    }
    _publish();
  }

  void _setOnline(bool online) {
    if (_state.online == online) return;
    _state = _state.copyWith(online: online);
    Crash.breadcrumb(online ? 'online' : 'offline');
    if (!_disposed) notifyListeners();
  }

  @visibleForTesting
  void setOnlineForTest(bool online) => _setOnline(online);

  void _publish() {
    _state = _state.copyWith(
      pendingCount: _queue.where(_isMine).length,
      rejectedCount: _rejected.where(_isMine).length,
      pendingImages: _images.where(_imageIsMine).length,
    );
    if (!_disposed) notifyListeners();
  }

  /// إضافة عملية للطابور فورًا في الذاكرة — الواجهة لا تنتظر drift
  /// ولا السيرفر. الحفظ المحلي ثم الإرسال يكمّلان في الخلفية بالترتيب،
  /// ونفس clientOpId لا يتكرر أبدًا.
  SyncOp enqueueNow({
    required String type,
    required Map<String, dynamic> payload,
    String? clientOpId,
  }) {
    final id = clientOpId ?? newClientOpId();
    final existing = _queue.where((o) => o.clientOpId == id);
    if (existing.isNotEmpty) return existing.first;
    final op = SyncOp(
      clientOpId: id,
      type: type,
      payload: {
        ...payload,
        if (_ownerGate &&
            _currentOwnerId != null &&
            payload[ownerKey] == null)
          ownerKey: _currentOwnerId,
      },
      createdAt: DateTime.now(),
      seq: _nextSeq++,
    );
    _queue.add(op);
    _queue.sort((a, b) => a.seq.compareTo(b.seq));
    Crash.breadcrumb('sync_enqueue', data: {'type': type});
    _publish();
    final persisted = _db.upsertSyncOp(op);
    _persisting[id] = persisted;
    unawaited(persisted.then((_) {
      _persisting.remove(id);
      return flush();
    }, onError: (Object e, StackTrace st) {
      _persisting.remove(id);
      // العملية تفضل في الطابور المحلي وتتحاول تاني؛ لا تضيع بصمت.
      unawaited(Crash.recordError(e, st, reason: 'sync_persist:$type'));
      _backoffTimer?.cancel();
      _backoffTimer = Timer(const Duration(seconds: 5), () {
        final retry = _db.upsertSyncOp(op);
        _persisting[id] = retry;
        unawaited(retry.then((_) {
          _persisting.remove(id);
          return flush();
        }, onError: (_) => _persisting.remove(id)));
      });
    }));
    return op;
  }

  /// نسخة تنتظر الحفظ المحلي فقط (للترحيل والاختبارات)، لا السيرفر.
  Future<SyncOp> enqueue({
    required String type,
    required Map<String, dynamic> payload,
    String? clientOpId,
  }) async {
    final op =
        enqueueNow(type: type, payload: payload, clientOpId: clientOpId);
    await _persisting[op.clientOpId];
    return op;
  }

  /// حذف عملية معلّقة (إلغاء محلي قبل المزامنة) فورًا في الواجهة.
  bool removePendingNow(String clientOpId) {
    if (_inFlightOpId == clientOpId) return false;
    final i = _queue.indexWhere((o) => o.clientOpId == clientOpId);
    if (i < 0) return false;
    _queue.removeAt(i);
    _publish();
    unawaited(() async {
      await _persisting[clientOpId];
      await _db.deleteSyncOp(clientOpId);
    }());
    return true;
  }

  Future<bool> removePending(String clientOpId) async =>
      removePendingNow(clientOpId);

  /// تعديل حقول عملية معلّقة لسه ما اتبعتتش (تعديل عميل إنشاؤه
  /// في الطابور): التعديل يركب على عملية الإنشاء نفسها بدل تحديث
  /// مباشر على صف مش موجود على السيرفر لسه فيضيع بصمت. بيرجع
  /// false لو العملية بتتبعت دلوقتي أو مش في الطابور.
  bool updatePendingPayload(
      String clientOpId, Map<String, dynamic> fields) {
    if (_inFlightOpId == clientOpId) return false;
    final i = _queue.indexWhere((o) => o.clientOpId == clientOpId);
    if (i < 0) return false;
    final old = _queue[i];
    final updated = SyncOp(
      clientOpId: old.clientOpId,
      type: old.type,
      payload: {...old.payload, ...fields},
      createdAt: old.createdAt,
      seq: old.seq,
      attempts: old.attempts,
      lastError: old.lastError,
      status: old.status,
    );
    _queue[i] = updated;
    _publish();
    unawaited(() async {
      await _persisting[clientOpId];
      await _db.upsertSyncOp(updated);
    }());
    return true;
  }

  bool isPending(String clientOpId) =>
      _queue.any((o) => o.clientOpId == clientOpId);

  /// العملية بتتبعت للسيرفر دلوقتي: حذفها أو تعديلها مستحيل لحد
  /// ما تخلص، فاللي هيشيل مجموعة عمليات يتحقق الأول قبل ما يشيل
  /// أي واحدة منها.
  bool isInFlight(String clientOpId) => _inFlightOpId == clientOpId;

  /// إعادة محاولة عملية مرفوضة يدويًا (بعد تصحيح السبب).
  /// بتاخد رقم جديد في آخر الطابور: العمليات اللي اتعملت بعد رفضها
  /// اتبنت على الحالة بعد الرجوع عنها، فلو رجعت برقمها القديم
  /// هتقفز قبلها — تحصيل اترفض لعدم وجود دين، وبعده بيع آجل
  /// معلّق هو اللي هيعمل الدين، فالتحصيل لازم يمشي بعد البيع
  /// وإلا هيترفض تاني بنفس السبب.
  Future<void> retryRejected(String clientOpId) async {
    final i = _rejected.indexWhere((o) => o.clientOpId == clientOpId);
    if (i < 0) return;
    final op = _rejected.removeAt(i).copyWith(
        status: SyncStatus.pending,
        attempts: 0,
        lastError: null,
        seq: _nextSeq++);
    _queue.add(op);
    _queue.sort((a, b) => a.seq.compareTo(b.seq));
    _publish();
    // الحالة المحلية اترجعت وقت الرفض، فإعادة المحاولة لازم
    // ترجّعها متفائلة فورًا — وإلا العملية في الطابور وشكلها
    // مرفوض/ملغي وإجمالياتها بره الحساب لحد المزامنة وإعادة
    // التحميل، والمستخدم ممكن يعيد إدخالها فيتضاعف أثرها.
    onRetry?.call(op);
    final persisted = _db.upsertSyncOp(op);
    _persisting[clientOpId] = persisted;
    unawaited(persisted.then((_) {
      _persisting.remove(clientOpId);
      return flush();
    }, onError: (_) => _persisting.remove(clientOpId)));
  }

  /// تجاهل عملية مرفوضة نهائيًا (قرار واعٍ من المستخدم/المدير).
  Future<void> dismissRejected(String clientOpId) async {
    _rejected.removeWhere((o) => o.clientOpId == clientOpId);
    _publish();
    unawaited(_db.deleteSyncOp(clientOpId));
  }

  static Duration backoffFor(int attempts) {
    final seconds = [2, 5, 15, 30, 60, 120][attempts.clamp(0, 5)];
    return Duration(seconds: seconds);
  }

  /// تنفيذ الطابور بالترتيب الصارم.
  Future<void> flush() async {
    if (_disposed || _flushing || _executor == null) return;
    _flushing = true;
    _state = _state.copyWith(syncing: true);
    if (!_disposed) notifyListeners();
    try {
      while (true) {
        // عمليات صاحب تاني على نفس الجهاز تستنى رجوعه، وعمليات
        // صاحب الجلسة الحالية تكمل بترتيبها من غير ما تتقفل وراها.
        final op = _queue.where(_isMine).firstOrNull;
        if (op == null) break;
        try {
          // لا نرسل قبل ما العملية تتسجل محليًا، عشان إعادة الفتح
          // ما تضيّعش عملية اتبعتت ولسه ما اتحفظتش.
          await _persisting[op.clientOpId];
          if (!_queue.contains(op)) continue;
          _inFlightOpId = op.clientOpId;
          try {
            await _executor!(op).timeout(const Duration(seconds: 30));
          } finally {
            _inFlightOpId = null;
          }
          _queue.removeWhere((o) => o.clientOpId == op.clientOpId);
          await _db.deleteSyncOp(op.clientOpId);
          _recentSynced.insert(
              0, op.copyWith(status: SyncStatus.synced, lastError: null));
          if (_recentSynced.length > 30) _recentSynced.removeLast();
          await _db.putCache(CacheKeys.recentSynced,
              _recentSynced.map((o) => o.toJson()).toList());
          _state = _state.copyWith(lastSyncedAt: DateTime.now());
          _setOnline(true);
          Crash.breadcrumb('sync_ok', data: {'type': op.type});
          _publish();
        } on SyncRejectedException catch (e, st) {
          // رفض دائم: ظاهر في السجل + إشعار، والطابور يكمل
          _queue.removeWhere((o) => o.clientOpId == op.clientOpId);
          final rejectedOp = op.copyWith(
              status: SyncStatus.rejected,
              attempts: op.attempts + 1,
              lastError: e.message);
          _rejected.insert(0, rejectedOp);
          await _db.upsertSyncOp(rejectedOp);
          await Crash.recordError(e, st, reason: 'sync_rejected:${op.type}');
          onRejected?.call(rejectedOp, e);
          if (_notifyOnReject) {
            unawaited(NotificationService.instance.showSyncRejected(
                SyncOpTypes.labels[op.type] ?? op.type, e.message));
          }
          _publish();
        } catch (e, st) {
          // خطأ عابر: نقف عند العملية (ترتيب صارم) ونعيد بعد backoff
          final updated =
              op.copyWith(attempts: op.attempts + 1, lastError: '$e');
          final qi =
              _queue.indexWhere((o) => o.clientOpId == op.clientOpId);
          if (qi >= 0) _queue[qi] = updated;
          await _db.upsertSyncOp(updated);
          _setOnline(false);
          await Crash.recordError(e, st, reason: 'sync_transient:${op.type}');
          _backoffTimer?.cancel();
          _backoffTimer =
              Timer(backoffFor(updated.attempts), () => unawaited(flush()));
          _publish();
          break;
        }
      }
    } finally {
      _flushing = false;
      _state = _state.copyWith(syncing: false);
      if (!_disposed) notifyListeners();
    }
  }

  // ---------- طابور الصور المنفصل ----------
  /// إضافة الصورة للطابور فورًا؛ كتابة الملف والحفظ في drift والرفع
  /// يكمّلوا في الخلفية، فزر الحفظ ما يستناش القرص ولا الشبكة.
  ImageOp enqueueImageNow({
    required String kind,
    required String storagePath,
    required Uint8List bytes,
    String? linkedOpId,
  }) {
    final id = newClientOpId();
    // مسار مؤقت معروف فورًا، ويتحدث للمسار الحقيقي قبل الرفع.
    final op = ImageOp(
      id: id,
      kind: kind,
      storagePath: storagePath,
      localPath: '',
      linkedOpId: linkedOpId,
      ownerUserId: _ownerGate ? _currentOwnerId : null,
      createdAt: DateTime.now(),
    );
    _images.add(op);
    _publish();
    final persisted = () async {
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory(p.join(dir.path, 'ohda_images'));
      await folder.create(recursive: true);
      final localPath = p.join(folder.path, '$id.jpg');
      await File(localPath).writeAsBytes(bytes, flush: true);
      final saved = ImageOp(
        id: id,
        kind: kind,
        storagePath: storagePath,
        localPath: localPath,
        linkedOpId: linkedOpId,
        ownerUserId: op.ownerUserId,
        createdAt: op.createdAt,
      );
      final i = _images.indexWhere((e) => e.id == id);
      if (i >= 0) _images[i] = saved;
      await _db.upsertImageOp(saved);
    }();
    _persistingImages[id] = persisted;
    unawaited(persisted.then((_) {
      _persistingImages.remove(id);
      return flushImages();
    }, onError: (Object e, StackTrace st) {
      _persistingImages.remove(id);
      unawaited(Crash.recordError(e, st, reason: 'image_persist:$kind'));
    }));
    return op;
  }

  Future<ImageOp> enqueueImage({
    required String kind,
    required String storagePath,
    required Uint8List bytes,
    String? linkedOpId,
  }) async {
    final op = enqueueImageNow(
        kind: kind,
        storagePath: storagePath,
        bytes: bytes,
        linkedOpId: linkedOpId);
    await _persistingImages[op.id];
    return _images.firstWhere((e) => e.id == op.id, orElse: () => op);
  }

  Future<void> flushImages() async {
    if (_disposed || _flushingImages || _imageExecutor == null) return;
    _flushingImages = true;
    try {
      while (true) {
        // صورة فاتورة/مصروف صاحب تاني تستنى رجوعه زي عمليتها.
        final first = _images.where(_imageIsMine).firstOrNull;
        if (first == null) break;
        var op = first;
        try {
          await _persistingImages[op.id];
          op = _images.firstWhere((e) => e.id == op.id, orElse: () => op);
          if (op.localPath.isEmpty) break;
          await _imageExecutor!(op);
          _images.removeWhere((e) => e.id == op.id);
          await _db.deleteImageOp(op.id);
          try {
            await File(op.localPath).delete();
          } catch (_) {}
          Crash.breadcrumb('image_upload_ok', data: {'kind': op.kind});
          _publish();
        } on SyncRejectedException catch (e, st) {
          _images.removeWhere((e2) => e2.id == op.id);
          await _db.upsertImageOp(op.copyWith(
              status: SyncStatus.rejected,
              attempts: op.attempts + 1,
              lastError: e.message));
          await Crash.recordError(e, st, reason: 'image_rejected');
          if (_notifyOnReject) {
            unawaited(NotificationService.instance
                .showSyncRejected('رفع صورة', e.message));
          }
          // المتجر يفضّي «صورة بانتظار الرفع» بدل ما تفضل معلّقة للأبد.
          onImageRejected?.call(op, e);
          _publish();
        } catch (e, st) {
          final updated =
              op.copyWith(attempts: op.attempts + 1, lastError: '$e');
          final i = _images.indexWhere((e2) => e2.id == op.id);
          if (i >= 0) _images[i] = updated;
          await _db.upsertImageOp(updated);
          await Crash.recordError(e, st, reason: 'image_transient');
          break;
        }
      }
    } finally {
      _flushingImages = false;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sub?.cancel();
    _retryTimer?.cancel();
    _backoffTimer?.cancel();
    super.dispose();
  }
}
