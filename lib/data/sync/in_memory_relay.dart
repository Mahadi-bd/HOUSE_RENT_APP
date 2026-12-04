import 'package:rent_solution/core/permissions/role.dart';
import 'package:rent_solution/core/security/key_hierarchy.dart';
import 'package:rent_solution/data/sync/relay.dart';

/// A relay kept in memory for tests. It applies the SAME rules as `firestore.rules`, including
/// "a query must stay inside what you may read", so tests prove the engine and the rules agree.
class InMemoryRelay {
  /// Creates a relay for [orgId].
  InMemoryRelay(this.orgId);

  /// The organization.
  final String orgId;

  /// Current key epoch (the rules require new operations to carry it).
  int currentKeyVersion = 1;

  final List<OpEnvelope> _ops = [];
  var _tick = 0;

  /// Everything stored (tests may look, including tampering).
  List<OpEnvelope> get stored => _ops;

  /// Replaces one stored operation (to simulate a malicious or damaged record).
  void replace(int index, OpEnvelope envelope) => _ops[index] = envelope;

  /// The relay as seen by one signed-in member.
  Relay viewFor(AccessProfile who) => _View(this, who);

  bool _mayTouch(AccessProfile who, String type, String id, String? propertyId) {
    switch (type) {
      case 'org':
        return true;
      case 'vault':
        return who.role.isAdminLevel || who.vaultAccess;
      case 'property':
        return who.role.isAdminLevel || _staffCovers(who, id);
      case 'tenant':
        return who.role.isAdminLevel ||
            (who.linkedTenantId != null && who.linkedTenantId == id) ||
            _staffCovers(who, propertyId ?? '');
      default:
        return false;
    }
  }

  bool _staffCovers(AccessProfile who, String propertyId) =>
      (who.role == Role.manager || who.role == Role.caretaker) &&
      (who.propertyIds.isEmpty || who.propertyIds.contains(propertyId));
}

class _View implements Relay {
  _View(this._relay, this._who);

  final InMemoryRelay _relay;
  final AccessProfile _who;

  @override
  Future<int> keyVersion() async => _relay.currentKeyVersion;

  @override
  Future<void> publish(OpEnvelope e) async {
    final ok = e.senderUid == _who.uid &&
        const {'org', 'property', 'tenant', 'vault'}.contains(e.scopeType) &&
        e.scopeId.isNotEmpty &&
        ((e.scopeType != 'org' && e.scopeType != 'vault') || e.scopeId == _relay.orgId) &&
        (e.scopeType != 'tenant' || (e.propertyId != null && e.propertyId!.isNotEmpty)) &&
        (e.scopeType != 'org' || _who.role != Role.tenant) &&
        _relay._mayTouch(_who, e.scopeType, e.scopeId, e.propertyId) &&
        e.keyVersion == _relay.currentKeyVersion &&
        e.ciphertext.isNotEmpty &&
        e.nonce.length >= 12;
    if (!ok) {
      throw const RelayDenied('publish refused by the rules');
    }
    _relay._ops.add(e.stamped(DateTime.fromMillisecondsSinceEpoch(++_relay._tick * 1000, isUtc: true)));
  }

  @override
  Future<List<OpEnvelope>> fetch(PullQuery q, {DateTime? after, int limit = 200}) async {
    final matching = _relay._ops.where((e) {
      if (e.scopeType != q.scopeType) {
        return false;
      }
      if (q.scopeId != null && e.scopeId != q.scopeId) {
        return false;
      }
      if (q.propertyId != null && e.propertyId != q.propertyId) {
        return false;
      }
      return true;
    }).toList();
    // Like Firestore: if ANY record the query could return is forbidden, the whole query is refused.
    final forbidden = matching.any((e) => !_relay._mayTouch(_who, e.scopeType, e.scopeId, e.propertyId));
    final broadQuery = !_relay._mayTouch(_who, q.scopeType, q.scopeId ?? '*', q.propertyId) &&
        !(q.scopeType == 'org');
    final wholeTypeAllowed = _wholeTypeAllowed(q);
    if (forbidden || (!wholeTypeAllowed && broadQuery)) {
      throw const RelayDenied('query is wider than the member may read');
    }
    final result = matching.where((e) => after == null || e.createdAt!.isAfter(after)).toList()
      ..sort((a, b) => a.createdAt!.compareTo(b.createdAt!));
    return result.take(limit).toList();
  }

  bool _wholeTypeAllowed(PullQuery q) {
    switch (q.scopeType) {
      case 'org':
        return true;
      case 'vault':
        return _who.role.isAdminLevel || _who.vaultAccess;
      case 'property':
        return q.scopeId != null
            ? _relay._mayTouch(_who, 'property', q.scopeId!, null)
            : _who.role.isAdminLevel || ((_who.role == Role.manager || _who.role == Role.caretaker) && _who.propertyIds.isEmpty);
      case 'tenant':
        if (q.scopeId != null) {
          return _who.role.isAdminLevel || _who.linkedTenantId == q.scopeId || (q.propertyId != null && _relay._staffCovers(_who, q.propertyId!));
        }
        if (q.propertyId != null) {
          return _who.role.isAdminLevel || _relay._staffCovers(_who, q.propertyId!);
        }
        return _who.role.isAdminLevel || ((_who.role == Role.manager || _who.role == Role.caretaker) && _who.propertyIds.isEmpty);
      default:
        return false;
    }
  }
}
