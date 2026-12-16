import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kyomi/features/library/episode_matcher.dart';
import 'package:kyomi/features/subtitles/subtitle_parser.dart';
import 'package:kyomi/features/subtitles/subtitle_models.dart';
import 'package:kyomi/features/subtitles/subtitle_retimer.dart';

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
}
