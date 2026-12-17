import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kzdownloader/models/download_task.dart';
import 'package:kzdownloader/core/download/providers/download_provider.dart';
import 'package:kzdownloader/core/utils/utils.dart';
import 'package:kzdownloader/views/chat/widgets/rainbow.dart';
import 'package:kzdownloader/views/widgets/confirm_dialog.dart';
import 'package:ultimate_flutter_icons/ficon.dart';
import 'package:ultimate_flutter_icons/icons/ri.dart';
import 'package:open_file/open_file.dart';
import 'package:kzdownloader/l10n/arb/app_localizations.dart';

// Card widget for YouTube playlists (non-expandable, tap to open detail pane).
class YouTubePlaylistCard extends ConsumerStatefulWidget {
  final DownloadTask playlist;
  final VoidCallback? onTap;
  final bool isSelected;

  const YouTubePlaylistCard({
    super.key,
    required this.playlist,
    this.onTap,
    required this.isSelected,
  });

  @override
  ConsumerState<YouTubePlaylistCard> createState() =>
      _YouTubePlaylistCardState();
}

class _YouTubePlaylistCardState extends ConsumerState<YouTubePlaylistCard> {
  bool _isHovered = false;

  Future<void> _openFolder() async {
    if (widget.playlist.dirPath != null) {
      await OpenFile.open(widget.playlist.dirPath);
    }
  }

  /// True when the container is an HLS/M3U8 playlist (not a YouTube playlist).
  /// Relies on [DownloadTask.isPlaylistContainer] set by M3U8Strategy at runtime,
  /// which is reliable regardless of whether the source URL has an .m3u8 extension.
  bool get _isM3U8 =>
      widget.playlist.isPlaylistContainer &&
      !UrlUtils.isYouTubePlaylist(widget.playlist.url);

