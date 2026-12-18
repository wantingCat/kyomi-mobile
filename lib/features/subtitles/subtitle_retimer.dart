import 'dart:isolate';
import 'dart:math' as math;
import 'mkv_subtitle_extractor.dart';
import 'subtitle_models.dart';

/// Language-agnostic subtitle-to-subtitle synchronizer inspired by `alass`
/// and hardened with Kyomi Desktop's dialogue-overlap confidence gates.
///
/// Aligns an out-of-sync external subtitle track (e.g., Japanese TV/Web rip `.srt`)
/// against a synced reference subtitle track (e.g., embedded English `.mkv` dialogue).
/// Handles both global constant offsets AND mid-episode commercial break splits,
/// while refusing to corrupt already-synced or sparse sign-only tracks.
class SubtitleRetimer {
  static const int _minScore = -1 << 50;

  /// Runs [alignToReference] on a background isolate so large subtitle files
  /// never block Flutter's UI thread.
  static Future<RetimeSummary> alignToReferenceInIsolate({
    required List<SubtitleCue> targetCues,
    required List<SubtitleCue> referenceCues,
    int maxSearchShiftMs = 35000,
    double splitPenaltyMs = 9500,
  }) {
    final targetCopy = List<SubtitleCue>.of(targetCues);
    final refCopy = List<SubtitleCue>.of(referenceCues);
    return Isolate.run(
      () => alignToReference(
        targetCues: targetCopy,
        referenceCues: refCopy,
        maxSearchShiftMs: maxSearchShiftMs,
        splitPenaltyMs: splitPenaltyMs,
      ),
    );
  }

  // Keep integer scoring, tie breaks and confidence checks in sync with
  // src-tauri/src/subtitles/alignment.rs. Both suites use retiming.json.
  static RetimeSummary alignToReference({
    required List<SubtitleCue> targetCues,
    required List<SubtitleCue> referenceCues,
    int maxSearchShiftMs = 35000,
    double splitPenaltyMs = 9500,
  }) {
    RetimeSummary unchanged({bool synced = false, double confidence = 0}) =>
        RetimeSummary(
          retimedCues: targetCues,
          segmentsCount: synced ? 1 : 0,
          segmentOffsetsMs: const [0],
          matchConfidence: confidence,
          applied: false,
          alreadyInSync: synced,
        );

    final target = _dialogue(targetCues);
    final ref = _dialogue(referenceCues);
    if (target.length < 5 || ref.length < 15) return unchanged();
    final span = target.last.endMs - target.first.startMs;
    if (target.length >= 25 &&
        (span <= 0 || ref.last.endMs - ref.first.startMs < span * 55 ~/ 100)) {
      return unchanged();
    }

    final cand = _candidates(target, ref, maxSearchShiftMs);
    if (cand.offsets.isEmpty) return unchanged();
    int globalScore(int offset) =>
        target.fold<int>(0, (sum, cue) => sum + _score(cue, offset, ref));
    final baseline = globalScore(0);
    var best = 0;
    var bestScore = _minScore;
    final refined = <int>[];
    for (var i = 0; i < cand.offsets.length; i++) {
      final base = cand.offsets[i];
      final isExactZeroBaseline =
          cand.appendedZero && i == cand.offsets.length - 1;
      final radius = isExactZeroBaseline ? 0 : 150;
      var bestOff = base;
      var peak = _minScore;
      for (var off = base - radius; off <= base + radius; off += 10) {
        if (off.abs() > maxSearchShiftMs) continue;
        final score = globalScore(off);
        if (score > peak || (score == peak && off.abs() < bestOff.abs())) {
          bestOff = off;
          peak = score;
        }
      }
      if (!refined.contains(bestOff)) {
        refined.add(bestOff);
      }
      if (peak > bestScore ||
          (peak == bestScore && bestOff.abs() < best.abs())) {
        bestScore = peak;
        best = bestOff;
      }
    }
    if (!refined.contains(0)) {
      refined.add(0);
    }

    final shifts = _fit(target, ref, refined, best, splitPenaltyMs.round());
    var score = 0;
    var hits = 0;
    for (var i = 0; i < target.length; i++) {
      final cue = target[i];
      final value = _score(cue, math.max(-cue.startMs, shifts[i]), ref);
      score += value;
      if (value > 250) hits++;
    }
    if (score <= 0 || score * 100 < baseline * 118) {
      hits = target.where((cue) => _score(cue, 0, ref) > 250).length;
      shifts.fillRange(0, shifts.length, 0);
    }
    final confidence = hits / target.length;
    if (confidence < 0.30) return unchanged();
    if (shifts.every((ms) => ms == 0)) {
      return unchanged(synced: true, confidence: confidence);
    }

    final segments = <({int start, int offset})>[];
    for (var i = 0; i < shifts.length; i++) {
      if (i == 0 || shifts[i] != shifts[i - 1]) {
        segments
            .add((start: i == 0 ? 0 : target[i].startMs, offset: shifts[i]));
      }
    }
    int offsetAt(int ms) {
      final segment = segments.lastWhere(
        (s) => s.start <= ms,
        orElse: () => segments.first,
      );
      return segment.offset;
    }

    return RetimeSummary(
      retimedCues: targetCues.map((cue) {
        final offset = offsetAt(cue.startMs);
        final start = math.max<int>(0, cue.startMs + offset);
        final end = math.max<int>(
          cue.endMs + offset,
          start + math.min<int>(100, cue.durationMs),
        );
        return cue.copyWithTiming(
          startMs: start,
          endMs: end,
        );
      }).toList(),
      segmentsCount: segments.length,
      segmentOffsetsMs: segments.map((s) => s.offset).toList(),
      matchConfidence: confidence,
      applied: true,
      alreadyInSync: false,
    );
  }

