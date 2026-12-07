import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:prismaura_core/prismaura_core.dart';

/// Cross-platform QuickJS (Windows/Linux/Android) & JavaScriptCore (macOS/iOS)
/// implementation of [JsEngine] using **3 dedicated background Isolates**:
/// - Playback Isolate: EXCLUSIVE for foreground `getMediaSource` / `getMvSource`
///   so active multi-source searches NEVER block clicking Play!
/// - Foreground Isolate: interactive browsing (`search`, `discover`, `describe`, `loginQr`)
/// - Background Isolate: low-priority prefetching & lyrics
class QuickJsPluginEngine implements JsEngine {
  QuickJsPluginEngine({
    String? runtimeAssetScript,
    Map<String, dynamic>? initialCookies,
    void Function(Map<String, dynamic> cookies)? onCookiesChanged,
  })  : _preloadedRuntimeScript = runtimeAssetScript,
        _onCookiesChanged = onCookiesChanged {
    if (initialCookies != null) {
      for (final entry in initialCookies.entries) {
        if (entry.value is Map) {
          _cookieSnapshot[entry.key] =
              Map<String, dynamic>.from(entry.value as Map);
        }
      }
    }
    _playback = _WorkerHandle(
      'PrismAuraJsPlayback',
      getInitialCookies: _cloneCookieSnapshot,
      onCookiesChanged: (pluginId, cookies) =>
          _handleWorkerCookiesChanged(_playback, pluginId, cookies),
    );
    _foreground = _WorkerHandle(
      'PrismAuraJsForeground',
      getInitialCookies: _cloneCookieSnapshot,
      onCookiesChanged: (pluginId, cookies) =>
          _handleWorkerCookiesChanged(_foreground, pluginId, cookies),
    );
    _background = _WorkerHandle(
      'PrismAuraJsBackground',
      getInitialCookies: _cloneCookieSnapshot,
      onCookiesChanged: (pluginId, cookies) =>
          _handleWorkerCookiesChanged(_background, pluginId, cookies),
    );
  }

  static const String _runtimeAssetPath =
      'packages/prismaura_js_engine/assets/plugin-runtime.js';

  final String? _preloadedRuntimeScript;
  final void Function(Map<String, dynamic> cookies)? _onCookiesChanged;
  final Map<String, Map<String, dynamic>> _cookieSnapshot = {};
  String? _cachedRuntimeScript;
  late final _WorkerHandle _playback;
  late final _WorkerHandle _foreground;
  late final _WorkerHandle _background;

  Map<String, dynamic> _cloneCookieSnapshot() {
    if (_cookieSnapshot.isEmpty) return const {};
    return jsonDecode(jsonEncode(_cookieSnapshot)) as Map<String, dynamic>;
  }

  void _handleWorkerCookiesChanged(
    _WorkerHandle source,
    String pluginId,
    Map<String, dynamic>? cookies,
  ) {
    if (pluginId.isEmpty) return;
    if (cookies == null || cookies.isEmpty) {
      _cookieSnapshot.remove(pluginId);
    } else {
      _cookieSnapshot[pluginId] = cookies;
    }
    for (final w in [_playback, _foreground, _background]) {
      if (!identical(w, source)) {
        w.syncCookiesIfRunning(pluginId, cookies);
      }
    }
    _onCookiesChanged?.call(_cloneCookieSnapshot());
  }

  Future<String> _loadRuntimeScript() async {
    return _cachedRuntimeScript ??= _preloadedRuntimeScript ??
        await rootBundle.loadString(_runtimeAssetPath);
  }

  @override
  Future<void> ensureInitialized() async {
    final script = await _loadRuntimeScript();
    // Pre-warm playback + foreground lanes; background lane starts lazily on first prefetch.
    await Future.wait([
      _playback.ensureStarted(script),
      _foreground.ensureStarted(script),
    ]);
  }

  @override
  Future<PluginMeta> describe(
    String sourceCode, {
    String appVersion = '1.0.0',
  }) async {
    final script = await _loadRuntimeScript();
    final result = await _foreground.send(script, {
      'cmd': 'describe',
      'sourceCode': sourceCode,
      'appVersion': appVersion,
    });
    if (result is! Map) {
      throw StateError('插件元数据格式无效');
    }
    return PluginMeta.fromDescribeJson(Map<String, dynamic>.from(result));
  }

  @override
  Future<dynamic> invoke({
    required String pluginId,
    required String sourceCode,
    required Map<String, String> userVariables,
    required String method,
    required List<dynamic> args,
    required PluginHostBridge bridge,
    Duration timeout = const Duration(seconds: 35),
    String appVersion = '1.0.0',
    bool background = false,
  }) async {
    final script = await _loadRuntimeScript();
    final _WorkerHandle worker;
    if (background) {
      worker = _background;
    } else if (method == 'getMediaSource' || method == 'getMvSource') {
      worker = _playback;
    } else {
      worker = _foreground;
    }
    return worker.send(
      script,
      {
        'cmd': 'invoke',
        'pluginId': pluginId,
        'sourceCode': sourceCode,
        'userVariables': userVariables,
        'method': method,
        'args': args,
        'timeoutMs': timeout.inMilliseconds,
        'appVersion': appVersion,
      },
      timeout: timeout + const Duration(seconds: 5),
    );
  }

