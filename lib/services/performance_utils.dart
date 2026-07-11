import 'dart:async';
import 'dart:collection';

/// Serializes Gemma inference so camera, speech, and translate never run in parallel.
class InferenceQueue {
  InferenceQueue();

  Future<void>? _chain;
  bool _busy = false;

  bool get isBusy => _busy;

  Future<T> run<T>(
    Future<T> Function() task, {
    Duration timeout = const Duration(seconds: 120),
  }) {
    final completer = Completer<T>();

    _chain = (_chain ?? Future.value()).then((_) async {
      _busy = true;
      try {
        final result = await task().timeout(timeout);
        completer.complete(result);
      } on TimeoutException {
        completer.completeError(
          TimeoutException('Gemma inference timed out after ${timeout.inSeconds}s'),
        );
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        _busy = false;
      }
    }).catchError((Object e, StackTrace st) {
      _busy = false;
      if (!completer.isCompleted) {
        completer.completeError(e, st);
      }
    });

    return completer.future;
  }

  void reset() {
    _chain = null;
    _busy = false;
  }
}

/// Limits how often a callback can fire (e.g. UI rebuilds from watch ticks).
class Throttle {
  Throttle(this.interval);

  final Duration interval;
  DateTime? _last;

  bool shouldRun() {
    final now = DateTime.now();
    if (_last != null && now.difference(_last!) < interval) {
      return false;
    }
    _last = now;
    return true;
  }

  void reset() => _last = null;
}

/// Simple LRU cache for short strings (e.g. skip duplicate frame analyses).
class LruCache<K> {
  LruCache({this.maxSize = 16});

  final int maxSize;
  final LinkedHashMap<K, DateTime> _entries = LinkedHashMap();

  bool contains(K key) => _entries.containsKey(key);

  void add(K key) {
    _entries.remove(key);
    _entries[key] = DateTime.now();
    while (_entries.length > maxSize) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}
