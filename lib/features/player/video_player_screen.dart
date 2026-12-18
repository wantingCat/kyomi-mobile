import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../core/theme/kyomi_theme.dart';
import '../dictionary/dictionary_models.dart';
import '../dictionary/yomitan_lookup_service.dart';
import '../dictionary/yomitan_popup_card.dart';
import '../library/episode_matcher.dart';
import '../library/library_repository.dart';
import '../subtitles/mkv_subtitle_extractor.dart';
import '../subtitles/subtitle_models.dart';
import '../subtitles/subtitle_parser.dart';
import '../subtitles/subtitle_retimer.dart';
import 'cinema_subtitle_overlay.dart';

part 'video_player_subtitle_tools.dart';
part 'video_player_controls.dart';
part 'video_player_settings.dart';

class VideoPlayerScreen extends StatefulWidget {
  final EpisodeItem episode;
  final List<String> availableSeriesSubtitles;
  final bool? singleVideoFolder;

  const VideoPlayerScreen({
    super.key,
    required this.episode,
    this.availableSeriesSubtitles = const [],
    this.singleVideoFolder,
  });

  /// Resolves the original non-retimed subtitle path for Undo Retime,
  /// passing `singleVideo: true` when the folder contains only one video so
  /// differently-named movie subtitles still pair cleanly.
  static String? findOriginalNonRetimedSubtitle({
    required String videoPath,
    required List<String> availableSeriesSubtitles,
    String? preRetimeOriginalSubPath,
    bool? singleVideoFolder,
  }) {
    if (preRetimeOriginalSubPath != null &&
        !preRetimeOriginalSubPath.toLowerCase().endsWith('.retimed.srt')) {
      return preRetimeOriginalSubPath;
    }
    final nonRetimed = availableSeriesSubtitles
        .where((s) => !s.toLowerCase().endsWith('.retimed.srt'))
        .toList();
    bool isSingleVideo = singleVideoFolder ?? false;
    if (singleVideoFolder == null) {
      try {
        final parent = Directory(p.dirname(videoPath));
        if (parent.existsSync()) {
          int videoCount = 0;
          for (final entity in parent.listSync(followLinks: false)) {
            if (entity is File && EpisodeMatcher.isVideoFile(entity.path)) {
              videoCount++;
              if (videoCount > 1) break;
            }
          }
          isSingleVideo = videoCount == 1;
        }
      } catch (_) {}
    }
    return EpisodeMatcher.matchSubtitlesForVideo(
      videoPath,
      nonRetimed,
      singleVideo: isSingleVideo,
    ).primarySubtitle;
  }

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;
  final FlutterTts _tts = FlutterTts();

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<bool>? _playSub;
  StreamSubscription<Tracks>? _tracksSub;
  Timer? _hudHideTimer;
  Timer? _saveProgressTimer;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isPlaying = false;
  bool _hudVisible = true;
  bool _transcriptOpen = false;
  bool _showEnglishSecondary = false;
  bool _autoResumeOnDismiss = true;
  bool _pausedByWordTap = false;
  bool _initialSeekDone = false;
  bool _audioAutoSelected = false;
  double _playbackRate = 1.0;
  final GlobalKey _bottomHudKey = GlobalKey();
  double _measuredBottomHudTopFromBottom = 0.0;

  // Subtitles & Auto-Retime state
  String? _activePrimarySubPath;
  String? _preRetimeOriginalSubPath;
  List<SubtitleCue> _primaryCues = const [];
  List<SubtitleCue>? _preRetimeBackupCues;
  List<SubtitleCue> _secondaryCues = const [];
  ExtractedMkvSubtitles _embeddedSubs =
      const ExtractedMkvSubtitles(tracks: [], cuesByTrack: {});
  int? _selectedEmbeddedPrimaryTrack;
  int? _selectedEmbeddedSecondaryTrack;
  int _subtitleOffsetMs = 0;
  bool _extractingEmbedded = false;
  bool _retiming = false;

  SubtitleStyleConfig _subStyle = const SubtitleStyleConfig();

  // Active Yomitan lookup state
  List<YomitanTermResult>? _popupResults;
  Rect _popupAnchorRect = Rect.zero;
  int? _highlightStart;
  int? _highlightEnd;
  String _activeLookupSentence = '';

