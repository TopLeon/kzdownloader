import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kzdownloader/core/services/db_service.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:kzdownloader/models/playlist.dart';
import 'package:kzdownloader/core/download/providers/download_provider.dart';

final playlistListProvider =
    NotifierProvider<PlaylistNotifier, List<Playlist>>(PlaylistNotifier.new);

class PlaylistNotifier extends Notifier<List<Playlist>> {
  late DbService _db;
  StreamSubscription<List<Playlist>>? _subscription;
  bool _disposed = false;

  @override
  List<Playlist> build() {
    _db = ref.watch(dbServiceProvider);
    _disposed = false;

    // Register dispose synchronously so it is never called after an async gap
    ref.onDispose(() {
      _disposed = true;
      _subscription?.cancel();
      _subscription = null;
    });

    _loadPlaylists();
    return [];
  }

  Future<void> _loadPlaylists() async {
    // Ensure Isar is initialized before watching playlists
    await ref.read(dbInitProvider.future);
    if (_disposed) return;

    await _subscription?.cancel();
    _subscription = _db.watchPlaylists().listen((playlists) {
      if (!_disposed) {
        state = playlists;
      }
    });
  }

  Future<Playlist> createPlaylist(String name) async {
    final colors = Playlist.generateRandomGradientColors();
    final playlist = Playlist()
      ..name = name
      ..gradientColor1 = colors[0]
      ..gradientColor2 = colors[1];
    await _db.savePlaylist(playlist);
    return playlist;
  }

  Future<void> deletePlaylist(int id) async {
    await _db.deletePlaylist(id);
  }

  Future<void> renamePlaylist(int id, String newName) async {
    await _db.updatePlaylistName(id, newName);
  }

  Future<void> updatePlaylistImage(int id, String? imagePath) async {
    await _db.updatePlaylistImage(id, imagePath);
  }

  Future<void> addTasksToPlaylist(
      int playlistId, List<DownloadTask> tasks) async {
    await _db.addTasksToPlaylist(playlistId, tasks);
  }

  Future<void> removeTaskFromPlaylist(int playlistId, DownloadTask task) async {
    await _db.removeTaskFromPlaylist(playlistId, task);
  }
}
