/// Plugin user variable descriptor (PLUGIN_API §1.1).
class PluginUserVariable {
  const PluginUserVariable({
    required this.key,
    required this.name,
    this.hint,
  });

  final String key;
  final String name;
  final String? hint;

  bool get isSensitive {
    final lower = key.toLowerCase();
    return lower.contains('password') ||
        lower.contains('cookie') ||
        lower.contains('token') ||
        lower.contains('secret') ||
        lower.contains('auth') ||
        lower.contains('key');
  }

  factory PluginUserVariable.fromJson(Map<String, dynamic> json) {
    final key = json['key']?.toString() ?? '';
    final name = (json['name'] ?? json['title'] ?? key).toString();
    return PluginUserVariable(
      key: key,
      name: name.isEmpty ? key : name,
      hint: json['hint']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        if (hint != null) 'hint': hint,
      };
}

class PluginLoginMethod {
  const PluginLoginMethod({required this.key, required this.name});
  final String key;
  final String name;

  factory PluginLoginMethod.fromJson(Map<String, dynamic> json) =>
      PluginLoginMethod(
        key: json['key']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
      );

  Map<String, dynamic> toJson() => {'key': key, 'name': name};
}

class PluginCapabilities {
  const PluginCapabilities({
    this.search = false,
    this.media = false,
    this.lyric = false,
    this.recommendTags = false,
    this.recommendSheets = false,
    this.sheetInfo = false,
    this.albumInfo = false,
    this.artistWorks = false,
    this.topLists = false,
    this.topDetail = false,
    this.importSheet = false,
    this.importItem = false,
    this.mvSource = false,
    this.hotSearch = false,
    this.loginQr = false,
    this.accountInfo = false,
    this.userPlaylists = false,
    this.dailyRecommend = false,
    this.personalRadar = false,
  });

  final bool search;
  final bool media;
  final bool lyric;
  final bool recommendTags;
  final bool recommendSheets;
  final bool sheetInfo;
  final bool albumInfo;
  final bool artistWorks;
  final bool topLists;
  final bool topDetail;
  final bool importSheet;
  final bool importItem;
  final bool mvSource;
  final bool hotSearch;
  final bool loginQr;
  final bool accountInfo;
  final bool userPlaylists;
  final bool dailyRecommend;
  final bool personalRadar;

  bool get canShowUserPlaylists => userPlaylists && sheetInfo;
  bool get canShowTopLists => topLists && topDetail;
  bool get canShowRecommendSheets => recommendSheets && sheetInfo;
  bool get hasCloudFeatures =>
      canShowUserPlaylists || dailyRecommend || personalRadar;

  List<String> get labels => [
        if (search) '搜索',
        if (media) '播放',
        if (lyric) '歌词',
        if (canShowRecommendSheets) '推荐歌单',
        if (canShowTopLists) '榜单',
        if (albumInfo) '专辑',
        if (artistWorks) '歌手',
        if (importSheet || importItem) '链接导入',
        if (mvSource) 'MV',
        if (hotSearch) '热搜',
        if (loginQr) '扫码登录',
        if (accountInfo) '账号信息',
        if (canShowUserPlaylists) '云端歌单',
        if (dailyRecommend) '每日推荐',
        if (personalRadar) '私人雷达',
      ];

