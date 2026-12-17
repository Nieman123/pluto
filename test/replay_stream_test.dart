import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/replay_stream.dart';

void main() {
  test('a late listener gets the latest value without a new event', () async {
    final StreamController<int> source = StreamController<int>.broadcast();
    final ReplayStream<int> stream = ReplayStream<int>(source.stream);
    final List<int> first = <int>[];
    final StreamSubscription<int> sub = stream.listen(first.add);
    source.add(1);
    await pumpEventQueue();

    // A second section opens while the first is still listening.
    final List<int> second = <int>[];
    stream.listen(second.add);
    await pumpEventQueue();
    expect(second, <int>[1]);
    expect(stream.latest, 1);

    source.add(2);
    await pumpEventQueue();
    expect(first, <int>[1, 2]);
    expect(second, <int>[1, 2]);

    await sub.cancel();
    stream.close();
    await source.close();
  });

  test('errors are replayed too', () async {
    final StreamController<int> source = StreamController<int>();
    final ReplayStream<int> stream = ReplayStream<int>(source.stream);
    source.addError(StateError('denied'));
    await pumpEventQueue();
    final List<Object> errors = <Object>[];
    stream.listen((_) {}, onError: errors.add);
    await pumpEventQueue();
    expect(errors, hasLength(1));
    stream.close();
  });
}
