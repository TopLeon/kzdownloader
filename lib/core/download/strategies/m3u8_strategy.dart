import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as stdhttp;
import 'package:rhttp_plus/rhttp_plus.dart';
import 'package:kzdownloader/core/download/logic/speed_tracker.dart';
import 'package:kzdownloader/core/download/strategies/download_strategy.dart';
import 'package:kzdownloader/core/services/settings_service.dart';
import 'package:kzdownloader/core/utils/m3u8_utils.dart';
import 'package:kzdownloader/core/utils/utils.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:path_provider/path_provider.dart';
import 'package:encrypt/encrypt.dart' as encrypt;

/// Strategy for downloading HLS (M3U8) streams.
///
/// Handles master → variant resolution, segment downloading with retries and
/// connection pooling, AES-128 decryption, and concatenation into a single output file.
class M3U8Strategy extends DownloadStrategy {
  bool _isCancelled = false;
  int _completedSegments = 0;
  stdhttp.Client? _httpClient;

  /// Optional: which variant to select from a master playlist (0-indexed).
  /// If null, picks the first (best quality) variant.
  final int? selectedVariantIndex;

  /// Optional per-download overrides (null = use global settings)
  final String? targetDirOverride;
  final int? speedLimitBpsOverride;

  M3U8Strategy(super.taskId, super.db, super.ref,
      {this.selectedVariantIndex,
      this.targetDirOverride,
      this.speedLimitBpsOverride});

