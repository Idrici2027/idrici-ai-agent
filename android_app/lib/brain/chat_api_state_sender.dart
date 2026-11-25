import '../chat_api.dart';
import 'brain_item_identity.dart';
import 'brain_state_coordinator.dart';

/// مرسل حالة الخادم فوق [ChatApi] الموجود (B127B1/B127B2). يترجم النوع إلى
/// مجموعة الخادم، ويصنّف الانقطاع من [ChatApiException.offline] فقط،
/// والعنصر المحذوف نهائياً من رمز الرد.
class ChatApiStateSender implements BrainServerStateSender {
  ChatApiStateSender(this._api);

  final ChatApi _api;

  static const Map<String, String> _collections = {
    'memory': 'memories',
    'experience': 'experiences',
    'skill': 'skills',
  };

  Future<void> _send(BrainStoreRef ref, String state, DateTime at) {
    final id = ref.serverId;
    final collection = _collections[ref.kind.name];
    if (id == null || collection == null) {
      throw ArgumentError('not a server item of a supported kind');
    }
    return _api.setServerItemState(collection, id, state, at);
  }

  @override
  Future<void> disable(BrainStoreRef ref, {required DateTime requestedAt}) =>
      _send(ref, 'disabled', requestedAt);

  @override
  Future<void> enable(BrainStoreRef ref, {required DateTime requestedAt}) =>
      _send(ref, 'active', requestedAt);

  @override
  Future<BrainServerPurgeResult> purge(BrainStoreRef ref,
      {String? requestId, String? sharedId}) async {
    final id = ref.serverId;
    final collection = _collections[ref.kind.name];
    if (id == null || collection == null) {
      throw ArgumentError('not a server item of a supported kind');
    }
    final data = await _api.deleteServerItem(collection, id,
        requestId: requestId, sharedId: sharedId);
    // نتيجة الخادم كما هي: لا يُفترض التحقق من نجاح 2xx وحده.
    return BrainServerPurgeResult(
      verified: data['verified'] == true,
      alreadyDeleted: data['already_deleted'] == true,
    );
  }

  @override
  bool isOffline(Object error) => error is ChatApiException && error.offline;

  /// 410 = محذوف نهائياً. 404 يُعدّ حذفاً فقط إذا لم يكن «Not Found» العارية
  /// (غياب المسار نفسه لا يعني حذف العنصر).
  @override
  bool isGone(Object error) {
    if (error is! ChatApiException) return false;
    if (error.statusCode == 410) return true;
    return error.statusCode == 404 &&
        error.message.trim().toLowerCase() != 'not found';
  }
}
