import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:kzdownloader/core/download/logic/yt_dlp_service.dart';
import 'package:kzdownloader/core/download/providers/download_provider.dart';
import 'package:kzdownloader/core/download/strategies/download_strategy.dart';
import 'package:kzdownloader/core/services/settings_service.dart';
import 'package:kzdownloader/core/utils/utils.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:path_provider/path_provider.dart';

// Orchestrates multi-video playlist downloads through individual yt-dlp invocations.
class PlaylistStrategy extends DownloadStrategy {
  final YtDlpService _service;
  bool _isCancelled = false;
  final List<Process> _activeProcesses = [];
  final Map<int, double> _activeChildrenProgress = {};

  /// Override the per-playlist concurrency from settings (1-6).
  final int? overrideParallelDownloads;

  /// If non-empty, only download videos at these 0-based indices from the playlist.
  final Set<int> selectedVideoIndices;

  /// Optional per-download overrides (null = use global settings)
  final String? targetDirOverride;
  final int? speedLimitBpsOverride;

  PlaylistStrategy(
    super.taskId,
    super.db,
    super.ref,
    this._service, {
    this.overrideParallelDownloads,
    this.selectedVideoIndices = const {},
    this.targetDirOverride,
    this.speedLimitBpsOverride,
  });

  @override
  Future<void> start(
      {String? format, String? quality, bool isAudio = false}) async {
    _isCancelled = false;

    try {
      final task = await db.getTask(taskId);
      if (task == null) throw Exception('Task $taskId not found');

      final metadata = await _service.getPlaylistMetadata(task.url);
      final videos = metadata['videos'] as List<Map<String, dynamic>>? ?? [];

      // Update container task
      task.title ??= metadata['title'] ?? 'Playlist';
      task.thumbnail ??= metadata['thumbnail'];
      task.playlistTotalVideos = videos.length;
      task.playlistCompletedVideos = 0;
      task.isPlaylistContainer = true;
      task.downloadStatus = WorkStatus.running;
      await db.saveTask(task);

      // Resolve target directory: per-download override first, then global
      final settings = SettingsService();
      final userPath = targetDirOverride ?? await settings.getDownloadPath();
      final baseDir = userPath ??
          ((await getDownloadsDirectory()) ??
                  await getApplicationDocumentsDirectory())
              .path;

      final playlistDir =
          '$baseDir${Platform.pathSeparator}${FileUtils.sanitizeFilename(task.title ?? "Playlist")}';
      await Directory(playlistDir).create(recursive: true);

      task.dirPath = playlistDir;
      await db.saveTask(task);

      // Filter videos by selected indices (if any specific selection was made)
      final List<Map<String, dynamic>> videosToDownload;
      if (selectedVideoIndices.isNotEmpty) {
        videosToDownload = [
          for (int i = 0; i < videos.length; i++)
            if (selectedVideoIndices.contains(i)) videos[i],
        ];
      } else {
        videosToDownload = videos;
      }

      // Process videos using a continuous worker pool (no idle slots waiting for slow batch items)
      int completed = 0;
      int failed = 0;
      final settingsConcurrency = await settings.getMaxConcurrentDownloads();
      final concurrency =
          (overrideParallelDownloads ?? settingsConcurrency).clamp(1, 8);

      // Fetch shared settings/paths once instead of per-video
      final globalLimit = await settings.getGlobalSpeedLimitBps();
      final childSpeedLimit = speedLimitBpsOverride ?? globalLimit;
      final appTempDir = await getTemporaryDirectory();
      final resolvedFormat = _resolveFormat(format, isAudio: isAudio);
      final resolvedQuality = _resolveQuality(quality);

      // Update total so progress bar reflects the actual download count
      await db.updateTask(taskId, (t) {
        t.playlistTotalVideos = videosToDownload.length;
      });

      final existingChildren = await db.getTasksByPlaylistParent(taskId);
      final existingByUrl = <String, DownloadTask>{
        for (final c in existingChildren) c.url: c,
      };

      int nextVideoIndex = 0;

      Future<void> runWorker() async {
        while (!_isCancelled) {
          final currentIdx = nextVideoIndex++;
          if (currentIdx >= videosToDownload.length) return;

          final video = videosToDownload[currentIdx];
          final videoUrl =
              video['url'] as String? ?? video['webpage_url'] as String?;
          if (videoUrl == null) continue;

          DownloadTask? childTask = existingByUrl[videoUrl];

          if (childTask != null &&
              childTask.downloadStatus == WorkStatus.completed) {
            completed++;
            await _persistContainerProgress(completed, videosToDownload.length);
            continue; // Skip already completed
          }

          if (childTask == null) {
            String? childThumbnail = video['thumbnail'] as String?;
            if (childThumbnail == null && video['thumbnails'] is List) {
              final thumbs = video['thumbnails'] as List;
              if (thumbs.isNotEmpty && thumbs.last is Map) {
                childThumbnail = thumbs.last['url'] as String?;
              }
            }

            childTask = DownloadTask()
              ..url = videoUrl
              ..provider = task.provider
              ..title = video['title'] ?? 'Video'
              ..thumbnail = childThumbnail
              ..channelName = video['channel'] ?? video['uploader']
              ..category = task.category
              ..playlistParentId = taskId;
          }

          childTask.downloadStatus = WorkStatus.running;
          await db.saveTask(childTask);
          final childId = childTask.id;
          final childTitle = childTask.title;

          try {
            final childFilename =
                FileUtils.sanitizeFilename(childTitle ?? "Video");
            final ext = resolvedFormat.name;
            final expectedChildPath =
                '$playlistDir${Platform.pathSeparator}$childFilename.$ext';

            final process = await _service.startDownload(
              videoUrl,
              playlistDir,
              format: resolvedFormat,
              quality: resolvedQuality,
              tempPath: appTempDir.path,
              customFilename: childFilename,
              limitRateBps: childSpeedLimit,
            );

            _activeProcesses.add(process);

            final stdoutSub = process.stdout
                .transform(const Utf8Decoder(allowMalformed: true))
                .transform(const LineSplitter())
                .listen((line) {
              final l = line.trim();
              if (l.isEmpty) return;
              final progress = _service.parseProgress(l);
              if (progress != null) {
                final childProgress = (progress['progress'] ?? 0.0) / 100.0;

                _activeChildrenProgress[childId] = childProgress;
                double runningSum = 0.0;
                for (final val in _activeChildrenProgress.values) {
                  runningSum += val;
                }

                // Update parent container with overall progress
                updateProgress({
                  'progress':
                      ((completed + runningSum) / videosToDownload.length)
                          .clamp(0.0, 1.0),
                  'downloadSpeed': progress['speed'],
                  'childTitle': childTitle,
                  'childProgress': childProgress,
                });

                // Update individual child task so its UI row updates
                try {
                  final notifier =
                      ref.read(activeDownloadProgressProvider.notifier);
                  notifier.update(childId, {
                    'progress': childProgress,
                    'downloadSpeed': progress['speed'],
                    'eta': progress['eta'],
                    'totalSize': progress['totalSize'],
                  });
                } catch (_) {}
              }
            });

            // Always drain stderr so OS pipe buffers never deadlock the child process
            final stderrSub = process.stderr
                .transform(const Utf8Decoder(allowMalformed: true))
                .transform(const LineSplitter())
                .listen((line) {
              if (!_isCancelled && line.isNotEmpty) {
                debugPrint('yt-dlp playlist child stderr: $line');
              }
            });

            final exitCode = await process.exitCode;
            await stdoutSub.cancel();
            await stderrSub.cancel();
            _activeProcesses.remove(process);
            _activeChildrenProgress.remove(childId);

            if (_isCancelled) return;

            try {
              ref.read(activeDownloadProgressProvider.notifier).remove(childId);
            } catch (_) {}

            String? finalFilePath;
            if (exitCode == 0) {
              if (await File(expectedChildPath).exists()) {
                finalFilePath = expectedChildPath;
              } else {
                finalFilePath =
                    await _findChildFile(playlistDir, childFilename) ??
                        expectedChildPath;
              }
            }

            await db.updateTask(childId, (child) {
              child.downloadStatus =
                  exitCode == 0 ? WorkStatus.completed : WorkStatus.failed;
              child.progress = exitCode == 0 ? 1.0 : 0.0;
              if (exitCode == 0) {
                child.dirPath = playlistDir;
                child.filePath = finalFilePath;
              }
            });

            if (exitCode == 0) {
              completed++;
            } else {
              failed++;
            }
            await _persistContainerProgress(completed, videosToDownload.length);
          } catch (e) {
            failed++;
            _activeChildrenProgress.remove(childId);
            try {
              ref.read(activeDownloadProgressProvider.notifier).remove(childId);
            } catch (_) {}
            if (!_isCancelled) {
              await db.updateTask(childId, (child) {
                child.downloadStatus = WorkStatus.failed;
                child.errorMessage = e.toString();
              });
            }
            debugPrint('Playlist child download failed: $e');
          }
        }
      }

      final workerCount = concurrency.clamp(1, videosToDownload.isEmpty ? 1 : videosToDownload.length);
      await Future.wait(List.generate(workerCount, (_) => runWorker()));

      if (!_isCancelled) {
        if (completed == 0 && failed > 0) {
          throw Exception('All $failed playlist items failed to download');
        }
        await db.updateTask(taskId, (container) {
          container.downloadStatus = WorkStatus.completed;
          container.playlistCompletedVideos = completed;
          container.progress = 1.0;
          container.completedAt = DateTime.now();
        });
        removeProgress();
      }
    } catch (e) {
      if (_isCancelled) return;
      await handleError(e);
      rethrow;
    }
  }

