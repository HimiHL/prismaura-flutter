import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'js_engine.dart';

/// In-memory per-plugin cookie jar isolating cookies by pluginId & domain.
/// Supports JSON snapshot export/import and change callbacks for persistence
/// and cross-Isolate synchronization.
class MemoryPluginCookieStore implements PluginCookieStore {
  MemoryPluginCookieStore({this.onChanged});

  final void Function(String pluginId)? onChanged;

  // pluginId -> (domain -> (name -> cookie map))
  final Map<String, Map<String, Map<String, Map<String, dynamic>>>> _store = {};
  bool _suppressNotify = false;

  void _emitChanged(String pluginId) {
    if (!_suppressNotify) {
      onChanged?.call(pluginId);
    }
  }

  /// Exports all plugins' cookies as a JSON-encodable nested map.
  Map<String, dynamic> exportAll() {
    final out = <String, dynamic>{};
    for (final pEntry in _store.entries) {
      final exported = exportPlugin(pEntry.key);
      if (exported != null && exported.isNotEmpty) {
        out[pEntry.key] = exported;
      }
    }
    return out;
  }

  /// Exports a single plugin's cookies (`domain -> name -> cookieMap`), or null if empty.
  Map<String, dynamic>? exportPlugin(String pluginId) {
    final byDomain = _store[pluginId];
    if (byDomain == null || byDomain.isEmpty) return null;
    final out = <String, dynamic>{};
    for (final dEntry in byDomain.entries) {
      if (dEntry.value.isEmpty) continue;
      final bucket = <String, dynamic>{};
      for (final cEntry in dEntry.value.entries) {
        bucket[cEntry.key] = Map<String, dynamic>.from(cEntry.value);
      }
      out[dEntry.key] = bucket;
    }
    return out.isEmpty ? null : out;
  }

  /// Hydrates all plugins' cookies from a previously exported snapshot.
  void importAll(Map<String, dynamic> snapshot, {bool notify = false}) {
    final prev = _suppressNotify;
    _suppressNotify = !notify;
    try {
      for (final entry in snapshot.entries) {
        if (entry.value is Map) {
          replacePlugin(
            entry.key,
            Map<String, dynamic>.from(entry.value as Map),
            notify: notify,
          );
        }
      }
    } finally {
      _suppressNotify = prev;
    }
  }

  /// Replaces a single plugin's cookies from a snapshot (`null` clears it).
  void replacePlugin(
    String pluginId,
    Map<String, dynamic>? snapshot, {
    bool notify = false,
  }) {
    if (pluginId.isEmpty) return;
    if (snapshot == null || snapshot.isEmpty) {
      final removed = _store.remove(pluginId) != null;
      if (removed && notify) _emitChanged(pluginId);
      return;
    }
    final byDomain = <String, Map<String, Map<String, dynamic>>>{};
    for (final dEntry in snapshot.entries) {
      if (dEntry.value is! Map) continue;
      final domain = dEntry.key.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
      if (domain.isEmpty) continue;
      final rawBucket = dEntry.value as Map;
      final bucket = <String, Map<String, dynamic>>{};
      for (final cEntry in rawBucket.entries) {
        if (cEntry.value is! Map) continue;
        final cMap = Map<String, dynamic>.from(cEntry.value as Map);
        final name = (cMap['name']?.toString().trim().isNotEmpty == true)
            ? cMap['name'].toString().trim()
            : cEntry.key.toString().trim();
        if (name.isEmpty) continue;
        bucket[name] = {
          'name': name,
          'value': cMap['value']?.toString() ?? '',
          'domain': domain,
          'path': cMap['path']?.toString() ?? '/',
        };
      }
      if (bucket.isNotEmpty) {
        byDomain[domain] = bucket;
      }
    }
    if (byDomain.isEmpty) {
      _store.remove(pluginId);
    } else {
      _store[pluginId] = byDomain;
    }
    if (notify) _emitChanged(pluginId);
  }

  String _hostOf(String url) {
    final uri = Uri.tryParse(url);
    return (uri?.host ?? '').toLowerCase();
  }

  bool _domainMatches(String host, String cookieDomain) {
    final clean = cookieDomain.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (clean.isEmpty || host.isEmpty) return false;
    return host == clean || host.endsWith('.$clean');
  }

  @override
  Map<String, Map<String, dynamic>> getCookies(String pluginId, String url) {
    final host = _hostOf(url);
    final byDomain = _store[pluginId];
    if (byDomain == null || host.isEmpty) return {};
    final out = <String, Map<String, dynamic>>{};
    for (final entry in byDomain.entries) {
      if (_domainMatches(host, entry.key)) {
        for (final c in entry.value.entries) {
          out[c.key] = Map<String, dynamic>.from(c.value);
        }
      }
    }
    return out;
  }

