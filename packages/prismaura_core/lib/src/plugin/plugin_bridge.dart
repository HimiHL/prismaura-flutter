import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'js_engine.dart';

/// In-memory per-plugin cookie jar isolating cookies by pluginId & domain.
class MemoryPluginCookieStore implements PluginCookieStore {
  // pluginId -> (domain -> (name -> cookie map))
  final Map<String, Map<String, Map<String, Map<String, dynamic>>>> _store = {};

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
    final byDomain = _store.putIfAbsent(pluginId, () => {});
    final bucket = byDomain.putIfAbsent(domain, () => {});
    bucket[name] = {
      'name': name,
      'value': cookie['value']?.toString() ?? '',
      'domain': domain,
      'path': cookie['path']?.toString() ?? '/',
    };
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
    for (final attr in parts.skip(1)) {
      final idx = attr.indexOf('=');
      if (idx <= 0) continue;
      final k = attr.substring(0, idx).trim().toLowerCase();
      final v = attr.substring(idx + 1).trim();
      if (k == 'domain' && v.isNotEmpty) domain = v;
      if (k == 'path' && v.isNotEmpty) path = v;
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
    for (final header in setCookies) {
      if (header.trim().isNotEmpty) {
        setFromResponse(pluginId, url, header);
      }
    }
  }

  @override
  void clearAll(String pluginId) {
    _store.remove(pluginId);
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
      final headers = <String, dynamic>{};
      var hasExplicitCookie = false;
      request.headers.forEach((k, v) {
        if (k.toLowerCase() == 'cookie') hasExplicitCookie = true;
        headers[k] = v;
      });
      if (allowCookies && !hasExplicitCookie) {
        final cookieHeader = cookieStore.buildCookieHeader(pluginId, request.url);
        if (cookieHeader.isNotEmpty) {
          headers['Cookie'] = cookieHeader;
        }
      }

      dynamic body = request.body;
      if (body is String && utf8.encode(body).length > maxBodyBytes) {
        return const BridgeHttpResponse(
          ok: false,
          error: '请求体超过 4 MiB 上限',
        );
      }

      final wantBinary = request.responseType.toLowerCase() == 'arraybuffer';
      final response = await _dio.requestUri<List<int>>(
        uri,
        data: body,
        cancelToken: cancelToken,
        options: Options(
          method: request.method,
          headers: headers,
          responseType: ResponseType.bytes,
          followRedirects: request.followRedirects,
          maxRedirects: request.followRedirects ? 5 : 0,
          sendTimeout: Duration(milliseconds: request.timeoutMs),
          receiveTimeout: Duration(milliseconds: request.timeoutMs),
          validateStatus: (_) => true,
        ),
      );

      final bytes = response.data ?? const <int>[];
      if (bytes.length > maxBodyBytes) {
        return const BridgeHttpResponse(
          ok: false,
          error: '响应体超过 4 MiB 上限',
        );
      }

      final finalUrl = response.realUri.toString();
      final outHeaders = <String, dynamic>{};
      final setCookies = <String>[];
      response.headers.forEach((name, values) {
        if (name.toLowerCase() == 'set-cookie') {
          setCookies.addAll(values);
          outHeaders[name] = values;
        } else {
          outHeaders[name] = values.length == 1 ? values.first : values.join(', ');
        }
      });

      if (allowCookies && setCookies.isNotEmpty) {
        cookieStore.ingestResponseCookies(pluginId, finalUrl, setCookies);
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
