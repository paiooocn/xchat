import 'dart:async';
import 'dart:io';
import '../../data/agent_store.dart';

typedef _Request = ({Object key, String root, bool write, String? owner});

/// A live view of the operations ahead of an already-running task. Locks
/// themselves are process-local: after a crash, the persisted running batch
/// must still recover as interrupted rather than automatically replaying.
class ResourceWait {
  ResourceWait(Iterable<String> owners) : owners = List.unmodifiable(owners);
  final List<String> owners;
}

/// Lock only the filesystem operation. Human approval and model inference
/// must happen outside the lock. Earlier conflicting waiters have priority.
class WorkspaceResources {
  WorkspaceResources({this.onChanged});
  final void Function()? onChanged;
  final _held = <_Request>[];
  final _waiting = <_Request>[];
  Completer<void> _changed = Completer<void>();

  static bool _conflict(_Request request, _Request other) =>
      (request.write || other.write) &&
      AgentStore.overlaps(request.root, other.root);

  Iterable<_Request> _blockers(_Request request) sync* {
    yield* _held.where((other) => _conflict(request, other));
    yield* _waiting
        .takeWhile((other) => other.key != request.key)
        .where((other) => _conflict(request, other));
  }

  /// Reports both current holders and conflicting earlier queue entries.
  /// No path or file contents are exposed.
  ResourceWait? waitingFor(String owner) {
    final requests = _waiting.where((r) => r.owner == owner);
    if (requests.isEmpty) return null;
    return ResourceWait({
      for (final request in requests)
        for (final other in _blockers(request))
          if (other.owner != null && other.owner != owner) other.owner!,
    });
  }

  void _notify() {
    final previous = _changed;
    _changed = Completer<void>();
    previous.complete();
    onChanged?.call();
  }

  /// A stopped/replaced task cannot open an operation after a long queue
  /// wait. Held operations are not released until their actual cleanup.
  void cancelWaiters(String owner) {
    final before = _waiting.length;
    _waiting.removeWhere((r) => r.owner == owner);
    if (before != _waiting.length) _notify();
  }

  void cancelAllWaiters() {
    if (_waiting.isEmpty) return;
    _waiting.clear();
    _notify();
  }

  Future<T> use<T>(
    String path,
    Future<T> Function() operation, {
    bool write = false,
    String? owner,
    Future<bool> Function()? unchanged,
  }) async {
    final request = (
      key: Object(),
      root: await Directory(path).resolveSymbolicLinks(),
      write: write,
      owner: owner,
    );
    _waiting.add(request);
    if (_blockers(request).isNotEmpty) _notify();
    while (_waiting.contains(request) && _blockers(request).isNotEmpty) {
      await _changed.future;
    }
    if (!_waiting.remove(request)) throw StateError('任务已停止等待资源');
    _held.add(request);
    _notify();
    try {
      if (await Directory(path).resolveSymbolicLinks() != request.root ||
          (unchanged != null && !await unchanged())) {
        throw StateError('目录或文件已变化，请重新确认');
      }
      return await operation();
    } finally {
      _held.remove(request);
      _notify();
    }
  }
}
