import 'package:flutter/material.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:kzdownloader/l10n/arb/app_localizations.dart';

class UrlUtils {
  static const _ytDlpDomains = [
    'youtube.com',
    'youtu.be',
    'dailymotion.com',
    'dai.ly',
    'vimeo.com',
    'twitch.tv',
    'tiktok.com',
    'instagram.com',
    'facebook.com',
    'fb.watch',
    'twitter.com',
    'x.com',
    'reddit.com',
    'soundcloud.com',
    'mixcloud.com',
    'bandcamp.com',
  ];

  static const _videoDomains = [
    'youtube.com',
    'youtu.be',
    'vimeo.com',
    'twitch.tv',
    'dailymotion.com',
    'dai.ly',
    'tiktok.com',
    'facebook.com',
    'fb.watch',
    'instagram.com',
  ];

  static const _musicDomains = [
    'spotify.com',
    'soundcloud.com',
    'bandcamp.com',
    'mixcloud.com',
  ];

  static final _urlRegExp = RegExp(
    r"(https?:\/\/(?:www\.|(?!www))[a-zA-Z0-9][a-zA-Z0-9-]+[a-zA-Z0-9]\.[^\s]{2,}|www\.[a-zA-Z0-9][a-zA-Z0-9-]+[a-zA-Z0-9]\.[^\s]{2,}|https?:\/\/[^\s]+)",
    caseSensitive: false,
  );

  /// Matches exact domain or subdomain (e.g. `x.com` matches `www.x.com`
  /// but NOT `dropbox.com` or `linux.com`).
  static bool _hostMatchesDomain(String host, String domain) {
    return host == domain || host.endsWith('.$domain');
  }

  /// Safely extracts a display host without `www.` prefix.
  static String extractDisplayHost(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host.replaceFirst(RegExp(r'^www\.'), '');
    }
    return url;
  }

  // Detects the provider (e.g., yt-dlp, http) based on the URL.
  static String detectProvider(String url) {
    try {
      final uri = Uri.parse(url.trim());
      final host = uri.host.toLowerCase();
      if (host.isEmpty) return 'http';

      if (_ytDlpDomains.any((domain) => _hostMatchesDomain(host, domain))) {
        return 'yt-dlp';
      }

      return 'http';
    } catch (_) {
      return 'http';
    }
  }

  // Extracts the first valid URL from a given text.
  static String? extractUrl(String text) {
    final match = _urlRegExp.firstMatch(text);
    return match?.group(0);
  }

  // Categorizes a URL into specific types like video or music.
  static TaskCategory detectCategory(String url) {
    if (isYouTubePlaylist(url)) {
      return TaskCategory.playlist;
    }

    final uri = Uri.tryParse(url.trim());
    final host = uri?.host.toLowerCase() ?? '';
    if (host.isNotEmpty) {
      if (_videoDomains.any((d) => _hostMatchesDomain(host, d))) {
        return TaskCategory.video;
      }
      if (_musicDomains.any((d) => _hostMatchesDomain(host, d))) {
        return TaskCategory.music;
      }
    }

    return TaskCategory.generic;
  }

  // Checks if the URL is a YouTube playlist.
  static bool isYouTubePlaylist(String url) {
    try {
      final uri = Uri.parse(url.trim());
      final host = uri.host.toLowerCase();

      if (!_hostMatchesDomain(host, 'youtube.com') &&
          !_hostMatchesDomain(host, 'youtu.be')) {
        return false;
      }

      return uri.queryParameters.containsKey('list');
    } catch (_) {
      return false;
    }
  }

  // Extracts the playlist ID from a YouTube URL.
  static String? extractPlaylistId(String url) {
    try {
      final uri = Uri.parse(url);
      return uri.queryParameters['list'];
    } catch (_) {
      return null;
    }
  }

  /// Returns true if the URL path ends with a known M3U8 file extension.
  ///
  /// This is a **best-effort fast-path hint** based solely on the URL path.
  /// A `.m3u8` extension strongly suggests HLS content, but many M3U8 streams
  /// are served from URLs with no recognisable extension.  For definitive
  /// detection, always check the `Content-Type` response header using
  /// [isM3U8ContentType] after a HEAD/GET request.
  static bool isM3U8Playlist(String url) {
    try {
      final uri = Uri.parse(url);
      final path = uri.path.toLowerCase();
      return path.endsWith('.m3u8') || path.endsWith('.m3u');
    } catch (_) {
      return false;
    }
  }

  // Checks if the Content-Type indicates an M3U8 playlist.
  static bool isM3U8ContentType(String? contentType) {
    if (contentType == null) return false;
    final ct = contentType.toLowerCase().split(';').first.trim();
    return ct == 'application/vnd.apple.mpegurl' ||
        ct == 'audio/mpegurl' ||
        ct == 'application/x-mpegurl' ||
        ct == 'audio/x-mpegurl';
  }
}

