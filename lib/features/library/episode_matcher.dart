import 'package:path/path.dart' as p;

/// Smart anime episode number extractor and subtitle auto-pairer.
///
/// Handles fansub / release naming conventions so dropping 12 `.mkv`s and 12
/// differently named `.srt`/`.ass` files into a Series folder pairs them
/// accurately without manual renaming.
class EpisodeMatcher {
  static const Set<String> videoExtensions = {
    '.mkv',
    '.mp4',
    '.webm',
    '.m4v',
    '.mov',
    '.avi',
  };

  static const Set<String> subtitleExtensions = {
    '.srt',
    '.ass',
    '.ssa',
    '.vtt',
  };

  static bool isVideoFile(String filePath) =>
      videoExtensions.contains(p.extension(filePath).toLowerCase());

  static bool isSubtitleFile(String filePath) =>
      subtitleExtensions.contains(p.extension(filePath).toLowerCase());

  static bool isDictionaryZip(String filePath) =>
      p.extension(filePath).toLowerCase() == '.zip';

  /// Strips subtitle extension and trailing language/CC/retimed tags so
  /// `<stem>.ja.srt`, `<stem>.ja.cc.srt`, and `<stem>.ja.retimed.srt` all
  /// resolve to `<stem>`.
  static String baseStemWithoutTrackSuffixes(String filePathOrName) {
    String stem = p.basenameWithoutExtension(filePathOrName);
    stem = stem.replaceAll(
      RegExp(
        r'(?:\.(?:ja|jp|jpn|japanese|en|eng|english|chs|cht))?(?:\.(?:cc|retimed|sdh|forced))+$|\.(?:ja|jp|jpn|japanese|en|eng|english|chs|cht)$',
        caseSensitive: false,
      ),
      '',
    );
    return stem.trim();
  }