  @override
  void initState() {
    super.initState();
    _subtitleOffsetMs = widget.episode.subtitleOffsetMs;
    _activePrimarySubPath = widget.episode.primarySubtitlePath;

    _enterCinemaOrientation();
    _loadUserPreferences();
    _initTts();
    _initPlayer();
    _loadSubtitles();
  }

  Future<void> _enterCinemaOrientation() async {
    if (Platform.isIOS || Platform.isAndroid) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    try {
      await WakelockPlus.enable();
    } catch (_) {}
  }

  Future<void> _restoreSystemOrientation() async {
    if (Platform.isIOS || Platform.isAndroid) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  Future<void> _loadUserPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _autoResumeOnDismiss = prefs.getBool('auto_resume_popup') ?? true;
      _subStyle = SubtitleStyleConfig(
        ipadFontSize: prefs.getDouble('sub_ipad_font_size') ?? 42.0,
        strokeWidth: prefs.getDouble('sub_stroke_width') ?? 5.2,
        bottomMargin: prefs.getDouble('sub_bottom_margin') ?? 34.0,
        showFurigana: prefs.getBool('sub_show_furigana') ?? true,
        filterSoundEffects: prefs.getBool('sub_filter_sfx') ?? true,
        showBackgroundWindow: prefs.getBool('sub_bg_window') ?? false,
      );
    });
  }

  Future<void> _persistSubPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_resume_popup', _autoResumeOnDismiss);
    await prefs.setDouble('sub_ipad_font_size', _subStyle.ipadFontSize);
    await prefs.setDouble('sub_stroke_width', _subStyle.strokeWidth);
    await prefs.setDouble('sub_bottom_margin', _subStyle.bottomMargin);
    await prefs.setBool('sub_show_furigana', _subStyle.showFurigana);
    await prefs.setBool('sub_filter_sfx', _subStyle.filterSoundEffects);
    await prefs.setBool('sub_bg_window', _subStyle.showBackgroundWindow);
  }

  Future<void> _initTts() async {
    try {
      await _tts.setLanguage('ja-JP');
      await _tts.setSpeechRate(0.45);
    } catch (_) {}
  }

  Future<void> _initPlayer() async {
    _player = Player(
      configuration: const PlayerConfiguration(
        osc: false,
        title: 'Kyomi',
      ),
    );
    _videoController = VideoController(_player);

    _posSub = _player.stream.position.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });

    _durSub = _player.stream.duration.listen((dur) {
      if (!mounted) return;
      setState(() => _duration = dur);
      if (!_initialSeekDone && dur.inMilliseconds > 0) {
        _initialSeekDone = true;
        final ep = widget.episode;
        final start = ep.playback.resumePoint(ep.watchedPositionMs, dur.inMilliseconds);
        if (start > 0) _player.seek(Duration(milliseconds: start));
      }
    });

    _playSub = _player.stream.playing.listen((playing) {
      if (!mounted) return;
      setState(() => _isPlaying = playing);
      if (playing) _scheduleHudHide();
    });

    _tracksSub = _player.stream.tracks.listen((tracks) {
      // Hide libmpv burned-in subtitle track so only our crisp interactive overlay renders
      _player.setSubtitleTrack(SubtitleTrack.no());

      // Auto-select Japanese audio track on Dual-Audio MKVs!
      if (!_audioAutoSelected && tracks.audio.isNotEmpty) {
        for (final a in tracks.audio) {
          final lang = (a.language ?? '').toLowerCase();
          final title = (a.title ?? '').toLowerCase();
          if (lang.startsWith('ja') ||
              lang.startsWith('jpn') ||
              title.contains('japan')) {
            _audioAutoSelected = true;
            _player.setAudioTrack(a);
            break;
          }
        }
      }
    });

    await _player.open(Media(widget.episode.videoPath));

    _saveProgressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistWatchProgress();
    });
    _scheduleHudHide();
  }

  bool _cuesContainJapanese(List<SubtitleCue> cues) {
    final jpRe = RegExp(r'[ぁ-んァ-ヶ一-龯]');
    for (final c in cues.take(25)) {
      if (jpRe.hasMatch(c.plainText)) return true;
    }
    return false;
  }

  Future<void> _loadSubtitles() async {
    // 1. Load external primary subtitle if present (UTF-8 / UTF-16 resilient)
    if (_activePrimarySubPath != null &&
        await File(_activePrimarySubPath!).exists()) {
      if (!_activePrimarySubPath!.toLowerCase().endsWith('.retimed.srt')) {
        _preRetimeOriginalSubPath = _activePrimarySubPath;
      } else {
        _preRetimeOriginalSubPath = _findOriginalNonRetimedSubPath();
      }
      try {
        final raw =
            await SubtitleParser.readSubtitleFile(File(_activePrimarySubPath!));
        final parsed =
            SubtitleParser.parse(raw, fileName: _activePrimarySubPath!);
        if (mounted && parsed.isNotEmpty) {
          setState(() => _primaryCues = parsed);
        }
      } catch (_) {}
    }

    // 2. Load external secondary English subtitle if present
    if (widget.episode.secondarySubtitlePath != null &&
        await File(widget.episode.secondarySubtitlePath!).exists()) {
      try {
        final raw = await SubtitleParser.readSubtitleFile(
          File(widget.episode.secondarySubtitlePath!),
        );
        final parsed = SubtitleParser.parse(
          raw,
          fileName: widget.episode.secondarySubtitlePath!,
        );
        if (mounted && parsed.isNotEmpty) {
          setState(() => _secondaryCues = parsed);
        }
      } catch (_) {}
    }

    // 3. Extract embedded MKV subtitle tracks in background Isolate
    if (mounted) setState(() => _extractingEmbedded = true);
    final extracted =
        await MkvSubtitleExtractor.extractFromFile(widget.episode.videoPath);
    if (!mounted) return;

    setState(() {
      _extractingEmbedded = false;
      _embeddedSubs = extracted;

      // Pick best embedded reference/English dialogue track by deduplicated spoken dialogue density
      // (strictly excluding FlagForced / "S&S" / Signs & Songs tracks first)
      final enFull = MkvSubtitleExtractor.selectBestReferenceTrack(extracted);

      if (_secondaryCues.isEmpty && enFull != null) {
        _selectedEmbeddedSecondaryTrack = enFull.trackNumber;
        _secondaryCues = extracted.cuesByTrack[enFull.trackNumber] ?? const [];
      }

      // Auto-populate Primary Subtitles if no external file was paired yet:
      if (_primaryCues.isEmpty && extracted.tracks.isNotEmpty) {
        // Check explicit Japanese tag first, then untagged [UND] tracks containing kana/kanji,
        // and finally fall back to the first dialogue subtitle track so subs are NEVER blank!
        EmbeddedSubtitleTrackInfo? chosenPrimary =
            extracted.tracks.where((t) => t.isJapanese).firstOrNull;

        chosenPrimary ??= extracted.tracks.where((t) {
          final cues = extracted.cuesByTrack[t.trackNumber] ?? const [];
          return _cuesContainJapanese(cues);
        }).firstOrNull;

        chosenPrimary ??= enFull ?? extracted.tracks.first;

        _selectedEmbeddedPrimaryTrack = chosenPrimary.trackNumber;
        _primaryCues =
            extracted.cuesByTrack[chosenPrimary.trackNumber] ?? const [];
      }
    });
  }

  Future<void> _persistWatchProgress() async {
    await LibraryRepository.saveWatchProgress(
      videoPath: widget.episode.videoPath,
      positionMs: _position.inMilliseconds,
      durationMs: _duration.inMilliseconds,
      subtitleOffsetMs: _subtitleOffsetMs,
      externalSubPath: _activePrimarySubPath,
    );
  }

  @override
  void dispose() {
    _hudHideTimer?.cancel();
    _saveProgressTimer?.cancel();
    _persistWatchProgress();
    _posSub?.cancel();
    _durSub?.cancel();
    _playSub?.cancel();
    _tracksSub?.cancel();
    _tts.stop();
    _player.dispose();
    _restoreSystemOrientation();
    super.dispose();
  }

  // --- Cue Timing Lookup ---

  int get _effectiveSubTimeMs => _position.inMilliseconds - _subtitleOffsetMs;

  SubtitleCue? _findActiveCue(List<SubtitleCue> cues, int timeMs) {
    if (cues.isEmpty) return null;
    int lo = 0;
    int hi = cues.length - 1;
    int lastStarted = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= timeMs) {
        lastStarted = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (lastStarted < 0) return null;

    // Scan recent cues to capture simultaneous spoken lines or overlapping ASS sign layers
    final active = <SubtitleCue>[];
    final minScanIdx = (lastStarted - 45).clamp(0, lastStarted);
    for (int i = minScanIdx; i <= lastStarted; i++) {
      final c = cues[i];
      if (c.startMs <= timeMs && timeMs <= c.endMs) {
        active.add(c);
      }
    }
    if (active.isEmpty) return null;
    if (active.length == 1) return active.first;

    // Prioritize spoken dialogue cues over positioned ASS signs/karaoke
    final dialogueOnly = active.where((c) => !c.isSignOrSong).toList();
    final chosen = dialogueOnly.isNotEmpty
        ? dialogueOnly
        : active.take(2).toList();

    final seenPlain = <String>{};
    final unique = <SubtitleCue>[];
    for (final c in chosen) {
      if (seenPlain.add(c.plainText.trim())) {
        unique.add(c);
      }
    }
    if (unique.length == 1) return unique.first;

    return SubtitleCue(
      index: unique.last.index,
      startMs: unique.first.startMs,
      endMs: unique.last.endMs,
      rawText: unique.map((c) => c.rawText).join('\n'),
      plainText: unique.map((c) => c.plainText).join('\n'),
      isSignOrSong: unique.every((c) => c.isSignOrSong),
    );
  }

  void _jumpRelativeSubtitleLine(int delta) {
    if (_primaryCues.isEmpty) return;
    final nowMs = _effectiveSubTimeMs;
    int curIdx = _primaryCues.lastIndexWhere((c) => c.startMs <= nowMs + 120);
    if (curIdx < 0) curIdx = 0;

    int targetIdx;
    if (delta == 0) {
      // Replay current line
      targetIdx = curIdx;
    } else if (delta < 0) {
      targetIdx = (curIdx - 1).clamp(0, _primaryCues.length - 1);
    } else {
      targetIdx = (curIdx + 1).clamp(0, _primaryCues.length - 1);
    }

    final targetStartMs =
        (_primaryCues[targetIdx].startMs + _subtitleOffsetMs).clamp(0, 999999999);
    _dismissPopup(allowAutoResume: false);
    _player.seek(Duration(milliseconds: targetStartMs));
  }

  // --- Tap-to-Pause + Yomitan Lookup ---

  Future<void> _onTapSubtitleCharacter(
    SubtitleCue cue,
    int charIndex,
    Rect anchorRect,
  ) async {
    _hudHideTimer?.cancel();
    if (_popupResults == null) {
      _pausedByWordTap = _isPlaying;
      if (_isPlaying) {
        await _player.pause();
      }
    }

    final parsed = SubtitleParser.parseJapaneseCue(
      cue.rawText,
      filterSoundEffects: _subStyle.filterSoundEffects,
    );
    if (charIndex < 0 || charIndex >= parsed.cleanText.length) return;

    final matches = await YomitanLookupService.lookupAtPosition(
      parsed.cleanText,
      charIndex,
    );
    if (!mounted) return;

    final matchedLen = matches.isNotEmpty ? matches.first.matchedLength : 1;
    setState(() {
      _popupResults = matches;
      _popupAnchorRect = anchorRect;
      _highlightStart = charIndex;
      _highlightEnd = (charIndex + matchedLen).clamp(0, parsed.cleanText.length);
      _activeLookupSentence = parsed.cleanText;
      _hudVisible = false;
    });
  }

  void _dismissPopup({bool allowAutoResume = true}) {
    if (_popupResults == null) return;
    final shouldResume =
        allowAutoResume && _pausedByWordTap && _autoResumeOnDismiss;
    setState(() {
      _popupResults = null;
      _highlightStart = null;
      _highlightEnd = null;
      _pausedByWordTap = false;
    });
    if (shouldResume) {
      _player.play();
    }
  }

  // Keep State.setState inside its owning State subclass.
  void _updateUi(VoidCallback update) => setState(update);

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: const Color(0xE61B1E28),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  void _scheduleHudHide() {
    _hudHideTimer?.cancel();
    if (!_isPlaying) return;
    _hudHideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _isPlaying && _popupResults == null && !_transcriptOpen) {
        setState(() => _hudVisible = false);
      }
    });
  }

  void _toggleHudOrDismissPopup() {
    if (_popupResults != null) {
      _dismissPopup(allowAutoResume: true);
      return;
    }
    setState(() => _hudVisible = !_hudVisible);
    if (_hudVisible) _scheduleHudHide();
  }

  void _measureBottomHud() {
    if (!_hudVisible) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _bottomHudKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        // Bottom HUD is Positioned(bottom: 14), so top edge from screen bottom is 14 + box.size.height
        final totalFromBottom = 14.0 + box.size.height;
        if ((totalFromBottom - _measuredBottomHudTopFromBottom).abs() > 1.0) {
          setState(() => _measuredBottomHudTopFromBottom = totalFromBottom);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_hudVisible) {
      _measureBottomHud();
    }
    final nowSubMs = _effectiveSubTimeMs;
    final activePrimary = _findActiveCue(_primaryCues, nowSubMs);
    final activeSecondary =
        _findActiveCue(_secondaryCues, _position.inMilliseconds);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Hardware-decoded libmpv Video Surface
          Center(
            child: Video(
              controller: _videoController,
              controls: NoVideoControls,
              fill: Colors.black,
            ),
          ),

          // 2. Touch Gesture Layer (Single-tap HUD / dismiss popup; Double-tap +/-10s edges)
          Row(
            children: [
              Expanded(
                flex: 3,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () {
                    final target = (_position.inMilliseconds - 10000).clamp(
                      0,
                      _duration.inMilliseconds > 0
                          ? _duration.inMilliseconds
                          : 999999999,
                    );
                    _player.seek(Duration(milliseconds: target));
                  },
                ),
              ),
              Expanded(
                flex: 4,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () => _player.playOrPause(),
                ),
              ),
              Expanded(
                flex: 3,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _toggleHudOrDismissPopup,
                  onDoubleTap: () {
                    final maxMs = _duration.inMilliseconds > 0
                        ? _duration.inMilliseconds
                        : 999999999;
                    final target =
                        (_position.inMilliseconds + 10000).clamp(0, maxMs);
                    _player.seek(Duration(milliseconds: target));
                  },
                ),
              ),
            ],
          ),

          // 3. Smoked-Glass Bottom Player HUD (rendered beneath subtitle layer so glass blur never hides text)
          if (_hudVisible) _buildBottomHud(),

          // 4. Cinema-Grade Crunchyroll / Netflix Japanese Subtitle Overlay
          CinemaSubtitleOverlay(
            primaryCue: activePrimary,
            secondaryCue: activeSecondary,
            showSecondary: _showEnglishSecondary,
            hudVisible: _hudVisible,
            hudBottomClearance: _measuredBottomHudTopFromBottom,
            extraRightMargin: _transcriptOpen ? 348.0 : 0.0,
            config: _subStyle,
            highlightedStart: _highlightStart,
            highlightedEnd: _highlightEnd,
            onTapCharacter: (charIdx, rect) {
              if (activePrimary != null) {
                _onTapSubtitleCharacter(activePrimary, charIdx, rect);
              }
            },
            onSwipePreviousLine: () => _jumpRelativeSubtitleLine(-1),
            onSwipeNextLine: () => _jumpRelativeSubtitleLine(1),
          ),

          // 5. Smoked-Glass Top Player HUD
          if (_hudVisible) _buildTopHud(),

          // 5. Collapsible Live Transcript Drawer
          if (_transcriptOpen) _buildTranscriptDrawer(activePrimary),

          // 6. Floating Yomitan Popup Card (Above Subtitle Sentence)
          if (_popupResults != null)
            YomitanPopupCard(
              results: _popupResults!,
              anchorRect: _popupAnchorRect,
              contextSentence: _activeLookupSentence,
              seriesTitle: widget.episode.seriesName,
              episodeTitle: widget.episode.displayTitle,
              timestampMs: _position.inMilliseconds,
              onSpeak: (text) => _tts.speak(text),
              onClose: () => _dismissPopup(allowAutoResume: true),
            ),
        ],
      ),
    );
  }

  String _formatTime(Duration d) {
    final totalSec = d.inSeconds;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
