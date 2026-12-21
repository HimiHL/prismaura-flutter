import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/app_providers.dart';
import '../state/sleep_timer_provider.dart';
import '../theme/aurora_themes.dart';
import '../widgets/prism_tabs.dart';
import '../widgets/prism_ui.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/sleep_timer_sheet.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  int _tab = 0;
  final _pageCtrl = PageController();
  final _urlCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _subUrlCtrl = TextEditingController();

  @override
  void dispose() {
    _pageCtrl.dispose();
    _urlCtrl.dispose();
    _nameCtrl.dispose();
    _subUrlCtrl.dispose();
    super.dispose();
  }

  Future<String?> _readPicked(PlatformFile file) async {
    if (file.bytes != null) return utf8.decode(file.bytes!);
    final path = file.path;
    if (path == null) return null;
    return File(path).readAsString();
  }

  Future<void> _importLocalJs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['js'],
      withData: true,
    );
    final file = result?.files.single;
    if (file == null) return;
    try {
      final source = await _readPicked(file);
      if (source == null) return;
      final installed =
          await ref.read(pluginsProvider.notifier).installFromSource(source);
      if (mounted) {
        showPrismNotice(
          context,
          '已导入音源：${installed.platform} (${installed.meta.version})',
        );
      }
    } catch (e) {
      if (mounted) showPrismNotice(context, '导入插件失败：$e');
    }
  }

  Future<void> _installFromUrl() async {
    _urlCtrl.clear();
    final url = await showPrismDialog<String>(
      context: context,
      title: '从 URL 安装插件',
      content: PrismTextField(
        controller: _urlCtrl,
        hintText: 'https://example.com/plugin.js',
      ),
      actions: [
        PrismButton(label: '取消', compact: true, onPressed: () => popPrism(context)),
        PrismButton(
          label: '安装',
          primary: true,
          compact: true,
          onPressed: () => popPrism(context, _urlCtrl.text),
        ),
      ],
    );
    if (url == null || url.trim().isEmpty) return;
    try {
      final installed =
          await ref.read(pluginsProvider.notifier).installFromUrl(url.trim());
      if (mounted) showPrismNotice(context, '已安装音源：${installed.platform}');
    } catch (e) {
      if (mounted) showPrismNotice(context, '安装失败：$e');
    }
  }

  Future<void> _addSubscription() async {
    _nameCtrl.clear();
    _subUrlCtrl.clear();
    final ok = await showPrismDialog<bool>(
      context: context,
      title: '添加音源订阅',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PrismTextField(controller: _nameCtrl, hintText: '订阅名称（可选）'),
          const SizedBox(height: 10),
          PrismTextField(controller: _subUrlCtrl, hintText: '订阅 JSON 地址'),
        ],
      ),
      actions: [
        PrismButton(
          label: '取消',
          compact: true,
          onPressed: () => popPrism(context, false),
        ),
        PrismButton(
          label: '添加',
          primary: true,
          compact: true,
          onPressed: () => popPrism(context, true),
        ),
      ],
    );
    if (ok != true || _subUrlCtrl.text.trim().isEmpty) return;
    final rawUrl = _subUrlCtrl.text.trim();
    try {
      if (rawUrl.toLowerCase().endsWith('.js')) {
        final installed =
            await ref.read(pluginsProvider.notifier).installFromUrl(rawUrl);
        if (mounted) {
          showPrismNotice(context, '已安装音源插件：${installed.platform}');
        }
        return;
      }
      final result = await ref.read(pluginsProvider.notifier).addOrRefreshSubscription(
            _nameCtrl.text.trim().isEmpty ? '订阅' : _nameCtrl.text.trim(),
            rawUrl,
          );
      if (mounted) {
        showPrismNotice(context, '订阅完成：成功 ${result.succeeded}，失败 ${result.failed}');
      }
    } catch (e) {
      if (mounted) showPrismNotice(context, '订阅同步失败：$e');
    }
  }

  Future<void> _refreshSubscription(PluginSubscription sub) async {
    try {
      final res = await ref
          .read(pluginsProvider.notifier)
          .addOrRefreshSubscription(sub.name, sub.url, existingId: sub.id);
      if (!mounted) return;
      final suffix = res.failed > 0 ? '（点顶部进度可看详情）' : '';
      showPrismNotice(
        context,
        '订阅「${sub.name}」同步完成：成功 ${res.succeeded}，失败 ${res.failed}$suffix',
      );
    } catch (e) {
      if (mounted) {
        showPrismNotice(context, '订阅「${sub.name}」同步失败：${prismErrorText(e)}');
      }
    }
  }

  void _openSyncProgressDialog() {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭',
      barrierColor: const Color(0x66000000),
      pageBuilder: (ctx, _, __) => Consumer(
        builder: (ctx, dialogRef, _) {
          final p = PrismPalette.of(ctx);
          final state = dialogRef.watch(pluginsProvider);
          final prog = state.syncProgress;
          final pct = prog == null
              ? 0.0
              : (prog.finished ? 1.0 : (prog.fraction ?? 0.25));
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400, maxHeight: 520),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.dialogBg,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: p.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          prog != null ? '同步进度 · ${prog.title}' : '插件同步进度',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: p.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (prog == null)
                          Text(
                            state.busy ? '正在安装或解析插件，请稍候…' : '当前没有进行中的同步任务',
                            style: TextStyle(fontSize: 13.5, color: p.textSecondary),
                          )
                        else ...[
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  prog.fatalError != null
                                      ? '同步失败'
                                      : prog.finished
                                          ? '同步已完成'
                                          : (prog.currentName.isNotEmpty
                                              ? '正在同步：${prog.currentName}'
                                              : '正在准备…'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                              if (prog.total > 0)
                                Text(
                                  '${prog.completed}/${prog.total}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: p.textMuted,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              height: 6,
                              color: p.border,
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: pct.clamp(0.0, 1.0),
                                child: Container(
                                  color: prog.fatalError != null
                                      ? const Color(0xFFEF4444)
                                      : p.accent,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '成功 ${prog.succeeded} 个 · 失败 ${prog.failed} 个',
                            style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                          ),
                          if (prog.fatalError != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0x18EF4444),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                prismErrorText(prog.fatalError),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFFEF4444),
                                ),
                              ),
                            ),
                          ],
                          if (prog.failures.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(
                              '失败详情 (${prog.failures.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: p.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Flexible(
                              child: ListView.separated(
                                padding: EdgeInsets.zero,
                                shrinkWrap: true,
                                itemCount: prog.failures.length,
                                separatorBuilder: (_, __) => Container(
                                  height: 0.5,
                                  margin: const EdgeInsets.symmetric(vertical: 6),
                                  color: p.border,
                                ),
                                itemBuilder: (_, idx) {
                                  final f = prog.failures[idx];
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        f.name,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        prismErrorText(f.error),
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: p.textMuted,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (state.busy) ...[
                              PrismButton(
                                label: '停止同步',
                                compact: true,
                                onPressed: () {
                                  dialogRef
                                      .read(pluginsProvider.notifier)
                                      .cancelActiveSubscriptionSync();
                                  Navigator.pop(ctx);
                                },
                              ),
                              const SizedBox(width: 8),
                            ],
                            if (prog != null && prog.finished) ...[
                              PrismButton(
                                label: '清除记录',
                                compact: true,
                                onPressed: () {
                                  dialogRef
                                      .read(pluginsProvider.notifier)
                                      .clearSyncProgress();
                                  Navigator.pop(ctx);
                                },
                              ),
                              const SizedBox(width: 8),
                            ],
                            PrismButton(
                              label: '关闭',
                              primary: true,
                              compact: true,
                              onPressed: () => Navigator.pop(ctx),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _exportBackup() async {
    final json = ref.read(libraryProvider.notifier).exportBackupJson();
    final savePath = await FilePicker.platform.saveFile(
      dialogTitle: '导出 PrismAura 备份',
      fileName: 'prismaura-backup.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (savePath == null) return;
    await File(savePath).writeAsString(json);
    if (mounted) showPrismNotice(context, '备份已导出');
  }

  Future<void> _importBackup() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    final file = res?.files.single;
    if (file == null) return;
    try {
      final raw = await _readPicked(file);
      if (raw == null) return;
      ref.read(libraryProvider.notifier).importBackupJson(raw);
      ref.read(settingsProvider.notifier).reloadFromStorage();
      if (mounted) showPrismNotice(context, '备份恢复成功');
    } catch (e) {
      if (mounted) showPrismNotice(context, '备份恢复失败：$e');
    }
  }

  void _openPluginConfig(InstalledPlugin plugin) {
    final controllers = <String, TextEditingController>{
      for (final v in plugin.meta.userVariables)
        v.key: TextEditingController(text: plugin.userVariables[v.key] ?? ''),
    };
    if (plugin.meta.capabilities.accountInfo) {
      ref.read(pluginsProvider.notifier).refreshAccountInfo(plugin.id);
    }
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭',
      barrierColor: const Color(0x66000000),
      pageBuilder: (ctx, _, __) {
        return Consumer(
          builder: (ctx, dialogRef, _) {
            final p = PrismPalette.of(ctx);
            final account = dialogRef.watch(pluginsProvider).accounts[plugin.id];
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.dialogBg,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('${plugin.platform} 配置',
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary)),
                          const SizedBox(height: 12),
                          Flexible(
                            child: ListView(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              children: [
                                if (plugin.meta.description.isNotEmpty)
                                  Text(plugin.meta.description,
                                      style: TextStyle(color: p.textSecondary)),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final label in plugin.meta.capabilities.labels)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: p.accent.withValues(alpha: 0.10),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(label,
                                            style: TextStyle(
                                                fontSize: 11, color: p.textPrimary)),
                                      ),
                                  ],
                                ),
                                if (account != null) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    account.profile?.nickname ??
                                        '账号状态：${account.status.name}',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w600, color: p.textPrimary),
                                  ),
                                ],
                                if (plugin.meta.capabilities.loginQr) ...[
                                  const SizedBox(height: 12),
                                  PrismButton(
                                    label: '扫码登录该音源',
                                    compact: true,
                                    onPressed: () => showQrLogin(ctx, plugin),
                                  ),
                                ],
                                for (final v in plugin.meta.userVariables) ...[
                                  const SizedBox(height: 10),
                                  Text(v.name,
                                      style: TextStyle(
                                          fontSize: 12, color: p.textSecondary)),
                                  const SizedBox(height: 4),
                                  PrismTextField(
                                    controller: controllers[v.key]!,
                                    obscureText: v.isSensitive,
                                    hintText: v.hint ?? v.key,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            children: [
                              PrismButton(
                                label: '清除 Cookie',
                                compact: true,
                                onPressed: () {
                                  ref
                                      .read(pluginsProvider.notifier)
                                      .clearPluginCookies(plugin.id);
                                  showPrismNotice(context, '已清除该插件 Cookie');
                                },
                              ),
                              PrismButton(
                                label: '取消',
                                compact: true,
                                onPressed: () => Navigator.pop(ctx),
                              ),
                              PrismButton(
                                label: '保存',
                                primary: true,
                                compact: true,
                                onPressed: () {
                                  ref.read(pluginsProvider.notifier).updateUserVariables(
                                        plugin.id,
                                        {
                                          for (final e in controllers.entries)
                                            e.key: e.value.text.trim(),
                                        },
                                      );
                                  Navigator.pop(ctx);
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final pluginsState = ref.watch(pluginsProvider);
    final settings = ref.watch(settingsProvider);
    final bottom = PrismChrome.bottomOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('设置',
                  style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: p.textPrimary)),
              const Spacer(),
              if (pluginsState.busy || pluginsState.syncProgress != null)
                Builder(
                  builder: (context) {
                    final prog = pluginsState.syncProgress;
                    final hasErr = prog != null &&
                        (prog.failed > 0 || prog.fatalError != null);
                    final label = pluginsState.busy
                        ? (prog != null && prog.total > 0
                            ? '同步 ${prog.completed}/${prog.total}'
                            : '同步中…')
                        : (hasErr
                            ? '失败 ${prog.failed > 0 ? prog.failed : 1} 项'
                            : '同步完成');
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _openSyncProgressDialog,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: hasErr ? const Color(0x18EF4444) : p.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: hasErr
                                ? const Color(0x55EF4444)
                                : p.border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (pluginsState.busy) ...[
                              CupertinoActivityIndicator(
                                radius: 7,
                                color: p.accent,
                              ),
                              const SizedBox(width: 6),
                            ] else ...[
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: hasErr
                                      ? const Color(0xFFEF4444)
                                      : const Color(0xFF22C55E),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: hasErr
                                    ? const Color(0xFFEF4444)
                                    : p.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          PrismTabs(
            tabs: [
              '常规',
              '插件 (${pluginsState.plugins.length})',
              '订阅 (${pluginsState.subscriptions.length})',
            ],
            selectedIndex: _tab,
            onChanged: (i) {
              setState(() => _tab = i);
              if (_pageCtrl.hasClients) {
                _pageCtrl.animateToPage(
                  i,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
              }
            },
          ),
          if (_tab != 0) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                PrismButton(
                  icon: CupertinoIcons.doc_on_doc,
                  label: '导入 .js',
                  compact: true,
                  onPressed: _importLocalJs,
                ),
                const SizedBox(width: 8),
                PrismButton(
                  icon: CupertinoIcons.link,
                  label: 'URL',
                  compact: true,
                  onPressed: _installFromUrl,
                ),
                const Spacer(),
                PrismButton(
                  icon: CupertinoIcons.add,
                  label: '添加订阅',
                  primary: true,
                  compact: true,
                  onPressed: _addSubscription,
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: PageView(
              controller: _pageCtrl,
              onPageChanged: (i) => setState(() => _tab = i),
              children: [
                _general(settings, p, bottom),
                _plugins(pluginsState, p, bottom),
                _subs(pluginsState, p, bottom),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const _qualities = [
    ('low', '流畅', '128 kbps · 省流量'),
    ('standard', '标准', '192–320 kbps · 均衡'),
    ('high', '高品质', '320 kbps · 高清晰'),
    ('super', '无损', 'SQ · CD 级音质'),
    ('flac', 'FLAC', 'Hi-Res · 母带级无损'),
  ];

  void _pickQuality(SettingsState settings) {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) {
        final p = PrismPalette.of(ctx);
        return Container(
          decoration: BoxDecoration(
            color: p.dialogBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border(top: BorderSide(color: p.border, width: 0.5)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.textMuted.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '默认播放音质',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '切歌与预加载将优先请求所选音质，不可用时自动降级',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: p.textMuted,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.border),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < _qualities.length; i++) ...[
                          if (i > 0)
                            Padding(
                              padding: const EdgeInsets.only(left: 16),
                              child: Container(height: 0.5, color: p.border),
                            ),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              ref
                                  .read(settingsProvider.notifier)
                                  .setPreferredQuality(_qualities[i].$1);
                              Navigator.pop(ctx);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _qualities[i].$2,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight:
                                                settings.preferredQuality ==
                                                        _qualities[i].$1
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                            color:
                                                settings.preferredQuality ==
                                                        _qualities[i].$1
                                                    ? p.accent
                                                    : p.textPrimary,
                                            decoration: TextDecoration.none,
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          _qualities[i].$3,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w400,
                                            color: p.textMuted,
                                            decoration: TextDecoration.none,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (settings.preferredQuality ==
                                      _qualities[i].$1)
                                    Icon(
                                      CupertinoIcons.check_mark,
                                      size: 16,
                                      color: p.accent,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static const _cacheLimits = [
    (0, '关闭', '不写入本地歌曲缓存'),
    (512, '512 MB', '约可缓存 15–50 首'),
    (1024, '1 GB', '推荐 · 平衡空间与命中率'),
    (2048, '2 GB', '适合无损 FLAC 收藏党'),
    (5120, '5 GB', '大容量离线回听缓存'),
  ];

  void _pickAudioCacheLimit(SettingsState settings) {
    final diskCache = ref.read(audioDiskCacheProvider);
    final usedMb = (diskCache.totalBytes / (1024 * 1024)).toStringAsFixed(1);
    showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) {
        final p = PrismPalette.of(ctx);
        return Container(
          decoration: BoxDecoration(
            color: p.dialogBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border(top: BorderSide(color: p.border, width: 0.5)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.textMuted.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '歌曲本地缓存',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                                decoration: TextDecoration.none,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '当前已占用 $usedMb MB（${diskCache.entryCount} 首），超限自动 LRU 淘汰',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w400,
                                color: p.textMuted,
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ],
                        ),
                      ),
                      PrismButton(
                        label: '清空缓存',
                        compact: true,
                        onPressed: () async {
                          await diskCache.clear();
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            setState(() {});
                            showPrismNotice(context, '歌曲本地缓存已清空');
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.border),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < _cacheLimits.length; i++) ...[
                          if (i > 0)
                            Padding(
                              padding: const EdgeInsets.only(left: 16),
                              child: Container(height: 0.5, color: p.border),
                            ),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () async {
                              await ref
                                  .read(settingsProvider.notifier)
                                  .setAudioCacheMaxMb(_cacheLimits[i].$1);
                              if (ctx.mounted) Navigator.pop(ctx);
                              if (mounted) setState(() {});
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _cacheLimits[i].$2,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight:
                                                settings.audioCacheMaxMb ==
                                                        _cacheLimits[i].$1
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                            color: settings.audioCacheMaxMb ==
                                                    _cacheLimits[i].$1
                                                ? p.accent
                                                : p.textPrimary,
                                            decoration: TextDecoration.none,
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          _cacheLimits[i].$3,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w400,
                                            color: p.textMuted,
                                            decoration: TextDecoration.none,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (settings.audioCacheMaxMb ==
                                      _cacheLimits[i].$1)
                                    Icon(
                                      CupertinoIcons.check_mark,
                                      size: 16,
                                      color: p.accent,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static const _mobileThemes = [
    AuroraThemeId.daybreak,
    AuroraThemeId.dark,
  ];

  Widget _general(SettingsState settings, PrismPalette p, double bottom) {
    final activeTheme = settings.themeId == AuroraThemeId.frosted
        ? AuroraThemeId.daybreak
        : settings.themeId;
    final currentQuality = _qualities.firstWhere(
      (q) => q.$1 == settings.preferredQuality,
      orElse: () => _qualities.last,
    );
    return ListView(
      padding: EdgeInsets.only(top: 12, bottom: bottom + 28),
      children: [
        _sectionHeader('外观主题', p),
        Row(
          children: [
            for (var i = 0; i < _mobileThemes.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(
                child: _ThemePreviewCard(
                  themeId: _mobileThemes[i],
                  selected: activeTheme == _mobileThemes[i],
                  onTap: () => ref
                      .read(settingsProvider.notifier)
                      .setTheme(_mobileThemes[i]),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 24),
        _sectionHeader('播放与音质', p),
        _SettingsCard(
          children: [
            _SettingsActionRow(
              icon: CupertinoIcons.waveform,
              label: '默认音质',
              trailingText: currentQuality.$2,
              subtitle: currentQuality.$3,
              onTap: () => _pickQuality(settings),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 58),
              child: Container(height: 0.5, color: p.border),
            ),
            Builder(
              builder: (context) {
                final diskCache = ref.read(audioDiskCacheProvider);
                final usedMb =
                    (diskCache.totalBytes / (1024 * 1024)).toStringAsFixed(1);
                final limitLabel = _cacheLimits
                    .firstWhere(
                      (c) => c.$1 == settings.audioCacheMaxMb,
                      orElse: () => _cacheLimits[2],
                    )
                    .$2;
                return _SettingsActionRow(
                  icon: CupertinoIcons.tray_arrow_down,
                  label: '歌曲本地缓存',
                  trailingText: settings.audioCacheMaxMb == 0
                      ? '已关闭'
                      : '$usedMb MB / $limitLabel',
                  subtitle: '稳定播放 5 秒后落盘，单曲循环与重听 0 流量秒播',
                  onTap: () => _pickAudioCacheLimit(settings),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.only(left: 58),
              child: Container(height: 0.5, color: p.border),
            ),
            Consumer(
              builder: (context, timerRef, _) {
                final st = timerRef.watch(sleepTimerProvider);
                return _SettingsActionRow(
                  icon: CupertinoIcons.timer,
                  label: '定时关闭',
                  trailingText: st.shortLabel,
                  subtitle: st.isActive
                      ? (st.waitingTrackEnd
                          ? '当前歌曲播放完后自动暂停'
                          : '倒计时结束后自动暂停播放')
                      : '睡前定时停止播放',
                  onTap: () => showSleepTimerSheet(context),
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 24),
        _sectionHeader('曲库与备份', p),
        _SettingsCard(
          children: [
            _SettingsActionRow(
              icon: CupertinoIcons.square_arrow_up,
              label: '导出曲库备份',
              subtitle: '导出收藏、自建歌单与历史为 JSON',
              onTap: _exportBackup,
            ),
            Padding(
              padding: const EdgeInsets.only(left: 50),
              child: Container(height: 0.5, color: p.border),
            ),
            _SettingsActionRow(
              icon: CupertinoIcons.square_arrow_down,
              label: '从备份恢复',
              subtitle: '导入本地 JSON 备份文件',
              onTap: _importBackup,
            ),
          ],
        ),
        const SizedBox(height: 24),
        _sectionHeader('关于', p),
        _SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: Image.asset(
                      'assets/brand/app_icon.png',
                      width: 40,
                      height: 40,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'PrismAura',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        const _AppVersionSubtitle(),
                      ],
                    ),
                  ),
                  if (Platform.isAndroid) const _AndroidUpdateButton(),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sectionHeader(String title, PrismPalette p) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          color: p.textMuted,
        ),
      ),
    );
  }

  Widget _plugins(PluginsState pluginsState, PrismPalette p, double bottom) {
    if (pluginsState.plugins.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          child: Text('尚未安装音源插件', style: TextStyle(color: p.textSecondary)),
        ),
      );
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(
              '拖动左侧手柄或长按调整顺序，首页、云端、搜索及音源回退将同步生效',
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
          ),
        ),
        SliverReorderableList(
          itemCount: pluginsState.plugins.length,
          onReorderStart: (_) => HapticFeedback.selectionClick(),
          onReorderItem: (oldIndex, newIndex) {
            HapticFeedback.selectionClick();
            ref.read(pluginsProvider.notifier).reorderPlugins(oldIndex, newIndex);
          },
          proxyDecorator: (child, index, animation) => AnimatedBuilder(
            animation: animation,
            builder: (context, child) {
              final t = Curves.easeOutCubic.transform(animation.value);
              return Container(
                decoration: BoxDecoration(
                  color: p.dialogBg,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF000000)
                          .withValues(alpha: (p.isDark ? 0.36 : 0.14) * t),
                      blurRadius: 16 * t,
                      offset: Offset(0, 6 * t),
                    ),
                  ],
                ),
                child: child,
              );
            },
            child: child,
          ),
          itemBuilder: (context, i) {
            final plugin = pluginsState.plugins[i];
            final isLast = i == pluginsState.plugins.length - 1;
            final subtitleParts = <String>[
              if (plugin.meta.version.isNotEmpty) 'v${plugin.meta.version}',
              if (plugin.meta.author.isNotEmpty) plugin.meta.author,
              if (plugin.meta.isLxSource && plugin.meta.safeLxSources.isNotEmpty)
                plugin.meta.safeLxSources.map(friendlySourceLabel).join('/'),
            ];
            return ReorderableDelayedDragStartListener(
              key: ValueKey(plugin.id),
              index: i,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        ReorderableDragStartListener(
                          index: i,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 10, top: 6, bottom: 6),
                            child: Icon(
                              CupertinoIcons.line_horizontal_3,
                              size: 16,
                              color: p.textMuted.withValues(alpha: 0.65),
                            ),
                          ),
                        ),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: plugin.enabled
                                ? const Color(0xFF22C55E)
                                : p.textMuted,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      friendlySourceLabel(plugin.platform),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                        color: plugin.enabled
                                            ? p.textPrimary
                                            : p.textMuted,
                                      ),
                                    ),
                                  ),
                                  if (plugin.meta.isLxSource) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 5, vertical: 1),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(5),
                                        color: p.chipActiveBg,
                                      ),
                                      child: Text(
                                        'LX',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          color: p.chipActiveFg,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (subtitleParts.isNotEmpty)
                                Text(
                                  subtitleParts.join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12, color: p.textMuted),
                                ),
                            ],
                          ),
                        ),
                        if (plugin.meta.capabilities.loginQr)
                          PrismIconButton(
                            icon: CupertinoIcons.qrcode,
                            size: 16,
                            onPressed: () => showQrLogin(context, plugin),
                          ),
                        PrismIconButton(
                          icon: CupertinoIcons.slider_horizontal_3,
                          size: 16,
                          onPressed: () => _openPluginConfig(plugin),
                        ),
                        PrismSwitch(
                          value: plugin.enabled,
                          onChanged: (v) => ref
                              .read(pluginsProvider.notifier)
                              .setEnabled(plugin.id, v),
                        ),
                        PrismIconButton(
                          icon: CupertinoIcons.trash,
                          size: 16,
                          color: p.textMuted,
                          onPressed: () => ref
                              .read(pluginsProvider.notifier)
                              .deletePlugin(plugin.id),
                        ),
                      ],
                    ),
                  ),
                  if (!isLast) Container(height: 0.5, color: p.border),
                ],
              ),
            );
          },
        ),
        SliverPadding(padding: EdgeInsets.only(bottom: bottom + 28)),
      ],
    );
  }

  Widget _subs(PluginsState pluginsState, PrismPalette p, double bottom) {
    if (pluginsState.subscriptions.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(child: Text('暂无音源订阅', style: TextStyle(color: p.textSecondary))),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.only(bottom: bottom + 28),
      itemCount: pluginsState.subscriptions.length,
      separatorBuilder: (_, __) => Container(height: 0.5, color: p.border),
      itemBuilder: (context, i) {
        final sub = pluginsState.subscriptions[i];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(sub.name,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary)),
                    Text(sub.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: p.textMuted)),
                  ],
                ),
              ),
              PrismIconButton(
                icon: CupertinoIcons.refresh,
                onPressed: () => _refreshSubscription(sub),
              ),
              PrismIconButton(
                icon: CupertinoIcons.trash,
                color: p.textMuted,
                onPressed: () =>
                    ref.read(pluginsProvider.notifier).deleteSubscription(sub.id),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Column(children: children),
    );
  }
}

class _ThemePreviewCard extends StatelessWidget {
  const _ThemePreviewCard({
    required this.themeId,
    required this.selected,
    required this.onTap,
  });

  final AuroraThemeId themeId;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final preview = PrismPalette.forId(themeId);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? p.accent : p.border,
            width: selected ? 1.5 : 0.8,
          ),
        ),
        child: Column(
          children: [
            Container(
              height: 44,
              decoration: BoxDecoration(
                color: preview.bg,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: preview.border, width: 0.6),
              ),
              padding: const EdgeInsets.all(7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 24,
                    height: 5,
                    decoration: BoxDecoration(
                      color: preview.accent,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Container(
                    height: 5,
                    decoration: BoxDecoration(
                      color: preview.textMuted.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    height: 7,
                    decoration: BoxDecoration(
                      color: preview.surface,
                      borderRadius: BorderRadius.circular(3.5),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  themeId.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? p.accent : p.textSecondary,
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 4),
                  Icon(CupertinoIcons.check_mark, size: 11, color: p.accent),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsActionRow extends StatelessWidget {
  const _SettingsActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.trailingText,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final String? trailingText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: p.isDark ? 0.14 : 0.10),
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 16, color: p.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: p.textPrimary,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingText != null) ...[
              const SizedBox(width: 8),
              Text(
                trailingText!,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: p.accent,
                ),
              ),
            ],
            const SizedBox(width: 6),
            Icon(CupertinoIcons.chevron_right, size: 14, color: p.textMuted),
          ],
        ),
      ),
    );
  }
}

