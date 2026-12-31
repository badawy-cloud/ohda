/// عملية في طابور المزامنة دون اتصال.
/// `clientOpId` (uuid) مفتاح عدم التكرار عند السيرفر ومحليًا.
/// `seq` ترتيب صارم FIFO — العمليات بتتنفذ بترتيب إنشائها.
library;

enum SyncStatus { pending, synced, rejected }

class SyncOp {
  final String clientOpId;
  final String type; // SyncOpTypes.*
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  final int seq;
  final int attempts;
  final String? lastError;
  final SyncStatus status;

  const SyncOp({
    required this.clientOpId,
    required this.type,
    required this.payload,
    required this.createdAt,
    this.seq = 0,
    this.attempts = 0,
    this.lastError,
    this.status = SyncStatus.pending,
  });

  SyncOp copyWith(
          {int? attempts, String? lastError, SyncStatus? status, int? seq}) =>
      SyncOp(
        clientOpId: clientOpId,
        type: type,
        payload: payload,
        createdAt: createdAt,
        seq: seq ?? this.seq,
        attempts: attempts ?? this.attempts,
        lastError: lastError ?? this.lastError,
        status: status ?? this.status,
      );

  Map<String, dynamic> toJson() => {
        'client_op_id': clientOpId,
        'type': type,
        'payload': payload,
        'created_at': createdAt.toIso8601String(),
        'seq': seq,
        'attempts': attempts,
        'last_error': lastError,
        'status': status.name,
      };

  factory SyncOp.fromJson(Map<String, dynamic> j) => SyncOp(
        clientOpId: j['client_op_id']?.toString() ?? '',
        type: j['type']?.toString() ?? '',
        payload: Map<String, dynamic>.from(j['payload'] as Map? ?? const {}),
        createdAt:
            DateTime.tryParse(j['created_at']?.toString() ?? '')?.toLocal() ??
                DateTime.now(),
        seq: (j['seq'] as num?)?.toInt() ?? 0,
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
        lastError: j['last_error'] as String?,
        status: SyncStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => SyncStatus.pending,
        ),
      );
}

/// صورة في طابور الصور المنفصل (فواتير/مصاريف) — لا تعطّل طابور العمليات.
class ImageOp {
  final String id; // uuid
  final String kind; // invoice | expense
  final String storagePath;
  final String localPath; // ملف محلي في مجلد التطبيق
  final String? linkedOpId; // عملية الطابور المرتبطة (فاتورة/مصروف)
  final String? ownerUserId; // صاحب الصورة — ما تترفعش تحت حساب غيره
  final DateTime createdAt;
  final int attempts;
  final String? lastError;
  final SyncStatus status;

  const ImageOp({
    required this.id,
    required this.kind,
    required this.storagePath,
    required this.localPath,
    this.linkedOpId,
    this.ownerUserId,
    required this.createdAt,
    this.attempts = 0,
    this.lastError,
    this.status = SyncStatus.pending,
  });

  ImageOp copyWith({int? attempts, String? lastError, SyncStatus? status}) =>
      ImageOp(
        id: id,
        kind: kind,
        storagePath: storagePath,
        localPath: localPath,
        linkedOpId: linkedOpId,
        ownerUserId: ownerUserId,
        createdAt: createdAt,
        attempts: attempts ?? this.attempts,
        lastError: lastError ?? this.lastError,
        status: status ?? this.status,
      );
}