  @override
  void setCookie(String pluginId, String url, Map<String, dynamic> cookie) {
    final name = cookie['name']?.toString().trim() ?? '';
    if (name.isEmpty) return;
    final domain = (cookie['domain']?.toString().trim().isNotEmpty == true
            ? cookie['domain'].toString().trim()
            : _hostOf(url))
        .toLowerCase()
        .replaceFirst(RegExp(r'^\.'), '');
    if (domain.isEmpty) return;
    final value = cookie['value']?.toString() ?? '';
    final path = cookie['path']?.toString() ?? '/';
    final byDomain = _store.putIfAbsent(pluginId, () => {});
    final bucket = byDomain.putIfAbsent(domain, () => {});
    final existing = bucket[name];
    if (existing != null &&
        existing['value'] == value &&
        existing['path'] == path) {
      return;
    }
    bucket[name] = {
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
    };
    _emitChanged(pluginId);
  }

  @override
  void setFromResponse(String pluginId, String url, String setCookieHeader) {
    final parts = setCookieHeader.split(';').map((e) => e.trim()).toList();
    if (parts.isEmpty) return;
    final eq = parts.first.indexOf('=');
    if (eq <= 0) return;
    final name = parts.first.substring(0, eq).trim();
    final value = parts.first.substring(eq + 1).trim();
    var domain = _hostOf(url);
    var path = '/';
    var expired = false;
    for (final attr in parts.skip(1)) {
      final idx = attr.indexOf('=');
      if (idx <= 0) continue;
      final k = attr.substring(0, idx).trim().toLowerCase();
      final v = attr.substring(idx + 1).trim();
      if (k == 'domain' && v.isNotEmpty) domain = v;
      if (k == 'path' && v.isNotEmpty) path = v;
      if (k == 'max-age') {
        final secs = int.tryParse(v);
        if (secs != null && secs <= 0) expired = true;
      }
    }
    if (expired) {
      final cleanDomain = domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
      final removed = _store[pluginId]?[cleanDomain]?.remove(name) != null;
      if (removed) _emitChanged(pluginId);
      return;
    }
    setCookie(pluginId, url, {
      'name': name,
      'value': value,
      'domain': domain,
      'path': path,
    });
  }

  @override
  void ingestResponseCookies(
    String pluginId,
    String url,
    List<String> setCookies,
  ) {
    if (setCookies.isEmpty) return;
    final before = jsonEncode(exportPlugin(pluginId));
    final prev = _suppressNotify;
    _suppressNotify = true;
    try {
      for (final header in setCookies) {
        if (header.trim().isNotEmpty) {
          setFromResponse(pluginId, url, header);
        }
      }
    } finally {
      _suppressNotify = prev;
    }
    final after = jsonEncode(exportPlugin(pluginId));
    if (before != after) {
      _emitChanged(pluginId);
    }
  }

  @override
  void clearAll(String pluginId) {
    if (_store.remove(pluginId) != null) {
      _emitChanged(pluginId);
    }
  }

  @override
  String buildCookieHeader(String pluginId, String url) {
    final cookies = getCookies(pluginId, url);
    if (cookies.isEmpty) return '';
    return cookies.values
        .map((c) => '${c['name']}=${c['value'] ?? ''}')
        .join('; ');
  }
}

/// Default Dio-backed [PluginHostBridge] enforcing PLUGIN_API §2.2 & §2.3:
/// - 4 MiB request/response body cap
/// - 1..30s timeout
/// - binary arraybuffer via base64
/// - redirect tracking (`responseUrl`)
/// - per-plugin isolated cookie store
class DioPluginHostBridge implements PluginHostBridge {
  DioPluginHostBridge({
    Dio? dio,
    PluginCookieStore? cookieStore,
  })  : _dio = dio ?? Dio(),
        cookieStore = cookieStore ?? MemoryPluginCookieStore();

  static const int maxBodyBytes = 4 * 1024 * 1024;

  final Dio _dio;
  final PluginCookieStore cookieStore;
  final Map<String, CancelToken> _inflight = {};

  @override
  void abortHttp(String requestId) {
    final token = _inflight.remove(requestId);
    if (token != null && !token.isCancelled) {
      token.cancel('aborted');
    }
  }