  factory PluginCapabilities.fromDescribeJson(Map<String, dynamic> json) {
    return PluginCapabilities(
      search: json['search'] == true,
      media: json['media'] == true,
      lyric: json['lyric'] == true,
      recommendTags: json['recommendTags'] == true,
      recommendSheets: json['recommendSheets'] == true,
      sheetInfo: json['sheetInfo'] == true,
      albumInfo: json['albumInfo'] == true,
      artistWorks: json['artistWorks'] == true,
      topLists: json['topLists'] == true,
      topDetail: json['topDetail'] == true,
      importSheet: json['importSheet'] == true,
      importItem: json['importItem'] == true,
      mvSource: json['mvSource'] == true,
      hotSearch: json['hotSearch'] == true,
      loginQr: json['loginQr'] == true,
      accountInfo: json['accountInfo'] == true,
      userPlaylists: json['userPlaylists'] == true,
      dailyRecommend: json['dailyRecommend'] == true,
      personalRadar: json['personalRadar'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'search': search,
        'media': media,
        'lyric': lyric,
        'recommendTags': recommendTags,
        'recommendSheets': recommendSheets,
        'sheetInfo': sheetInfo,
        'albumInfo': albumInfo,
        'artistWorks': artistWorks,
        'topLists': topLists,
        'topDetail': topDetail,
        'importSheet': importSheet,
        'importItem': importItem,
        'mvSource': mvSource,
        'hotSearch': hotSearch,
        'loginQr': loginQr,
        'accountInfo': accountInfo,
        'userPlaylists': userPlaylists,
        'dailyRecommend': dailyRecommend,
        'personalRadar': personalRadar,
      };
}

/// Metadata extracted during `describe` stage of plugin loading.
class PluginMeta {
  const PluginMeta({
    required this.platform,
    this.author = '',
    this.version = '',
    this.description = '',
    this.srcUrl = '',
    this.protocol = 'musicfree',
    this.lxSources = const [],
    this.supportedSearchTypes,
    this.supportedQualities = const [],
    this.supportedVideoQualities = const [],
    this.userVariables = const [],
    this.loginMethods = const [],
    this.hints = const {},
    this.capabilities = const PluginCapabilities(),
  });

  final String platform;
  final String author;
  final String version;
  final String description;
  final String srcUrl;
  final String? protocol;
  final List<String>? lxSources;
  final List<String>? supportedSearchTypes;
  final List<String> supportedQualities;
  final List<String> supportedVideoQualities;
  final List<PluginUserVariable> userVariables;
  final List<PluginLoginMethod> loginMethods;
  final Map<String, List<String>> hints;
  final PluginCapabilities capabilities;

  bool get isLxSource => protocol == 'lx';
  List<String> get safeLxSources => lxSources ?? const [];

  static String? normalizeLxPlatformKey(String platform) {
    final s = platform.trim().toLowerCase();
    if (s == 'qq' || s == 'qqmusic' || s == 'tx' || s.contains('qq')) return 'tx';
    if (s == 'netease' || s == 'wy' || s == 'cloudmusic' || s.contains('网易')) {
      return 'wy';
    }
    if (s == 'kugou' || s == 'kg' || s.contains('酷狗')) return 'kg';
    if (s == 'kuwo' || s == 'kw' || s.contains('酷我')) return 'kw';
    if (s == 'migu' || s == 'mg' || s.contains('咪咕')) return 'mg';
    return null;
  }

  /// Maps raw plugin platform IDs / English codes to concise, consistent Chinese labels.
  static String friendlySourceLabel(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return clean;
    final key = clean.toLowerCase().replaceAll(RegExp(r'[-_\s]+'), '');
    return switch (key) {
      'qq' || 'qqmusic' || 'tx' || 'qq音乐' => 'QQ',
      'netease' || 'wy' || 'cloudmusic' || 'neteasemusic' || '网易云音乐' => '网易云',
      'neteaseradio' || '网易云电台' => '网易云电台',
      'kugou' || 'kg' || 'kugoumusic' || '酷狗音乐' => '酷狗',
      'kuwo' || 'kw' || 'kuwomusic' || '酷我音乐' => '酷我',
      'migu' || 'mg' || 'migumusic' || '咪咕音乐' => '咪咕',
      'qishui' || 'qishuimusic' || 'luna' || '汽水音乐' => '汽水',
      'bilibili' || 'bili' || '哔哩哔哩' => 'B站',
      'ximalaya' || 'xmly' => '喜马拉雅',
      'qianqian' || 'qianqianmusic' || '千千音乐' => '千千',
      'missevan' || 'maoerfm' || 'maoer' => '猫耳FM',
      'qingting' || 'qingtingfm' => '蜻蜓FM',
      'lizhi' || 'lizhifm' => '荔枝FM',
      'lrts' => '懒人听书',
      'bokantingshu' || 'bokan' => '博看听书',
      'fanqie' => '番茄畅听',
      'fanqieaudio' => '番茄畅听·有声书',
      '1ting' || 'oneting' => '一听音乐',
      'streetvoice' => '街声',
      'hwmusic' || 'huawei' => '华为音乐',
      'kuaiyin' => '快音',
      'djduoduo' => 'DJ多多',
      'huolongdj' => '火龙DJ',
      'djcsj' => 'DJ串烧集',
      'djshow' => 'DJ秀',
      'ddddj' => '清风DJ',
      'pgdjz' => '皮狗DJ',
      'bibdj' => '宝贝DJ',
      'djyyy' => 'DJ耶耶耶',
      'hy57' => '黑色音频',
      'htqyy' => '好听轻音乐',
      '54dj' => '我是DJ',
      'dianyinge' => '电音阁',
      'bobidj' => '波比DJ',
      'djmei' => '魅力DJ',
      'djyule' => 'DJ娱乐',
      'xxedm' => '小熊电音',
      'xiangshengpingshu' => '相声评书',
      'cctv' => 'CCTV听音',
      'agg' => '聚合',
      'joox' => 'JOOX音乐',
      'applemusic' => 'Apple Music',
      'kuaishou' => '快手',
      'yinyuetai' => '音悦台',
      'geciwang' => '歌词网',
      'geciqianxun' => '歌词千寻',
      _ => clean,
    };
  }

  bool supportsLxPlatform(String platform) {
    if (!isLxSource) return false;
    final key = normalizeLxPlatformKey(platform);
    return key != null && safeLxSources.contains(key);
  }

  bool supportsSearchType(String type) {
    if (!capabilities.search) return false;
    final declared = supportedSearchTypes;
    if (declared == null || declared.isEmpty) return true;
    if (type == 'playlist' || type == 'sheet') {
      return declared.contains('playlist') || declared.contains('sheet');
    }
    return declared.contains(type);
  }

  factory PluginMeta.fromDescribeJson(Map<String, dynamic> json) {
    final searchTypes = json['supportedSearchType'] is List
        ? (json['supportedSearchType'] as List).map((e) => '$e').toList()
        : null;
    final qualities = json['supportedQualities'] is List
        ? (json['supportedQualities'] as List).map((e) => '$e').toList()
        : const <String>[];
    final videoQualities = <String>[];
    if (json['supportedVideoQualities'] is List) {
      for (final item in json['supportedVideoQualities'] as List) {
        if (item is String && item.trim().isNotEmpty) {
          videoQualities.add(item.trim());
        } else if (item is Map && item['key'] != null) {
          videoQualities.add(item['key'].toString());
        }
      }
    }
    final vars = (json['userVariables'] as List?)
            ?.whereType<Map>()
            .map((e) => PluginUserVariable.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <PluginUserVariable>[];
    final loginMethods = (json['loginMethods'] as List?)
            ?.whereType<Map>()
            .map((e) => PluginLoginMethod.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const <PluginLoginMethod>[];
    final hints = <String, List<String>>{};
    if (json['hints'] is Map) {
      (json['hints'] as Map).forEach((k, v) {
        if (v is List) {
          hints['$k'] = v.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList();
        }
      });
    }
    final lxSources = json['lxSources'] is List
        ? (json['lxSources'] as List).map((e) => '$e').toList()
        : const <String>[];
    return PluginMeta(
      platform: json['platform']?.toString().trim() ?? '',
      author: json['author']?.toString() ?? '',
      version: json['version']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      srcUrl: json['srcUrl']?.toString() ?? '',
      protocol: json['protocol']?.toString() ?? 'musicfree',
      lxSources: lxSources,
      supportedSearchTypes: searchTypes,
      supportedQualities: qualities,
      supportedVideoQualities: videoQualities,
      userVariables: vars,
      loginMethods: loginMethods,
      hints: hints,
      capabilities: PluginCapabilities.fromDescribeJson(json),
    );
  }

  Map<String, dynamic> toJson() => {
        'platform': platform,
        'author': author,
        'version': version,
        'description': description,
        'srcUrl': srcUrl,
        if (protocol != null && protocol != 'musicfree') 'protocol': protocol,
        if (safeLxSources.isNotEmpty) 'lxSources': safeLxSources,
        if (supportedSearchTypes != null)
          'supportedSearchType': supportedSearchTypes,
        'supportedQualities': supportedQualities,
        'supportedVideoQualities': supportedVideoQualities,
        'userVariables': userVariables.map((e) => e.toJson()).toList(),
        'loginMethods': loginMethods.map((e) => e.toJson()).toList(),
        'hints': hints,
        ...capabilities.toJson(),
      };
}

class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.meta,
    required this.sourceCode,
    required this.sourceHash,
    this.installUrl = '',
    this.subscriptionId,
    this.enabled = true,
    this.order = 0,
    this.userVariables = const {},
    this.updatedAtMs = 0,
  });

  final String id;
  final PluginMeta meta;
  final String sourceCode;
  final String sourceHash;
  final String installUrl;
  final String? subscriptionId;
  final bool enabled;
  final int order;
  final Map<String, String> userVariables;
  final int updatedAtMs;

  String get platform => meta.platform;
  String get effectiveUpdateUrl =>
      meta.srcUrl.isNotEmpty ? meta.srcUrl : installUrl;

  InstalledPlugin copyWith({
    PluginMeta? meta,
    String? sourceCode,
    String? sourceHash,
    String? installUrl,
    String? subscriptionId,
    bool? enabled,
    int? order,
    Map<String, String>? userVariables,
    int? updatedAtMs,
  }) {
    return InstalledPlugin(
      id: id,
      meta: meta ?? this.meta,
      sourceCode: sourceCode ?? this.sourceCode,
      sourceHash: sourceHash ?? this.sourceHash,
      installUrl: installUrl ?? this.installUrl,
      subscriptionId: subscriptionId ?? this.subscriptionId,
      enabled: enabled ?? this.enabled,
      order: order ?? this.order,
      userVariables: userVariables ?? this.userVariables,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }
}

class PluginSubscription {
  const PluginSubscription({
    required this.id,
    required this.name,
    required this.url,
    this.lastCheckedAtMs = 0,
  });

  final String id;
  final String name;
  final String url;
  final int lastCheckedAtMs;
}

class ScanSession {
  const ScanSession({
    required this.session,
    this.qrText,
    this.qrImageBase64,
    this.expiresInSec,
    this.hint,
  });

  final String session;
  final String? qrText;
  final String? qrImageBase64;
  final int? expiresInSec;
  final String? hint;

  factory ScanSession.fromJson(Map<String, dynamic> json) {
    final exp = json['expiresIn'];
    int? expiresIn;
    if (exp is num && exp.isFinite && exp > 0) {
      expiresIn = exp.round().clamp(1, 86400);
    }
    return ScanSession(
      session: json['session']?.toString() ?? '',
      qrText: json['qrText']?.toString(),
      qrImageBase64: json['qrImageBase64']?.toString(),
      expiresInSec: expiresIn,
      hint: json['hint']?.toString(),
    );
  }
}

enum ScanPollState { pending, confirmed, expired, failed }

class ScanStatus {
  const ScanStatus({
    required this.state,
    this.message,
    this.variables,
    this.session,
    this.qrText,
    this.qrImageBase64,
    this.expiresInSec,
  });

  final ScanPollState state;
  final String? message;
  final Map<String, String>? variables;
  final String? session;
  final String? qrText;
  final String? qrImageBase64;
  final int? expiresInSec;

  factory ScanStatus.fromJson(Map<String, dynamic> json) {
    final rawState = json['state']?.toString() ?? 'failed';
    final state = switch (rawState) {
      'pending' => ScanPollState.pending,
      'confirmed' => ScanPollState.confirmed,
      'expired' => ScanPollState.expired,
      _ => ScanPollState.failed,
    };
    Map<String, String>? vars;
    if (json['variables'] is Map) {
      vars = {};
      (json['variables'] as Map).forEach((k, v) {
        if (k != null && v != null) vars!['$k'] = '$v';
      });
    }
    final exp = json['expiresIn'];
    return ScanStatus(
      state: state,
      message: json['message']?.toString(),
      variables: vars,
      session: json['session']?.toString(),
      qrText: json['qrText']?.toString(),
      qrImageBase64: json['qrImageBase64']?.toString(),
      expiresInSec:
          exp is num && exp.isFinite && exp > 0 ? exp.round().clamp(1, 86400) : null,
    );
  }
}

enum AccountStatus { authenticated, unauthenticated, expired, unknown }

class AccountEntitlement {
  const AccountEntitlement({
    required this.name,
    this.status = 'unknown',
    this.expiresAt,
  });

  final String name;
  final String status;
  final String? expiresAt;

  factory AccountEntitlement.fromJson(Map<String, dynamic> json) {
    return AccountEntitlement(
      name: json['name']?.toString() ?? '',
      status: json['status']?.toString() ?? 'unknown',
      expiresAt: json['expiresAt']?.toString(),
    );
  }
}

class AccountProfile {
  const AccountProfile({this.nickname, this.id, this.avatar});
  final String? nickname;
  final String? id;
  final String? avatar;

  factory AccountProfile.fromJson(Map<String, dynamic> json) {
    final rawAvatar = json['avatar']?.toString();
    final validAvatar = rawAvatar != null &&
            (rawAvatar.startsWith('http://') || rawAvatar.startsWith('https://'))
        ? rawAvatar
        : null;
    return AccountProfile(
      nickname: json['nickname']?.toString(),
      id: json['id']?.toString(),
      avatar: validAvatar,
    );
  }
}

class AccountInfo {
  const AccountInfo({
    required this.status,
    this.message,
    this.profile,
    this.entitlements = const [],
    this.level,
    this.checkedAtMs = 0,
  });

  final AccountStatus status;
  final String? message;
  final AccountProfile? profile;
  final List<AccountEntitlement> entitlements;
  final String? level;
  final int checkedAtMs;

  factory AccountInfo.fromJson(Map<String, dynamic> json, {int? checkedAtMs}) {
    final status = switch (json['status']?.toString()) {
      'authenticated' => AccountStatus.authenticated,
      'unauthenticated' => AccountStatus.unauthenticated,
      'expired' => AccountStatus.expired,
      _ => AccountStatus.unknown,
    };
    return AccountInfo(
      status: status,
      message: json['message']?.toString(),
      profile: json['profile'] is Map
          ? AccountProfile.fromJson(
              Map<String, dynamic>.from(json['profile'] as Map))
          : null,
      entitlements: (json['entitlements'] as List?)
              ?.whereType<Map>()
              .map((e) =>
                  AccountEntitlement.fromJson(Map<String, dynamic>.from(e)))
              .where((e) => e.name.isNotEmpty)
              .toList() ??
          const [],
      level: json['level']?.toString(),
      checkedAtMs: checkedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  factory AccountInfo.unknown([String? message]) => AccountInfo(
        status: AccountStatus.unknown,
        message: message,
        checkedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
}