  static List<SubtitleCue> _dialogue(List<SubtitleCue> cues) {
    final sorted = cues
        .where((c) =>
            !c.isSignOrSong &&
            c.durationMs > 0 &&
            c.durationMs <= 15000 &&
            !MkvSubtitleExtractor.isEarlyBumperCue(c.startMs, c.plainText))
        .toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    final result = <SubtitleCue>[];
    for (final cue in sorted) {
      if (result.isNotEmpty &&
          cue.startMs - result.last.startMs < 40 &&
          (cue.endMs - result.last.endMs).abs() < 40) {
        continue;
      }
      result.add(cue);
    }
    return result;
  }

  static int _lowerBound(List<SubtitleCue> ref, int ms, {bool end = false}) {
    var lo = 0;
    var hi = ref.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if ((end ? ref[mid].endMs : ref[mid].startMs) < ms) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  static int _score(SubtitleCue cue, int offset, List<SubtitleCue> ref) {
    final start = cue.startMs + offset;
    final end = cue.endMs + offset;
    if (end < 0) return -400;
    if (end < ref.first.startMs - 1000) return -300;
    var best = 0;
    for (var i = _lowerBound(ref, start - 500, end: true);
        i < ref.length;
        i++) {
      final r = ref[i];
      if (r.startMs > end + 500) break;
      final overlap = math.max<int>(
          0, math.min<int>(end, r.endMs) - math.max<int>(start, r.startMs));
      final bonus = math.max<int>(0, 250 - (start - r.startMs).abs()) * 2;
      best = math.max(best, overlap + bonus);
    }
    return best;
  }

  static ({List<int> offsets, bool appendedZero}) _candidates(
      List<SubtitleCue> target, List<SubtitleCue> ref, int limit) {
    final histogram = <int, int>{};
    for (final t in target) {
      for (var i = _lowerBound(ref, t.startMs - limit); i < ref.length; i++) {
        final r = ref[i];
        final delta = r.startMs - t.startMs;
        if (delta > limit) break;
        final diff = (t.durationMs - r.durationMs).abs();
        if (diff > 2500) continue;
        final bin = (delta / 50).round() * 50;
        final weight = math.max(200, 1500 - diff ~/ 2);
        for (final offset in [bin - 50, bin, bin + 50]) {
          histogram[offset] =
              (histogram[offset] ?? 0) + weight * (offset == bin ? 2 : 1);
        }
      }
    }
    if (histogram.isEmpty) return (offsets: const [], appendedZero: false);
    final ranked = histogram.keys.toList()
      ..sort((a, b) {
        final score = histogram[b]!.compareTo(histogram[a]!);
        if (score != 0) return score;
        final distance = a.abs().compareTo(b.abs());
        return distance != 0 ? distance : a.compareTo(b);
      });
    // Pick up to 9 distinct histogram peaks FIRST, then append 0ms as an
    // unshifted baseline so small offsets in (-350ms, +350ms) aren't blocked.
    final result = <int>[];
    for (final offset in ranked) {
      if (result.every((v) => (v - offset).abs() >= 350)) result.add(offset);
      if (result.length == 9) break;
    }
    final appendedZero = !result.contains(0);
    if (appendedZero) {
      result.add(0);
    }
    return (offsets: result, appendedZero: appendedZero);
  }

  // Penalize changing offset between adjacent lines. Backtrack the best path
  // so a commercial break can shift the second half independently.
  static List<int> _fit(List<SubtitleCue> target, List<SubtitleCue> ref,
      List<int> offsets, int best, int penalty) {
    final n = target.length;
    final k = offsets.length;
    if (n < 20 || k < 2) return List.filled(n, best);
    var scores = [
      for (final off in offsets)
        _score(target.first, off, ref) - (off == best ? 0 : 200)
    ];
    final back = List.generate(n, (_) => List.filled(k, 0));
    for (var i = 1; i < n; i++) {
      final next = List.filled(k, 0);
      for (var j = 0; j < k; j++) {
        var value = scores[j];
        back[i][j] = j;
        for (var prev = 0; prev < k; prev++) {
          if (scores[prev] - penalty > value) {
            value = scores[prev] - penalty;
            back[i][j] = prev;
          }
        }
        next[j] = value + _score(target[i], offsets[j], ref);
      }
      scores = next;
    }
    var index = scores.lastIndexOf(scores.reduce(math.max));
    final shifts = List.filled(n, 0);
    for (var i = n - 1; i >= 0; i--) {
      shifts[i] = offsets[index];
      index = back[i][index];
    }
    return shifts;
  }
}