class _AppVersionSubtitle extends StatefulWidget {
  const _AppVersionSubtitle();

  @override
  State<_AppVersionSubtitle> createState() => _AppVersionSubtitleState();
}

class _AppVersionSubtitleState extends State<_AppVersionSubtitle> {
  String _label = 'Pure Lossless Music';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (!mounted) return;
      final build = info.buildNumber.trim();
      final ver = build.isNotEmpty
          ? 'v${info.version} (+$build)'
          : 'v${info.version}';
      setState(() => _label = '$ver · Pure Lossless Music');
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Text(
      _label,
      style: TextStyle(fontSize: 12, color: p.textMuted),
    );
  }
}

class _AndroidUpdateButton extends StatefulWidget {
  const _AndroidUpdateButton();

  @override
  State<_AndroidUpdateButton> createState() => _AndroidUpdateButtonState();
}

class _AndroidUpdateButtonState extends State<_AndroidUpdateButton> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final pkg = await PackageInfo.fromPlatform();
      final info = await AppUpdateService().checkForUpdate(
        currentVersion: pkg.version,
        target: UpdatePlatformTarget.android,
      );
      if (!mounted) return;
      if (!info.hasUpdate) {
        showPrismNotice(context, '当前已是最新版本 (v${info.currentVersion})');
        return;
      }
      final asset = info.asset;
      final sizeLabel = asset != null && asset.sizeBytes > 0
          ? ' (${(asset.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
          : '';
      final confirmed = await showPrismDialog<bool>(
        context: context,
        title: '发现新版本 ${info.tagName}',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前 v${info.currentVersion} → 最新 v${info.latestVersion}$sizeLabel',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: PrismPalette.of(context).textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '将通过 gh-proxy.com 代理加速下载安装包',
              style: TextStyle(
                fontSize: 12,
                color: PrismPalette.of(context).textMuted,
              ),
            ),
            if (info.releaseNotes.isNotEmpty) ...[
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  child: Text(
                    info.releaseNotes,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: PrismPalette.of(context).textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          PrismButton(
            label: '稍后',
            compact: true,
            onPressed: () => popPrism(context, false),
          ),
          PrismButton(
            label: '立即下载',
            primary: true,
            compact: true,
            onPressed: () => popPrism(context, true),
          ),
        ],
      );
      if (confirmed == true && mounted) {
        final targetUrl = asset?.proxiedDownloadUrl ?? info.releasePageUrl;
        final uri = Uri.tryParse(targetUrl);
        if (uri != null) {
          final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (!ok && mounted) {
            showPrismNotice(context, '无法打开下载链接');
          }
        }
      }
    } catch (e) {
      if (mounted) showPrismNotice(context, '检查更新失败：$e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PrismButton(
      label: _checking ? '检查中…' : '检查更新',
      compact: true,
      onPressed: _checking ? null : _check,
    );
  }
}
