import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kyomi/features/library/episode_matcher.dart';
import 'package:kyomi/features/player/video_player_screen.dart';
import 'package:kyomi/features/subtitles/subtitle_parser.dart';
import 'package:kyomi/features/subtitles/subtitle_models.dart';
import 'package:kyomi/features/subtitles/subtitle_retimer.dart';
import 'package:path/path.dart' as p;

void main() {
  final fixtures =
      jsonDecode(File('test/fixtures/subtitle_cases.json').readAsStringSync())
          as Map;
  for (final entry in (fixtures['timestamps'] as Map).entries) {
    test('Timestamp ${entry.key}', () {
      expect(SubtitleParser.parseSrtVttTimestamp(entry.key), entry.value);
    });
  }
  for (final entry in (fixtures['episodes'] as Map).entries) {
    test('Episode number in ${entry.key}', () {
      expect(EpisodeMatcher.extractEpisodeNumber(entry.key), entry.value);
    });
  }

  const video = 'Show S02E03.mkv';
  for (final wrong in [
    'Show S02E04.ja.srt',
    'Show S01E03.ja.srt',
    'Show S02E03.5.ja.srt',
    'Other - 04.ja.retimed.srt',
    'Show S02E03.zh.srt',
    'Show S02E03.ko.ass',
    'Other - 04.srt',
    'Show S02E03.mkv'
  ]) {
    test('Reject unrelated subtitle $wrong', () {
      final pair = EpisodeMatcher.matchSubtitlesForVideo(video, [wrong]);
      expect(pair.primarySubtitle, isNull);
      expect(pair.secondarySubtitle, isNull);
    });
  }
  test('English alone is not also Japanese', () {
    final pair =
        EpisodeMatcher.matchSubtitlesForVideo(video, ['Show S02E03.eng.srt']);
    expect(pair.primarySubtitle, isNull);
    expect(pair.secondarySubtitle, 'Show S02E03.eng.srt');
  });
  test('Japanese and English stay distinct and retimed wins', () {
    final pair = EpisodeMatcher.matchSubtitlesForVideo(video, [
      'Show S02E03.ja.ass',
      'Show S02E03.ja.retimed.srt',
      'Show S02E03.en.srt'
    ]);
    expect(pair.primarySubtitle, 'Show S02E03.ja.retimed.srt');
    expect(pair.secondarySubtitle, 'Show S02E03.en.srt');
  });
  test('OVA and regular episode numbers are not interchangeable', () {
    final pair = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv', ['Show OVA 01.ja.srt']);
    expect(pair.primarySubtitle, isNull);
  });
  test('Unnumbered movie can still use its exact subtitle', () {
    expect(
        EpisodeMatcher.matchSubtitlesForVideo('Film.mkv', ['Film.ja.srt'])
            .primarySubtitle,
        'Film.ja.srt');
  });
  test('Malformed or reversed cues do not swallow the following dialogue', () {
    final cues = SubtitleParser.parse(
        '00:10.0 --> 00:02.0\nbad\n\n00:02.0 --> 00:03.0\ngood');
    expect(cues.single.plainText, 'good');
  });
  test('A short reference never changes the original timings', () {
    final cues = List.generate(
        14,
        (i) => SubtitleCue(
            index: i,
            startMs: i * 2000,
            endMs: i * 2000 + 1000,
            plainText: 'line',
            rawText: 'line'));
    final result =
        SubtitleRetimer.alignToReference(targetCues: cues, referenceCues: cues);
    expect(result.applied, isFalse);
    expect(result.retimedCues, same(cues));
  });

  group('EpisodeMatcher language, special, season & resolution regressions', () {
    test('Does not treat prose words in titles as subtitle language codes', () {
      for (final file in [
        'Episode 01 - Kono Sekai de.srt',
        'Show - 01 - Do It.srt',
        'Show - 01 - En Garde.srt',
        'English Teacher - 01.srt',
      ]) {
        expect(EpisodeMatcher.subtitleLanguage(file), isNull, reason: file);
      }

      final pairDe = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Episode 01 - Kono Sekai de.srt'],
      );
      expect(pairDe.primarySubtitle, 'Episode 01 - Kono Sekai de.srt');
      expect(pairDe.secondarySubtitle, isNull);

      final pairIt = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Show - 01 - Do It.srt'],
      );
      expect(pairIt.primarySubtitle, 'Show - 01 - Do It.srt');

      final pairEn = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Show - 01 - En Garde.srt'],
      );
      expect(pairEn.primarySubtitle, 'Show - 01 - En Garde.srt');
      expect(pairEn.secondarySubtitle, isNull);
    });

    test('Detects trailing dot/bracketed language tags followed by v2, resolution, or CRC tags', () {
      expect(EpisodeMatcher.subtitleLanguage('Show - 01.eng.v2.srt'), 'en');
      expect(EpisodeMatcher.subtitleLanguage('Show - 01 [ENG][1080p].ass'), 'en');
      expect(EpisodeMatcher.subtitleLanguage('Show - 01.zh.v2.srt'), 'zh');
      expect(EpisodeMatcher.subtitleLanguage('Show - 01.ja.cc.srt'), 'ja');
      expect(EpisodeMatcher.subtitleLanguage('Show - 01 [JPN][1080p][A1B2C3D4].srt'), 'ja');
      expect(EpisodeMatcher.subtitleLanguage('Show - 01 (ENG) [DEADBEEF].ass'), 'en');

      final pairEngV2 = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Show - 01.eng.v2.srt'],
      );
      expect(pairEngV2.primarySubtitle, isNull);
      expect(pairEngV2.secondarySubtitle, 'Show - 01.eng.v2.srt');

      final pairBracketEng = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Show - 01 [ENG][1080p].ass'],
      );
      expect(pairBracketEng.primarySubtitle, isNull);
      expect(pairBracketEng.secondarySubtitle, 'Show - 01 [ENG][1080p].ass');

      final pairZhV2 = EpisodeMatcher.matchSubtitlesForVideo(
        'Show - 01.mkv',
        ['Show - 01.zh.v2.srt'],
      );
      expect(pairZhV2.primarySubtitle, isNull);
      expect(pairZhV2.secondarySubtitle, isNull);
    });

    test('Handles bracketed/parenthesized seasons & specials without misclassifying title words', () {
      // Regular episode with "Special" in its title pairs with regular episode sub
      final jjk = EpisodeMatcher.matchSubtitlesForVideo(
        'Jujutsu Kaisen - 01 - You Are My Special.mkv',
        [
          'Jujutsu Kaisen - 01.ja.srt',
          'Jujutsu Kaisen Special 01.ja.srt',
        ],
      );
      expect(jjk.primarySubtitle, 'Jujutsu Kaisen - 01.ja.srt');

      // Bracketed/parenthesized [OVA] / (OVA) / [SP]
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [OVA] - 01.mkv', 'Show - 01.ja.srt'),
        isFalse,
      );
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [OVA] - 01.mkv', 'Show (OVA) - 01.ja.srt'),
        isTrue,
      );
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [SP] - 02.mkv', 'Show SP02.ja.srt'),
        isTrue,
      );
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [SP] - 02.mkv', 'Show - 02.ja.srt'),
        isFalse,
      );
      expect(
        EpisodeMatcher.compatibleEpisodes('Show Special.mkv', 'Show - 01.ja.srt'),
        isFalse,
      );

      // Bracketed/parenthesized [S2] / (S2)
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [S2] - 01.mkv', 'Show (S2) - 01.ja.srt'),
        isTrue,
      );
      expect(
        EpisodeMatcher.compatibleEpisodes('Show [S2] - 01.mkv', 'Show (S1) - 01.ja.srt'),
        isFalse,
      );
    });

    test('Guards extractEpisodeNumber against unbracketed resolution numbers', () {
      for (final file in [
        'Movie.1920x1080.mkv',
        'Movie.1280x720.mkv',
        'Movie.3840x2160.mkv',
        'Movie.480.mkv',
        'Movie.576.mkv',
        'Movie.720.mkv',
        'Movie.1080.mkv',
        'Movie.1440.mkv',
        'Movie.1920.mkv',
        'Movie.2160.mkv',
      ]) {
        expect(EpisodeMatcher.extractEpisodeNumber(file), isNull, reason: file);
      }
      expect(EpisodeMatcher.extractEpisodeNumber('Show.05.1920x1080.mkv'), 5.0);
      expect(EpisodeMatcher.extractEpisodeNumber('Show.05.1080.mkv'), 5.0);
      expect(EpisodeMatcher.extractEpisodeNumber('Show - 1001.ja.srt'), 1001.0);
    });
  });

  group('SubtitleRetimer boundary, small-offset, sentinel & isolate regressions', () {
    List<SubtitleCue> buildIrregularRef(int count, {int startCursor = 40000}) {
      const gaps = [1400, 3100, 900, 4700, 2050, 6200, 1150, 3850, 2600, 5100];
      const durs = [1800, 2900, 1100, 3400, 1550, 2400, 1950, 3200, 1300, 2750];
      final out = <SubtitleCue>[];
      var cursor = startCursor;
      for (var i = 0; i < count; i++) {
        final dur = durs[i % durs.length];
        out.add(SubtitleCue(
          index: i,
          startMs: cursor,
          endMs: cursor + dur,
          rawText: 'Ref $i',
          plainText: 'Ref $i',
        ));
        cursor += dur + gaps[i % gaps.length];
      }
      return out;
    }

    test('Boundary cue straddling a commercial-break split shifts both startMs and endMs by the same offset', () {
      // First half needs -12500ms, second half needs +4500ms (+17s jump that used to stretch endMs!)
      final act1Ref = buildIrregularRef(20, startCursor: 40000);
      final act2Start = act1Ref.last.endMs + 25000;
      final act2Ref = buildIrregularRef(20, startCursor: act2Start);
      final ref = [...act1Ref, ...act2Ref];

      // Build target cues where the last cue of Act 1 crosses past act2TargetStart
      final act1Target = [
        for (var i = 0; i < 20; i++)
          SubtitleCue(
            index: i,
            startMs: act1Ref[i].startMs + 12500,
            endMs: act1Ref[i].endMs + 12500,
            rawText: 'A1 $i',
            plainText: 'A1 $i',
          ),
      ];
      final act2Target = [
        for (var i = 0; i < 20; i++)
          SubtitleCue(
            index: 20 + i,
            startMs: act2Ref[i].startMs - 4500,
            endMs: act2Ref[i].endMs - 4500,
            rawText: 'A2 $i',
            plainText: 'A2 $i',
          ),
      ];

      // Insert a long non-dialogue sign cue starting just BEFORE the split (act2Target.first.startMs)
      // and ending AFTER the split, so it straddles the segment boundary!
      final splitTargetMs = act2Target.first.startMs;
      final straddlingCue = SubtitleCue(
        index: 40,
        startMs: splitTargetMs - 1000,
        endMs: splitTargetMs + 2000,
        rawText: '看板',
        plainText: '看板',
        isSignOrSong: true,
      );
      final target = [...act1Target, straddlingCue, ...act2Target];

      final summary = SubtitleRetimer.alignToReference(
        targetCues: target,
        referenceCues: ref,
      );
      expect(summary.applied, isTrue);
      expect(summary.segmentsCount, 2);
      final shifted = summary.retimedCues[20]; // straddlingCue
      final expectedOffset = summary.segmentOffsetsMs.first; // -12500
      expect(shifted.startMs, straddlingCue.startMs + expectedOffset);
      expect(shifted.endMs, straddlingCue.endMs + expectedOffset);
      expect(shifted.endMs - shifted.startMs, straddlingCue.durationMs);
    });

    test('Boundary cue does not crush to 100ms when second segment offset drops sharply', () {
      // First half needs +2500ms, second half needs -12500ms (-15s drop that used to crush endMs!)
      final act1Ref = buildIrregularRef(20, startCursor: 40000);
      final act2Start = act1Ref.last.endMs + 25000;
      final act2Ref = buildIrregularRef(20, startCursor: act2Start);
      final ref = [...act1Ref, ...act2Ref];

      final act1Target = [
        for (var i = 0; i < 20; i++)
          SubtitleCue(
            index: i,
            startMs: act1Ref[i].startMs - 2500,
            endMs: act1Ref[i].endMs - 2500,
            rawText: 'A1 $i',
            plainText: 'A1 $i',
          ),
      ];
      final act2Target = [
        for (var i = 0; i < 20; i++)
          SubtitleCue(
            index: 20 + i,
            startMs: act2Ref[i].startMs + 12500,
            endMs: act2Ref[i].endMs + 12500,
            rawText: 'A2 $i',
            plainText: 'A2 $i',
          ),
      ];

      final splitTargetMs = act2Target.first.startMs;
      final straddlingCue = SubtitleCue(
        index: 40,
        startMs: splitTargetMs - 1000,
        endMs: splitTargetMs + 2000,
        rawText: 'テロップ',
        plainText: 'テロップ',
        isSignOrSong: true,
      );
      final target = [...act1Target, straddlingCue, ...act2Target];

      final summary = SubtitleRetimer.alignToReference(
        targetCues: target,
        referenceCues: ref,
      );
      expect(summary.applied, isTrue);
      expect(summary.segmentsCount, 2);
      final shifted = summary.retimedCues[20];
      final expectedOffset = summary.segmentOffsetsMs.first; // +2500
      expect(shifted.startMs, straddlingCue.startMs + expectedOffset);
      expect(shifted.endMs, straddlingCue.endMs + expectedOffset);
      expect(shifted.endMs - shifted.startMs, straddlingCue.durationMs);
    });

    test('Detects small offsets in 200ms-349ms range (not blocked by 0ms spacing) and works in isolate', () async {
      // Use short 800ms cues shifted by +260ms so alignment gain clears the 18% gate
      final ref = <SubtitleCue>[];
      var cursor = 30000;
      const gaps = [1100, 2300, 950, 3100, 1700];
      for (var i = 0; i < 30; i++) {
        ref.add(SubtitleCue(
          index: i,
          startMs: cursor,
          endMs: cursor + 800,
          rawText: 'R$i',
          plainText: 'R$i',
        ));
        cursor += 800 + gaps[i % gaps.length];
      }
      final shiftedTarget = [
        for (final r in ref)
          SubtitleCue(
            index: r.index,
            startMs: r.startMs - 260,
            endMs: r.endMs - 260,
            rawText: 'T${r.index}',
            plainText: 'T${r.index}',
          ),
      ];

      final summary = await SubtitleRetimer.alignToReferenceInIsolate(
        targetCues: shiftedTarget,
        referenceCues: ref,
      );
      expect(summary.applied, isTrue);
      expect(summary.segmentOffsetsMs, [260]);
      expect(summary.retimedCues.first.startMs, ref.first.startMs);
      expect(summary.retimedCues.first.endMs, ref.first.endMs);
    });

    test('Handles negative baseline scores cleanly without failing on -1 sentinel', () {
      // Shift target 15s earlier so all target cues precede ref.first.startMs - 1000
      // (scoring -300 each at offset 0 -> baseline is strongly negative).
      final ref = <SubtitleCue>[];
      var cursor = 30000;
      for (var i = 0; i < 20; i++) {
        ref.add(SubtitleCue(
          index: i,
          startMs: cursor,
          endMs: cursor + 700,
          rawText: 'R$i',
          plainText: 'R$i',
        ));
        cursor += 900;
      }
      final earlyTarget = [
        for (var i = 0; i < 10; i++)
          SubtitleCue(
            index: i,
            startMs: ref[i].startMs - 20000,
            endMs: ref[i].endMs - 20000,
            rawText: 'Early $i',
            plainText: 'Early $i',
          ),
      ];

      final summary = SubtitleRetimer.alignToReference(
        targetCues: earlyTarget,
        referenceCues: ref,
      );
      expect(summary.applied, isTrue);
      expect((summary.segmentOffsetsMs.first - 20000).abs(), lessThanOrEqualTo(50));
    });
  });

  test('ASS style check is token-delimited so spoken styles like Red or Top are not filtered out', () {
    const ass = '''
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.00,Red,,0,0,0,,赤いセリフ
Dialogue: 0,0:00:04.00,0:00:06.00,Top,,0,0,0,,上のセリフ
Dialogue: 0,0:00:07.00,0:00:09.00,Subtitles,,0,0,0,,普通の字幕
Dialogue: 0,0:00:10.00,0:00:12.00,OP_Romaji,,0,0,0,,Opening lyrics
Dialogue: 0,0:00:13.00,0:00:15.00,ED,,0,0,0,,Ending lyrics
Dialogue: 0,0:00:16.00,0:00:18.00,Signs-Top,,0,0,0,,看板テキスト
''';
    final cues = SubtitleParser.parse(ass, fileName: 'styles.ass');
    expect(cues, hasLength(6));
    expect(cues[0].isSignOrSong, isFalse); // Red
    expect(cues[1].isSignOrSong, isFalse); // Top
    expect(cues[2].isSignOrSong, isFalse); // Subtitles
    expect(cues[3].isSignOrSong, isTrue); // OP_Romaji
    expect(cues[4].isSignOrSong, isTrue); // ED
    expect(cues[5].isSignOrSong, isTrue); // Signs-Top
  });

  test('Undo Retime finds differently-named original subtitle on single-movie folders', () async {
    final tmp = await Directory.systemTemp.createTemp('kyomi_single_movie_');
    try {
      final movie = File(p.join(tmp.path, 'Spirited Away (2001).mkv'));
      final originalSub = File(p.join(tmp.path, '千と千尋の神隠し.ja.srt'));
      final retimedSub = File(p.join(tmp.path, 'Spirited Away (2001).ja.retimed.srt'));
      await movie.writeAsBytes([1, 2, 3]);
      await originalSub.writeAsString('1\n00:00:01,000 --> 00:00:02,000\n千尋\n');
      await retimedSub.writeAsString('1\n00:00:02,000 --> 00:00:03,000\n千尋\n');

      // Auto-detected single-video folder from disk
      final restored = VideoPlayerScreen.findOriginalNonRetimedSubtitle(
        videoPath: movie.path,
        availableSeriesSubtitles: [retimedSub.path, originalSub.path],
      );
      expect(restored, originalSub.path);

      // Adding a second video disables single-video fallback so unrelated subs aren't paired
      await File(p.join(tmp.path, 'Other Movie.mkv')).writeAsBytes([4, 5, 6]);
      final multiVideo = VideoPlayerScreen.findOriginalNonRetimedSubtitle(
        videoPath: movie.path,
        availableSeriesSubtitles: [retimedSub.path, originalSub.path],
      );
      expect(multiVideo, isNull);
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}
