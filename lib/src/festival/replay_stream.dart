import 'dart:async';

/// Listens to [source] once and replays the latest value (or error) to every
/// new listener.
class ReplayStream<T> extends Stream<T> {
  ReplayStream(Stream<T> source) {
    _subscription = source.listen(
      (T value) {
        latest = value;
        _error = null;
        _changes.add(value);
      },
      onError: (Object error, StackTrace stack) {
        _error = error;
        _stack = stack;
        _changes.addError(error, stack);
      },
    );
  }

  late final StreamSubscription<T> _subscription;
  final StreamController<T> _changes = StreamController<T>.broadcast();
  T? latest;
  Object? _error;
  StackTrace? _stack;

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<T>.multi((MultiStreamController<T> controller) {
      final Object? error = _error;
      if (error != null) {
        controller.addError(error, _stack);
      } else if (latest != null) {
        controller.add(latest as T);
      }
      final StreamSubscription<T> changes = _changes.stream.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = changes.cancel;
    }, isBroadcast: true).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  void close() {
    _subscription.cancel();
    _changes.close();
  }
}
