part of 'video_player_screen.dart';

extension _SubtitleTools on _VideoPlayerScreenState {
  // --- 1-Tap Auto-Retime Subtitles ---

  String _retimedSidecarPath() {
    final dir = p.dirname(widget.episode.videoPath);
    final stem = p.basenameWithoutExtension(widget.episode.videoPath);
    return p.join(dir, '$stem.ja.retimed.srt');
  }

  String? _findOriginalNonRetimedSubPath() {
    if (_preRetimeOriginalSubPath != null &&
        !_preRetimeOriginalSubPath!.toLowerCase().endsWith('.retimed.srt')) {
      return _preRetimeOriginalSubPath;
    }
    final nonRetimed = widget.availableSeriesSubtitles
        .where((s) => !s.toLowerCase().endsWith('.retimed.srt'))
        .toList();
    return EpisodeMatcher.matchSubtitlesForVideo(
      widget.episode.videoPath,
      nonRetimed,
    ).primarySubtitle;
  }

  bool get _canUndoRetime =>
      _preRetimeBackupCues != null ||
      (_activePrimarySubPath?.toLowerCase().endsWith('.retimed.srt') ?? false);

  Future<void> _runAutoRetime() async {
    if (_primaryCues.isEmpty) {
      _showToast('Load a Japanese subtitle file first.');
      return;
    }
    if (_secondaryCues.isEmpty) {
      _showToast(
        _extractingEmbedded
            ? 'Still scanning MKV embedded subtitles — try again in a moment.'
            : 'No synced reference subtitle track found in this MKV.',
      );
      return;
    }

    _updateUi(() => _retiming = true);
    await Future<void>.delayed(const Duration(milliseconds: 16));

    final originalPath = (_activePrimarySubPath != null &&
            !_activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt'))
        ? _activePrimarySubPath
        : _findOriginalNonRetimedSubPath();
    if (originalPath != null) {
      _preRetimeOriginalSubPath = originalPath;
    }

    List<SubtitleCue> sourceCues = _preRetimeBackupCues ?? _primaryCues;
    bool loadedCleanOriginalFromDisk = false;
    if (_preRetimeBackupCues == null &&
        (_activePrimarySubPath?.toLowerCase().endsWith('.retimed.srt') ?? false) &&
        originalPath != null &&
        await File(originalPath).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(File(originalPath));
        final parsed = SubtitleParser.parse(raw, fileName: originalPath);
        if (parsed.isNotEmpty) {
          sourceCues = parsed;
          loadedCleanOriginalFromDisk = true;
        }
      } catch (_) {}
    }

    final summary = SubtitleRetimer.alignToReference(
      targetCues: sourceCues,
      referenceCues: _secondaryCues,
    );

    if (!summary.applied) {
      // If a stale .ja.retimed.srt was active from a prior run, clean it up and restore original!
      if (loadedCleanOriginalFromDisk && originalPath != null) {
        final staleFile = File(_retimedSidecarPath());
        if (await staleFile.exists()) {
          try {
            await staleFile.delete();
          } catch (_) {}
        }
        if (!mounted) return;
        _updateUi(() {
          _primaryCues = sourceCues;
          _activePrimarySubPath = originalPath;
          _preRetimeBackupCues = null;
          _subtitleOffsetMs = 0;
          _retiming = false;
        });
        await _persistWatchProgress();
      } else {
        if (!mounted) return;
        _updateUi(() => _retiming = false);
      }

      _showToast(
        summary.alreadyInSync
            ? 'Already in sync — kept original subtitle timing.'
            : 'Could not find a reliable sync match — kept original timing.',
      );
      return;
    }

    // Save retimed `.ja.retimed.srt` alongside the video only when confidence gate passed!
    String? savedPath;
    try {
      savedPath = _retimedSidecarPath();
      await File(savedPath).writeAsString(
        SubtitleParser.toSrt(summary.retimedCues),
      );
    } catch (_) {
      savedPath = null;
    }

    if (!mounted) return;
    _updateUi(() {
      _preRetimeBackupCues ??= List.of(sourceCues);
      _primaryCues = summary.retimedCues;
      _subtitleOffsetMs = 0;
      if (savedPath != null) _activePrimarySubPath = savedPath;
      _retiming = false;
    });
    await _persistWatchProgress();

    final offsetsLabel = summary.segmentOffsetsMs
        .take(3)
        .map((ms) => '${ms >= 0 ? "+" : ""}${(ms / 1000).toStringAsFixed(1)}s')
        .join(', ');
    _showToast(
      'Auto-retimed! (${summary.segmentsCount} ${summary.segmentsCount == 1 ? "segment" : "segments"}: $offsetsLabel)',
    );
  }