  @override
  Future<BridgeHttpResponse> executeHttp(
    String pluginId,
    BridgeHttpRequest request, {
    required bool allowCookies,
  }) async {
    final uri = Uri.tryParse(request.url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return const BridgeHttpResponse(
        ok: false,
        error: '仅支持 HTTP(S) 网络请求',
      );
    }

    final cancelToken = CancelToken();
    _inflight[request.id] = cancelToken;

    try {
      dynamic currentBody = request.body;
      if (currentBody is String && utf8.encode(currentBody).length > maxBodyBytes) {
        return const BridgeHttpResponse(
          ok: false,
          error: '请求体超过 4 MiB 上限',
        );
      }

      final wantBinary = request.responseType.toLowerCase() == 'arraybuffer';
      final maxHops = request.followRedirects ? 5 : 0;
      var currentUri = uri;
      var currentMethod = request.method.toUpperCase();
      final allSetCookies = <String>[];
      late Response<List<int>> response;

      for (var hop = 0; hop <= maxHops; hop++) {
        final hopHeaders = <String, dynamic>{};
        var hasExplicitCookie = false;
        request.headers.forEach((k, v) {
          final lower = k.toLowerCase();
          if (lower == 'cookie') hasExplicitCookie = true;
          if (hop > 0 &&
              (lower == 'host' ||
                  (currentBody == null &&
                      (lower == 'content-length' || lower == 'content-type')))) {
            return;
          }
          hopHeaders[k] = v;
        });
        if (allowCookies && (!hasExplicitCookie || hop > 0)) {
          final cookieHeader =
              cookieStore.buildCookieHeader(pluginId, currentUri.toString());
          if (cookieHeader.isNotEmpty) {
            hopHeaders['Cookie'] = cookieHeader;
          }
        }

        response = await _dio.requestUri<List<int>>(
          currentUri,
          data: currentBody,
          cancelToken: cancelToken,
          options: Options(
            method: currentMethod,
            headers: hopHeaders,
            responseType: ResponseType.bytes,
            followRedirects: false,
            maxRedirects: 0,
            sendTimeout: Duration(milliseconds: request.timeoutMs),
            receiveTimeout: Duration(milliseconds: request.timeoutMs),
            validateStatus: (_) => true,
          ),
        );

        final hopSetCookies = <String>[];
        response.headers.forEach((name, values) {
          if (name.toLowerCase() == 'set-cookie') {
            hopSetCookies.addAll(values);
          }
        });
        if (hopSetCookies.isNotEmpty) {
          allSetCookies.addAll(hopSetCookies);
          if (allowCookies) {
            cookieStore.ingestResponseCookies(
              pluginId,
              currentUri.toString(),
              hopSetCookies,
            );
          }
        }

        final status = response.statusCode ?? 0;
        final isRedirect = status == 301 ||
            status == 302 ||
            status == 303 ||
            status == 307 ||
            status == 308;
        if (request.followRedirects && isRedirect && hop < maxHops) {
          final location = response.headers.value('location')?.trim();
          if (location != null && location.isNotEmpty) {
            final nextUri = currentUri.resolve(location);
            if (nextUri.scheme == 'http' || nextUri.scheme == 'https') {
              if ((status == 301 || status == 302 || status == 303) &&
                  currentMethod != 'GET' &&
                  currentMethod != 'HEAD') {
                currentMethod = 'GET';
                currentBody = null;
              }
              currentUri = nextUri;
              continue;
            }
          }
        }
        break;
      }

      final bytes = response.data ?? const <int>[];
      if (bytes.length > maxBodyBytes) {
        return const BridgeHttpResponse(
          ok: false,
          error: '响应体超过 4 MiB 上限',
        );
      }

      final finalUrl = currentUri.toString();
      final outHeaders = <String, dynamic>{};
      response.headers.forEach((name, values) {
        if (name.toLowerCase() == 'set-cookie') {
          return;
        }
        outHeaders[name] = values.length == 1 ? values.first : values.join(', ');
      });
      if (allSetCookies.isNotEmpty) {
        outHeaders['set-cookie'] = allSetCookies;
      }

      if (wantBinary) {
        return BridgeHttpResponse(
          ok: true,
          status: response.statusCode ?? 0,
          statusText: response.statusMessage ?? '',
          url: finalUrl,
          headers: outHeaders,
          body: base64Encode(Uint8List.fromList(bytes)),
          binary: true,
        );
      }

      final text = utf8.decode(bytes, allowMalformed: true);
      return BridgeHttpResponse(
        ok: true,
        status: response.statusCode ?? 0,
        statusText: response.statusMessage ?? '',
        url: finalUrl,
        headers: outHeaders,
        body: text,
        binary: false,
      );
    } on DioException catch (e) {
      return BridgeHttpResponse(
        ok: false,
        error: e.message ?? '网络请求失败',
      );
    } catch (e) {
      return BridgeHttpResponse(
        ok: false,
        error: e.toString(),
      );
    } finally {
      _inflight.remove(request.id);
    }
  }

  @override
  Map<String, dynamic> handleCookieAction(
    String pluginId,
    String action,
    Map<String, dynamic> data, {
    required bool allowCookies,
  }) {
    if (!allowCookies) {
      return {'ok': false, 'error': 'describe 阶段不允许访问 Cookie'};
    }
    try {
      switch (action) {
        case 'get':
          final url = data['url']?.toString() ?? '';
          return {'ok': true, 'value': cookieStore.getCookies(pluginId, url)};
        case 'set':
          final url = data['url']?.toString() ?? '';
          final cookie = data['cookie'] is Map
              ? Map<String, dynamic>.from(data['cookie'] as Map)
              : <String, dynamic>{};
          cookieStore.setCookie(pluginId, url, cookie);
          return {'ok': true, 'value': true};
        case 'setFromResponse':
          final url = data['url']?.toString() ?? '';
          final value = data['value']?.toString() ?? '';
          cookieStore.setFromResponse(pluginId, url, value);
          return {'ok': true, 'value': true};
        case 'clearAll':
          cookieStore.clearAll(pluginId);
          return {'ok': true, 'value': true};
        default:
          return {'ok': false, 'error': '不支持的 Cookie 操作: $action'};
      }
    } catch (e) {
      return {'ok': false, 'error': e.toString()};
    }
  }
}
