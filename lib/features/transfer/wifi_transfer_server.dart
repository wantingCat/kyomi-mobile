import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../dictionary/yomitan_importer.dart';
import '../dictionary/yomitan_lookup_service.dart';
import '../library/anilist_sync_service.dart';
import '../library/episode_matcher.dart';
import '../library/library_repository.dart';
import '../library/series_metadata_service.dart';

class TransferEvent {
  final String fileName;
  final String targetLabel;
  final double progress;
  final bool completed;
  final String? error;
  final double? mbps;

  const TransferEvent({
    required this.fileName,
    required this.targetLabel,
    required this.progress,
    this.completed = false,
    this.error,
    this.mbps,
  });
}

class WifiTransferServer {
  static const int protocolVersion = 2;
  static const int udpDiscoveryPort = 48888;
  static const List<int> candidateHttpPorts = [8080, 8088, 8765, 0];

  HttpServer? _server;
  RawDatagramSocket? _udpDiscoverySocket;
  StreamSubscription<RawSocketEvent>? _udpSub;
  Future<String>? _startFuture;
  InternetAddress? _lastBindAddress;
  int? _lastPreferredPort;
  bool _lastEnableUdpDiscovery = true;
  String? _activeUrl;
  List<String> _candidateUrls = const [];
  String? _lastError;
  bool _viewWantsWakelock = false;
  int _activeUploadCount = 0;
  final _activeTargets = <String>{};
  final List<TransferEvent> _recentEvents = [];

  final StreamController<TransferEvent> _eventsController =
      StreamController<TransferEvent>.broadcast();
  final VoidCallbackList onLibraryChanged = VoidCallbackList();
  final VoidCallbackList onStateChanged = VoidCallbackList();

  Stream<TransferEvent> get events => _eventsController.stream;
  bool get isRunning => _server != null;
  bool get isStarting => _startFuture != null;
  String? get activeUrl => _activeUrl;
  List<String> get candidateUrls => List.unmodifiable(_candidateUrls);
  String? get lastError => _lastError;
  int? get activePort => _server?.port;
  List<TransferEvent> get recentEvents => List.unmodifiable(_recentEvents);

  void _recordEvent(TransferEvent ev) {
    final idx = _recentEvents.indexWhere((e) => e.fileName == ev.fileName);
    if (idx >= 0) {
      _recentEvents[idx] = ev;
    } else {
      _recentEvents.insert(0, ev);
      if (_recentEvents.length > 20) {
        _recentEvents.removeLast();
      }
    }
    if (!_eventsController.isClosed) {
      _eventsController.add(ev);
    }
    onStateChanged.notify();
  }

  static String get currentPlatformLabel {
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return Platform.operatingSystem;
  }

  static String get currentDeviceName {
    try {
      final raw = Platform.localHostname.trim();
      if (raw.isNotEmpty && raw.toLowerCase() != 'localhost') {
        return raw;
      }
    } catch (_) {}
    if (Platform.isIOS) return 'Kyomi iPad';
    if (Platform.isAndroid) return 'Kyomi Android';
    return 'Kyomi Device';
  }

  /// Exposes the full Protocol v2 HTTP handler for both live LAN sockets and unit tests.
  Handler buildHandler() {
    final router = Router()
      ..get('/', _handleIndexHtml)
      ..get('/api/status', _handleStatusJson)
      ..post('/api/series', _handleCreateSeries)
      ..post('/api/upload', _handleRawFileUpload)
      ..post('/api/upload-dictionary', _handleDictionaryUpload)
      ..delete('/api/file', _handleDeleteFile)
      ..get('/api/sync/progress', _handleGetSyncProgress)
      ..post('/api/sync/progress', _handlePostSyncProgress)
      ..get('/api/sync/words', _handleGetSyncWords)
      ..post('/api/sync/words', _handlePostSyncWords)
      ..post('/api/sync/anilist-auth', _handlePostAniListAuth);

    return const Pipeline().addHandler(router.call);
  }

  void setViewKeepAwake(bool keepAwake) {
    _viewWantsWakelock = keepAwake;
    _refreshWakelock();
  }

  void _refreshWakelock() {
    final shouldWake =
        _server != null && (_viewWantsWakelock || _activeUploadCount > 0);
    try {
      if (shouldWake) {
        WakelockPlus.enable().ignore();
      } else {
        WakelockPlus.disable().ignore();
      }
    } catch (_) {}
  }

  Future<String> start({
    int? preferredPort,
    bool enableUdpDiscovery = true,
    InternetAddress? bindAddress,
  }) async {
    if (_server != null && _activeUrl != null) {
      return _activeUrl!;
    }
    if (_startFuture != null) {
      return _startFuture!;
    }

    _lastPreferredPort = preferredPort;
    _lastEnableUdpDiscovery = enableUdpDiscovery;
    _lastBindAddress = bindAddress;
    _lastError = null;
    onStateChanged.notify();

    final future = _startInternal(
      preferredPort: preferredPort,
      enableUdpDiscovery: enableUdpDiscovery,
      bindAddress: bindAddress,
    );
    _startFuture = future;
    try {
      return await future;
    } catch (e) {
      _lastError = e.toString();
      rethrow;
    } finally {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
      onStateChanged.notify();
    }
  }

