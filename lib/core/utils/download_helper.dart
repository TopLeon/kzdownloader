import 'dart:math';

// Helper methods for download related formatting.
class DownloadHelper {
  static const _suffixes = ["B", "KB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"];
  static final _ln1024 = log(1024);

  // Formats bytes into human readable string.
  static String formatBytes(int bytes, {int decimals = 2}) {
    if (bytes <= 0) return "0 B";
    final i = (log(bytes) / _ln1024).floor().clamp(0, _suffixes.length - 1);
    return '${(bytes / pow(1024, i)).toStringAsFixed(decimals)} ${_suffixes[i]}';
  }

  // Formats download speed into human readable string.
  static String formatSpeed(double bytesPerSecond) {
    if (!bytesPerSecond.isFinite || bytesPerSecond <= 0) return '0 B/s';
    return '${formatBytes(bytesPerSecond.toInt())}/s';
  }
}
