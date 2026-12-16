part of 'video_player_screen.dart';

extension _PlayerControls on _VideoPlayerScreenState {
  Widget _buildTopHud() {
    return Positioned(
      top: 16,
      left: 20,
      right: 20,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            SmokedGlassPanel(
              borderRadius: BorderRadius.circular(99),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        widget.episode.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            SmokedGlassPanel(
              borderRadius: BorderRadius.circular(99),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 1-Tap Auto-Retime Quick Action
                  if (_secondaryCues.isNotEmpty && _primaryCues.isNotEmpty)
                    TextButton.icon(
                      onPressed: _retiming ? null : _runAutoRetime,
                      style: TextButton.styleFrom(
                        foregroundColor: KyomiColors.highlightGold,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: _retiming
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_fix_high_rounded, size: 17),
                      label: const Text(
                        'Auto-Retime',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  // Secondary English Peek Toggle
                  if (_secondaryCues.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        _updateUi(
                          () => _showEnglishSecondary = !_showEnglishSecondary,
                        );
                        _scheduleHudHide();
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: _showEnglishSecondary
                            ? KyomiColors.accent
                            : KyomiColors.textSecondary,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      child: Text(
                        _showEnglishSecondary ? 'EN: ON' : 'Peek EN',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Subtitle Size, Sync & Tracks',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openSubtitleSettingsSheet,
                    icon: const Icon(Icons.subtitles_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Audio Track & Speed',
                    visualDensity: VisualDensity.compact,
                    onPressed: _openAudioAndSpeedSheet,
                    icon: const Icon(Icons.tune_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Live Transcript',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      _updateUi(() => _transcriptOpen = !_transcriptOpen);
                    },
                    icon: Icon(
                      Icons.menu_book_rounded,
                      size: 20,
                      color: _transcriptOpen
                          ? KyomiColors.accent
                          : KyomiColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomHud() {
    final posMs = _position.inMilliseconds;
    final durMs = _duration.inMilliseconds;
    final sliderMax = durMs > 0 ? durMs.toDouble() : 1.0;
    final sliderVal = posMs.clamp(0, durMs > 0 ? durMs : 1).toDouble();

    return Positioned(
      left: 24,
      right: 24,
      bottom: 14,
      child: SafeArea(
        key: _bottomHudKey,
        top: false,
        child: SmokedGlassPanel(
          borderRadius: BorderRadius.circular(20),
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    _formatTime(_position),
                    style: const TextStyle(
                      fontSize: 12,
                      color: KyomiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6.5,
                        ),
                      ),
                      child: Slider(
                        value: sliderVal,
                        min: 0,
                        max: sliderMax,
                        onChanged: (v) {
                          _hudHideTimer?.cancel();
                          _player.seek(Duration(milliseconds: v.round()));
                        },
                        onChangeEnd: (_) => _scheduleHudHide(),
                      ),
                    ),
                  ),
                  Text(
                    _formatTime(_duration),
                    style: const TextStyle(
                      fontSize: 12,
                      color: KyomiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Subtitle Offset Pill
                  if (_subtitleOffsetMs != 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        'Sub ${_subtitleOffsetMs > 0 ? "+" : ""}${(_subtitleOffsetMs / 1000).toStringAsFixed(1)}s',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: KyomiColors.highlightGold,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Previous Subtitle Line',
                    onPressed: () => _jumpRelativeSubtitleLine(-1),
                    icon: const Icon(Icons.skip_previous_rounded, size: 26),
                  ),
                  IconButton(
                    tooltip: 'Replay Current Line',
                    onPressed: () => _jumpRelativeSubtitleLine(0),
                    icon: const Icon(Icons.replay_rounded, size: 22),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: () {
                      _player.playOrPause();
                      _scheduleHudHide();
                    },
                    iconSize: 36,
                    icon: Icon(
                      _isPlaying
                          ? Icons.pause_circle_filled_rounded
                          : Icons.play_circle_filled_rounded,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Next Subtitle Line',
                    onPressed: () => _jumpRelativeSubtitleLine(1),
                    icon: const Icon(Icons.skip_next_rounded, size: 26),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTranscriptDrawer(SubtitleCue? activeCue) {
    return Positioned(
      top: 74,
      bottom: 96,
      right: 20,
      width: 340,
      child: SmokedGlassPanel(
        borderRadius: BorderRadius.circular(18),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
              child: Row(
                children: [
                  Text(
                    'Transcript (${_primaryCues.length})',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _updateUi(() => _transcriptOpen = false),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0x22FFFFFF)),
            Expanded(
              child: _primaryCues.isEmpty
                  ? const Center(
                      child: Text(
                        'No Japanese subtitles loaded.',
                        style: TextStyle(color: KyomiColors.textSecondary),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: _primaryCues.length,
                      itemBuilder: (context, idx) {
                        final c = _primaryCues[idx];
                        final isCurrent = activeCue?.index == c.index;
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            final seekMs = (c.startMs + _subtitleOffsetMs)
                                .clamp(0, 999999999);
                            _player.seek(Duration(milliseconds: seekMs));
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isCurrent
                                  ? KyomiColors.accentSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _formatTime(Duration(milliseconds: c.startMs)),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: isCurrent
                                        ? KyomiColors.accent
                                        : KyomiColors.textMuted,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    c.plainText,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: isCurrent
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                      color: isCurrent
                                          ? KyomiColors.highlightGold
                                          : KyomiColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