  /// Parse variant metadata from stepDetailsJson (stored by M3U8Strategy)
  Map<String, dynamic>? get _variantMeta {
    final json = widget.playlist.stepDetailsJson;
    if (json == null || json.isEmpty) return null;
    try {
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  void _copyLink() {
    final l10n = AppLocalizations.of(context)!;
    Clipboard.setData(ClipboardData(text: widget.playlist.url));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.linkCopiedToClipboard),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _confirmDelete() {
    final l10n = AppLocalizations.of(context)!;
    showConfirmDialog(
      context,
      title: l10n.deletePlaylist,
      content: l10n.deletePlaylistConfirmMessage,
      onConfirm: () async {
        await ref
            .read(downloadListProvider.notifier)
            .deleteTask(widget.playlist.id);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final hoverColor = isDark
        ? Colors.white.withValues(alpha: 0.05)
        : Colors.black.withValues(alpha: 0.05);

    final baseColor = widget.isSelected
        ? colorScheme.tertiary
        : Theme.of(context).scaffoldBackgroundColor;

    // Watch only this playlist's live progress entry
    final live = ref.watch(
      activeDownloadProgressProvider.select((m) => m[widget.playlist.id]),
    );
    final variantMeta = _isM3U8 ? _variantMeta : null;
    final effectiveProgress =
        (live?['progress'] as num?)?.toDouble() ?? widget.playlist.progress;

    // Consider downloading active if status is 'downloading' OR if there's live progress data
    final isDownloading =
        widget.playlist.downloadStatus == WorkStatus.running || live != null;

    // Determine border color based on status
    Color borderColor = colorScheme.primary.withValues(alpha: 0.15);
    if (widget.playlist.downloadStatus == WorkStatus.failed) {
      borderColor = colorScheme.error.withValues(alpha: 0.5);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          if (widget.isSelected)
            Container(
              width: 6,
              height: 40,
              decoration: BoxDecoration(
                color: colorScheme.primary,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(12),
                  bottomLeft: Radius.circular(12),
                ),
              ),
            ),
          Expanded(
            child: MouseRegion(
              onEnter: (_) => setState(() => _isHovered = true),
              onExit: (_) => setState(() => _isHovered = false),
              child: RainbowAnimatedBorderForever(
                disabled: !isDownloading,
                borderRadius: 16,
                child: Container(
                  decoration: BoxDecoration(
                    color: _isHovered
                        ? Color.alphaBlend(hoverColor, baseColor)
                        : baseColor,
                    borderRadius: BorderRadius.circular(16),
                    border: (widget.isSelected ||
                            widget.playlist.downloadStatus == WorkStatus.failed)
                        ? Border.all(color: borderColor, width: 1)
                        : null,
                  ),
                  child: InkWell(
                    onTap: widget.onTap,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Stack(
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Thumbnail
                              Container(
                                width: 120,
                                height: 68,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.1)
                                      : colorScheme.surfaceContainerHighest,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (widget.playlist.thumbnail != null)
                                        CachedNetworkImage(
                                          imageUrl: widget.playlist.thumbnail!,
                                          fit: BoxFit.cover,
                                          errorWidget: (context, url, error) =>
                                              _buildPlaceholder(colorScheme),
                                        )
                                      else
                                        _buildPlaceholder(colorScheme),
                                      Container(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              Colors.black.withValues(alpha: 0.3),
                                              Colors.black.withValues(alpha: 0.6),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const Center(
                                        child: FIcon(
                                          RI.RiPlayListFill,
                                          color: Colors.white,
                                          size: 32,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 16),

                              // Playlist info
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Title
                                    Text(
                                      widget.playlist.title ?? l10n.playlist,
                                      style: GoogleFonts.montserrat(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          height: 1.2,
                                          wordSpacing: 0.2,
                                          letterSpacing: 0.1),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),

                                    // Channel
                                    if (widget.playlist.channelName != null)
                                      Text(
                                        '${UrlUtils.extractDisplayHost(widget.playlist.url)} - ${widget.playlist.channelName!}',
                                        style: GoogleFonts.montserrat(
                                            fontSize: 12,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurfaceVariant),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),

                                    // Video info and status
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Row(
                                        children: [
                                          if (_isM3U8) ...[
                                            // M3U8 badge
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 6, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: colorScheme.primary
                                                    .withValues(alpha: 0.15),
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                'HLS',
                                                style: GoogleFonts.montserrat(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  color: colorScheme.primary,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            // Resolution from variant metadata
                                            if (variantMeta?['resolution'] !=
                                                null) ...[
                                              Text(
                                                variantMeta!['resolution']
                                                    as String,
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: colorScheme
                                                        .onSurfaceVariant),
                                              ),
                                              const SizedBox(width: 6),
                                            ],
                                            // FPS
                                            if (variantMeta?['frameRate'] !=
                                                null) ...[
                                              Text(
                                                '${(variantMeta!['frameRate'] as num).toStringAsFixed(0)}fps',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: colorScheme
                                                        .onSurfaceVariant),
                                              ),
                                              const SizedBox(width: 6),
                                            ],
                                            // Segment progress
                                            if (widget.playlist
                                                        .playlistTotalVideos !=
                                                    null &&
                                                widget.playlist
                                                        .playlistTotalVideos! >
                                                    0)
                                              Text(
                                                '${widget.playlist.playlistCompletedVideos ?? 0}/${widget.playlist.playlistTotalVideos} seg',
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: colorScheme
                                                        .onSurfaceVariant),
                                              ),
                                          ] else ...[
                                            // YT playlist info (original)
                                            FIcon(RI.RiPlayListLine,
                                                size: 12,
                                                color:
                                                    colorScheme.onSurfaceVariant),
                                            const SizedBox(width: 4),
                                            Text(
                                              l10n.playlist,
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: colorScheme
                                                      .onSurfaceVariant),
                                            ),
                                            const SizedBox(width: 8),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),

                                    if (isDownloading)

                                      // Progress bar
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(4),
                                        child: LinearProgressIndicator(
                                          value:
                                              effectiveProgress.clamp(0.0, 1.0),
                                          backgroundColor: colorScheme.primary
                                              .withValues(alpha: 0.2),
                                          minHeight: 3,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),

                          // Hover action buttons
                          if (_isHovered)
                            Positioned(
                              right: 0,
                              top: 0,
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 200),
                                opacity: _isHovered ? 1.0 : 0.0,
                                child: Container(
                                  padding:
                                      const EdgeInsets.only(left: 80, right: 0),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Color.alphaBlend(hoverColor, baseColor)
                                            .withValues(alpha: 0.0),
                                        Color.alphaBlend(hoverColor, baseColor),
                                        Color.alphaBlend(hoverColor, baseColor),
                                      ],
                                      stops: const [0.0, 0.5, 1.0],
                                      begin: Alignment.centerLeft,
                                      end: Alignment.centerRight,
                                    ),
                                  ),
                                  alignment: Alignment.centerRight,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (widget.playlist.dirPath != null)
                                        IconButton(
                                          icon:
                                              const FIcon(RI.RiFolderOpenLine),
                                          onPressed: _openFolder,
                                          tooltip: l10n.openFolderTooltip,
                                          style: IconButton.styleFrom(
                                            shape: CircleBorder(
                                                side: BorderSide(
                                                    width: 1,
                                                    color: colorScheme.primary
                                                        .withValues(alpha: 0.15))),
                                            backgroundColor:
                                                colorScheme.tertiary,
                                            foregroundColor:
                                                colorScheme.primary,
                                          ),
                                        ),
                                      // Pause / Resume button
                                      if (isDownloading)
                                        IconButton(
                                          icon: const FIcon(RI.RiPauseFill),
                                          onPressed: () => ref
                                              .read(
                                                  downloadListProvider.notifier)
                                              .pauseTask(widget.playlist.id),
                                          tooltip: l10n.actionPause,
                                          style: IconButton.styleFrom(
                                            shape: CircleBorder(
                                                side: BorderSide(
                                                    width: 1,
                                                    color: colorScheme.primary
                                                        .withValues(alpha: 0.15))),
                                            backgroundColor:
                                                colorScheme.tertiary,
                                            foregroundColor:
                                                colorScheme.primary,
                                          ),
                                        )
                                      else if (widget.playlist.downloadStatus ==
                                          WorkStatus.paused)
                                        IconButton(
                                          icon: const FIcon(RI.RiPlayFill),
                                          onPressed: () => ref
                                              .read(
                                                  downloadListProvider.notifier)
                                              .resumeTask(widget.playlist.id),
                                          tooltip: l10n.actionResume,
                                          style: IconButton.styleFrom(
                                            shape: CircleBorder(
                                                side: BorderSide(
                                                    width: 1,
                                                    color: colorScheme.primary
                                                        .withValues(alpha: 0.15))),
                                            backgroundColor:
                                                colorScheme.tertiary,
                                            foregroundColor:
                                                colorScheme.primary,
                                          ),
                                        ),
                                      const SizedBox(width: 6),
                                      IconButton(
                                        icon: const FIcon(RI.RiLinkM),
                                        onPressed: _copyLink,
                                        tooltip: "Copia Link",
                                        style: IconButton.styleFrom(
                                          shape: CircleBorder(
                                              side: BorderSide(
                                                  width: 1,
                                                  color: colorScheme.primary
                                                      .withValues(alpha: 0.15))),
                                          backgroundColor: colorScheme.tertiary,
                                          foregroundColor: colorScheme.primary,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      IconButton(
                                        icon: FIcon(
                                          RI.RiDeleteBinLine,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .error,
                                        ),
                                        onPressed: _confirmDelete,
                                        tooltip: "Elimina",
                                        style: IconButton.styleFrom(
                                          backgroundColor: colorScheme.tertiary,
                                          shape: CircleBorder(
                                              side: BorderSide(
                                                  width: 1,
                                                  color: colorScheme.primary
                                                      .withValues(alpha: 0.15))),
                                          foregroundColor: colorScheme.error,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaceholder(ColorScheme colorScheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      color: isDark
          ? Colors.white.withValues(alpha: 0.1)
          : colorScheme.surfaceContainerHighest,
      child: Center(
        child: FIcon(
          RI.RiPlayListLine,
          color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
          size: 32,
        ),
      ),
    );
  }
}