  /// Clears per-plugin cookies across all worker Isolates and persisted storage.
  Future<void> clearPluginCookies(String pluginId) async {
    _cookieSnapshot.remove(pluginId);
    _onCookiesChanged?.call(_cloneCookieSnapshot());
    await Future.wait([
      _playback.clearCookiesIfRunning(pluginId),
      _foreground.clearCookiesIfRunning(pluginId),
      _background.clearCookiesIfRunning(pluginId),
    ]);
  }

  @override
  Future<void> dispose() async {
    _playback.dispose();
    _foreground.dispose();
    _background.dispose();
  }
}

class _WorkerHandle {
  _WorkerHandle(
    this.debugName, {
    required this.getInitialCookies,
    required this.onCookiesChanged,
  });

  final String debugName;
  final Map<String, dynamic> Function() getInitialCookies;
  final void Function(String pluginId, Map<String, dynamic>? cookies)
      onCookiesChanged;
  Isolate? _isolate;
  SendPort? _workerPort;
  ReceivePort? _responsePort;
  Completer<void>? _initCompleter;
  final Map<int, Completer<dynamic>> _pending = {};
  int _reqSeq = 0;

  Future<void> ensureStarted(String runtimeScript) async {
    if (_workerPort != null) return;
    if (_initCompleter != null) return _initCompleter!.future;

    final init = Completer<void>();
    _initCompleter = init;

    try {
      final handshakePort = ReceivePort();
      _responsePort = ReceivePort();
      _responsePort!.listen(_onWorkerResponse);

      _isolate = await Isolate.spawn<_WorkerBootstrap>(
        _workerMain,
        _WorkerBootstrap(
          handshakePort: handshakePort.sendPort,
          responsePort: _responsePort!.sendPort,
          runtimeScript: runtimeScript,
          initialCookies: getInitialCookies(),
        ),
        debugName: debugName,
      );

      final firstMsg = await handshakePort.first;
      handshakePort.close();

      if (firstMsg is SendPort) {
        _workerPort = firstMsg;
        init.complete();
      } else {
        throw StateError('JS 后台工作线程启动失败: $firstMsg');
      }
    } catch (e, st) {
      _initCompleter = null;
      init.completeError(e, st);
      rethrow;
    }
  }

  void _onWorkerResponse(dynamic message) {
    if (message is! Map) return;
    if (message['event'] == 'cookiesChanged') {
      final pluginId = message['pluginId']?.toString() ?? '';
      final rawCookies = message['cookies'];
      final cookies = rawCookies is Map
          ? Map<String, dynamic>.from(rawCookies)
          : null;
      onCookiesChanged(pluginId, cookies);
      return;
    }
    final id = message['id'] as int?;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (message['ok'] == true) {
      completer.complete(message['value']);
    } else {
      completer.completeError(
        StateError(message['error']?.toString() ?? '插件执行失败'),
      );
    }
  }

  void syncCookiesIfRunning(String pluginId, Map<String, dynamic>? cookies) {
    final port = _workerPort;
    if (port == null) return;
    port.send({
      'cmd': 'syncCookies',
      'pluginId': pluginId,
      'cookies': cookies,
    });
  }

  Future<dynamic> send(
    String runtimeScript,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 40),
  }) async {
    await ensureStarted(runtimeScript);
    final id = ++_reqSeq;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    _workerPort!.send({'id': id, ...payload});
    return completer.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('插件任务超时 (${timeout.inSeconds}s)');
    });
  }

  Future<void> clearCookiesIfRunning(String pluginId) async {
    if (_workerPort == null) return;
    final id = ++_reqSeq;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    _workerPort!.send({'id': id, 'cmd': 'clearCookies', 'pluginId': pluginId});
    await completer.future.timeout(const Duration(seconds: 5));
  }

  void dispose() {
    _workerPort?.send({'cmd': 'dispose'});
    _responsePort?.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _workerPort = null;
    _responsePort = null;
    _initCompleter = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('JS 引擎已释放'));
      }
    }
    _pending.clear();
  }
}

class _WorkerBootstrap {
  const _WorkerBootstrap({
    required this.handshakePort,
    required this.responsePort,
    required this.runtimeScript,
    required this.initialCookies,
  });

  final SendPort handshakePort;
  final SendPort responsePort;
  final String runtimeScript;
  final Map<String, dynamic> initialCookies;
}

/// Entry point running completely inside the background Isolate.
Future<void> _workerMain(_WorkerBootstrap boot) async {
  final commandPort = ReceivePort();
  final worker = _IsolateJsWorker(
    responsePort: boot.responsePort,
    runtimeScript: boot.runtimeScript,
    initialCookies: boot.initialCookies,
  );

  try {
    worker.init();
    boot.handshakePort.send(commandPort.sendPort);
  } catch (e) {
    boot.handshakePort.send('init error: $e');
    commandPort.close();
    return;
  }

  await for (final msg in commandPort) {
    if (msg is! Map) continue;
    final cmd = msg['cmd']?.toString();
    if (cmd == 'dispose') {
      worker.dispose();
      commandPort.close();
      break;
    }
    if (cmd == 'syncCookies') {
      final pluginId = msg['pluginId']?.toString() ?? '';
      final rawCookies = msg['cookies'];
      worker.syncCookiesFromHost(
        pluginId,
        rawCookies is Map ? Map<String, dynamic>.from(rawCookies) : null,
      );
      continue;
    }
    worker.enqueue(Map<String, dynamic>.from(msg));
  }
}

