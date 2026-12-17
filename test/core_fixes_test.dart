import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kzdownloader/core/download/logic/speed_tracker.dart';
import 'package:kzdownloader/core/download/strategies/download_manager.dart';
import 'package:kzdownloader/core/utils/checksum_verifier.dart';
import 'package:kzdownloader/core/utils/download_helper.dart';
import 'package:kzdownloader/core/utils/m3u8_utils.dart';
import 'package:kzdownloader/core/utils/utils.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('UrlUtils domain matching', () {
    test('does not misclassify domains containing x.com substring as yt-dlp', () {
      expect(UrlUtils.detectProvider('https://www.dropbox.com/s/file.zip'), 'http');
      expect(UrlUtils.detectProvider('https://box.com/shared/test.iso'), 'http');
      expect(UrlUtils.detectProvider('https://cdn.linux.com/kernel.tar.xz'), 'http');
      expect(UrlUtils.detectProvider('https://netflix.com/watch/123'), 'http');
      expect(UrlUtils.detectProvider('https://friday.ly/archive.zip'), 'http');
    });

    test('matches exact and subdomain yt-dlp hosts accurately', () {
      expect(UrlUtils.detectProvider('https://x.com/user/status/123'), 'yt-dlp');
      expect(UrlUtils.detectProvider('https://www.x.com/user/status/123'), 'yt-dlp');
      expect(UrlUtils.detectProvider('https://www.youtube.com/watch?v=abc'), 'yt-dlp');
      expect(UrlUtils.detectProvider('https://youtu.be/abc'), 'yt-dlp');
      expect(UrlUtils.detectProvider('https://m.soundcloud.com/artist/track'), 'yt-dlp');
    });

    test('extractDisplayHost handles malformed URLs safely', () {
      expect(UrlUtils.extractDisplayHost('https://www.youtube.com/watch?v=1'), 'youtube.com');
      expect(UrlUtils.extractDisplayHost('not-a-valid-url'), 'not-a-valid-url');
      expect(UrlUtils.extractDisplayHost(''), '');
    });

    test('detectCategory checks host instead of substring in query params', () {
      expect(
        UrlUtils.detectCategory('https://example.com/file.zip?ref=youtube.com'),
        TaskCategory.generic,
      );
      expect(
        UrlUtils.detectCategory('https://www.youtube.com/watch?v=123&list=PL123'),
        TaskCategory.playlist,
      );
      expect(
        UrlUtils.detectCategory('https://www.youtube.com/watch?v=123'),
        TaskCategory.video,
      );
      expect(
        UrlUtils.detectCategory('https://soundcloud.com/artist/song'),
        TaskCategory.music,
      );
    });
  });

  group('M3U8Utils HLS parsing and URL resolution', () {
    test('preserves query strings on relative URLs (RFC 3986)', () {
      expect(
        M3U8Utils.resolveUrl(
          'https://cdn.example.com/hls/v1/playlist.m3u8?session=old',
          'seg_001.ts?token=abc&exp=999',
        ),
        'https://cdn.example.com/hls/v1/seg_001.ts?token=abc&exp=999',
      );
      expect(
        M3U8Utils.resolveUrl(
          'https://cdn.example.com/hls/v1/playlist.m3u8',
          '/keys/aes.key?auth=1',
        ),
        'https://cdn.example.com/keys/aes.key?auth=1',
      );
      expect(
        M3U8Utils.resolveUrl(
          'https://cdn.example.com/hls/v1/playlist.m3u8',
          '../shared/seg.ts',
        ),
        'https://cdn.example.com/hls/shared/seg.ts',
      );
    });

    test('parses #EXT-X-MEDIA-SEQUENCE and #EXT-X-KEY:METHOD=NONE', () {
      const playlist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-MEDIA-SEQUENCE:42
#EXT-X-KEY:METHOD=AES-128,URI="key.bin"
#EXTINF:6.0,
seg42.ts
#EXT-X-KEY:METHOD=NONE
#EXTINF:6.0,
seg43.ts
''';
      final result = M3U8Utils.parseHLS(playlist);
      expect(result.isMasterPlaylist, isFalse);
      expect(result.mediaSequence, 42);
      expect(result.segments.length, 2);
      expect(result.encryption, isNull);
    });
  });

  group('ChecksumVerifier streaming verification', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kz_checksum_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('computes accurate MD5 and SHA256 using streaming isolate', () async {
      final file = File('${tempDir.path}/sample.txt');
      await file.writeAsBytes(utf8.encode('hello world'));

      final md5Hash = await ChecksumVerifier.computeChecksum(file.path, 'md5');
      final sha256Hash =
          await ChecksumVerifier.computeChecksum(file.path, 'sha256');

      expect(md5Hash, '5eb63bbbe01eeed093cb22bb8f5acdc3');
      expect(
        sha256Hash,
        'b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9',
      );
      expect(
        await ChecksumVerifier.verify(file.path, md5Hash.toUpperCase(), 'md5'),
        'match',
      );
      expect(
        await ChecksumVerifier.verify(file.path, '0' * 32, 'md5'),
        'mismatch',
      );
    });
  });

  group('DownloadHelper formatting safety', () {
    test('handles zero, negative, NaN, Infinity, and large byte values', () {
      expect(DownloadHelper.formatBytes(0), '0 B');
      expect(DownloadHelper.formatBytes(-50), '0 B');
      expect(DownloadHelper.formatBytes(1024), '1.00 KB');
      expect(DownloadHelper.formatSpeed(double.nan), '0 B/s');
      expect(DownloadHelper.formatSpeed(double.infinity), '0 B/s');
      expect(DownloadHelper.formatSpeed(-10), '0 B/s');
    });
  });

  group('SpeedTracker edge cases', () {
    test('handles update before start and decays speed on stall', () async {
      final tracker = SpeedTracker(emaAlpha: 0.5);
      expect(tracker.update(1024), 0.0);

      await Future.delayed(const Duration(milliseconds: 350));
      final speed1 = tracker.update(1024 + 100 * 1024);
      expect(speed1, greaterThan(0));

      await Future.delayed(const Duration(milliseconds: 350));
      final speedStalled = tracker.update(1024 + 100 * 1024);
      expect(speedStalled, lessThan(speed1));
    });
  });

  group('DownloadManager concurrency and error cleanup', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'max_concurrent_global_downloads': 2,
      });
    });

    test('deduplicates concurrent enqueues and releases slot on throw', () async {
      final manager = DownloadManager();
      int starts = 0;

      // Concurrent enqueue for same task ID must only run once
      final c1 = Completer<void>();
      final f1 = manager.enqueue(1, () async {
        starts++;
        await c1.future;
      });
      final f2 = manager.enqueue(1, () async {
        starts++;
      });

      // Second task throws -> must release its concurrency slot cleanly
      await manager.enqueue(2, () async {
        throw Exception('boom');
      });

      expect(manager.runningCount, 1);
      expect(starts, 1);

      c1.complete();
      await Future.wait([f1, f2]);
      manager.onComplete(1);
      expect(manager.runningCount, 0);
    });
  });

  group('RandomAccessFile FileMode.append random seek check', () {
    test('verifies whether FileMode.append writes at setPosition offset', () async {
      final tempDir = await Directory.systemTemp.createTemp('kz_raf_test_');
      try {
        final f = File('${tempDir.path}/data.bin');
        await f.writeAsBytes([1, 2, 3, 4, 5, 6, 7, 8]);

        final raf = await f.open(mode: FileMode.append);
        await raf.setPosition(2);
        await raf.writeFrom([99, 100]);
        await raf.close();

        final result = await f.readAsBytes();
        expect(result, [1, 2, 99, 100, 5, 6, 7, 8]);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
