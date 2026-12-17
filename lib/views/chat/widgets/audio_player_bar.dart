import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kzdownloader/core/services/audio_player_service.dart';
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import 'package:kzdownloader/l10n/arb/app_localizations.dart';

// Shows audio metadata (thumbnail, progress), and controls for play/pause/stop.
// It appears only when there is an active audio track in [AudioState].
class AudioPlayerBar extends ConsumerStatefulWidget {
  const AudioPlayerBar({super.key});

  @override
  ConsumerState<AudioPlayerBar> createState() => _AudioPlayerBarState();
}

class _AudioPlayerBarState extends ConsumerState<AudioPlayerBar> {
  //bool _isCompact = true;
  bool hovered = false;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(audioStateProvider);
    final l10n = AppLocalizations.of(context)!;

    if (state.currentFilePath == null) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Horizontal compact player bar
    return MouseRegion(
      onEnter: (_) {
        setState(() {
          hovered = true;
        });
      },
      onExit: (_) {
        setState(() {
          hovered = false;
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        margin: const EdgeInsets.only(bottom: 0, left: 14, right: 14),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color:
              hovered ? theme.colorScheme.tertiary : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: colorScheme.primary.withValues(alpha: 0.15), width: 1),
          boxShadow: [
            if (hovered)
              BoxShadow(
                color: colorScheme.shadow.withValues(alpha: 0.05),
                blurRadius: 20,
                offset: const Offset(0, 2),
              )
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: const BorderRadius.all(Radius.circular(4)),
                  child: state.currentThumbnail != null
                      ? Transform.scale(
                          scale: 1.35,
                          child: CachedNetworkImage(
                            imageUrl: state.currentThumbnail!,
                            height: 32,
                            width: 32,
                            fit: BoxFit.cover,
                            filterQuality: FilterQuality.medium,
                            errorWidget: (context, url, error) {
                              return Container(
                                height: 32,
                                width: 32,
                                color: Theme.brightnessOf(context) ==
                                        Brightness.dark
                                    ? Colors.grey[800]
                                    : Colors.grey[500],
                                child: const Icon(Icons.music_note,
                                    size: 18, color: Colors.white54),
                              );
                            },
                          ),
                        )
                      : Container(
                          height: 32,
                          width: 32,
                          color: Theme.brightnessOf(context) == Brightness.dark
                              ? Colors.grey[800]
                              : Colors.grey[500],
                          child: const Icon(Icons.music_note,
                              size: 18, color: Colors.white54),
                        ),
                ),
                const SizedBox(
                  width: 8,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hovered) ...[
                        _MarqueeText(
                          text: state.currentTitle ?? l10n.analyzing,
                          style: GoogleFonts.montserrat(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ] else ...[
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Text(
                            state.currentTitle ?? l10n.analyzing,
                            style: GoogleFonts.montserrat(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                      Text(
                        state.currentChannel ?? l10n.analyzing,
                        style: GoogleFonts.montserrat(
                          fontSize: 12,
                          fontWeight: FontWeight.w400,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () {
                    ref.read(audioStateProvider.notifier).stop();
                    setState(() {
                      hovered = false;
                    });
                  },
                  child: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Progress bar with time labels
            Row(
              children: [
                Text(
                  _formatDuration(state.position),
                  style: GoogleFonts.montserrat(
                    fontSize: 12,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ProgressBar(
                    progress: state.position,
                    total: state.duration,
                    onSeek: (duration) {
                      ref
                          .read(audioPlayerServiceProvider)
                          .player
                          .seek(duration);
                    },
                    timeLabelLocation: TimeLabelLocation.none,
                    progressBarColor: colorScheme.primary,
                    baseBarColor: hovered
                        ? colorScheme.primary.withValues(alpha: 0.2)
                        : colorScheme.primary.withValues(alpha: 0.1),
                    thumbColor: colorScheme.primary,
                    thumbRadius: 0,
                    thumbGlowRadius: 5,
                    barHeight: 3,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatDuration(state.duration),
                  style: GoogleFonts.montserrat(
                    fontSize: 12,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (hovered) const SizedBox(height: 8),

            if (hovered)
              // Controls row
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    onPressed: () {
                      final target = state.position - const Duration(seconds: 10);
                      ref.read(audioPlayerServiceProvider).player.seek(
                            target < Duration.zero ? Duration.zero : target,
                          );
                    },
                    icon: const Icon(Icons.replay_10_rounded),
                    iconSize: 22,
                    color: colorScheme.primary,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    onPressed: () {
                      if (state.isPlaying) {
                        ref.read(audioPlayerServiceProvider).pause();
                      } else {
                        ref.read(audioPlayerServiceProvider).play();
                      }
                    },
                    icon: Icon(
                      state.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    iconSize: 32,
                    color: colorScheme.primary,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    onPressed: () {
                      final target = state.position + const Duration(seconds: 10);
                      final maxDur = state.duration;
                      ref.read(audioPlayerServiceProvider).player.seek(
                            maxDur > Duration.zero && target > maxDur
                                ? maxDur
                                : target,
                          );
                    },
                    icon: const Icon(Icons.forward_10_rounded),
                    iconSize: 22,
                    color: colorScheme.primary,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }
}

// Widget for marquee scrolling text
class _MarqueeText extends StatefulWidget {
  final String text;
  final TextStyle style;

  const _MarqueeText({
    required this.text,
    required this.style,
  });

  @override
  State<_MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<_MarqueeText>
    with SingleTickerProviderStateMixin {
  late ScrollController _scrollController;
  late AnimationController _animationController;
  double _maxScroll = 0.0;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _animationController = AnimationController(
      vsync: this,
      duration:
          const Duration(seconds: 1), // Will be updated based on actual width
    )..addListener(_onTick);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients &&
          _scrollController.position.maxScrollExtent > 0) {
        _startScrolling();
      }
    });
  }

  void _onTick() {
    if (_scrollController.hasClients && _maxScroll > 0) {
      _scrollController.jumpTo(_maxScroll * _animationController.value);
    }
  }

  void _startScrolling() async {
    if (!mounted) return;
    await Future.delayed(const Duration(seconds: 1));
    if (!mounted || !_scrollController.hasClients) return;

    const pixelsPerSecond = 10.0;
    final maxScroll = _scrollController.position.maxScrollExtent;
    if (maxScroll <= 0) return;
    _maxScroll = maxScroll;
    final durationMs = ((maxScroll / pixelsPerSecond) * 1000).round().clamp(500, 600000);

    _animationController.duration = Duration(milliseconds: durationMs);
    _animationController.repeat();
  }

  @override
  void didUpdateWidget(_MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _animationController.stop();
      _animationController.reset();
      _maxScroll = 0.0;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _scrollController.hasClients &&
            _scrollController.position.maxScrollExtent > 0) {
          _startScrolling();
        }
      });
    }
  }

  @override
  void dispose() {
    _animationController.removeListener(_onTick);
    _scrollController.dispose();
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.style.fontSize! * (widget.style.height ?? 1.3),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        controller: _scrollController,
        child: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            overflow: TextOverflow.visible,
          ),
        ),
      ),
    );
  }
}