// Calculates the elapsed time since [startTime] and returns a human-readable string.
// If [context] is provided, it uses localized strings, otherwise defaults to english.
String calculateProcessTime(DateTime startTime, [BuildContext? context]) {
  final duration = DateTime.now().difference(startTime);
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);
  final milliseconds = duration.inMilliseconds.remainder(1000);

  // Get localized strings or use english as fallback
  String hourStr,
      hoursStr,
      minuteStr,
      minutesStr,
      secondStr,
      secondsStr,
      millisecondStr,
      millisecondsStr,
      andStr;

  if (context != null) {
    final l10n = AppLocalizations.of(context);
    if (l10n != null) {
      hourStr = l10n.hour;
      hoursStr = l10n.hours;
      minuteStr = l10n.minute;
      minutesStr = l10n.minutes;
      secondStr = l10n.second;
      secondsStr = l10n.seconds;
      millisecondStr = l10n.millisecond;
      millisecondsStr = l10n.milliseconds;
      andStr = l10n.and;
    } else {
      // Fallback to english
      hourStr = 'hour';
      hoursStr = 'hours';
      minuteStr = 'minute';
      minutesStr = 'minutes';
      secondStr = 'second';
      secondsStr = 'seconds';
      millisecondStr = 'millisecond';
      millisecondsStr = 'milliseconds';
      andStr = 'and';
    }
  } else {
    // Fallback to english when no context
    hourStr = 'hour';
    hoursStr = 'hours';
    minuteStr = 'minute';
    minutesStr = 'minutes';
    secondStr = 'second';
    secondsStr = 'seconds';
    millisecondStr = 'millisecond';
    millisecondsStr = 'milliseconds';
    andStr = 'and';
  }

  if (hours > 0) {
    final hStr = "$hours ${hours == 1 ? hourStr : hoursStr}";
    final mStr = "$minutes ${minutes == 1 ? minuteStr : minutesStr}";
    return minutes > 0 ? "$hStr $andStr $mStr" : hStr;
  } else if (minutes > 0) {
    final mStr = "$minutes ${minutes == 1 ? minuteStr : minutesStr}";
    final sStr = "$seconds ${seconds == 1 ? secondStr : secondsStr}";
    return seconds > 0 ? "$mStr $andStr $sStr" : mStr;
  } else if (seconds > 0) {
    return "$seconds ${seconds == 1 ? secondStr : secondsStr}";
  } else {
    // Show milliseconds when less than 1 second
    return "$milliseconds ${milliseconds == 1 ? millisecondStr : millisecondsStr}";
  }
}

class FileUtils {
  /// Reserved Windows device names (case-insensitive).
  static const _windowsReservedNames = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM0',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT0',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };

  /// Returns a version of [name] that is safe to use as a filename on
  /// Windows, macOS and Linux.
  ///
  /// - Replaces characters forbidden by Windows / Unix filesystems with [replacement].
  /// - Strips control characters (U+0000–U+001F).
  /// - Removes trailing dots and spaces (disallowed by Windows).
  /// - Prefixes Windows reserved device names with [replacement].
  /// - Trims the result to [maxLength] characters.
  /// - Falls back to `'download'` when the result would otherwise be empty.
  static final _forbiddenCharsRegex = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final _trailingDotsSpacesRegex = RegExp(r'[. ]+$');

  static String sanitizeFilename(
    String name, {
    String replacement = '_',
    int maxLength = 200,
  }) {
    // 1. Replace forbidden characters and control characters.
    var result = name.replaceAll(_forbiddenCharsRegex, replacement);

    // 2. Strip trailing dots and spaces (Windows rejects them).
    result = result.replaceAll(_trailingDotsSpacesRegex, '');

    // 3. Prefix reserved Windows device names to avoid conflicts.
    final stem = result.contains('.')
        ? result.substring(0, result.lastIndexOf('.'))
        : result;
    if (_windowsReservedNames.contains(stem.toUpperCase())) {
      result = '$replacement$result';
    }

    // 4. Enforce maximum length.
    if (result.length > maxLength) {
      result = result.substring(0, maxLength);
    }

    // 5. Fallback for empty result.
    return result.trim().isEmpty ? 'download' : result;
  }
}
