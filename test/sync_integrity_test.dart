import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kyomi/core/db/app_database.dart';
import 'package:kyomi/features/dictionary/yomitan_importer.dart';
import 'package:kyomi/features/dictionary/yomitan_lookup_service.dart';
import 'package:kyomi/features/library/anilist_sync_service.dart';
import 'package:kyomi/features/library/library_repository.dart';
import 'package:kyomi/features/library/series_metadata_service.dart';
import 'package:kyomi/features/transfer/wifi_transfer_server.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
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

  test('Uploading untagged .srt removes stale untagged .ass while preserving .en.srt', () async {
    final oldAss = File(p.join(series.path, 'Show S02E01.ass'));
    final enSub = File(p.join(series.path, 'Show S02E01.en.srt'));
    await oldAss.writeAsString('stale ass');
    await enSub.writeAsString('english sub');

    final res = await upload(
      utf8.encode('1\n00:00:01,000 --> 00:00:02,000\n新しい字幕\n'),
      name: 'Show S02E01.srt',
    );
    expect(res.statusCode, 200);
    expect(await oldAss.exists(), isFalse);
    expect(await enSub.exists(), isTrue);
    expect(await File(p.join(series.path, 'Show S02E01.srt')).exists(), isTrue);

    final snap = await LibraryRepository.scanLibrary();
    expect(
      p.basename(snap.seriesList.single.episodes.single.primarySubtitlePath!),
      'Show S02E01.srt',
    );
  });

  test('DB upgrade from v1 is idempotent even when playback_settings already exists', () async {
    final db = await AppDatabase.instance();
    await db.execute('DROP TABLE anilist_scrobble_queue');
    await db.insert('playback_settings', {'id': 1, 'threshold': 90, 'resume': 0});
    await db.execute('PRAGMA user_version = 1');
    await AppDatabase.close();

    final upgraded = await AppDatabase.instance();
    final tables = await upgraded.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('anilist_scrobble_queue', 'playback_settings')",
    );
    expect(tables.map((r) => r['name']).toSet(), {
      'anilist_scrobble_queue',
      'playback_settings',
    });
    final settings = await PlaybackSettings.load(upgraded);
    expect(settings.thresholdPercent, 90);
    expect(settings.resume, isFalse);
  });

  test('AniList scrobble treats null progress on PLANNING entries as 0', () async {
    SharedPreferences.setMockInitialValues({
      'anilist_token': 'test-token',
      'anilist_user_id': 77,
      'anilist_auto_sync': true,
    });
    addTearDown(() => AniListSyncService.setTestTransport(null));

    Map<String, dynamic>? savedVars;
    AniListSyncService.setTestTransport((query, variables, token) async {
      if (query.contains('MediaList(')) {
        return (
          statusCode: 200,
          body: jsonEncode({
            'data': {
              'MediaList': {
                'id': 501,
                'status': 'PLANNING',
                'progress': null,
              },
            },
          }),
        );
      }
      if (query.contains('SaveMediaListEntry')) {
        savedVars = Map<String, dynamic>.from(variables);
        return (
          statusCode: 200,
          body: jsonEncode({
            'data': {
              'SaveMediaListEntry': {
                'id': 501,
                'status': variables['status'],
                'progress': variables['progress'],
              },
            },
          }),
        );
      }
      return null;
    });

    final db = await AppDatabase.instance();
    await db.insert('anilist_scrobble_queue', {
      'anilist_id': 154587,
      'episode_number': 1,
      'total_episodes': 28,
      'queued_at': DateTime.now().millisecondsSinceEpoch,
    });

    final synced = await AniListSyncService.flushQueue();
    expect(synced, 1);
    expect(savedVars, isNotNull);
    expect(savedVars!['mediaId'], 154587);
    expect(savedVars!['progress'], 1);
    expect(savedVars!['status'], 'CURRENT');
    expect(await db.query('anilist_scrobble_queue'), isEmpty);
  });

  test('Sweeps stale .upload-* temp folders on startup/scan without touching active uploads', () async {
    // 1. Stale crash-interrupted upload inside an otherwise empty series folder + .kyomi_meta
    final orphanSeries = await LibraryRepository.ensureSeriesFolder('Interrupted Show');
    final orphanMeta = SeriesMetadataService.metaDirForSeries(orphanSeries.path);
    await orphanMeta.create(recursive: true);
    await File(p.join(orphanMeta.path, 'poster.jpg')).writeAsBytes([1, 2, 3]);
    final staleStaging = await orphanSeries.createTemp('.upload-');
    await File(p.join(staleStaging.path, 'data.part')).writeAsBytes([9, 9, 9]);

    // 2. Active registered staging dir inside a live series folder
    final activeStaging = await series.createTemp('.upload-');
    await File(p.join(activeStaging.path, 'data.part')).writeAsBytes([7, 7, 7]);
    LibraryRepository.registerActiveUploadStagingDir(activeStaging.path);
    addTearDown(() => LibraryRepository.unregisterActiveUploadStagingDir(activeStaging.path));

    final removed = await LibraryRepository.sweepStaleUploadTempDirs();
    expect(removed, 1);
    expect(await staleStaging.exists(), isFalse);
    expect(await orphanSeries.exists(), isFalse); // Empty folder cleanup no longer blocked!
    expect(await activeStaging.exists(), isTrue); // Live upload preserved!
  });

  test('LAN IP ranking prefers Wi-Fi RFC1918 over cellular, VPN, AirDrop, and public 172.x', () {
    expect(WifiTransferServer.isPrivateLanIpv4('192.168.1.42'), isTrue);
    expect(WifiTransferServer.isPrivateLanIpv4('172.16.0.5'), isTrue);
    expect(WifiTransferServer.isPrivateLanIpv4('172.31.255.1'), isTrue);
    expect(WifiTransferServer.isPrivateLanIpv4('172.56.10.20'), isFalse); // Public cellular
    expect(WifiTransferServer.isPrivateLanIpv4('169.254.1.2'), isFalse); // Link-local

    final ranked = WifiTransferServer.rankLanIpv4Candidates([
      (interfaceName: 'pdp_ip0', address: '10.12.34.56'),
      (interfaceName: 'rmnet_data0', address: '172.56.10.20'),
      (interfaceName: 'utun0', address: '10.8.0.2'),
      (interfaceName: 'awdl0', address: '169.254.12.34'),
      (interfaceName: 'en0', address: '192.168.1.42'),
      (interfaceName: 'tailscale0', address: '100.64.0.9'),
    ]);
    expect(ranked.first, '192.168.1.42');
    expect(ranked, isNot(contains('169.254.12.34')));
  });

  test('Concurrent start() shares a single socket and restart() cleanly rebinds', () async {
    final server = WifiTransferServer();
    addTearDown(server.stop);

    final results = await Future.wait([
      server.start(
        preferredPort: 0,
        enableUdpDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
      ),
      server.start(
        preferredPort: 0,
        enableUdpDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
      ),
    ]);
    expect(results[0], results[1]);
    expect(server.isRunning, isTrue);

    final restartedUrl = await server.restart();
    expect(server.isRunning, isTrue);
    final uri = Uri.parse(restartedUrl);
    final sock = await Socket.connect(uri.host, uri.port);
    try {
      sock.write('GET /api/status HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n');
      await sock.flush();
      final rawResp = await utf8.decoder.bind(sock).join();
      expect(rawResp, contains('200 OK'));
      expect(rawResp, contains('"app":"Kyomi"'));
    } finally {
      await sock.close();
    }
  });

  test('YomitanImporter deduplicates matching revision and replaces older revision cleanly', () async {
    Future<File> buildDictZip(String name, String revision, String word) async {
      final archive = Archive();
      final idxBytes = utf8.encode(jsonEncode({
        'title': 'Dedup Dict',
        'revision': revision,
        'format': 3,
      }));
      final termBytes = utf8.encode(jsonEncode([
        [word, 'てすと', 'n', '', 100, ['meaning'], 1, ''],
      ]));
      archive.addFile(ArchiveFile('index.json', idxBytes.length, idxBytes));
      archive.addFile(ArchiveFile('term_bank_1.json', termBytes.length, termBytes));
      final zipFile = File(p.join(root.path, name));
      await zipFile.writeAsBytes(ZipEncoder().encode(archive)!);
      return zipFile;
    }

    final v1 = await buildDictZip('d_v1.zip', '1.0', '試す');
    final first = await YomitanImporter.importZipFile(v1);
    final second = await YomitanImporter.importZipFile(v1);
    expect(second.id, first.id);
    expect(await YomitanLookupService.listDictionaries(), hasLength(1));

    // Newer revision replaces v1 cleanly instead of creating a second row
    final v2 = await buildDictZip('d_v2.zip', '2.0', '更新');
    final replaced = await YomitanImporter.importZipFile(v2);
    expect(replaced.revision, '2.0');
    final all = await YomitanLookupService.listDictionaries();
    expect(all, hasLength(1));
    expect(all.single.revision, '2.0');
  });

  test('DELETE /api/file removes paired companion subtitles and empties the folder', () async {
    final jpSub = File(p.join(series.path, 'Show S02E01.ja.srt'));
    await jpSub.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nテスト\n');
    final meta = SeriesMetadataService.metaDirForSeries(series.path);
    await meta.create(recursive: true);
    await File(p.join(meta.path, 'poster.jpg')).writeAsBytes([1, 2, 3]);
    await LibraryRepository.saveWatchProgress(
      videoPath: video.path,
      positionMs: 5000,
      durationMs: 10000,
      triggerAniListScrobble: false,
    );

    final res = await handler(
      Request(
        'DELETE',
        Uri.http('localhost', '/api/file', {'path': video.path}),
      ),
    );
    expect(res.statusCode, 200);
    expect(await video.exists(), isFalse);
    expect(await jpSub.exists(), isFalse);
    expect(await series.exists(), isFalse);
    expect(await (await AppDatabase.instance()).query('watch_progress'), isEmpty);
  });
}