  Future<String> _startInternal({
    int? preferredPort,
    required bool enableUdpDiscovery,
    InternetAddress? bindAddress,
  }) async {
    final handler = buildHandler();
    final addr = bindAddress ?? InternetAddress.anyIPv4;
    final portsToTry = <int>[
      if (preferredPort != null) preferredPort,
      ...candidateHttpPorts.where((p) => p != preferredPort),
    ];

    HttpServer? bound;
    Object? lastErr;
    for (final port in portsToTry) {
      try {
        bound = await shelf_io.serve(handler, addr, port, shared: true);
        break;
      } on SocketException catch (e) {
        lastErr = e;
      }
    }
    if (bound == null) {
      throw lastErr ?? const SocketException('Unable to bind transfer server');
    }
    _server = bound;

    await _refreshLanAddressesInternal(
      forceLoopback: bindAddress == InternetAddress.loopbackIPv4,
    );

    if (enableUdpDiscovery) {
      await _startUdpDiscovery();
    }
    _refreshWakelock();
    return _activeUrl!;
  }

  /// Rebinds listening sockets cleanly (critical after iOS/Android background resume
  /// where the OS silently reclaims POSIX listening sockets) and refreshes LAN IPs.
  Future<String> restart() async {
    final preferredPort = _lastPreferredPort;
    final enableUdp = _lastEnableUdpDiscovery;
    final bindAddr = _lastBindAddress;
    await stop();
    return start(
      preferredPort: preferredPort,
      enableUdpDiscovery: enableUdp,
      bindAddress: bindAddr,
    );
  }

  /// Called when the app returns to the foreground. Rebinds sockets if the server
  /// was running (and no upload is actively streaming) so iOS/Android never stay
  /// stuck on dead backgrounded sockets or stale IPs.
  Future<void> handleAppResumed() async {
    if (!isRunning || _startFuture != null) return;
    if (_activeUploadCount > 0) {
      await refreshLanAddresses();
      return;
    }
    try {
      await restart();
    } catch (_) {}
  }

  Future<String?> refreshLanAddresses() async {
    if (_server == null) return null;
    await _refreshLanAddressesInternal(
      forceLoopback: _lastBindAddress == InternetAddress.loopbackIPv4,
    );
    _sendLanAnnouncementProbe();
    onStateChanged.notify();
    return _activeUrl;
  }

  Future<void> _refreshLanAddressesInternal({bool forceLoopback = false}) async {
    final port = _server?.port;
    if (port == null) return;
    if (forceLoopback) {
      _candidateUrls = ['http://127.0.0.1:$port'];
      _activeUrl = _candidateUrls.first;
      return;
    }
    final ips = await _resolveLanIps();
    _candidateUrls = [for (final ip in ips) 'http://$ip:$port'];
    _activeUrl = _candidateUrls.isNotEmpty
        ? _candidateUrls.first
        : 'http://127.0.0.1:$port';
  }