  @override
  Future<void> start(
      {String? format, String? quality, bool isAudio = false}) async {
    _isCancelled = false;
    final client = stdhttp.Client();
    _httpClient = client;

    try {
      final task = await db.getTask(taskId);
      if (task == null) throw Exception('Task $taskId not found');

      // Preserve any existing step details (e.g. m3u8_completed on resume)
      Map<String, dynamic> existingDetails = {};
      if (task.stepDetailsJson != null && task.stepDetailsJson!.isNotEmpty) {
        try {
          existingDetails =
              Map<String, dynamic>.from(jsonDecode(task.stepDetailsJson!));
        } catch (_) {}
      }

      // 1. Fetch top-level M3U8
      final topContent = await _fetchContent(task.url);
      var result = M3U8Utils.parseHLS(topContent);
      var currentBaseUrl = task.url;

      // 2. If master playlist, resolve to media playlist (pick selected or best variant)
      if (result.isMasterPlaylist) {
        if (result.variants.isEmpty) {
          throw Exception('Master playlist has no variants');
        }

        final savedVariant = existingDetails['selectedVariantIndex'] as int?;
        final variantIndex = (selectedVariantIndex ?? savedVariant ?? 0)
            .clamp(0, result.variants.length - 1);
        final selectedVariant = result.variants[variantIndex];
        final variantUrl =
            M3U8Utils.resolveUrl(currentBaseUrl, selectedVariant.url);

        debugPrint(
            '[M3U8] Resolved variant #$variantIndex: ${selectedVariant.resolution ?? "unknown"} '
            '(${selectedVariant.bandwidth ?? 0} bps)');

        // Merge variant metadata into stepDetailsJson without clobbering m3u8_completed
        existingDetails.addAll({
          'selectedVariantIndex': variantIndex,
          'resolution': selectedVariant.resolution,
          'bandwidth': selectedVariant.bandwidth,
          'codecs': selectedVariant.codecs,
          'frameRate': selectedVariant.frameRate,
        });
        await db.updateTask(taskId, (t) {
          t.stepDetailsJson = jsonEncode(existingDetails);
        });

        final variantContent = await _fetchContent(variantUrl);
        result = M3U8Utils.parseHLS(variantContent);
        currentBaseUrl = variantUrl;

        // Could still be nested — resolve once more
        if (result.isMasterPlaylist) {
          if (result.variants.isEmpty) {
            throw Exception('Nested master playlist has no variants');
          }
          final innerVariant = result.variants.first;
          final innerUrl =
              M3U8Utils.resolveUrl(currentBaseUrl, innerVariant.url);
          final innerContent = await _fetchContent(innerUrl);
          result = M3U8Utils.parseHLS(innerContent);
          currentBaseUrl = innerUrl;
        }
      }

      // 3. Now we have a media playlist with segments
      if (result.segments.isEmpty) {
        throw Exception('No segments found in media playlist');
      }

      debugPrint('[M3U8] Found ${result.segments.length} segments, '
          'encryption: ${result.encryption?.method ?? "NONE"}');

      // 4. Resolve target directory and output file
      final settings = SettingsService();
      final userPath = targetDirOverride ?? await settings.getDownloadPath();
      final baseDir = userPath ??
          ((await getDownloadsDirectory()) ??
                  await getApplicationDocumentsDirectory())
              .path;

      final taskTitle = task.title ?? _extractPlaylistName(task.url);
      final sanitizedTitle = FileUtils.sanitizeFilename(taskTitle);
      final outputDir = '$baseDir${Platform.pathSeparator}$sanitizedTitle';
      await Directory(outputDir).create(recursive: true);

      final outputPath =
          '$outputDir${Platform.pathSeparator}$sanitizedTitle.ts';

      int completed = (existingDetails['m3u8_completed'] as int?) ?? 0;
      final outputFile = File(outputPath);
      if (completed > 0 && !await outputFile.exists()) {
        completed = 0;
      }
      _completedSegments = completed;

      // Update container task
      await db.updateTask(taskId, (t) {
        t.title ??= taskTitle;
        t.playlistTotalVideos = result.segments.length;
        t.playlistCompletedVideos = completed;
        t.isPlaylistContainer = true;
        t.dirPath = outputDir;
        t.downloadStatus = WorkStatus.running;
      });

      // 5. Fetch encryption key if needed
      Uint8List? encryptionKey;
      Uint8List? encryptionIV;

      if (result.encryption != null &&
          result.encryption!.method == 'AES-128' &&
          result.encryption!.keyUri != null) {
        final keyUrl =
            M3U8Utils.resolveUrl(currentBaseUrl, result.encryption!.keyUri!);
        debugPrint('[M3U8] Fetching encryption key from: $keyUrl');

        final keyHttpResponse = await client
            .get(Uri.parse(keyUrl))
            .timeout(const Duration(seconds: 20));

        if (keyHttpResponse.statusCode == 200) {
          encryptionKey = keyHttpResponse.bodyBytes;
        } else {
          throw Exception(
              'Failed to fetch encryption key: HTTP ${keyHttpResponse.statusCode}');
        }

        if (result.encryption!.iv != null) {
          encryptionIV = _parseIV(result.encryption!.iv!);
        }
      }

      // 6. Download segments sequentially with pooled HTTP client & retries
      final mode = completed > 0 ? FileMode.append : FileMode.write;
      final sink = outputFile.openWrite(mode: mode);

      final globalSpeedLimit = await settings.getGlobalSpeedLimitBps();
      final speedLimitBps = speedLimitBpsOverride ?? globalSpeedLimit;

      final totalSegments = result.segments.length;
      final speedTracker = SpeedTracker()..start();
      int totalBytesDownloaded = 0;

      try {
        for (int i = completed; i < totalSegments && !_isCancelled; i++) {
          final segment = result.segments[i];
          final segmentUrl = M3U8Utils.resolveUrl(currentBaseUrl, segment.url);

          final sw = Stopwatch()..start();
          Uint8List segmentData =
              await _downloadSegmentWithRetry(client, segmentUrl, i);
          sw.stop();

          if (_isCancelled) break;

          totalBytesDownloaded += segmentData.length;
          final currentSpeed = speedTracker.update(totalBytesDownloaded);

          // Throttle: if speed limit is set, delay proportionally
          if (speedLimitBps > 0) {
            final elapsedMs = sw.elapsedMilliseconds.clamp(1, 999999999);
            final expectedMs = (segmentData.length * 1000) ~/ speedLimitBps;
            if (expectedMs > elapsedMs) {
              await Future.delayed(
                  Duration(milliseconds: expectedMs - elapsedMs));
            }
          }

          if (_isCancelled) break;

          // Decrypt if needed (HLS spec uses mediaSequence + segment index when IV is absent)
          if (encryptionKey != null && result.encryption?.method == 'AES-128') {
            segmentData = _decryptSegment(
              segmentData,
              encryptionKey,
              encryptionIV,
              result.mediaSequence + i,
            );
          }

          // Write to output and flush before advancing completed counter
          sink.add(segmentData);
          completed++;
          _completedSegments = completed;

          // Update live UI progress
          updateProgress({
            'progress': completed / totalSegments,
            'downloadSpeed': currentSpeed > 0
                ? SpeedTracker.formatSpeed(currentSpeed)
                : null,
            'childTitle': '${segment.duration?.toStringAsFixed(1) ?? "?"}s',
            'childProgress': completed / totalSegments,
          });

          // Update container in DB periodically (every 10 segments)
          if (completed % 10 == 0 || completed == totalSegments) {
            existingDetails['m3u8_completed'] = completed;
            await db.updateTask(taskId, (container) {
              container.playlistCompletedVideos = completed;
              container.progress = completed / totalSegments;
              container.stepDetailsJson = jsonEncode(existingDetails);
            });
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      if (!_isCancelled) {
        existingDetails['m3u8_completed'] = completed;
        await db.updateTask(taskId, (container) {
          container.downloadStatus = WorkStatus.completed;
          container.progress = 1.0;
          container.completedAt = DateTime.now();
          container.filePath = outputPath;
          container.playlistCompletedVideos = completed;
          container.stepDetailsJson = jsonEncode(existingDetails);
        });
        removeProgress();
      }
    } catch (e) {
      if (_isCancelled) return;
      await handleError(e);
      rethrow;
    } finally {
      client.close();
      if (_httpClient == client) {
        _httpClient = null;
      }
    }
  }

  Future<Uint8List> _downloadSegmentWithRetry(
    stdhttp.Client client,
    String segmentUrl,
    int index, {
    int maxRetries = 4,
  }) async {
    Object? lastError;
    for (int attempt = 0; attempt < maxRetries; attempt++) {
      if (_isCancelled) throw Exception('Download cancelled');
      try {
        final response = await client
            .get(Uri.parse(segmentUrl))
            .timeout(const Duration(seconds: 30));
        if (response.statusCode == 200) {
          return response.bodyBytes;
        }
        lastError = Exception('HTTP ${response.statusCode}');
        // Don't retry permanent client errors (except 429)
        if (response.statusCode >= 400 &&
            response.statusCode < 500 &&
            response.statusCode != 429) {
          break;
        }
      } catch (e) {
        lastError = e;
      }
      if (attempt < maxRetries - 1 && !_isCancelled) {
        await Future.delayed(Duration(milliseconds: 500 * (1 << attempt)));
      }
    }
    throw Exception('Segment $index failed after $maxRetries attempts: $lastError');
  }

  @override
  Future<void> pause() async {
    _isCancelled = true;
    _httpClient?.close();
    _httpClient = null;

    await db.updateTask(taskId, (task) {
      task.downloadStatus = WorkStatus.paused;
      task.playlistCompletedVideos = _completedSegments;

      // Save exact number of written segments to prevent duplication on resume
      Map<String, dynamic> details = {};
      if (task.stepDetailsJson != null && task.stepDetailsJson!.isNotEmpty) {
        try {
          details =
              Map<String, dynamic>.from(jsonDecode(task.stepDetailsJson!));
        } catch (_) {}
      }
      details['m3u8_completed'] = _completedSegments;
      task.stepDetailsJson = jsonEncode(details);
    });
    removeProgress();
  }

  @override
  Future<void> cancel() async {
    _isCancelled = true;
    _httpClient?.close();
    _httpClient = null;
    removeProgress();
  }

  /// Fetches M3U8 content from a URL.
  Future<String> _fetchContent(String url) async {
    const settings = ClientSettings(
      emulator: Emulation.chrome136,
      redirectSettings: RedirectSettings.limited(10),
    );
    final response = await Rhttp.get(url, settings: settings);
    if (response.statusCode != 200) {
      throw Exception('Failed to fetch M3U8: HTTP ${response.statusCode}');
    }
    return response.body;
  }

  /// Decrypts an AES-128 encrypted segment.
  Uint8List _decryptSegment(
    Uint8List data,
    Uint8List key,
    Uint8List? iv,
    int sequenceNumber,
  ) {
    try {
      final encKey = encrypt.Key(key);

      // If no explicit IV, use segment media sequence number as IV (HLS spec RFC 8216)
      final encIV = iv != null
          ? encrypt.IV(iv)
          : encrypt.IV(
              Uint8List(16)..buffer.asByteData().setInt64(8, sequenceNumber));

      final encrypter = encrypt.Encrypter(
          encrypt.AES(encKey, mode: encrypt.AESMode.cbc, padding: null));

      // PKCS7 unpadding is handled manually since we use padding: null
      final decrypted =
          encrypter.decryptBytes(encrypt.Encrypted(data), iv: encIV);

      return _removePKCS7Padding(Uint8List.fromList(decrypted));
    } catch (e) {
      debugPrint('[M3U8] Decryption failed for segment $sequenceNumber: $e');
      // Return raw data as fallback
      return data;
    }
  }

  /// Removes PKCS7 padding from decrypted data.
  Uint8List _removePKCS7Padding(Uint8List data) {
    if (data.isEmpty) return data;
    final padLen = data.last;
    if (padLen > 0 && padLen <= 16 && padLen <= data.length) {
      // Verify all padding bytes are correct
      bool allMatch = true;
      for (int i = data.length - padLen; i < data.length; i++) {
        if (data[i] != padLen) {
          allMatch = false;
          break;
        }
      }
      if (allMatch) {
        return Uint8List.sublistView(data, 0, data.length - padLen);
      }
    }
    return data;
  }

  /// Parses an IV hex string (e.g., 0x43A6D967...) to bytes.
  Uint8List _parseIV(String ivHex) {
    var hex = ivHex;
    if (hex.startsWith('0x') || hex.startsWith('0X')) {
      hex = hex.substring(2);
    }
    // Pad to 32 hex chars (16 bytes)
    hex = hex.padLeft(32, '0');

    final bytes = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < hex.length; i += 2) {
      bytes[i ~/ 2] = int.parse(hex.substring(i, i + 2), radix: 16);
    }
    return bytes;
  }

  /// Extracts a playlist name from the URL path.
  String _extractPlaylistName(String url) {
    try {
      final uri = Uri.parse(url);
      final segments = uri.pathSegments;
      if (segments.isNotEmpty) {
        final last = segments.last;
        if (last.contains('.')) {
          return last.substring(0, last.lastIndexOf('.'));
        }
        return last;
      }
    } catch (_) {}
    return 'M3U8 Video';
  }
}