class _IsolateJsWorker {
  _IsolateJsWorker({
    required this.responsePort,
    required this.runtimeScript,
    required Map<String, dynamic> initialCookies,
  }) {
    _cookieStore = MemoryPluginCookieStore(
      onChanged: _onLocalCookiesChanged,
    );
    if (initialCookies.isNotEmpty) {
      _cookieStore.importAll(initialCookies, notify: false);
    }
    _bridge = DioPluginHostBridge(cookieStore: _cookieStore);
  }

  final SendPort responsePort;
  final String runtimeScript;

  late final JavascriptRuntime _runtime;
  late final MemoryPluginCookieStore _cookieStore;
  late final DioPluginHostBridge _bridge;
  Future<void> _serial = Future.value();

  void _onLocalCookiesChanged(String pluginId) {
    responsePort.send({
      'event': 'cookiesChanged',
      'pluginId': pluginId,
      'cookies': _cookieStore.exportPlugin(pluginId),
    });
  }

  void syncCookiesFromHost(String pluginId, Map<String, dynamic>? cookies) {
    _cookieStore.replacePlugin(pluginId, cookies, notify: false);
  }

  String _activePluginId = '';
  bool _allowCookies = false;
  final Map<String, Completer<dynamic>> _pendingInvokes = {};
  final Map<int, Timer> _timers = {};
  int _invokeSeq = 0;

  void init() {
    // Pure FFI runtime (QuickJS on Windows/Linux/Android, JSC on macOS/iOS).
    _runtime = getJavascriptRuntime(xhr: false);

    _runtime.onMessage('PrismBridgeRequest', (dynamic raw) {
      _handleBridgeRequest(raw);
      return '';
    });
    _runtime.onMessage('PrismBridgeAbort', (dynamic raw) {
      final id = raw is String ? raw : (raw is Map ? '${raw['id']}' : '$raw');
      _bridge.abortHttp(id);
      return '';
    });
    _runtime.onMessage('PrismBridgeCookies', (dynamic raw) {
      return _handleBridgeCookies(raw);
    });
    _runtime.onMessage('PrismBridgeResult', (dynamic raw) {
      _handleBridgeResult(raw);
      return '';
    });
    _runtime.onMessage('PrismBridgeTimer', (dynamic raw) {
      _handleBridgeTimer(raw);
      return '';
    });

    final bootRes = _runtime.evaluate(_bootstrapPreamble);
    if (bootRes.isError) {
      throw StateError('JS preamble failed: ${bootRes.stringResult}');
    }
    final rtRes = _runtime.evaluate(runtimeScript);
    if (rtRes.isError) {
      throw StateError('plugin-runtime.js failed: ${rtRes.stringResult}');
    }
    final lxRes = _runtime.evaluate(_lxCompatAdapterScript);
    if (lxRes.isError) {
      throw StateError('LX adapter failed: ${lxRes.stringResult}');
    }
  }

  void enqueue(Map<String, dynamic> msg) {
    final reqId = msg['id'] as int;
    _serial = _serial.then((_) async {
      try {
        final value = await _handleCommand(msg);
        responsePort.send({'id': reqId, 'ok': true, 'value': value});
      } catch (e) {
        responsePort.send({'id': reqId, 'ok': false, 'error': '$e'});
      }
    });
  }

  Future<dynamic> _handleCommand(Map<String, dynamic> msg) async {
    final cmd = msg['cmd']?.toString();
    switch (cmd) {
      case 'clearCookies':
        _cookieStore.replacePlugin(
          msg['pluginId']?.toString() ?? '',
          null,
          notify: false,
        );
        return true;

      case 'describe':
        _activePluginId = '__describe__';
        _allowCookies = false;
        final src = msg['sourceCode'] as String;
        final ver = msg['appVersion'] as String? ?? '1.0.0';
        final eval = _runtime.evaluate(
          'window.PrismEngine.load(${jsonEncode(src)}, {}, ${jsonEncode(ver)})',
        );
        if (eval.isError) {
          throw StateError('插件解析失败: ${eval.stringResult}');
        }
        return jsonDecode(eval.stringResult);

      case 'invoke':
        _activePluginId = msg['pluginId'] as String;
        _allowCookies = true;
        final src = msg['sourceCode'] as String;
        final vars = Map<String, String>.from(msg['userVariables'] as Map);
        final method = msg['method'] as String;
        final args = List<dynamic>.from(msg['args'] as List);
        final timeoutMs = (msg['timeoutMs'] as int?) ?? 35000;
        final ver = msg['appVersion'] as String? ?? '1.0.0';

        final loadRes = _runtime.evaluate(
          'window.PrismEngine.load(${jsonEncode(src)}, ${jsonEncode(vars)}, ${jsonEncode(ver)})',
        );
        if (loadRes.isError) {
          throw StateError('插件加载失败: ${loadRes.stringResult}');
        }

        final invokeId = 'inv_${++_invokeSeq}';
        final completer = Completer<dynamic>();
        _pendingInvokes[invokeId] = completer;

        final invokeRes = _runtime.evaluate(
          'window.PrismEngine.invoke(${jsonEncode(invokeId)}, ${jsonEncode(method)}, ${jsonEncode(args)})',
        );
        if (invokeRes.isError) {
          _pendingInvokes.remove(invokeId);
          throw StateError('插件调用异常: ${invokeRes.stringResult}');
        }

        final pumpTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
          try {
            _runtime.executePendingJob();
          } catch (_) {}
        });
        try {
          _runtime.executePendingJob();
          return await completer.future.timeout(
            Duration(milliseconds: timeoutMs),
            onTimeout: () =>
                throw TimeoutException('插件调用 $method 超时'),
          );
        } finally {
          pumpTimer.cancel();
          _pendingInvokes.remove(invokeId);
        }

