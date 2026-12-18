part of 'video_player_screen.dart';

extension _PlayerSettings on _VideoPlayerScreenState {
  void _openSubtitleSettingsSheet() {
    _hudHideTimer?.cancel();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            void updateStyle(SubtitleStyleConfig next) {
              _updateUi(() => _subStyle = next);
              setModalState(() {});
              _persistSubPreferences();
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
                  maxWidth: 620,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Subtitles, Appearance & Auto-Retime',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _pickCustomExternalSubtitle();
                            },
                            icon: const Icon(Icons.folder_open_rounded, size: 17),
                            label: const Text('Load .SRT / .ASS'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Auto-Retime + Manual Offset Row
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.icon(
                            onPressed: _secondaryCues.isEmpty
                                ? null
                                : () {
                                    Navigator.pop(ctx);
                                    _runAutoRetime();
                                  },
                            icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                            label: Text(
                              _secondaryCues.isEmpty
                                  ? 'Auto-Retime (No Reference Track)'
                                  : 'Auto-Retime to Embedded Subs',
                            ),
                          ),
                          if (_canUndoRetime)
                            OutlinedButton(
                              onPressed: () async {
                                await _undoAutoRetime();
                                if (ctx.mounted) setModalState(() {});
                              },
                              child: const Text('Undo Retime'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // Manual Fine Offset Buttons
                      Row(
                        children: [
                          const Text(
                            'Manual Timing Offset:',
                            style: TextStyle(color: KyomiColors.textSecondary),
                          ),
                          const SizedBox(width: 12),
                          for (final delta in [-1000, -100, 100, 1000])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  minimumSize: const Size(0, 34),
                                ),
                                onPressed: () {
                                  _updateUi(() => _subtitleOffsetMs += delta);
                                  setModalState(() {});
                                },
                                child: Text(
                                  '${delta > 0 ? "+" : ""}${(delta / 1000).toStringAsFixed(1)}s',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          TextButton(
                            onPressed: () {
                              _updateUi(() => _subtitleOffsetMs = 0);
                              setModalState(() {});
                            },
                            child: Text(
                              '${(_subtitleOffsetMs / 1000).toStringAsFixed(1)}s (Reset)',
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 24),

                      // Live Cinema Size Slider
                      Text(
                        'Cinema Font Size (${_subStyle.ipadFontSize.round()} pt)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.ipadFontSize,
                        min: 24,
                        max: 72,
                        divisions: 48,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(ipadFontSize: v)),
                      ),

                      Text(
                        'Black Outline Thickness (${_subStyle.strokeWidth.toStringAsFixed(1)} px)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.strokeWidth,
                        min: 2.0,
                        max: 9.0,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(strokeWidth: v)),
                      ),

                      Text(
                        'Vertical Bottom Margin (${_subStyle.bottomMargin.round()} px)',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Slider(
                        value: _subStyle.bottomMargin,
                        min: 10,
                        max: 120,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(bottomMargin: v)),
                      ),

                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Auto-Resume Video When Closing Yomitan Popup'),
                        value: _autoResumeOnDismiss,
                        onChanged: (v) {
                          _updateUi(() => _autoResumeOnDismiss = v);
                          setModalState(() {});
                          _persistSubPreferences();
                        },
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Render Inline Broadcast Furigana (魔法(まほう))'),
                        value: _subStyle.showFurigana,
                        onChanged: (v) =>
                            updateStyle(_subStyle.copyWith(showFurigana: v)),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Hide Closed-Caption Sound Effects [効果音]'),
                        value: _subStyle.filterSoundEffects,
                        onChanged: (v) => updateStyle(
                          _subStyle.copyWith(filterSoundEffects: v),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Show Semi-Transparent Dark Subtitle Box'),
                        value: _subStyle.showBackgroundWindow,
                        onChanged: (v) => updateStyle(
                          _subStyle.copyWith(showBackgroundWindow: v),
                        ),
                      ),

                      if (widget.availableSeriesSubtitles.isNotEmpty ||
                          _embeddedSubs.tracks.isNotEmpty ||
                          _primaryCues.isNotEmpty) ...[
                        const Divider(height: 24),
                        Text(
                          'Primary Subtitle Track (${_primaryCues.length} lines active)',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('Off'),
                              selected: _primaryCues.isEmpty,
                              onSelected: (_) {
                                _updateUi(() {
                                  _primaryCues = const [];
                                  _selectedEmbeddedPrimaryTrack = null;
                                  _activePrimarySubPath = null;
                                });
                                setModalState(() {});
                              },
                            ),
                            for (final extPath in widget.availableSeriesSubtitles)
                              ChoiceChip(
                                label: Text(p.basename(extPath)),
                                selected: _activePrimarySubPath == extPath &&
                                    _selectedEmbeddedPrimaryTrack == null &&
                                    _primaryCues.isNotEmpty,
                                onSelected: (_) async {
                                  final raw = await SubtitleParser.readSubtitleFile(
                                    File(extPath),
                                  );
                                  final parsed = SubtitleParser.parse(
                                    raw,
                                    fileName: extPath,
                                  );
                                  if (!mounted) return;
                                  _updateUi(() {
                                    _activePrimarySubPath = extPath;
                                    if (!extPath.toLowerCase().endsWith('.retimed.srt')) {
                                      _preRetimeOriginalSubPath = extPath;
                                    }
                                    _selectedEmbeddedPrimaryTrack = null;
                                    _primaryCues = parsed;
                                    _preRetimeBackupCues = null;
                                  });
                                  setModalState(() {});
                                  await _persistWatchProgress();
                                },
                              ),
                            for (final t in _embeddedSubs.tracks)
                              ChoiceChip(
                                label: Text('MKV: ${t.displayLabel}'),
                                selected: _selectedEmbeddedPrimaryTrack ==
                                        t.trackNumber &&
                                    _primaryCues.isNotEmpty,
                                onSelected: (_) {
                                  final cues =
                                      _embeddedSubs.cuesByTrack[t.trackNumber] ??
                                          const [];
                                  _updateUi(() {
                                    _selectedEmbeddedPrimaryTrack = t.trackNumber;
                                    _activePrimarySubPath = null;
                                    _primaryCues = cues;
                                  });
                                  setModalState(() {});
                                },
                              ),
                          ],
                        ),
                      ],

                      if (_embeddedSubs.tracks.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Reference / Peek English Track (Used for Auto-Retime)',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final t in _embeddedSubs.tracks)
                              ChoiceChip(
                                label: Text(t.displayLabel),
                                selected: _selectedEmbeddedSecondaryTrack ==
                                    t.trackNumber,
                                onSelected: (_) {
                                  final cues =
                                      _embeddedSubs.cuesByTrack[t.trackNumber] ??
                                          const [];
                                  _updateUi(() {
                                    _selectedEmbeddedSecondaryTrack =
                                        t.trackNumber;
                                    _secondaryCues = cues;
                                  });
                                  setModalState(() {});
                                },
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openAudioAndSpeedSheet() {
    final audioTracks = _player.state.tracks.audio;
    final currentAudio = _player.state.track.audio;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: KyomiColors.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Audio Track',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final track in audioTracks)
                          if (track.id != 'no')
                            ChoiceChip(
                              label: Text(
                                [
                                  if (track.title != null && track.title!.isNotEmpty)
                                    track.title!,
                                  if (track.language != null &&
                                      track.language!.isNotEmpty)
                                    '[${track.language!.toUpperCase()}]',
                                  if (track.title == null && track.language == null)
                                    'Track ${track.id}',
                                ].join(' '),
                              ),
                              selected: currentAudio.id == track.id,
                              onSelected: (_) {
                                _player.setAudioTrack(track);
                                Navigator.pop(ctx);
                              },
                            ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Playback Speed',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final rate in [0.75, 0.85, 0.9, 1.0, 1.15, 1.25, 1.5, 2.0])
                          ChoiceChip(
                            label: Text('${rate}x'),
                            selected: (_playbackRate - rate).abs() < 0.01,
                            onSelected: (_) {
                              _updateUi(() => _playbackRate = rate);
                              _player.setRate(rate);
                              setModalState(() {});
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
