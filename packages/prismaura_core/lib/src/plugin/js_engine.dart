import '../models/plugin_meta.dart';

/// HTTP request initiated by a plugin through `PrismBridge.request`.
class BridgeHttpRequest {
  const BridgeHttpRequest({
    required this.id,
    required this.url,
    required this.method,
    this.headers = const {},
    this.body,
    this.timeoutMs = 15000,
    this.responseType = '',
    this.followRedirects = true,
  });

  final String id;
  final String url;
  final String method;
  final Map<String, String> headers;
  final dynamic body;
  final int timeoutMs;
  final String responseType;
  final bool followRedirects;

  factory BridgeHttpRequest.fromJson(String id, Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) headers['$k'] = '$v';
      });
    }
    return BridgeHttpRequest(
      id: id,
      url: json['url']?.toString() ?? '',
      method: (json['method']?.toString() ?? 'GET').toUpperCase(),
      headers: headers,
      body: json['body'],
      timeoutMs: ((json['timeout'] as num?)?.round() ?? 15000).clamp(1000, 30000),
      responseType: json['responseType']?.toString() ?? '',
      followRedirects: json['followRedirects'] != false,
    );
  }
}

/// HTTP response returned to `PrismEngine.networkComplete`.
class BridgeHttpResponse {
  const BridgeHttpResponse({
    required this.ok,
    this.status = 0,
    this.statusText = '',
    this.url = '',
    this.headers = const {},
    this.body,
    this.binary = false,
    this.error,
  });

  final bool ok;
  final int status;
  final String statusText;
  final String url;
  final Map<String, dynamic> headers;
  final String? body;
  final bool binary;
  final String? error;

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'status': status,
        'statusText': statusText,
        'url': url,
        'headers': headers,
        'body': body,
        'binary': binary,
        if (error != null) 'error': error,
      };
}

/// Per-plugin isolated cookie store interface.
abstract class PluginCookieStore {
  Map<String, Map<String, dynamic>> getCookies(String pluginId, String url);
  void setCookie(String pluginId, String url, Map<String, dynamic> cookie);
  void setFromResponse(String pluginId, String url, String setCookieHeader);
  void clearAll(String pluginId);
  String buildCookieHeader(String pluginId, String url);
  void ingestResponseCookies(
    String pluginId,
    String url,
    List<String> setCookies,
  );
}

/// Network & cookie delegate passed into a [JsEngine] invocation.
abstract class PluginHostBridge {
  Future<BridgeHttpResponse> executeHttp(
    String pluginId,
    BridgeHttpRequest request, {
    required bool allowCookies,
  });

  void abortHttp(String requestId);

  Map<String, dynamic> handleCookieAction(
    String pluginId,
    String action,
    Map<String, dynamic> data, {
    required bool allowCookies,
  });
}

/// Abstract JS execution engine implemented by `prismaura_js_engine`
/// (QuickJS / JSC) or mocked in pure Dart tests.
abstract class JsEngine {
  Future<void> ensureInitialized();

  /// Loads plugin source in a stateless `describe` sandbox
  /// (`env.getUserVariables()` is empty and cookie ops fail).
  Future<PluginMeta> describe(String sourceCode, {String appVersion = '1.0.0'});

  /// Invokes a plugin method in a fresh stateless context with [userVariables].
  /// Set [background] to `true` for low-priority tasks (prefetching, lyrics)
  /// so they never block foreground user actions.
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
  });

  Future<void> dispose();
}