      default:
        throw StateError('未知指令: $cmd');
    }
  }

  void _handleBridgeRequest(dynamic raw) {
    final pluginId = _activePluginId;
    final allowCookies = _allowCookies;
    try {
      final map = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
      final reqId = map['id']?.toString() ?? '';
      final payloadRaw = map['payload'];
      final payload = payloadRaw is String
          ? jsonDecode(payloadRaw) as Map<String, dynamic>
          : Map<String, dynamic>.from(payloadRaw as Map);

      if (!allowCookies) {
        _completeNetwork(
          reqId,
          const BridgeHttpResponse(ok: false, error: 'describe 阶段不允许发起网络请求'),
        );
        return;
      }

      final req = BridgeHttpRequest.fromJson(reqId, payload);
      _bridge
          .executeHttp(pluginId, req, allowCookies: allowCookies)
          .then((resp) => _completeNetwork(reqId, resp))
          .catchError((Object e) => _completeNetwork(
                reqId,
                BridgeHttpResponse(ok: false, error: e.toString()),
              ));
    } catch (_) {}
  }

  void _completeNetwork(String id, BridgeHttpResponse resp) {
    try {
      _runtime.evaluate(
        'window.PrismEngine.networkComplete(${jsonEncode(id)}, ${jsonEncode(resp.toJson())})',
      );
      _runtime.executePendingJob();
    } catch (_) {}
  }

  String _handleBridgeCookies(dynamic raw) {
    if (!_allowCookies) {
      return jsonEncode({'ok': false, 'error': 'describe 阶段不允许访问 Cookie'});
    }
    try {
      final map = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
      final action = map['action']?.toString() ?? '';
      final dataRaw = map['data'];
      final data = dataRaw is String
          ? jsonDecode(dataRaw) as Map<String, dynamic>
          : (dataRaw is Map
              ? Map<String, dynamic>.from(dataRaw)
              : <String, dynamic>{});
      final res = _bridge.handleCookieAction(
        _activePluginId,
        action,
        data,
        allowCookies: _allowCookies,
      );
      return jsonEncode(res);
    } catch (e) {
      return jsonEncode({'ok': false, 'error': e.toString()});
    }
  }

  void _handleBridgeResult(dynamic raw) {
    try {
      final map = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
      final id = map['id']?.toString() ?? '';
      final payloadRaw = map['payload'];
      final payload = payloadRaw is String
          ? jsonDecode(payloadRaw) as Map<String, dynamic>
          : Map<String, dynamic>.from(payloadRaw as Map);
      final completer = _pendingInvokes.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (payload['ok'] == true) {
        completer.complete(payload['value']);
      } else {
        completer.completeError(
          StateError(payload['error']?.toString() ?? '插件执行失败'),
        );
      }
    } catch (_) {}
  }

  void _handleBridgeTimer(dynamic raw) {
    try {
      final map = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
      final action = map['action']?.toString() ?? '';
      final id = (map['id'] as num?)?.toInt() ?? 0;
      if (id <= 0) return;

      if (action == 'clear') {
        _timers.remove(id)?.cancel();
        return;
      }
      if (action == 'set') {
        _timers.remove(id)?.cancel();
        final delayMs = ((map['delay'] as num?)?.toInt() ?? 0).clamp(0, 300000);
        final isInterval = map['interval'] == true;
        if (isInterval) {
          _timers[id] = Timer.periodic(
            Duration(milliseconds: delayMs < 10 ? 10 : delayMs),
            (_) {
              try {
                _runtime.evaluate('window.__prismFireTimer($id)');
                _runtime.executePendingJob();
              } catch (_) {}
            },
          );
        } else {
          _timers[id] = Timer(Duration(milliseconds: delayMs), () {
            _timers.remove(id);
            try {
              _runtime.evaluate('window.__prismFireTimer($id)');
              _runtime.executePendingJob();
            } catch (_) {}
          });
        }
      }
    } catch (_) {}
  }

  void dispose() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    _runtime.dispose();
  }

  static const String _lxCompatAdapterScript = r'''
(function () {
  var origEngine = window.PrismEngine;
  if (!origEngine) return;

  var origLoad = origEngine.load.bind(origEngine);
  var origInvoke = origEngine.invoke.bind(origEngine);

  var activeLxState = null;
  var lxCacheSrc = '';
  var lxCacheState = null;

  var SOURCE_LABELS = {
    tx: 'QQ',
    wy: '网易云',
    kg: '酷狗',
    kw: '酷我',
    mg: '咪咕'
  };

  function isLxScript(src) {
    if (typeof src !== 'string' || !src) return false;
    var hasLx =
      src.indexOf('globalThis.lx') >= 0 ||
      src.indexOf("globalThis['lx']") >= 0 ||
      src.indexOf('globalThis["lx"]') >= 0 ||
      src.indexOf('EVENT_NAMES') >= 0 ||
      /\blx\s*\[\s*['"]on['"]\s*\]|\blx\.on\s*\(/.test(src);
    if (!hasLx) return false;
    var hasMusicFree = /module\.exports\s*=\s*\{[\s\S]{0,600}platform\s*:/.test(src);
    return !hasMusicFree;
  }

  function parseJsDoc(src) {
    var info = { name: '', description: '', version: '1.0.0', author: '', homepage: '' };
    var m = src.match(/\/\*[\s\S]*?\*\//);
    if (!m) return info;
    var block = m[0];
    function tag(k) {
      var r = new RegExp('@' + k + '\\s+([^\\r\\n*]+)');
      var hit = block.match(r);
      return hit ? hit[1].trim() : '';
    }
    info.name = tag('name') || 'LX 音源';
    info.description = tag('description');
    info.version = tag('version') || '1.0.0';
    info.author = tag('author');
    info.homepage = tag('homepage');
    return info;
  }

  function mapPlatformToLxSource(raw) {
    var s = String(raw || '').trim().toLowerCase();
    if (s === 'qq' || s === 'qqmusic' || s === 'tx' || s.indexOf('qq') >= 0) return 'tx';
    if (s === 'netease' || s === 'wy' || s === 'cloudmusic' || s.indexOf('网易') >= 0) return 'wy';
    if (s === 'kugou' || s === 'kg' || s.indexOf('酷狗') >= 0) return 'kg';
    if (s === 'kuwo' || s === 'kw' || s.indexOf('酷我') >= 0) return 'kw';
    if (s === 'migu' || s === 'mg' || s.indexOf('咪咕') >= 0) return 'mg';
    return '';
  }

  function mapQualityToLxType(q, supported) {
    var raw = String(q || 'high').trim().toLowerCase();
    var target;
    if (raw === 'flac24bit' || raw === 'hires' || raw === 'master' || raw === 'atmos' || raw === 'dolby') {
      target = 'flac24bit';
    } else if (raw === 'flac' || raw === 'super') {
      target = 'flac';
    } else if (raw === 'high' || raw === '320k' || raw === '320') {
      target = '320k';
    } else {
      target = '128k';
    }
    if (Array.isArray(supported) && supported.length > 0 && supported.indexOf(target) < 0) {
      var order = ['flac24bit', 'flac', '320k', '128k'];
      var start = order.indexOf(target);
      for (var i = Math.max(0, start); i < order.length; i++) {
        if (supported.indexOf(order[i]) >= 0) return order[i];
      }
      return supported[supported.length - 1];
    }
    return target;
  }

  function formatInterval(sec) {
    var s = Math.floor(Number(sec) || 0);
    if (s <= 0) return '00:00';
    var m = Math.floor(s / 60);
    var r = s % 60;
    return (m < 10 ? '0' : '') + m + ':' + (r < 10 ? '0' : '') + r;
  }

  function buildLxMusicInfo(item, lxSource) {
    var raw = (item && typeof item.raw === 'object' && item.raw) ? item.raw : {};
    var id = String(item.id || raw.songmid || raw.id || raw.hash || '');
    var songmid = String(raw.songmid || raw.mid || raw.songMid || item.id || '');
    var hash = String(raw.hash || raw.FileHash || raw.sqhash || raw.hqhash || item.id || '');
    var copyrightId = String(raw.copyrightId || raw.contentId || item.id || '');
    var durationSec = Number(item.duration || raw.duration || 0);
    var out = {};
    for (var k in raw) {
      if (Object.prototype.hasOwnProperty.call(raw, k)) out[k] = raw[k];
    }
    out.id = id;
    out.songmid = lxSource === 'kg' ? hash : (songmid || id);
    out.mid = songmid || id;
    out.hash = hash || id;
    out.copyrightId = copyrightId || id;
    out.name = String(item.title || raw.name || raw.title || '');
    out.singer = String(item.artist || raw.singer || raw.artist || '');
    out.albumName = String(item.album || raw.albumName || raw.album || '');
    out.interval = raw.interval || formatInterval(durationSec);
    out.source = lxSource;
    return out;
  }

  function createLxSandbox(src) {
    var scriptInfo = parseJsDoc(src);
    scriptInfo.rawScript = src;

    var state = {
      scriptInfo: scriptInfo,
      requestHandler: null,
      initedData: null,
      sources: {}
    };

    var EVENT_NAMES = {
      inited: 'inited',
      request: 'request',
      updateAlert: 'updateAlert'
    };

    function lxRequest(url, options, callback) {
      if (typeof options === 'function') {
        callback = options;
        options = {};
      }
      options = options || {};
      var aborted = false;
      var method = String(options.method || 'GET').toUpperCase();
      var headers = {};
      if (options.headers && typeof options.headers === 'object') {
        for (var hk in options.headers) {
          if (Object.prototype.hasOwnProperty.call(options.headers, hk)) {
            headers[hk] = String(options.headers[hk]);
          }
        }
      }
      var body = undefined;
      if (options.body !== undefined && options.body !== null) {
        if (typeof options.body === 'string') {
          body = options.body;
        } else {
          body = JSON.stringify(options.body);
          if (!headers['Content-Type'] && !headers['content-type']) {
            headers['Content-Type'] = 'application/json';
          }
        }
      } else if (options.form && typeof options.form === 'object') {
        var pairs = [];
        for (var fk in options.form) {
          if (Object.prototype.hasOwnProperty.call(options.form, fk)) {
            pairs.push(encodeURIComponent(fk) + '=' + encodeURIComponent(String(options.form[fk])));
          }
        }
        body = pairs.join('&');
        if (!headers['Content-Type'] && !headers['content-type']) {
          headers['Content-Type'] = 'application/x-www-form-urlencoded';
        }
      }

      var fetchOpts = { method: method, headers: headers };
      if (body !== undefined && method !== 'GET' && method !== 'HEAD') {
        fetchOpts.body = body;
      }
      if (options.timeout) {
        fetchOpts.timeout = Number(options.timeout);
      }

      Promise.resolve().then(function () {
        return window.fetch(String(url), fetchOpts);
      }).then(function (resp) {
        return resp.text().then(function (text) {
          if (aborted) return;
          var parsed = text;
          if (text && (text.charAt(0) === '{' || text.charAt(0) === '[')) {
            try { parsed = JSON.parse(text); } catch (_) {}
          }
          var respHeaders = {};
          if (resp.headers && typeof resp.headers.forEach === 'function') {
            resp.headers.forEach(function (v, k) { respHeaders[k] = v; });
          } else if (resp.headers && typeof resp.headers === 'object') {
            respHeaders = resp.headers;
          }
          var lxResp = {
            statusCode: resp.status || 200,
            statusMessage: resp.statusText || '',
            headers: respHeaders,
            body: parsed,
            raw: text
          };
          if (typeof callback === 'function') callback(null, lxResp, parsed);
        });
      }).catch(function (err) {
        if (aborted) return;
        if (typeof callback === 'function') {
          callback(err instanceof Error ? err : new Error(String(err)), null, null);
        }
      });

      return function cancel() { aborted = true; };
    }

    var lxObj = {
      EVENT_NAMES: EVENT_NAMES,
      version: '2.0.0',
      env: 'desktop',
      currentScriptInfo: scriptInfo,
      request: lxRequest,
      on: function (eventName, handler) {
        if (eventName === EVENT_NAMES.request && typeof handler === 'function') {
          state.requestHandler = handler;
        }
      },
      send: function (eventName, data) {
        if (eventName === EVENT_NAMES.inited && data && typeof data === 'object') {
          state.initedData = data;
          if (data.sources && typeof data.sources === 'object') {
            state.sources = data.sources;
          }
        }
        return Promise.resolve();
      },
      utils: {
        buffer: {
          from: function (data, enc) {
            if (typeof data === 'string') {
              if (enc === 'base64') return new TextEncoder().encode(window.atob(data));
              return new TextEncoder().encode(data);
            }
            return new Uint8Array(data || []);
          },
          bufToString: function (buf, format) {
            var u8 = buf instanceof Uint8Array ? buf : new Uint8Array(buf || []);
            if (format === 'base64') {
              var bin = '';
              for (var i = 0; i < u8.length; i++) bin += String.fromCharCode(u8[i]);
              return window.btoa(bin);
            }
            if (format === 'hex') {
              var hex = '';
              for (var j = 0; j < u8.length; j++) {
                hex += (u8[j] < 16 ? '0' : '') + u8[j].toString(16);
              }
              return hex;
            }
            return new TextDecoder().decode(u8);
          }
        },
        crypto: {
          randomBytes: function (size) {
            var arr = new Uint8Array(Number(size) || 16);
            for (var i = 0; i < arr.length; i++) arr[i] = Math.floor(Math.random() * 256);
            return arr;
          },
          md5: function (str) {
            if (window.CryptoJS) return window.CryptoJS.MD5(String(str)).toString();
            return '';
          }
        }
      }
    };

    globalThis.lx = lxObj;
    window.lx = lxObj;

    var fn = new Function(src);
    fn();

    return state;
  }

  function sendResult(invokeId, ok, valueOrError) {
    sendMessage('PrismBridgeResult', JSON.stringify({
      id: invokeId,
      payload: JSON.stringify(ok ? { ok: true, value: valueOrError } : { ok: false, error: String(valueOrError) })
    }));
  }

  origEngine.load = function (sourceCode, userVars, appVersion) {
    if (!isLxScript(sourceCode)) {
      activeLxState = null;
      return origLoad(sourceCode, userVars, appVersion);
    }

    if (lxCacheSrc === sourceCode && lxCacheState) {
      activeLxState = lxCacheState;
    } else {
      activeLxState = createLxSandbox(sourceCode);
      lxCacheSrc = sourceCode;
      lxCacheState = activeLxState;
    }

    var srcKeys = Object.keys(activeLxState.sources || {});
    var labelList = srcKeys.map(function (k) { return SOURCE_LABELS[k] || k; });
    var descParts = [];
    if (activeLxState.scriptInfo.description) descParts.push(activeLxState.scriptInfo.description);
    descParts.push('洛雪 LX 音源' + (labelList.length ? ' · ' + labelList.join(' / ') : ''));

    return JSON.stringify({
      platform: activeLxState.scriptInfo.name,
      version: activeLxState.scriptInfo.version,
      author: activeLxState.scriptInfo.author,
      description: descParts.join(' · '),
      protocol: 'lx',
      lxSources: srcKeys,
      supportedSearchType: [],
      supportedQualities: ['low', 'standard', 'high', 'super', 'flac', 'flac24bit'],
      userVariables: [],
      media: true,
      search: false,
      lyric: false,
      recommendTags: false,
      recommendSheets: false,
      topLists: false
    });
  };

  origEngine.invoke = function (invokeId, method, args) {
    if (!activeLxState) {
      return origInvoke(invokeId, method, args);
    }
    if (method !== 'getMediaSource') {
      sendResult(invokeId, false, '洛雪 LX 脚本仅支持音频链接解析（不支持 ' + method + '）');
      return;
    }
    var handler = activeLxState.requestHandler;
    if (typeof handler !== 'function') {
      sendResult(invokeId, false, '洛雪 LX 脚本未注册 request 处理器');
      return;
    }
    var item = (Array.isArray(args) && args[0]) || {};
    var quality = (Array.isArray(args) && args[1]) || 'high';
    var lxSource = mapPlatformToLxSource(
      item.lxSource || (item.raw && item.raw.lxSource) || item.platform || item.source
    );
    var srcMeta = activeLxState.sources && activeLxState.sources[lxSource];
    if (!lxSource || !srcMeta) {
      sendResult(invokeId, false, '该 LX 音源不支持平台: ' + (item.platform || 'unknown'));
      return;
    }
    var lxType = mapQualityToLxType(quality, srcMeta.qualitys);
    var musicInfo = buildLxMusicInfo(item, lxSource);

    Promise.resolve().then(function () {
      return handler({
        source: lxSource,
        action: 'musicUrl',
        info: { type: lxType, musicInfo: musicInfo }
      });
    }).then(function (url) {
      if (typeof url === 'string' && url.indexOf('http') === 0) {
        sendResult(invokeId, true, { url: url, quality: lxType });
      } else if (url && typeof url === 'object' && url.url) {
        sendResult(invokeId, true, { url: String(url.url), quality: url.quality || lxType, headers: url.headers || {} });
      } else {
        sendResult(invokeId, false, 'LX 音源未返回有效音频链接');
      }
    }).catch(function (err) {
      sendResult(invokeId, false, err && err.message ? err.message : String(err));
    });
  };
})();
''';

  static const String _bootstrapPreamble = r'''
var window = typeof window !== 'undefined' ? window : globalThis;
var self = window;
var global = window;

(function () {
  var timerSeq = 0;
  var timers = {};
  window.setTimeout = function (fn, delay) {
    var id = ++timerSeq;
    var args = Array.prototype.slice.call(arguments, 2);
    timers[id] = { fn: fn, args: args, interval: false };
    sendMessage('PrismBridgeTimer', JSON.stringify({
      action: 'set',
      id: id,
      delay: Math.max(0, Number(delay) || 0),
      interval: false
    }));
    return id;
  };
  window.clearTimeout = function (id) {
    var numId = Number(id) || 0;
    if (timers[numId]) delete timers[numId];
    if (numId > 0) {
      sendMessage('PrismBridgeTimer', JSON.stringify({ action: 'clear', id: numId }));
    }
  };
  window.setInterval = function (fn, delay) {
    var id = ++timerSeq;
    var args = Array.prototype.slice.call(arguments, 2);
    timers[id] = { fn: fn, args: args, interval: true };
    sendMessage('PrismBridgeTimer', JSON.stringify({
      action: 'set',
      id: id,
      delay: Math.max(10, Number(delay) || 10),
      interval: true
    }));
    return id;
  };
  window.clearInterval = window.clearTimeout;
  window.__prismFireTimer = function (id) {
    var entry = timers[id];
    if (!entry) return;
    if (!entry.interval) delete timers[id];
    if (typeof entry.fn === 'function') {
      entry.fn.apply(null, entry.args);
    }
  };
  if (typeof window.queueMicrotask !== 'function') {
    window.queueMicrotask = function (fn) { Promise.resolve().then(fn); };
  }
  var B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
  if (typeof window.btoa !== 'function') {
    window.btoa = function (input) {
      var str = String(input);
      var out = '';
      for (var i = 0; i < str.length; i += 3) {
        var a = str.charCodeAt(i) & 0xff;
        var b = i + 1 < str.length ? str.charCodeAt(i + 1) & 0xff : NaN;
        var c = i + 2 < str.length ? str.charCodeAt(i + 2) & 0xff : NaN;
        var e1 = a >> 2;
        var e2 = ((a & 3) << 4) | (isNaN(b) ? 0 : (b >> 4));
        var e3 = isNaN(b) ? 64 : (((b & 15) << 2) | (isNaN(c) ? 0 : (c >> 6)));
        var e4 = isNaN(c) ? 64 : (c & 63);
        out += B64.charAt(e1) + B64.charAt(e2) + B64.charAt(e3) + B64.charAt(e4);
      }
      return out;
    };
  }
  if (typeof window.atob !== 'function') {
    window.atob = function (input) {
      var str = String(input).replace(/[\s=]+/g, '');
      var out = '';
      for (var i = 0; i < str.length; ) {
        var e1 = B64.indexOf(str.charAt(i++));
        var e2 = B64.indexOf(str.charAt(i++));
        var e3 = i < str.length ? B64.indexOf(str.charAt(i++)) : 64;
        var e4 = i < str.length ? B64.indexOf(str.charAt(i++)) : 64;
        out += String.fromCharCode((e1 << 2) | (e2 >> 4));
        if (e3 !== 64 && e3 >= 0) out += String.fromCharCode(((e2 & 15) << 4) | (e3 >> 2));
        if (e4 !== 64 && e4 >= 0) out += String.fromCharCode(((e3 & 3) << 6) | e4);
      }
      return out;
    };
  }
})();

if (typeof window.TextEncoder === 'undefined') {
  window.TextEncoder = function TextEncoder() {};
  window.TextEncoder.prototype.encode = function (str) {
    var s = String(str == null ? '' : str);
    var out = [];
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      if (c < 0x80) {
        out.push(c);
      } else if (c < 0x800) {
        out.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
      } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
        var next = s.charCodeAt(++i);
        var cp = 0x10000 + (((c & 0x3ff) << 10) | (next & 0x3ff));
        out.push(
          0xf0 | (cp >> 18),
          0x80 | ((cp >> 12) & 0x3f),
          0x80 | ((cp >> 6) & 0x3f),
          0x80 | (cp & 0x3f)
        );
      } else {
        out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
      }
    }
    return new Uint8Array(out);
  };
}

if (typeof window.TextDecoder === 'undefined') {
  window.TextDecoder = function TextDecoder() {};
  window.TextDecoder.prototype.decode = function (input) {
    if (!input) return '';
    var bytes = input instanceof Uint8Array ? input : new Uint8Array(input);
    var out = '';
    var i = 0;
    while (i < bytes.length) {
      var b0 = bytes[i++];
      if (b0 < 0x80) {
        out += String.fromCharCode(b0);
      } else if ((b0 & 0xe0) === 0xc0 && i < bytes.length) {
        var b1 = bytes[i++];
        out += String.fromCharCode(((b0 & 0x1f) << 6) | (b1 & 0x3f));
      } else if ((b0 & 0xf0) === 0xe0 && i + 1 < bytes.length) {
        var b1 = bytes[i++], b2 = bytes[i++];
        out += String.fromCharCode(((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f));
      } else if ((b0 & 0xf8) === 0xf0 && i + 2 < bytes.length) {
        var b1 = bytes[i++], b2 = bytes[i++], b3 = bytes[i++];
        var cp = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
        cp -= 0x10000;
        out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      } else {
        out += '\uFFFD';
      }
    }
    return out;
  };
}

if (typeof window.URL === 'undefined') {
  window.URL = function URL(input, base) {
    var raw = String(input || '');
    if (base && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(raw)) {
      var b = String(base);
      raw = raw.charAt(0) === '/'
        ? b.replace(/^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/]+).*$/, '$1') + raw
        : b.replace(/\/[^\/]*$/, '/') + raw;
    }
    var m = raw.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^\/?#]+)([^?#]*)(\?[^#]*)?(#.*)?$/);
    this.href = raw;
    this.protocol = m ? m[1] : '';
    this.host = m ? m[2] : '';
    this.hostname = this.host.split(':')[0];
    this.port = this.host.indexOf(':') >= 0 ? this.host.split(':')[1] : '';
    this.origin = this.protocol && this.host ? (this.protocol + '//' + this.host) : '';
    this.pathname = m ? (m[3] || '/') : raw;
    this.search = m ? (m[4] || '') : '';
    this.hash = m ? (m[5] || '') : '';
  };
  window.URL.prototype.toString = function () { return this.href; };
}

var PrismBridge = {
  request: function (id, payload) {
    sendMessage('PrismBridgeRequest', JSON.stringify({ id: String(id), payload: payload }));
  },
  abortRequest: function (id) {
    sendMessage('PrismBridgeAbort', String(id));
  },
  cookies: function (action, data) {
    return sendMessage('PrismBridgeCookies', JSON.stringify({ action: String(action), data: data }));
  },
  result: function (id, payload) {
    sendMessage('PrismBridgeResult', JSON.stringify({ id: String(id), payload: payload }));
  }
};
window.PrismBridge = PrismBridge;
''';
}