  Future<void> _persistContainerProgress(int completed, int total) async {
    await db.updateTask(taskId, (container) {
      container.playlistCompletedVideos = completed;
      container.progress = total > 0 ? completed / total : 0.0;
    });
  }

  // Scan directory for a file matching the base name (in case yt-dlp chose a different extension)
  Future<String?> _findChildFile(String dir, String baseName) async {
    try {
      final directory = Directory(dir);
      await for (final entity in directory.list()) {
        if (entity is File) {
          final name = entity.path.split(Platform.pathSeparator).last;
          if (name.startsWith(baseName)) {
            return entity.path;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  DownloadFormat _resolveFormat(String? format, {bool isAudio = false}) {
    switch (format?.toLowerCase()) {
      case 'mp4':
        return DownloadFormat.mp4;
      case 'mkv':
        return DownloadFormat.mkv;
      case 'mp3':
        return DownloadFormat.mp3;
      case 'm4a':
        return DownloadFormat.m4a;
      case 'ogg':
        return DownloadFormat.ogg;
      default:
        return isAudio ? DownloadFormat.mp3 : DownloadFormat.mp4;
    }
  }

  DownloadQuality _resolveQuality(String? quality) {
    switch (quality?.toLowerCase()) {
      case 'best':
        return DownloadQuality.best;
      case 'high':
      case '1080':
      case '1080p':
        return DownloadQuality.p1080;
      case 'medium':
      case '720':
      case '720p':
        return DownloadQuality.p720;
      case 'low':
      case '480':
      case '480p':
        return DownloadQuality.p480;
      case '1440':
      case '1440p':
        return DownloadQuality.p1440;
      case '2160':
      case '2160p':
      case '4k':
        return DownloadQuality.p2160;
      default:
        return DownloadQuality.best;
    }
  }

  void _killProcess(Process? process) {
    if (process == null) return;
    try {
      if (Platform.isWindows) {
        Process.runSync(
            'taskkill', ['/F', '/T', '/PID', process.pid.toString()]);
      } else {
        process.kill(ProcessSignal.sigkill);
      }
    } catch (_) {}
  }

  @override
  Future<void> pause() async {
    _isCancelled = true;
    for (var p in List<Process>.of(_activeProcesses)) {
      _killProcess(p);
    }
    _activeProcesses.clear();
    _activeChildrenProgress.clear();

    await db.updateTask(taskId, (task) {
      task.downloadStatus = WorkStatus.paused;
    });

    final children = await db.getTasksByPlaylistParent(taskId);
    final unfinishedIds = <int>[];
    for (var child in children) {
      if (!child.downloadStatus.isFinished) {
        unfinishedIds.add(child.id);
        try {
          ref.read(activeDownloadProgressProvider.notifier).remove(child.id);
        } catch (_) {}
      }
    }
    if (unfinishedIds.isNotEmpty) {
      await db.updateTasksBatch(unfinishedIds, (child) {
        child.downloadStatus = WorkStatus.paused;
      });
    }
    removeProgress();
  }

  @override
  Future<void> cancel() async {
    _isCancelled = true;
    for (var p in List<Process>.of(_activeProcesses)) {
      _killProcess(p);
    }
    _activeProcesses.clear();
    _activeChildrenProgress.clear();
    removeProgress();
  }
}
