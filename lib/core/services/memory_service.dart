import 'dart:async';
import 'dart:io';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'memory_service.g.dart';

/// Monitors the app's memory usage via ProcessInfo.currentRss.
/// Exposes a Stream<int> with the current MB usage and tracks peak memory.
/// Only polls while at least one listener is subscribed.
class MemoryService {
  late final StreamController<int> _controller;
  int _peakMb = 0;
  Timer? _timer;

  MemoryService() {
    _controller = StreamController<int>.broadcast(
      onListen: _startTimer,
      onCancel: _stopTimer,
    );
  }

  Stream<int> get stream => _controller.stream;
  int get peakMb => _peakMb;

  void _emitSample() {
    final mb = ProcessInfo.currentRss ~/ (1024 * 1024);
    if (mb > _peakMb) _peakMb = mb;
    if (!_controller.isClosed) _controller.add(mb);
  }

  void _startTimer() {
    if (_timer != null) return;
    _emitSample();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _emitSample());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void start() {
    // Lazy-started via onListen; emit initial peak baseline.
    final mb = ProcessInfo.currentRss ~/ (1024 * 1024);
    if (mb > _peakMb) _peakMb = mb;
  }

  void dispose() {
    _stopTimer();
    _controller.close();
  }
}

@Riverpod(keepAlive: true)
MemoryService memoryService(Ref ref) {
  final service = MemoryService();
  service.start();
  ref.onDispose(() => service.dispose());
  return service;
}

@riverpod
Stream<int> memoryUsage(Ref ref) {
  return ref.watch(memoryServiceProvider).stream;
}