  Future<void> _undoAutoRetime() async {
    if (!_canUndoRetime) return;

    // Delete persisted `$stem.ja.retimed.srt` on disk so EpisodeMatcher won't reload it!
    final retimedPath = _retimedSidecarPath();
    final pathsToDelete = <String>{
      retimedPath,
      if (_activePrimarySubPath != null &&
          _activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt'))
        _activePrimarySubPath!,
    };
    for (final pth in pathsToDelete) {
      try {
        final f = File(pth);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }

    final restoredPath = _findOriginalNonRetimedSubPath();
    List<SubtitleCue>? restoredCues = _preRetimeBackupCues;
    if (restoredCues == null &&
        restoredPath != null &&
        await File(restoredPath).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(File(restoredPath));
        final parsed = SubtitleParser.parse(raw, fileName: restoredPath);
        if (parsed.isNotEmpty) restoredCues = parsed;
      } catch (_) {}
    }

    if (!mounted) return;
    _updateUi(() {
      if (restoredCues != null) {
        _primaryCues = restoredCues;
      }
      _preRetimeBackupCues = null;
      _activePrimarySubPath = restoredPath;
      _subtitleOffsetMs = 0;
    });

    await LibraryRepository.saveWatchProgress(
      videoPath: widget.episode.videoPath,
      positionMs: _position.inMilliseconds,
      durationMs: _duration.inMilliseconds,
      subtitleOffsetMs: _subtitleOffsetMs,
      externalSubPath: restoredPath,
      clearExternalSub: restoredPath == null,
    );
    _showToast('Restored original subtitle timing.');
  }

  Future<void> _pickCustomExternalSubtitle() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['srt', 'ass', 'ssa', 'vtt'],
    );
    if (res == null || res.files.single.path == null) return;
    final srcPath = res.files.single.path!;

    // Copy into series directory so iOS doesn't purge FilePicker's tmp/ inbox!
    String persistentPath = srcPath;
    try {
      final seriesDir = p.dirname(widget.episode.videoPath);
      final dest = p.join(seriesDir, p.basename(srcPath));
      if (srcPath != dest) {
        await File(srcPath).copy(dest);
      }
      persistentPath = dest;
    } catch (_) {}

    final content = await SubtitleParser.readSubtitleFile(File(persistentPath));
    final parsed = SubtitleParser.parse(content, fileName: persistentPath);
    if (!mounted) return;
    if (parsed.isEmpty) {
      _showToast(
        'No readable subtitle timings found in ${p.basename(persistentPath)}',
      );
      return;
    }
    _updateUi(() {
      _activePrimarySubPath = persistentPath;
      if (!persistentPath.toLowerCase().endsWith('.retimed.srt')) {
        _preRetimeOriginalSubPath = persistentPath;
      }
      _selectedEmbeddedPrimaryTrack = null;
      _primaryCues = parsed;
      _preRetimeBackupCues = null;
      _subtitleOffsetMs = 0;
    });
    await _persistWatchProgress();
    _showToast('Loaded ${p.basename(persistentPath)} (${parsed.length} lines)');
  }
}