  Future<void> _startUdpDiscovery() async {
    await _stopUdpDiscovery();
    try {
      final udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        udpDiscoveryPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
      try {
        udp.broadcastEnabled = true;
      } catch (_) {}
      _udpDiscoverySocket = udp;
      _udpSub = udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = udp.receive();
        if (dg == null || _server == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true).trim();
        if (msg.startsWith('KYOMI_DISCOVER')) {
          final replyUrl = _bestUrlForPeer(dg.address.address);
          final reply = jsonEncode({
            'app': 'Kyomi',
            'protocolVersion': protocolVersion,
            'platform': currentPlatformLabel,
            'deviceName': currentDeviceName,
            if (replyUrl != null) 'url': replyUrl,
            'port': _server!.port,
          });
          try {
            udp.send(utf8.encode(reply), dg.address, dg.port);
          } catch (_) {}
          if (replyUrl == null) {
            unawaited(refreshLanAddresses());
          }
        }
      });
      // Send a single outgoing LAN UDP broadcast on startup so iOS 14+ immediately
      // triggers the native Local Network permission dialog instead of silently
      // dropping incoming HTTP (:8080) and UDP (:48888) packets.
      _sendLanAnnouncementProbe();
    } catch (_) {
      // Best-effort UDP bind — HTTP server continues even if port 48888 is busy
    }
  }

  String? _bestUrlForPeer(String peerIp) {
    final nonLoopback = _candidateUrls
        .where((u) => !u.contains('://127.0.0.1:'))
        .toList();
    if (nonLoopback.isEmpty) return null;
    final peerParts = peerIp.split('.');
    if (peerParts.length == 4) {
      final subnetPrefix =
          'http://${peerParts[0]}.${peerParts[1]}.${peerParts[2]}.';
      for (final u in nonLoopback) {
        if (u.startsWith(subnetPrefix)) return u;
      }
    }
    return nonLoopback.first;
  }

  void _sendLanAnnouncementProbe() {
    final udp = _udpDiscoverySocket;
    final port = _server?.port;
    if (udp == null || port == null) return;
    if (_lastBindAddress == InternetAddress.loopbackIPv4) return;

    final primaryUrl = _bestUrlForPeer('');
    final announceBytes = utf8.encode(
      jsonEncode({
        'app': 'Kyomi',
        'event': 'announce',
        'protocolVersion': protocolVersion,
        'platform': currentPlatformLabel,
        'deviceName': currentDeviceName,
        if (primaryUrl != null) 'url': primaryUrl,
        'port': port,
      }),
    );
    try {
      udp.send(
        announceBytes,
        InternetAddress('255.255.255.255'),
        udpDiscoveryPort,
      );
    } catch (_) {}

    if (primaryUrl != null) {
      final host = Uri.tryParse(primaryUrl)?.host;
      final parts = host?.split('.');
      if (parts != null && parts.length == 4) {
        try {
          udp.send(
            announceBytes,
            InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'),
            udpDiscoveryPort,
          );
        } catch (_) {}
      }
    }
  }

  Future<void> _stopUdpDiscovery() async {
    await _udpSub?.cancel();
    _udpSub = null;
    try {
      _udpDiscoverySocket?.close();
    } catch (_) {}
    _udpDiscoverySocket = null;
  }

  Future<void> stop() async {
    await _stopUdpDiscovery();
    await _server?.close(force: true);
    _server = null;
    _activeUrl = null;
    _candidateUrls = const [];
    _activeUploadCount = 0;
    _refreshWakelock();
    onStateChanged.notify();
  }

  static bool isPrivateLanIpv4(String ip) {
    final parts = ip.trim().split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final v = int.tryParse(part);
      if (v == null || v < 0 || v > 255) return false;
      octets.add(v);
    }
    final a = octets[0];
    final b = octets[1];
    if (a == 192 && b == 168) return true;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  static bool _isValidNonLoopbackIpv4(String ip) {
    final parts = ip.trim().split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final v = int.tryParse(part);
      if (v == null || v < 0 || v > 255) return false;
      octets.add(v);
    }
    final a = octets[0];
    final b = octets[1];
    if (a == 0 || a == 127 || a >= 224) return false;
    if (a == 169 && b == 254) return false; // Link-local (APIPA/AWDL)
    return true;
  }

  static int _scoreLanInterface(String interfaceName, String ip) {
    final name = interfaceName.toLowerCase();
    int score = 0;

    final isPreferredWifiOrLan = name == 'en0' ||
        name == 'en1' ||
        name.startsWith('wlan') ||
        name.startsWith('swlan') ||
        name.startsWith('ap') ||
        name.contains('wi-fi') ||
        name.contains('wifi') ||
        name.startsWith('eth');

    final isCellularOrVirtual = name.startsWith('pdp_ip') ||
        name.startsWith('rmnet') ||
        name.startsWith('r_rmnet') ||
        name.startsWith('ccmni') ||
        name.startsWith('utun') ||
        name.startsWith('tun') ||
        name.startsWith('tap') ||
        name.startsWith('ppp') ||
        name.startsWith('wg') ||
        name.startsWith('tailscale') ||
        name.startsWith('ipsec') ||
        name.startsWith('awdl') ||
        name.startsWith('llw') ||
        name.startsWith('anpi') ||
        name.startsWith('lo') ||
        name.startsWith('dummy') ||
        name.startsWith('docker') ||
        name.startsWith('veth') ||
        name.startsWith('virbr') ||
        name.contains('vethernet') ||
        name.contains('wsl') ||
        name.contains('hyper-v');

    if (isPreferredWifiOrLan) score += 100;
    if (isCellularOrVirtual) score -= 200;

    if (ip.startsWith('192.168.')) {
      score += 40;
    } else if (isPrivateLanIpv4(ip)) {
      score += 25;
    } else if (ip.startsWith('100.')) {
      score -= 80; // CGNAT / Tailscale
    } else {
      score -= 120; // Public / cellular routable IP
    }

    return score;
  }

  /// Ranks IPv4 interface addresses so Wi-Fi/LAN (`en0`/`wlan0`, RFC1918) always
  /// wins over cellular (`pdp_ip0`/`rmnet_data0`), VPN (`utun0`/`tun0`), AirDrop
  /// (`awdl0`), link-local (`169.254.x.x`), and public cellular IPs (`172.56.x.x`).
  static List<String> rankLanIpv4Candidates(
    List<({String interfaceName, String address})> candidates, {
    String? wifiPluginIp,
  }) {
    final scored = <String, int>{};

    for (final c in candidates) {
      final ip = c.address.trim();
      if (!_isValidNonLoopbackIpv4(ip)) continue;
      final score = _scoreLanInterface(c.interfaceName, ip);
      final prev = scored[ip];
      if (prev == null || score > prev) {
        scored[ip] = score;
      }
    }

    if (wifiPluginIp != null) {
      final clean = wifiPluginIp.trim();
      if (_isValidNonLoopbackIpv4(clean)) {
        final boost = isPrivateLanIpv4(clean) ? 160 : 50;
        final prev = scored[clean];
        if (prev == null || boost > prev) {
          scored[clean] = boost;
        }
      }
    }

    final sorted = scored.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return sorted.map((e) => e.key).toList();
  }

  Future<List<String>> _resolveLanIps() async {
    String? wifiIp;
    try {
      final raw = await NetworkInfo().getWifiIP();
      if (raw != null && raw.trim().isNotEmpty && raw.trim() != '0.0.0.0') {
        wifiIp = raw.trim();
      }
    } catch (_) {}

    final rawCandidates = <({String interfaceName, String address})>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            rawCandidates.add((interfaceName: iface.name, address: addr.address));
          }
        }
      }
    } catch (_) {}

    final ranked = rankLanIpv4Candidates(rawCandidates, wifiPluginIp: wifiIp);
    return ranked.isEmpty ? const ['127.0.0.1'] : ranked;
  }

  Future<Response> _handleStatusJson(Request req) async {
    final lib = await LibraryRepository.scanLibrary();
    final dicts = await YomitanLookupService.listDictionaries();
    final anilistConnected = await AniListSyncService.isConnected();

    final seriesPayload = <Map<String, dynamic>>[];
    for (final s in lib.seriesList) {
      final epList = <Map<String, dynamic>>[];
      for (final ep in s.episodes) {
        int? subSizeBytes;
        if (ep.primarySubtitlePath != null &&
            ep.primarySubtitlePath!.isNotEmpty) {
          try {
            final sf = File(ep.primarySubtitlePath!);
            if (await sf.exists()) {
              subSizeBytes = await sf.length();
            }
          } catch (_) {}
        }

        epList.add({
          'title': ep.displayTitle,
          'videoName': p.basename(ep.videoPath),
          'videoPath': ep.videoPath,
          'sizeFormatted': LibraryRepository.formatBytes(ep.fileSizeBytes),
          'subtitleName': ep.primarySubtitlePath != null
              ? p.basename(ep.primarySubtitlePath!)
              : null,
          'episodeNumber': ep.episodeNumber,
          'videoSizeBytes': ep.fileSizeBytes,
          'subtitleSizeBytes': subSizeBytes,
          'positionMs': ep.watchedPositionMs,
          'durationMs': ep.totalDurationMs,
          'completed': ep.isCompleted,
          'updatedAt': ep.lastWatchedAt?.millisecondsSinceEpoch ?? 0,
        });
      }

      seriesPayload.add({
        'name': s.name,
        'anilistId': s.metadata?.anilistId,
        'titleRomaji': s.metadata?.titleRomaji,
        'titleEnglish': s.metadata?.titleEnglish,
        'totalFormatted': LibraryRepository.formatBytes(s.totalBytes),
        'episodes': epList,
        'subtitles': [for (final sub in s.allSubtitlePaths) p.basename(sub)],
      });
    }

    final payload = {
      'app': 'Kyomi',
      'protocolVersion': protocolVersion,
      'platform': currentPlatformLabel,
      'deviceName': currentDeviceName,
      'anilistConnected': anilistConnected,
      'totalBytes': lib.totalStorageBytes,
      'totalFormatted': LibraryRepository.formatBytes(lib.totalStorageBytes),
      'series': seriesPayload,
      'dictionaries': [
        for (final d in dicts)
          {
            'title': d.title,
            'terms': d.termCount,
            'meta': d.metaCount,
            'kanji': d.kanjiCount,
          },
      ],
    };

    return Response.ok(
      jsonEncode(payload),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  static List<int>? _decodeOptionalBase64(Object? raw) {
    if (raw is! String) return null;
    String s = raw.trim();
    if (s.isEmpty) return null;
    final commaIdx = s.indexOf(',');
    if (s.startsWith('data:') && commaIdx != -1) {
      s = s.substring(commaIdx + 1);
    }
    try {
      return base64Decode(s);
    } catch (_) {
      return null;
    }
  }

  Future<Response> _handleCreateSeries(Request req) async {
    final body = await req.readAsString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    final name = (data['name']?.toString() ?? '').trim();
    if (name.isEmpty) {
      return Response.badRequest(body: 'Series name required');
    }

    final dir = await LibraryRepository.ensureSeriesFolder(name);

    final anilistId = (data['anilistId'] as num?)?.toInt();
    final metadataMap = data['metadata'] is Map
        ? Map<String, dynamic>.from(data['metadata'] as Map)
        : null;
    final posterBytes = _decodeOptionalBase64(data['posterBase64']);
    final bannerBytes = _decodeOptionalBase64(data['bannerBase64']);

    if (anilistId != null ||
        metadataMap != null ||
        posterBytes != null ||
        bannerBytes != null) {
      await SeriesMetadataService.writeSyncedMetadata(
        seriesDirPath: dir.path,
        anilistId: anilistId,
        rawMetadata: metadataMap,
        posterBytes: posterBytes,
        bannerBytes: bannerBytes,
      );
    }

    onLibraryChanged.notify();
    return Response.ok(
      jsonEncode({
        'ok': true,
        'name': p.basename(dir.path),
        if (anilistId != null) 'anilistId': anilistId,
      }),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  /// Streams raw request body directly to disk (`O(1)` memory even on 4GB MKVs).
  Future<Response> _handleRawFileUpload(Request req) async {
    final seriesParam = req.url.queryParameters['series'] ?? 'Unsorted Anime';
    final rawName = req.url.queryParameters['filename'] ?? 'upload.bin';
    final safeFileName = p.basename(rawName);

    // If user accidentally drops a Yomitan .zip into the anime zone, route it cleanly!
    if (EpisodeMatcher.isDictionaryZip(safeFileName)) {
      return _handleDictionaryUpload(req);
    }

    final seriesDir = await LibraryRepository.ensureSeriesFolder(seriesParam);
    final destFile = File(p.join(seriesDir.path, safeFileName));
    // Competing subtitle variants can remove each other during cleanup.
    final isSubtitle = EpisodeMatcher.isSubtitleFile(safeFileName);
    final target = isSubtitle
        ? p.join(seriesDir.path, EpisodeMatcher.baseStemWithoutTrackSuffixes(safeFileName))
        : destFile.path;
    if (!_activeTargets.add(target.toLowerCase())) {
      return Response(409, body: 'This file is already being uploaded.');
    }
    Directory? staging;
    var installed = false;

    final contentLength =
        int.tryParse(req.headers['content-length'] ?? '') ?? 0;
    int received = 0;

    _activeUploadCount++;
    _refreshWakelock();

    try {
      staging = await seriesDir.createTemp('.upload-');
      LibraryRepository.registerActiveUploadStagingDir(staging.path);
      final tempFile = File(p.join(staging.path, 'data.part'));
      final startedAt = DateTime.now().millisecondsSinceEpoch;
      var lastEmitAt = 0;
      _recordEvent(
        TransferEvent(
          fileName: safeFileName,
          targetLabel: seriesParam,
          progress: 0.0,
        ),
      );
      final sink = await tempFile.open(mode: FileMode.write);
      try {
        await for (final chunk in req.read()) {
          await sink.writeFrom(chunk);
          received += chunk.length;
          if (contentLength > 0) {
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - lastEmitAt >= 100 || received >= contentLength) {
              lastEmitAt = now;
              final elapsedSec = ((now - startedAt) / 1000.0).clamp(0.05, 1e9);
              final mbps = received / (1024 * 1024) / elapsedSec;
              _recordEvent(
                TransferEvent(
                  fileName: safeFileName,
                  targetLabel: seriesParam,
                  progress: (received / contentLength).clamp(0.0, 0.99),
                  mbps: mbps,
                ),
              );
            }
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received == 0 ||
          (req.headers.containsKey('content-length') && received != contentLength)) {
        throw const FormatException('Incomplete upload. Please retry.');
      }

      // Same filesystem rename replaces the old file atomically on Android/iOS.
      await tempFile.rename(destFile.path);
      installed = true;
      if (isSubtitle) {
        await LibraryRepository.prepareCleanSubtitleReplacement(
          seriesDir,
          safeFileName,
        );
      }

      _recordEvent(
        TransferEvent(
          fileName: safeFileName,
          targetLabel: seriesParam,
          progress: 1.0,
          completed: true,
        ),
      );
      onLibraryChanged.notify();

      return Response.ok(
        jsonEncode({
          'ok': true,
          'file': safeFileName,
          'sizeBytes': received,
        }),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    } catch (e) {
      if (installed) onLibraryChanged.notify();
      final message = installed
          ? 'Subtitle saved, but old subtitle settings could not be cleared. $e'
          : 'Upload failed. $e';
      _recordEvent(
        TransferEvent(
          fileName: safeFileName,
          targetLabel: seriesParam,
          progress: 0,
          error: message,
        ),
      );
      return e is FormatException
          ? Response.badRequest(body: message)
          : Response.internalServerError(body: message);
    } finally {
      _activeTargets.remove(target.toLowerCase());
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException catch (e) {
        stderr.writeln('Could not remove upload staging directory: $e');
      } finally {
        if (staging != null) {
          LibraryRepository.unregisterActiveUploadStagingDir(staging.path);
        }
      }
      _activeUploadCount = (_activeUploadCount - 1).clamp(0, 999);
      _refreshWakelock();
    }
  }

  Future<Response> _handleDictionaryUpload(Request req) async {
    final rawName = req.url.queryParameters['filename'] ?? 'dictionary.zip';
    final safeName = p.basename(rawName);
    final dictLockKey = 'dict:${safeName.toLowerCase()}';
    if (!_activeTargets.add(dictLockKey)) {
      return Response(409, body: 'This dictionary is already being imported.');
    }

    final tmpDir = await getTemporaryDirectory();
    final tmpZip = File(
      p.join(
        tmpDir.path,
        'dict_${DateTime.now().millisecondsSinceEpoch}_$safeName',
      ),
    );
    final contentLength =
        int.tryParse(req.headers['content-length'] ?? '') ?? 0;
    int received = 0;

    _activeUploadCount++;
    _refreshWakelock();

    try {
      final startedAt = DateTime.now().millisecondsSinceEpoch;
      var lastEmitAt = 0;
      _recordEvent(
        TransferEvent(
          fileName: safeName,
          targetLabel: 'Receiving dictionary archive...',
          progress: 0.0,
        ),
      );

      final sink = await tmpZip.open(mode: FileMode.write);
      try {
        await for (final chunk in req.read()) {
          await sink.writeFrom(chunk);
          received += chunk.length;
          if (contentLength > 0) {
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - lastEmitAt >= 100 || received >= contentLength) {
              lastEmitAt = now;
              final elapsedSec = ((now - startedAt) / 1000.0).clamp(0.05, 1e9);
              final mbps = received / (1024 * 1024) / elapsedSec;
              _recordEvent(
                TransferEvent(
                  fileName: safeName,
                  targetLabel: 'Receiving dictionary archive...',
                  progress: ((received / contentLength) * 0.25).clamp(0.0, 0.25),
                  mbps: mbps,
                ),
              );
            }
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (received == 0 ||
          (req.headers.containsKey('content-length') &&
              received != contentLength)) {
        throw const FormatException('Incomplete dictionary upload. Please retry.');
      }

      final imported = await YomitanImporter.importZipFile(
        tmpZip,
        onProgress: (prog, status) {
          _recordEvent(
            TransferEvent(
              fileName: safeName,
              targetLabel: status,
              progress: (0.25 + prog * 0.75).clamp(0.25, 0.99),
            ),
          );
        },
      );

      _recordEvent(
        TransferEvent(
          fileName: imported.title,
          targetLabel: 'Yomitan Dictionary Ready',
          progress: 1.0,
          completed: true,
        ),
      );
      onLibraryChanged.notify();

      return Response.ok(
        jsonEncode({
          'ok': true,
          'dictionary': imported.title,
          'terms': imported.termCount,
        }),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    } catch (e) {
      _recordEvent(
        TransferEvent(
          fileName: safeName,
          targetLabel: 'Dictionary Import Failed',
          progress: 0,
          error: e.toString(),
        ),
      );
      return e is FormatException
          ? Response.badRequest(body: e.toString())
          : Response.internalServerError(body: e.toString());
    } finally {
      _activeTargets.remove(dictLockKey);
      _activeUploadCount = (_activeUploadCount - 1).clamp(0, 999);
      _refreshWakelock();
      if (await tmpZip.exists()) {
        await tmpZip.delete();
      }
    }
  }

  Future<Response> _handleDeleteFile(Request req) async {
    final targetPath = req.url.queryParameters['path'];
    if (targetPath == null || targetPath.isEmpty) {
      return Response.badRequest(body: 'Missing path');
    }
    final mediaRoot = await LibraryRepository.mediaRootDir();
    final normalizedTarget = p.normalize(targetPath);
    if (!p.isWithin(mediaRoot.path, normalizedTarget)) {
      return Response.forbidden('Path outside Media directory');
    }
    final f = File(normalizedTarget);
    final parentDir = f.parent;
    if (EpisodeMatcher.isVideoFile(normalizedTarget)) {
      await LibraryRepository.deleteVideoFileAndCompanions(f);
    } else if (await f.exists()) {
      await f.delete();
      if (parentDir.path != mediaRoot.path) {
        await LibraryRepository.cleanupSeriesFolderIfEmpty(parentDir);
      }
    }
    onLibraryChanged.notify();
    return Response.ok(
      jsonEncode({'ok': true}),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  Future<Response> _handleGetSyncProgress(Request req) async {
    final lib = await LibraryRepository.scanLibrary();
    final items = <Map<String, dynamic>>[];

    for (final s in lib.seriesList) {
      for (final ep in s.episodes) {
        items.add({
          'seriesName': s.name,
          'anilistId': s.metadata?.anilistId,
          'videoName': p.basename(ep.videoPath),
          'episodeNumber': ep.episodeNumber,
          'positionMs': ep.watchedPositionMs,
          'durationMs': ep.totalDurationMs,
          'completed': ep.isCompleted,
          'updatedAt': ep.lastWatchedAt?.millisecondsSinceEpoch ?? 0,
        });
      }
    }

    return Response.ok(
      jsonEncode({'items': items}),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  Future<Response> _handlePostSyncProgress(Request req) async {
    try {
      final body = await req.readAsString();
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return Response.badRequest(body: 'Expected JSON object');
      }
      final rawItems = decoded['items'];
      if (rawItems is! List || rawItems.any((item) => item is! Map)) {
        return Response.badRequest(body: 'Expected items array');
      }

      final items = rawItems
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      final settings = decoded['playback'];
      PlaybackSettings? playback;
      if (settings != null) {
        if (settings is! Map || settings['resume'] is! bool ||
            settings['thresholdPercent'] is! int ||
            settings['thresholdPercent'] < 50 || settings['thresholdPercent'] > 100) {
          return Response.badRequest(body: 'Invalid playback settings');
        }
        playback = PlaybackSettings(
          thresholdPercent: settings['thresholdPercent'] as int,
          resume: settings['resume'] as bool,
        );
      }
      final updated = await LibraryRepository.syncWatchProgressFromRemote(
        items, playback: playback,
      );
      if (updated > 0 || playback != null) {
        onLibraryChanged.notify();
      }

      return Response.ok(
        jsonEncode({'ok': true, 'updated': updated}),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    } catch (e) {
      return Response.badRequest(body: e.toString());
    }
  }

  Future<Response> _handleGetSyncWords(Request req) async {
    final sinceParam = req.url.queryParameters['since'] ?? '0';
    final sinceMs = int.tryParse(sinceParam) ?? 0;
    final words = await YomitanLookupService.listSavedWordsSince(sinceMs);

    final payload = {
      'words': [
        for (final w in words)
          {
            'id': w.id,
            'expression': w.expression,
            'reading': w.reading,
            'glossarySummary': w.glossarySummary,
            'sentence': w.sentence,
            'seriesTitle': w.seriesTitle,
            'episodeTitle': w.episodeTitle,
            'timestampMs': w.timestampMs,
            'createdAt': w.createdAt.millisecondsSinceEpoch,
          },
      ],
    };

    return Response.ok(
      jsonEncode(payload),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }

  Future<Response> _handlePostSyncWords(Request req) async {
    try {
      final body = await req.readAsString();
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return Response.badRequest(body: 'Expected JSON object');
      }
      final rawList = decoded['words'] ?? decoded['items'];
      if (rawList is! List || rawList.any((item) => item is! Map)) {
        return Response.badRequest(body: 'Expected words array');
      }

      final wordMaps = rawList
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      final inserted = await YomitanLookupService.upsertSyncedWords(wordMaps);
      if (inserted > 0) {
        onLibraryChanged.notify();
      }

      return Response.ok(
        jsonEncode({'ok': true, 'inserted': inserted}),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    } catch (e) {
      return Response.badRequest(body: e.toString());
    }
  }

  Future<Response> _handlePostAniListAuth(Request req) async {
    try {
      final body = await req.readAsString();
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return Response.badRequest(body: 'Expected JSON object');
      }
      final rawToken = decoded['token']?.toString() ?? '';
      final account = await AniListSyncService.connectWithToken(rawToken);
      onLibraryChanged.notify();

      return Response.ok(
        jsonEncode({
          'ok': true,
          'userId': account.userId,
          'userName': account.userName,
          'avatarUrl': account.avatarUrl,
        }),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    } catch (e) {
      return Response.badRequest(
        body: jsonEncode({'ok': false, 'error': e.toString()}),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
  }

  Response _handleIndexHtml(Request req) {
    return Response.ok(
      _webDashboardHtml,
      headers: {'content-type': 'text/html; charset=utf-8'},
    );
  }
}

class VoidCallbackList {
  final List<void Function()> _listeners = [];
  void add(void Function() cb) => _listeners.add(cb);
  void remove(void Function() cb) => _listeners.remove(cb);
  void notify() {
    for (final cb in List.of(_listeners)) {
      cb();
    }
  }
}

const String _webDashboardHtml = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Kyomi 興味 — Wi-Fi Sync &amp; Transfer</title>
<style>
  :root {
    --bg: #0b0d14;
    --surface: #12141f;
    --elevated: #181b29;
    --border: #222638;
    --text: #f3f4f8;
    --muted: #a2a9be;
    --accent: #a78bfa;
    --gold: #ffd166;
    --green: #4ade80;
    --danger: #ef5350;
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    background: var(--bg);
    color: var(--text);
    max-width: 1040px;
    margin: 0 auto;
    padding: 32px 24px 64px;
  }
  header {
    display: flex; align-items: center; justify-content: space-between;
    margin-bottom: 28px; padding-bottom: 18px; border-bottom: 1px solid var(--border);
  }
  .brand { display: flex; align-items: center; gap: 14px; }
  .logo {
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 14px; padding: 10px 14px; font-size: 22px; font-weight: 700;
    letter-spacing: 2px;
  }
  .brand h1 { font-size: 22px; font-weight: 700; }
  .brand p { font-size: 13px; color: var(--muted); margin-top: 2px; }
  .storage-pill {
    background: var(--surface); border: 1px solid var(--border);
    padding: 8px 14px; border-radius: 99px; font-size: 13px; color: var(--muted);
  }
  .grid { display: grid; grid-template-columns: 1.35fr 1fr; gap: 20px; margin-bottom: 28px; }
  @media (max-width: 760px) { .grid { grid-template-columns: 1fr; } }
  .card {
    background: var(--surface); border: 1px solid var(--border);
    border-radius: 18px; padding: 20px;
  }
  .card h2 { font-size: 16px; margin-bottom: 6px; }
  .card p.sub { font-size: 13px; color: var(--muted); margin-bottom: 14px; }
  .series-row { display: flex; gap: 8px; margin-bottom: 14px; }
  select, input[type="text"] {
    background: var(--elevated); color: var(--text); border: 1px solid var(--border);
    border-radius: 10px; padding: 9px 12px; font-size: 14px; flex: 1;
  }
  button {
    background: #7c3aed; color: #fff; border: none; border-radius: 10px;
    padding: 9px 15px; font-size: 13px; font-weight: 600; cursor: pointer;
  }
  button.secondary { background: var(--elevated); border: 1px solid var(--border); color: var(--text); }
  button.danger { background: rgba(239,83,80,0.16); color: var(--danger); padding: 5px 10px; font-size: 12px; }
  .dropzone {
    border: 2px dashed var(--border); border-radius: 14px; padding: 32px 18px;
    text-align: center; cursor: pointer; transition: 0.16s ease;
    background: rgba(255,255,255,0.015);
  }
  .dropzone.dragover { border-color: var(--accent); background: rgba(167,139,250,0.09); }
  .dropzone strong { display: block; font-size: 15px; margin-bottom: 6px; }
  .dropzone span { font-size: 12.5px; color: var(--muted); }
  #queue { margin-top: 16px; display: flex; flex-direction: column; gap: 8px; }
  .q-item {
    background: var(--elevated); border-radius: 10px; padding: 10px 12px; font-size: 13px;
  }
  .q-top { display: flex; justify-content: space-between; margin-bottom: 6px; }
  .bar-bg { height: 6px; background: #080910; border-radius: 99px; overflow: hidden; }
  .bar-fill { height: 100%; background: var(--accent); width: 0%; transition: width 0.1s; }
  .series-block { margin-bottom: 16px; background: var(--elevated); border-radius: 12px; padding: 14px; }
  .series-head { display: flex; justify-content: space-between; margin-bottom: 8px; font-weight: 600; }
  .ep-row {
    display: flex; justify-content: space-between; align-items: center;
    padding: 7px 0; border-top: 1px solid rgba(255,255,255,0.05); font-size: 13px;
  }
  .badge {
    display: inline-block; padding: 2px 8px; border-radius: 6px; font-size: 11px;
    background: rgba(74,222,128,0.14); color: var(--green); margin-left: 8px;
  }
  .badge.warn { background: rgba(255,209,102,0.14); color: var(--gold); }
</style>
</head>
<body>
<header>
  <div class="brand">
    <div class="logo">興味</div>
    <div>
      <h1>Kyomi Wi-Fi Sync &amp; Transfer</h1>
      <p>Drop anime MKVs, Japanese subtitles (.srt / .ass), and Yomitan .zip dictionaries — or sync directly with Kyomi Desktop</p>
    </div>
  </div>
  <div class="storage-pill" id="storagePill">Library: 0 MB</div>
</header>

<div class="grid">
  <div class="card">
    <h2>1. Upload Anime &amp; Subtitles</h2>
    <p class="sub">Batch-drop 12 MKVs + 12 differently named SRTs — Kyomi pairs them by episode number automatically.</p>
    <div class="series-row">
      <select id="seriesSelect"><option value="Unsorted Anime">Unsorted Anime</option></select>
      <input type="text" id="newSeriesInput" placeholder="New series folder (e.g. Frieren)" />
      <button onclick="createSeries()">+ Folder</button>
    </div>
    <div class="dropzone" id="mediaDrop" onclick="document.getElementById('mediaInput').click()">
      <strong>Drag &amp; Drop .MKV / .MP4 + .SRT / .ASS here</strong>
      <span>or click to browse files from your PC</span>
      <input type="file" id="mediaInput" multiple hidden onchange="enqueueFiles(this.files, false)" />
    </div>
  </div>

  <div class="card">
    <h2>2. Upload Yomitan Dictionaries</h2>
    <p class="sub">Drop Jitendex, JMdict, Kanjidic, Frequency, or Pitch Accent <code>.zip</code> archives straight into SQLite.</p>
    <div class="dropzone" id="dictDrop" onclick="document.getElementById('dictInput').click()">
      <strong>Drag &amp; Drop Yomitan .ZIP Dictionary</strong>
      <span>Automatically indexes terms, pitch accent, frequency &amp; kanji</span>
      <input type="file" id="dictInput" accept=".zip" multiple hidden onchange="enqueueFiles(this.files, true)" />
    </div>
    <div id="dictList" style="margin-top:14px; font-size:12.5px; color:var(--muted);"></div>
  </div>
</div>

<div id="queue"></div>

<div class="card" style="margin-top: 20px;">
  <h2>On-Device Anime Library</h2>
  <p class="sub">Files currently stored on your device</p>
  <div id="libraryContainer">Loading...</div>
</div>

<script>
let currentSeriesList = ['Unsorted Anime'];

async function refreshStatus() {
  const res = await fetch('/api/status');
  const data = await res.json();
  document.getElementById('storagePill').textContent =
    (data.deviceName ? data.deviceName + ' • ' : '') + 'Library: ' + data.totalFormatted;

  const sel = document.getElementById('seriesSelect');
  const prevVal = sel.value;
  const names = new Set(['Unsorted Anime', ...currentSeriesList]);
  data.series.forEach(s => names.add(s.name));
  sel.innerHTML = '';
  names.forEach(name => {
    const opt = document.createElement('option');
    opt.value = name; opt.textContent = name;
    sel.appendChild(opt);
  });
  if ([...names].includes(prevVal)) sel.value = prevVal;

  const dictDiv = document.getElementById('dictList');
  if (data.dictionaries.length === 0) {
    dictDiv.textContent = 'No dictionaries installed yet.';
  } else {
    dictDiv.innerHTML = '<strong>Installed:</strong> ' + data.dictionaries
      .map(d => `${d.title} (${d.terms.toLocaleString()} terms)`).join(' • ');
  }

  const libDiv = document.getElementById('libraryContainer');
  if (data.series.length === 0) {
    libDiv.innerHTML = '<p style="color:var(--muted);font-size:13px;">No episodes uploaded yet.</p>';
    return;
  }
  libDiv.innerHTML = data.series.map(s => `
    <div class="series-block">
      <div class="series-head">
        <span>📁 ${escapeHtml(s.titleRomaji || s.name)}</span>
        <span style="color:var(--muted);font-size:12px;">${s.totalFormatted}</span>
      </div>
      ${s.episodes.map(ep => `
        <div class="ep-row">
          <div>
            <strong>${escapeHtml(ep.title)}</strong>
            <span style="color:var(--muted);margin-left:6px;">(${ep.sizeFormatted})</span>
            ${ep.subtitleName
              ? `<span class="badge">JP Sub: ${escapeHtml(ep.subtitleName)}</span>`
              : `<span class="badge warn">Embedded / No Ext Sub</span>`}
            ${ep.completed ? `<span class="badge">Watched ✓</span>` : ''}
          </div>
          <button class="danger" onclick="deleteFile(${JSON.stringify(ep.videoPath)})">Delete</button>
        </div>
      `).join('')}
    </div>
  `).join('');
}

async function createSeries() {
  const inp = document.getElementById('newSeriesInput');
  const name = inp.value.trim();
  if (!name) return;
  const res = await fetch('/api/series', {
    method: 'POST',
    body: JSON.stringify({ name })
  });
  const out = await res.json();
  currentSeriesList.push(out.name);
  inp.value = '';
  await refreshStatus();
  document.getElementById('seriesSelect').value = out.name;
}

async function deleteFile(path) {
  if (!confirm('Delete this episode from device?')) return;
  await fetch('/api/file?path=' + encodeURIComponent(path), { method: 'DELETE' });
  refreshStatus();
}

function wireDropzone(id, isDict) {
  const el = document.getElementById(id);
  el.addEventListener('dragover', e => { e.preventDefault(); el.classList.add('dragover'); });
  el.addEventListener('dragleave', () => el.classList.remove('dragover'));
  el.addEventListener('drop', e => {
    e.preventDefault();
    el.classList.remove('dragover');
    if (e.dataTransfer.files.length) enqueueFiles(e.dataTransfer.files, isDict);
  });
}

let uploadChain = Promise.resolve();

function enqueueFiles(fileList, forceDict) {
  const series = document.getElementById('seriesSelect').value || 'Unsorted Anime';
  for (const file of fileList) {
    const isDict = forceDict || file.name.toLowerCase().endsWith('.zip');
    const qEl = document.createElement('div');
    qEl.className = 'q-item';
    qEl.innerHTML = `
      <div class="q-top">
        <span>${isDict ? '📖' : '🎬'} ${escapeHtml(file.name)}</span>
        <span class="status">Queued</span>
      </div>
      <div class="bar-bg"><div class="bar-fill"></div></div>
    `;
    document.getElementById('queue').prepend(qEl);
    const statusSpan = qEl.querySelector('.status');
    const barFill = qEl.querySelector('.bar-fill');

    uploadChain = uploadChain.then(() => uploadSingle(file, series, isDict, statusSpan, barFill));
  }
}

function uploadSingle(file, series, isDict, statusSpan, barFill) {
  return new Promise(resolve => {
    const xhr = new XMLHttpRequest();
    const endpoint = isDict
      ? `/api/upload-dictionary?filename=${encodeURIComponent(file.name)}`
      : `/api/upload?series=${encodeURIComponent(series)}&filename=${encodeURIComponent(file.name)}`;

    const startedAt = Date.now();
    xhr.upload.onprogress = e => {
      if (!e.lengthComputable) return;
      const pct = Math.round((e.loaded / e.total) * 100);
      barFill.style.width = pct + '%';
      const elapsedSec = Math.max(0.2, (Date.now() - startedAt) / 1000);
      const mbps = (e.loaded / (1024 * 1024) / elapsedSec).toFixed(1);
      if (pct >= 100 && isDict) {
        statusSpan.textContent = 'Indexing into SQLite (may take ~15s)...';
      } else {
        statusSpan.textContent = `${pct}% (${mbps} MB/s)`;
      }
    };
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) {
        barFill.style.width = '100%';
        barFill.style.background = '#4ade80';
        statusSpan.textContent = isDict ? 'Imported ✓' : 'Uploaded ✓';
        refreshStatus();
      } else {
        barFill.style.background = '#ef5350';
        statusSpan.textContent = 'Error: ' + xhr.responseText;
      }
      resolve();
    };
    xhr.onerror = () => {
      barFill.style.background = '#ef5350';
      statusSpan.textContent = 'Network failed';
      resolve();
    };
    xhr.open('POST', endpoint);
    xhr.send(file);
  });
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

wireDropzone('mediaDrop', false);
wireDropzone('dictDrop', true);
refreshStatus();
</script>
</body>
</html>
''';
