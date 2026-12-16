import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kyomi/core/db/app_database.dart';
import 'package:kyomi/features/library/library_repository.dart';
import 'package:kyomi/features/library/series_metadata_service.dart';
import 'package:kyomi/features/transfer/wifi_transfer_server.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory root;
  late Directory series;
  late Handler handler;
  late File video;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kyomi_integrity_');
    AppDatabase.setTestDatabasePath(p.join(root.path, 'db.sqlite'));
    LibraryRepository.setTestRootPath(p.join(root.path, 'Media'));
    series = await LibraryRepository.ensureSeriesFolder('Show');
    video = File(p.join(series.path, 'Show S02E01.mkv'));
    await video.writeAsString('original');
    handler = WifiTransferServer().buildHandler();
  });
  tearDown(() async {
    await AppDatabase.close();
    AppDatabase.setTestDatabasePath(null);
    LibraryRepository.setTestRootPath(null);
    await root.delete(recursive: true);
  });
  Future<Response> upload(Object body,
          {String name = 'Show S02E01.mkv', int? length}) async =>
      await handler(Request(
          'POST',
          Uri.http(
              'localhost', '/api/upload', {'series': 'Show', 'filename': name}),
          body: body,
          headers: {if (length != null) 'content-length': '$length'}));
  Future<Response> post(String endpoint, Object body) async => await handler(
      Request('POST', Uri.parse('http://localhost/api/sync/$endpoint'),
          body: jsonEncode(body)));
  Future<void> verifyOriginal() async {
    expect(await video.readAsString(), 'original');
    expect(
        series
            .listSync()
            .whereType<Directory>()
            .where((d) => p.basename(d.path).startsWith('.upload-')),
        isEmpty);
  }

  for (final length in [1, 7]) {
    test('Wrong byte count $length leaves the destination alone', () async {
      expect((await upload(Stream.value([1, 2, 3]), length: length)).statusCode,
          400);
      await verifyOriginal();
    });
  }
  test('Empty upload does not erase the original', () async {
    expect((await upload(<int>[])).statusCode, 400);
    await verifyOriginal();
  });
  test('Disconnected stream is cleaned up and retry succeeds', () async {
    Stream<List<int>> interrupted() async* {
      yield [1, 2];
      throw const SocketException('simulated disconnect');
    }

    expect((await upload(interrupted())).statusCode, 500);
    await verifyOriginal();
    expect((await upload([4, 5, 6])).statusCode, 200);
    expect(await video.readAsBytes(), [4, 5, 6]);
  });
  test('A second upload to the same target cannot interleave bytes', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    Stream<List<int>> slow() async* {
      started.complete();
      await release.future;
      yield [1, 2];
    }

    final first = upload(slow());
    await started.future;
    try {
      expect((await upload([9])).statusCode, 409);
    } finally {
      release.complete();
      await first;
    }
    expect(await video.readAsBytes(), [1, 2]);
  });
  test('Failed destination replacement preserves unrelated files', () async {
    await Directory(p.join(series.path, 'blocked.mkv')).create();
    expect((await upload([1], name: 'blocked.mkv')).statusCode, 500);
    await verifyOriginal();
  });
  test('Repeated identical uploads produce one file', () async {
    for (var i = 0; i < 3; i++) {
      expect((await upload([1, 2])).statusCode, 200);
    }
    expect(series.listSync().whereType<File>(), hasLength(1));
  });
  for (final threshold in [49, 101, '85']) {
    test('Reject malformed playback threshold $threshold', () async {
      final result = await post('progress', {
        'items': [],
        'playback': {'thresholdPercent': threshold, 'resume': false}
      });
      expect(result.statusCode, 400);
      expect((await PlaybackSettings.load(await AppDatabase.instance())).resume,
          isTrue);
    });
  }
  for (final endpoint in ['words', 'progress']) {
    test(
        'Reject malformed $endpoint batch instead of reporting partial success',
        () async {
      final key = endpoint == 'words' ? 'words' : 'items';
      final result = await post(endpoint, {
        key: [
          {'expression': 'test'},
          42
        ]
      });
      expect(result.statusCode, 400);
      expect(
          await (await AppDatabase.instance()).query('saved_words'), isEmpty);
    });
  }
  test('Progress rollback also rolls back preferences', () async {
    final response = await post('progress', {
      'items': [
        for (final ms in [1000, -1])
          {
            'seriesName': 'Show',
            'videoName': 'Show S02E01.mkv',
            'positionMs': ms,
            'updatedAt': ms == 1000 ? 10 : 11
          }
      ],
      'playback': {'thresholdPercent': 99, 'resume': false}
    });
    expect(response.statusCode, 400);
    final db = await AppDatabase.instance();
    expect(await db.query('watch_progress'), isEmpty);
    expect((await PlaybackSettings.load(db)).thresholdPercent, 85);
  });
  test('Name fallback respects known series IDs', () async {
    final meta = SeriesMetadataService.metaDirForSeries(series.path);
    await meta.create(recursive: true);
    await File(p.join(meta.path, 'meta.json')).writeAsString(
        jsonEncode(const SeriesMetadata(anilistId: 33).toJson()));
    for (final id in [44, 33]) {
      final result = await post('progress', {
        'items': [
          {
            'seriesName': 'Show',
            'videoName': 'Show S02E01.mkv',
            'anilistId': id,
            'episodeNumber': 1,
            'positionMs': 60,
            'updatedAt': 2001
          }
        ]
      });
      expect(
          jsonDecode(await result.readAsString())['updated'], id == 33 ? 1 : 0);
    }
  });
  test('Older and tied updates preserve position and local subtitle offset',
      () async {
    await LibraryRepository.saveWatchProgress(
        videoPath: video.path,
        positionMs: 40,
        durationMs: 100,
        updatedAtMs: 2000,
        subtitleOffsetMs: 700,
        triggerAniListScrobble: false);
    for (final ms in [1999, 2000, 2001]) {
      final result = await post('progress', {
        'items': [
          {
            'seriesName': 'Show',
            'videoName': 'Show S02E01.mkv',
            'positionMs': 60,
            'updatedAt': ms
          }
        ]
      });
      expect(jsonDecode(await result.readAsString())['updated'],
          ms == 2001 ? 1 : 0);
      final row =
          (await (await AppDatabase.instance()).query('watch_progress')).single;
      expect(row['position_ms'], ms == 2001 ? 60 : 40);
      expect(row['subtitle_offset_ms'], 700);
      expect(row['duration_ms'], 100);
    }
  });
  for (final suffix in ['en', 'zh', 'ko']) {
    test('Uploading $suffix does not remove Japanese files or settings',
        () async {
      final jp = File(p.join(series.path, 'Show S02E01.ja.srt'));
      await jp.writeAsString('original');
      await LibraryRepository.saveWatchProgress(
          videoPath: video.path,
          positionMs: 10,
          durationMs: 100,
          subtitleOffsetMs: 500,
          externalSubPath: jp.path,
          triggerAniListScrobble: false);
      expect(
          (await upload([1], name: 'Show S02E01.$suffix.srt')).statusCode, 200);
      expect(await jp.exists(), isTrue);
      final row =
          (await (await AppDatabase.instance()).query('watch_progress')).single;
      expect(row['subtitle_offset_ms'], 500);
      expect(row['external_sub_path'], jp.path);
    });
  }
  test('Japanese replacement cannot reset a different season', () async {
    await LibraryRepository.saveWatchProgress(
        videoPath: video.path,
        positionMs: 10,
        durationMs: 100,
        subtitleOffsetMs: 600,
        triggerAniListScrobble: false);
    expect((await upload([1], name: 'Show S01E01.ja.srt')).statusCode, 200);
    final row =
        (await (await AppDatabase.instance()).query('watch_progress')).single;
    expect(row['subtitle_offset_ms'], 600);
  });
}