  /// Extracts a canonical episode number (supports decimals like `12.5` for OVAs)
  /// from messy anime release filenames while ignoring `[CRC32]`, `(1080p)`,
  /// `x264`, `x265`, `10bit`, `264`, `720p`, `AAC2.0`, etc.
  static double? extractEpisodeNumber(String filePathOrName) {
    String name = p.basenameWithoutExtension(filePathOrName);
    // Strip trailing language + `.cc` / `.retimed` / `.sdh` / `.forced` suffixes on multi-dot extensions
    name = name.replaceAll(
      RegExp(
        r'(?:\.(?:ja|jp|jpn|en|eng|chs|cht))?(?:\.(?:cc|retimed|sdh|forced))+$|\.(?:ja|jp|jpn|en|eng|chs|cht)$',
        caseSensitive: false,
      ),
      '',
    );

    // Strip bracketed hashes/tags `[SubsPlease]`, `[A1B2C3D4]`, `(1080p)`, `(BD 1920x1080)`
    String cleaned = name
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(
          RegExp(
            r'\b(1080p|720p|480p|2160p|4k|x264|x265|h\.?264|h\.?265|hevc|av1|10bit|8bit|flac|aac\d?(?:\.\d)?|eac3|bdrip|web-?dl|webrip)\b',
            caseSensitive: false,
          ),
          ' ',
        );

    // 1. Explicit S01E05 / S2E12 / 01x05
    final seMatch = RegExp(
      r'(?:S\d{1,2}\s*E|(?:\b\d{1,2}x))(\d{1,4}(?:\.\d)?)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (seMatch != null) {
      return double.tryParse(seMatch.group(1)!);
    }

    // 2. Japanese 第05話 / 第5話
    final jpMatch = RegExp(r'第\s*(\d{1,4}(?:\.\d)?)\s*[話回]').firstMatch(name);
    if (jpMatch != null) {
      return double.tryParse(jpMatch.group(1)!);
    }

    // 3. Explicit EP05 / Episode 05 / E05
    final epMatch = RegExp(
      r'\b(?:EP|Episode|E)\s*(\d{1,4}(?:\.\d)?)\b',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (epMatch != null) {
      return double.tryParse(epMatch.group(1)!);
    }

    // 4. Dash-separated release style: `Sousou no Frieren - 08` or `Frieren - 08v2`
    final dashMatch = RegExp(
      r'-\s*(\d{1,4}(?:\.\d)?)(?:v\d)?(?:\b|\s|$)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (dashMatch != null) {
      final value = double.tryParse(dashMatch.group(1)!);
      if (value != null && !(value >= 1970 && value <= 2099)) return value;
    }

    // 5. Fallback: last standalone 1–3 digit number (excluding years 1990–2039)
    final standaloneMatches = RegExp(r'(?<!\d)(\d{1,4}(?:\.\d)?)(?!\d)')
        .allMatches(cleaned.replaceAll('_', ' '))
        .toList();
    for (int i = standaloneMatches.length - 1; i >= 0; i--) {
      final val = double.tryParse(standaloneMatches[i].group(1)!);
      if (val != null &&
          val >= 0 &&
          val <= 9999 &&
          !(val >= 1970 && val <= 2099)) {
        return val;
      }
    }
    return null;
  }

  // Only inspect language tags after the episode/title. A title like
  // "English Teacher" must not turn a Japanese track into an English one.
  static String? subtitleLanguage(String path) {
    final stem = p.basenameWithoutExtension(path).toLowerCase();
    final tags = RegExp(
      r'(?:^|[ ._\-\[(])(ja|jp|jpn|japanese|en|eng|english|zh|chs|cht|zho|chi|ko|kor|fr|de|es|ru|it|pt)(?=$|[ ._\-\])])',
    ).allMatches(stem);
    if (tags.isEmpty) return null;
    final last = tags.last;
    if (RegExp(r'\d').hasMatch(stem.substring(last.end))) return null;
    final code = last.group(1)!;
    if (const {'ja', 'jp', 'jpn', 'japanese'}.contains(code)) return 'ja';
    if (const {'en', 'eng', 'english'}.contains(code)) return 'en';
    return code;
  }

  static int? _season(String path) {
    final match = RegExp(
            r'(?:^|[ ._\-\[])(?:s(?:eason)?\s*(\d{1,2})(?=[ ._\-e]|$)|(\d{1,2})x\d)',
            caseSensitive: false)
        .firstMatch(p.basenameWithoutExtension(path));
    return match == null ? null : int.tryParse(match[1] ?? match[2]!);
  }

  static String? _special(String path) {
    final match = RegExp(r'(?:^|[ ._\-\[])(ova|oad|special|sp)(?=[ ._\-\d]|$)',
            caseSensitive: false)
        .firstMatch(p.basenameWithoutExtension(path));
    final tag = match?[1]?.toLowerCase();
    return tag == 'special' ? 'sp' : tag;
  }

  static bool compatibleEpisodes(String video, String subtitle) {
    final a = _season(video);
    final b = _season(subtitle);
    if (a != null && b != null && a != b) return false;
    if (_special(video) != _special(subtitle)) return false;
    final v = extractEpisodeNumber(video);
    final s = extractEpisodeNumber(subtitle);
    return v == null || s == null || (v - s).abs() < 0.001;
  }

  static ({String? primarySubtitle, String? secondarySubtitle})
      matchSubtitlesForVideo(
    String videoPath,
    List<String> subtitlePaths, {
    bool singleVideo = false,
  }) {
    final videoStem = p.basenameWithoutExtension(videoPath).toLowerCase();
    final videoEp = extractEpisodeNumber(videoPath);
    final candidates = <({String path, int score, bool isEnglish})>[];
    for (final path in subtitlePaths) {
      if (!isSubtitleFile(path) || !compatibleEpisodes(videoPath, path))
        continue;
      final lang = subtitleLanguage(path);
      if (lang != null && lang != 'ja' && lang != 'en') continue;
      final exact =
          baseStemWithoutTrackSuffixes(path).toLowerCase() == videoStem;
      final numbered = videoEp != null && extractEpisodeNumber(path) != null;
      if (!exact && !numbered && !(singleVideo && subtitlePaths.length == 1))
        continue;
      final score = (exact ? 100 : 0) +
          (numbered ? 60 : 0) +
          (lang == 'ja' ? 15 : 0) +
          (path.toLowerCase().endsWith('.retimed.srt') ? 25 : 0);
      candidates.add((path: path, score: score, isEnglish: lang == 'en'));
    }
    candidates.sort((a, b) => a.score == b.score
        ? a.path.compareTo(b.path)
        : b.score.compareTo(a.score));
    String? primary;
    String? secondary;
    for (final c in candidates) {
      if (c.isEnglish) {
        secondary ??= c.path;
      } else {
        primary ??= c.path;
      }
    }
    return (primarySubtitle: primary, secondarySubtitle: secondary);
  }

  /// Cleans a messy video filename into a readable display title.
  static String cleanDisplayTitle(String videoPath) {
    final ep = extractEpisodeNumber(videoPath);
    String base = p.basenameWithoutExtension(videoPath);
    base = base
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'\([^)]*\)'), '')
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (ep != null) {
      final epLabel = ep == ep.roundToDouble()
          ? ep.toInt().toString().padLeft(2, '0')
          : ep.toString();
      return 'Episode $epLabel — $base';
    }
    return base.isEmpty ? p.basename(videoPath) : base;
  }
}
