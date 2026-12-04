import 'package:rent_solution/data/sync/relay_op.dart';

/// The relay refused an operation (rules said no, or the key version is old). Retrying the same
/// encrypted operation will never work; it must be rebuilt with the newest keys.
class RelayRejected implements Exception {
  /// Creates the exception.
  const RelayRejected([this.reason]);

  /// Short detail for the log.
  final String? reason;

  @override
  String toString() => 'RelayRejected($reason)';
}

/// The post-box between devices. Only encrypted operations pass through it.
abstract interface class RelayTransport {
  /// Stores [op]. Storing the same id again changes nothing.
  Future<void> push(RelayOp op);

  /// Operations of one scope that the relay stored after [afterOrder], oldest first.
  Future<List<RelayOp>> pull({
    required String scopeType,
    required String scopeId,
    required int afterOrder,
    int limit = 200,
  });
}

/// A relay that lives in memory: used by tests and by the local demo mode.
class InMemoryRelay implements RelayTransport {
  final List<RelayOp> _ops = [];
  final Set<String> _ids = {};
  int _clock = 0;

  /// When true, every call fails (simulates no internet).
  bool offline = false;

  /// Everything stored so far (tests may inspect or tamper with it).
  List<RelayOp> get stored => List.unmodifiable(_ops);

  /// Replaces a stored operation (tests use this to simulate a tampering server).
  void replaceAt(int index, RelayOp op) => _ops[index] = op;

  @override
  Future<void> push(RelayOp op) async {
    if (offline) {
      throw StateError('offline');
    }
    if (_ids.add(op.id)) {
      _ops.add(op.withOrder(++_clock));
    }
  }

  @override
  Future<List<RelayOp>> pull({
    required String scopeType,
    required String scopeId,
    required int afterOrder,
    int limit = 200,
  }) async {
    if (offline) {
      throw StateError('offline');
    }
    return [
      for (final op in _ops)
        if (op.scopeType == scopeType && op.scopeId == scopeId && op.order > afterOrder) op,
    ].take(limit).toList();
  }
}
