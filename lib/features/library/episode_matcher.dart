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

  static const Set<String> _languageCodes = {
    'ja',
    'jp',
    'jpn',
    'japanese',
    'en',
    'eng',
    'english',
    'zh',
    'chs',
    'cht',
    'zho',
    'chi',
    'ko',
    'kor',
    'fr',
    'de',
    'es',
    'ru',
    'it',
    'pt',
  };

  static const Set<int> _resolutionNumbers = {
    480,
    576,
    720,
    1080,
    1440,
    1920,
    2160,
  };

  static bool _isResolutionNumber(double value) =>
      value == value.roundToDouble() &&
      _resolutionNumbers.contains(value.toInt());

  static String _normalizeLangCode(String code) {
    if (const {'ja', 'jp', 'jpn', 'japanese'}.contains(code)) return 'ja';
    if (const {'en', 'eng', 'english'}.contains(code)) return 'en';
    return code;
  }

  static bool _isTrailingMetaToken(String token) {
    if (const {
      'cc',
      'sdh',
      'forced',
      'hi',
      'retimed',
      'default',
      'dub',
      'dubbed',
      'sub',
      'subs',
      'raw',
      'remux',
      'uncensored',
      'dual',
      'audio',
      'multi',
      'bd',
      'bdrip',
      'bluray',
      'web',
      'webdl',
      'webrip',
      'dl',
      'dvd',
      'dvdrip',
      'hevc',
      'av1',
      '10bit',
      '8bit',
      'flac',
      'aac',
      'eac3',
      'opus',
      'dts',
      '4k',
      '2k',
      'uhd',
      'fhd',
      'hd',
    }.contains(token)) {
      return true;
    }
    return RegExp(
      r'^(?:v\d+|\d{3,4}[pi]|\d{3,4}x\d{3,4}|[0-9a-f]{8}|x26[45]|h\.?26[45]|aac\d?(?:\.\d)?|ddp?\d?(?:\.\d)?)$',
    ).hasMatch(token);
  }

  /// Strips subtitle extension and trailing language/CC/retimed/version tags so
  /// `<stem>.ja.srt`, `<stem>.ja.cc.srt`, and `<stem>.ja.retimed.srt` all
  /// resolve to `<stem>`.
  static String baseStemWithoutTrackSuffixes(String filePathOrName) {
    String stem = p.basenameWithoutExtension(filePathOrName);
    stem = stem.replaceAll(
      RegExp(
        r'(?:\.(?:ja|jp|jpn|japanese|en|eng|english|zh|chs|cht|zho|chi|ko|kor|fr|de|es|ru|it|pt)(?:-[a-z]{2,4})?)?(?:\.(?:cc|retimed|sdh|forced|hi|v\d+))+$|\.(?:ja|jp|jpn|japanese|en|eng|english|zh|chs|cht|zho|chi|ko|kor|fr|de|es|ru|it|pt)(?:-[a-z]{2,4})?$',
        caseSensitive: false,
      ),
      '',
    );
    return stem.trim();
  }

  /// Extracts a canonical episode number (supports decimals like `12.5` for OVAs)
  /// from messy anime release filenames while ignoring `[CRC32]`, `(1080p)`,
  /// `1920x1080`, `x264`, `x265`, `10bit`, `264`, `720p`, `AAC2.0`, etc.
  static double? extractEpisodeNumber(String filePathOrName) {
    String name = baseStemWithoutTrackSuffixes(filePathOrName);

    // Strip bracketed hashes/tags `[SubsPlease]`, `[A1B2C3D4]`, `(1080p)`, `(BD 1920x1080)`
    // and unbracketed WxH resolutions like `1920x1080` or `1280x720`.
    String cleaned = name
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'\b\d{3,4}x\d{3,4}\b', caseSensitive: false), ' ')
        .replaceAll(
          RegExp(
            r'\b(2160[pi]|1440[pi]|1080[pi]|720[pi]|576[pi]|480[pi]|4k|2k|uhd|x264|x265|h\.?264|h\.?265|hevc|av1|10bit|8bit|flac|aac\d?(?:\.\d)?|ddp?\d?(?:\.\d)?|eac3|opus|bdrip|web-?dl|webrip)\b',
            caseSensitive: false,
          ),
          ' ',
        );

    // 1. Explicit S01E05 / S2E12 / 01x05
    final seMatch = RegExp(
      r'(?:(S\d{1,2}\s*E)|(?:\b\d{1,2}x))(\d{1,4}(?:\.\d)?)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (seMatch != null) {
      final value = double.tryParse(seMatch.group(2)!);
      final isExplicitSE = seMatch.group(1) != null;
      if (value != null && (isExplicitSE || !_isResolutionNumber(value))) {
        return value;
      }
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
      if (value != null &&
          !(value >= 1970 && value <= 2099) &&
          !_isResolutionNumber(value)) {
        return value;
      }
    }

    // 5. Fallback: last standalone number (excluding years 1970–2099 and resolutions)
    final standaloneMatches = RegExp(r'(?<!\d)(\d{1,4}(?:\.\d)?)(?!\d)')
        .allMatches(cleaned.replaceAll('_', ' '))
        .toList();
    for (int i = standaloneMatches.length - 1; i >= 0; i--) {
      final val = double.tryParse(standaloneMatches[i].group(1)!);
      if (val != null &&
          val >= 0 &&
          val <= 9999 &&
          !(val >= 1970 && val <= 2099) &&
          !_isResolutionNumber(val)) {
        return val;
      }
    }
    return null;
  }

  /// Detects a trailing dot- or bracket-delimited subtitle language suffix
  /// (e.g. `.ja`, `.jpn`, `.eng`, `[ENG]`, `.ja.cc`, `.eng.v2`, `[ENG][1080p]`)
  /// while ignoring bare prose words inside episode titles like `Kono Sekai de`,
  /// `Do It`, or `En Garde`.
  static String? subtitleLanguage(String path) {
    var tail = p.basenameWithoutExtension(path).trim().toLowerCase();
    while (tail.isNotEmpty) {
      // 1. Trailing dot language suffix: `.ja`, `.jpn`, `.eng`, `.ja-jp`
      final dotLang =
          RegExp(r'\.([a-z]{2,8})(?:-[a-z]{2,4})?$').firstMatch(tail);
      if (dotLang != null && _languageCodes.contains(dotLang.group(1)!)) {
        return _normalizeLangCode(dotLang.group(1)!);
      }

      // 2. Trailing bracketed/parenthesized language or metadata tag
      final bracketEnd =
          RegExp(r'[\s._-]*([\[(])([^\[\]()]+)[\])]$').firstMatch(tail);
      if (bracketEnd != null) {
        final open = bracketEnd.group(1)!;
        final close = tail[tail.length - 1];
        final balanced =
            (open == '[' && close == ']') || (open == '(' && close == ')');
        if (balanced) {
          final inner = bracketEnd.group(2)!.trim();
          final innerLang = RegExp(
            r'^([a-z]{2,8})(?:-[a-z]{2,4})?(?:[\s._-](?:cc|sdh|forced|hi))?$',
          ).firstMatch(inner);
          if (innerLang != null &&
              _languageCodes.contains(innerLang.group(1)!)) {
            return _normalizeLangCode(innerLang.group(1)!);
          }
          final tokens = inner
              .split(RegExp(r'[\s._\-+]+'))
              .where((t) => t.isNotEmpty)
              .toList();
          if (tokens.isNotEmpty && tokens.every(_isTrailingMetaToken)) {
            tail = tail.substring(0, bracketEnd.start).trimRight();
            continue;
          }
        }
      }

      // 3. Trailing dot track/version/resolution/CRC modifier
      final dotMeta = RegExp(
        r'\.(?:cc|retimed|sdh|forced|hi|default|v\d+|\d{3,4}[pi]|\d{3,4}x\d{3,4}|[0-9a-f]{8})$',
      ).firstMatch(tail);
      if (dotMeta != null) {
        tail = tail.substring(0, dotMeta.start).trimRight();
        continue;
      }

      // 4. Trailing version suffix separated by whitespace/underscore/hyphen
      final verMeta = RegExp(r'[\s._-]v\d+$').firstMatch(tail);
      if (verMeta != null) {
        tail = tail.substring(0, verMeta.start).trimRight();
        continue;
      }

      break;
    }
    return null;
  }

  static int? _season(String path) {
    final cleaned = p.basenameWithoutExtension(path).replaceAll(
          RegExp(r'\b\d{3,4}x\d{3,4}\b', caseSensitive: false),
          ' ',
        );
    final match = RegExp(
      r'(?:^|[ ._\-\[(])(?:s(?:eason)?[\s._-]*(\d{1,2})(?=[ ._\-\])e]|$)|(\d{1,2})x\d{1,3}(?=[ ._\-\])]|$))',
      caseSensitive: false,
    ).firstMatch(cleaned);
    return match == null ? null : int.tryParse(match[1] ?? match[2]!);
  }

  static String? _special(String path) {
    final stem = p.basenameWithoutExtension(path);

    String normalize(String raw) {
      final tag = raw.toLowerCase();
      return tag == 'special' ? 'sp' : tag;
    }

    // 1. Bracketed / parenthesized special tag: `[OVA]`, `(OVA)`, `[SP]`, `(Special)`, `[OVA 01]`
    final bracketed = RegExp(
      r'([\[(])\s*(ova|oad|special|sp)(?:[\s._-]*\d{1,3})?\s*([\])])',
      caseSensitive: false,
    ).firstMatch(stem);
    if (bracketed != null) {
      final open = bracketed.group(1)!;
      final close = bracketed.group(3)!;
      if ((open == '[' && close == ']') || (open == '(' && close == ')')) {
        return normalize(bracketed.group(2)!);
      }
    }

    // 2. Numbered special marker: `OVA 01`, `SP02`, `Special 1`, `OVA - 01`
    final numbered = RegExp(
      r'(?:^|[ ._\-\[(])(ova|oad|special|sp)[\s._-]*(\d{1,3})(?=[ ._\-\])]|$)',
      caseSensitive: false,
    ).firstMatch(stem);
    if (numbered != null) {
      final numVal = int.tryParse(numbered.group(2)!);
      if (numVal != null && !_resolutionNumbers.contains(numVal)) {
        return normalize(numbered.group(1)!);
      }
    }

    // 3. Unbracketed bare special word only when no regular episode number exists
    //    (avoids misclassifying episode titles like `Jujutsu Kaisen - 01 - You Are My Special.mkv`).
    if (extractEpisodeNumber(path) == null) {
      final bare = RegExp(
        r'(?:^|[ ._\-\[(])(ova|oad|special|sp)(?=[ ._\-\])]|$)',
        caseSensitive: false,
      ).firstMatch(stem);
      if (bare != null) {
        return normalize(bare.group(1)!);
      }
    }

    return null;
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
      if (!isSubtitleFile(path) || !compatibleEpisodes(videoPath, path)) {
        continue;
      }
      final lang = subtitleLanguage(path);
      if (lang != null && lang != 'ja' && lang != 'en') continue;
      final exact =
          baseStemWithoutTrackSuffixes(path).toLowerCase() == videoStem;
      final numbered = videoEp != null && extractEpisodeNumber(path) != null;
      if (!exact && !numbered && !(singleVideo && subtitlePaths.length == 1)) {
        continue;
      }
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
