import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/prism_ui.dart';
import '../widgets/qr_login_dialog.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  int _tab = 0; // 0: 常规与外观, 1: 音源插件, 2: 音源订阅

  Future<void> _importLocalJs() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['js'],
      dialogTitle: '选择 MusicFree / PrismAura 插件 (.js)',
    );
    final path = result?.files.single.path;
    if (path == null) return;
    try {
      final source = await File(path).readAsString();
      final installed = await ref
          .read(pluginsProvider.notifier)
          .installFromSource(source);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('已导入音源：${installed.platform} (${installed.meta.version})'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入插件失败：$e')));
      }
    }
  }

  Future<void> _installFromUrl() async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从 URL 安装插件'),
        content: SizedBox(
          width: 440,
          child: PrismTextField(
            controller: ctrl,
            hintText: 'https://example.com/plugin.js',
          ),
        ),
        actions: [
          PrismButton(
              label: '取消', compact: true, onPressed: () => Navigator.pop(ctx)),
          PrismButton(
              label: '安装',
              primary: true,
              compact: true,
              onPressed: () => Navigator.pop(ctx, ctrl.text)),
        ],
      ),
    );
    if (url == null || url.trim().isEmpty) return;
    try {
      final installed =
          await ref.read(pluginsProvider.notifier).installFromUrl(url.trim());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已安装音源：${installed.platform}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('安装失败：$e')));
      }
    }
  }

  Future<void> _addSubscription() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加音源订阅'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PrismTextField(controller: nameCtrl, hintText: '订阅名称（可选）'),
              const SizedBox(height: 10),
              PrismTextField(
                controller: urlCtrl,
                hintText: '订阅 JSON 地址，如 https://example.com/plugins.json',
              ),
            ],
          ),
        ),
        actions: [
          PrismButton(
              label: '取消',
              compact: true,
              onPressed: () => Navigator.pop(ctx, false)),
          PrismButton(
              label: '添加并同步',
              primary: true,
              compact: true,
              onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok != true || urlCtrl.text.trim().isEmpty) return;
    final rawUrl = urlCtrl.text.trim();
    try {
      if (rawUrl.toLowerCase().endsWith('.js')) {
        final installed =
            await ref.read(pluginsProvider.notifier).installFromUrl(rawUrl);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已安装音源插件：${installed.platform}')),
          );
        }
        return;
      }
      final res = await ref
          .read(pluginsProvider.notifier)
          .addOrRefreshSubscription(nameCtrl.text, rawUrl);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('订阅同步完成：成功 ${res.succeeded} 个，失败 ${res.failed} 个'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('订阅同步失败：$e')));
      }
    }
  }

  Future<void> _refreshSubscription(PluginSubscription sub) async {
    try {
      final res = await ref
          .read(pluginsProvider.notifier)
          .addOrRefreshSubscription(sub.name, sub.url, existingId: sub.id);
      if (!mounted) return;
      final suffix = res.failed > 0 ? '（点击顶部进度可查看失败原因）' : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '订阅「${sub.name}」同步完成：成功 ${res.succeeded} 个，失败 ${res.failed} 个$suffix',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('订阅「${sub.name}」同步失败：$e')),
      );
    }
  }

  void _openSyncProgressDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dialogRef, _) {
          final p = PrismPalette.of(ctx);
          final state = dialogRef.watch(pluginsProvider);
          final prog = state.syncProgress;
          return AlertDialog(
            title: Text(
              prog != null ? '同步进度 · ${prog.title}' : '插件同步进度',
            ),
            content: SizedBox(
              width: 460,
              child: prog == null
                  ? Text(
                      state.busy ? '正在安装或解析插件，请稍候…' : '当前没有进行中的同步任务',
                      style: TextStyle(color: p.textSecondary),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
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
                                '${prog.completed} / ${prog.total}',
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
                          child: LinearProgressIndicator(
                            value: prog.finished ? 1.0 : prog.fraction,
                            minHeight: 6,
                            backgroundColor: p.border,
                            valueColor: AlwaysStoppedAnimation(
                              prog.fatalError != null
                                  ? const Color(0xFFEF4444)
                                  : p.accent,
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
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: const Color(0x18EF4444),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              prog.fatalError!,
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
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 200),
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: prog.failures.length,
                              separatorBuilder: (_, __) =>
                                  Divider(color: p.border, height: 10),
                              itemBuilder: (_, idx) {
                                final f = prog.failures[idx];
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      f.name,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      f.error,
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
                    ),
            ),
            actions: [
              if (state.busy)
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
              if (prog != null && prog.finished)
                PrismButton(
                  label: '清除记录',
                  compact: true,
                  onPressed: () {
                    dialogRef.read(pluginsProvider.notifier).clearSyncProgress();
                    Navigator.pop(ctx);
                  },
                ),
              PrismButton(
                label: '关闭',
                primary: true,
                compact: true,
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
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
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('备份已导出到 $savePath')));
    }
  }

  Future<void> _importBackup() async {
    final res = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 PrismAura 备份文件 (.json)',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = res?.files.single.path;
    if (path == null) return;
    try {
      final raw = await File(path).readAsString();
      ref.read(libraryProvider.notifier).importBackupJson(raw);
      ref.read(settingsProvider.notifier).reloadFromStorage();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('备份恢复成功')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('备份恢复失败：$e')));
      }
    }
  }

  void _openPluginConfig(InstalledPlugin plugin) {
    final p = PrismPalette.of(context);
    final controllers = <String, TextEditingController>{};
    for (final v in plugin.meta.userVariables) {
      controllers[v.key] =
          TextEditingController(text: plugin.userVariables[v.key] ?? '');
    }
    if (plugin.meta.capabilities.accountInfo) {
      ref.read(pluginsProvider.notifier).refreshAccountInfo(plugin.id);
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dialogRef, _) {
          final account = dialogRef.watch(pluginsProvider).accounts[plugin.id];
          return AlertDialog(
            title: Text('${plugin.platform} 配置'),
            content: SizedBox(
              width: 500,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (plugin.meta.description.isNotEmpty) ...[
                      Text(plugin.meta.description,
                          style: TextStyle(color: p.textSecondary)),
                      const SizedBox(height: 12),
                    ],
                    Text('支持能力',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: p.textMuted)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final label in plugin.meta.capabilities.labels)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              color: p.accent.withValues(alpha: 0.10),
                            ),
                            child: Text(label,
                                style: TextStyle(
                                    fontSize: 11, color: p.textPrimary)),
                          ),
                      ],
                    ),
                    if (plugin.meta.capabilities.accountInfo &&
                        account != null) ...[
                      const SizedBox(height: 14),
                      PrismSurface(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            account.profile?.avatar != null
                                ? CircleAvatar(
                                    backgroundImage:
                                        NetworkImage(account.profile!.avatar!),
                                  )
                                : const CircleAvatar(
                                    child: Icon(Icons.person_outline_rounded)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    account.profile?.nickname ??
                                        '账号状态：${account.status.name}',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: p.textPrimary),
                                  ),
                                  Text(
                                    [
                                      if (account.level != null) account.level!,
                                      ...account.entitlements
                                          .map((e) => '${e.name}(${e.status})'),
                                      if (account.message != null)
                                        account.message!,
                                    ].join(' · '),
                                    style: TextStyle(
                                        fontSize: 12, color: p.textMuted),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: '刷新账号状态',
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              onPressed: () => dialogRef
                                  .read(pluginsProvider.notifier)
                                  .refreshAccountInfo(plugin.id),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (plugin.meta.capabilities.loginQr) ...[
                      const SizedBox(height: 12),
                      PrismButton(
                        icon: Icons.qr_code_scanner_rounded,
                        label: '扫码登录该音源',
                        compact: true,
                        onPressed: () async {
                          await showDialog<bool>(
                            context: ctx,
                            builder: (_) => QrLoginDialog(plugin: plugin),
                          );
                        },
                      ),
                    ],
                    if (plugin.meta.userVariables.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text('音源变量配置',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary)),
                      const SizedBox(height: 8),
                      for (final v in plugin.meta.userVariables)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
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
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              PrismButton(
                label: '清除 Cookie',
                compact: true,
                onPressed: () {
                  ref
                      .read(pluginsProvider.notifier)
                      .clearPluginCookies(plugin.id);
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已清除该插件 Cookie')));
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
                  final nextVars = <String, String>{};
                  controllers.forEach((k, c) => nextVars[k] = c.text.trim());
                  ref
                      .read(pluginsProvider.notifier)
                      .updateUserVariables(plugin.id, nextVars);
                  Navigator.pop(ctx);
                },
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final pluginsState = ref.watch(pluginsProvider);
    final settings = ref.watch(settingsProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('音源与设置',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary)),
              const SizedBox(width: 20),
              PrismPillTabs(
                tabs: [
                  '常规与外观',
                  '音源插件 (${pluginsState.plugins.length})',
                  '音源订阅 (${pluginsState.subscriptions.length})',
                ],
                selectedIndex: _tab,
                onChanged: (idx) => setState(() => _tab = idx),
              ),
              const Spacer(),
              if (pluginsState.busy || pluginsState.syncProgress != null)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Builder(
                    builder: (context) {
                      final prog = pluginsState.syncProgress;
                      final hasErr = prog != null &&
                          (prog.failed > 0 || prog.fatalError != null);
                      final label = pluginsState.busy
                          ? (prog != null && prog.total > 0
                              ? '同步中 ${prog.completed}/${prog.total}'
                              : '同步中…')
                          : (hasErr
                              ? '失败 ${prog.failed > 0 ? prog.failed : 1} 项 · 查看'
                              : '同步完成 · 查看');
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: _openSyncProgressDialog,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: hasErr
                                  ? const Color(0x18EF4444)
                                  : p.surface,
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
                                  SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 1.8, color: p.accent),
                                  ),
                                  const SizedBox(width: 6),
                                ] else ...[
                                  Container(
                                    width: 7,
                                    height: 7,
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
                        ),
                      );
                    },
                  ),
                ),
              if (_tab != 0) ...[
                PrismButton(
                  icon: Icons.upload_file_rounded,
                  label: '导入 .js',
                  compact: true,
                  onPressed: _importLocalJs,
                ),
                const SizedBox(width: 8),
                PrismButton(
                  icon: Icons.link_rounded,
                  label: 'URL 安装',
                  compact: true,
                  onPressed: _installFromUrl,
                ),
                const SizedBox(width: 8),
                PrismButton(
                  icon: Icons.rss_feed_rounded,
                  label: '添加订阅',
                  primary: true,
                  compact: true,
                  onPressed: _addSubscription,
                ),
              ],
            ],
          ),
          const SizedBox(height: 22),
          Expanded(
            child: switch (_tab) {
              0 => _buildGeneralTab(settings, p),
              1 => _buildPluginsTab(pluginsState, p),
              _ => _buildSubscriptionsTab(pluginsState, p),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildGeneralTab(SettingsState settings, PrismPalette p) {
    const qualityOptions = [
      ('low', '流畅'),
      ('standard', '标准'),
      ('high', '高品质'),
      ('super', '无损'),
      ('flac', 'FLAC'),
    ];
    final qualityIndex = qualityOptions
        .indexWhere((e) => e.$1 == settings.preferredQuality)
        .clamp(0, qualityOptions.length - 1);

    const cacheOptions = [
      (0, '关闭'),
      (512, '512 MB'),
      (1024, '1 GB'),
      (2048, '2 GB'),
      (5120, '5 GB'),
    ];
    final cacheIdx = cacheOptions
        .indexWhere((e) => e.$1 == settings.audioCacheMaxMb)
        .clamp(0, cacheOptions.length - 1);
    final diskCache = ref.read(audioDiskCacheProvider);
    final usedMb = (diskCache.totalBytes / (1024 * 1024)).toStringAsFixed(1);

    return ListView(
      padding: const EdgeInsets.only(top: 6, bottom: 32, right: 8),
      children: [
        _SettingsSection(
          title: '外观主题',
          subtitle: '切换界面材质与明暗模式，立即生效',
          trailing: PrismPillTabs(
            tabs: [for (final t in AuroraThemeId.values) t.label],
            selectedIndex: AuroraThemeId.values.indexOf(settings.themeId),
            onChanged: (i) => ref
                .read(settingsProvider.notifier)
                .setTheme(AuroraThemeId.values[i]),
          ),
        ),
        Divider(color: p.border, height: 1),
        _SettingsSection(
          title: '音质优先策略',
          subtitle: '所选音质不可用时自动向下兼容至最高可用音质',
          trailing: PrismPillTabs(
            tabs: [for (final q in qualityOptions) q.$2],
            selectedIndex: qualityIndex,
            onChanged: (i) => ref
                .read(settingsProvider.notifier)
                .setPreferredQuality(qualityOptions[i].$1),
          ),
        ),
        Divider(color: p.border, height: 1),
        _SettingsSection(
          title: '歌曲本地缓存',
          subtitle:
              '已占用 $usedMb MB（${diskCache.entryCount} 首）· 稳定播放 5 秒后低 IO 顺序落盘，单曲循环与重听 0 流量秒播',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PrismPillTabs(
                tabs: [for (final c in cacheOptions) c.$2],
                selectedIndex: cacheIdx,
                onChanged: (i) async {
                  await ref
                      .read(settingsProvider.notifier)
                      .setAudioCacheMaxMb(cacheOptions[i].$1);
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(width: 8),
              PrismButton(
                icon: Icons.cleaning_services_outlined,
                label: '清空',
                compact: true,
                onPressed: () async {
                  await ref.read(audioDiskCacheProvider).clear();
                  if (!mounted) return;
                  setState(() {});
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('歌曲本地缓存已清空')),
                  );
                },
              ),
            ],
          ),
        ),
        Divider(color: p.border, height: 1),
        _SettingsSection(
          title: '关闭主窗口时',
          subtitle: '最小化到托盘后音乐将继续在后台播放，点击托盘图标可随时恢复',
          trailing: PrismPillTabs(
            tabs: const ['最小化到托盘', '直接退出'],
            selectedIndex: settings.closeToTray ? 0 : 1,
            onChanged: (i) =>
                ref.read(settingsProvider.notifier).setCloseToTray(i == 0),
          ),
        ),
        Divider(color: p.border, height: 1),
        _SettingsSection(
          title: '曲库数据备份与恢复',
          subtitle: '导出或恢复喜欢列表、本机歌单、播放历史与偏好设置（不含登录凭据）',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PrismButton(
                icon: Icons.download_rounded,
                label: '导出备份',
                compact: true,
                onPressed: _exportBackup,
              ),
              const SizedBox(width: 8),
              PrismButton(
                icon: Icons.restore_rounded,
                label: '从备份恢复',
                compact: true,
                onPressed: _importBackup,
              ),
            ],
          ),
        ),
        Divider(color: p.border, height: 1),
        const _DesktopVersionSection(),
      ],
    );
  }

  Widget _buildPluginsTab(PluginsState pluginsState, PrismPalette p) {
    if (pluginsState.plugins.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.extension_outlined, size: 44, color: p.textMuted),
            const SizedBox(height: 12),
            Text(
              '尚未安装音源插件，请点击右上角导入本地 .js 或添加订阅',
              style: TextStyle(color: p.textSecondary),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 10),
          child: Text(
            '拖拽左侧手柄调整顺序，首页发现、云端、搜索及音源回退将同步按此顺序生效',
            style: TextStyle(fontSize: 12, color: p.textMuted),
          ),
        ),
        Expanded(
          child: PrismSurface(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              itemCount: pluginsState.plugins.length,
              onReorderItem: (oldIndex, newIndex) => ref
                  .read(pluginsProvider.notifier)
                  .reorderPlugins(oldIndex, newIndex),
              proxyDecorator: (child, index, animation) => AnimatedBuilder(
                animation: animation,
                builder: (context, child) {
                  final t = Curves.easeOutCubic.transform(animation.value);
                  return Material(
                    color: Colors.transparent,
                    child: Container(
                      decoration: BoxDecoration(
                        color: p.dialogBg,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black
                                .withValues(alpha: (p.isDark ? 0.36 : 0.12) * t),
                            blurRadius: 16 * t,
                            offset: Offset(0, 6 * t),
                          ),
                        ],
                      ),
                      child: child,
                    ),
                  );
                },
                child: child,
              ),
              itemBuilder: (context, i) {
                final plugin = pluginsState.plugins[i];
                final isLast = i == pluginsState.plugins.length - 1;
                return Column(
                  key: ValueKey(plugin.id),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: i,
                            child: MouseRegion(
                              cursor: SystemMouseCursors.grab,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 4, vertical: 4),
                                child: Icon(
                                  Icons.drag_indicator_rounded,
                                  size: 16,
                                  color: p.textMuted.withValues(alpha: 0.65),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: plugin.enabled
                                  ? const Color(0xFF22C55E)
                                  : p.textMuted.withValues(alpha: 0.4),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Row(
                              children: [
                                Text(
                                  friendlySourceLabel(plugin.platform),
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: plugin.enabled
                                        ? p.textPrimary
                                        : p.textMuted,
                                  ),
                                ),
                                if (plugin.meta.isLxSource) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(5),
                                      color: p.chipActiveBg,
                                    ),
                                    child: Text(
                                      'LX',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: p.chipActiveFg,
                                      ),
                                    ),
                                  ),
                                ],
                                if (plugin.meta.version.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text('v${plugin.meta.version}',
                                      style: TextStyle(
                                          fontSize: 12, color: p.textMuted)),
                                ],
                                if (plugin.meta.author.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      plugin.meta.author,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12, color: p.textMuted),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          Text(
                            plugin.meta.isLxSource
                                ? plugin.meta.safeLxSources
                                    .map(friendlySourceLabel)
                                    .join(' / ')
                                : '${plugin.meta.capabilities.labels.length} 项能力',
                            style: TextStyle(fontSize: 12, color: p.textMuted),
                          ),
                          const SizedBox(width: 12),
                          if (plugin.meta.capabilities.loginQr)
                            IconButton(
                              tooltip: '扫码登录',
                              icon: Icon(Icons.qr_code_scanner_rounded,
                                  size: 17, color: p.textSecondary),
                              onPressed: () => showDialog<bool>(
                                context: context,
                                builder: (_) => QrLoginDialog(plugin: plugin),
                              ),
                            ),
                          IconButton(
                            tooltip: '详情与配置',
                            icon: Icon(Icons.tune_rounded,
                                size: 17, color: p.textSecondary),
                            onPressed: () => _openPluginConfig(plugin),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: PrismSwitch(
                              value: plugin.enabled,
                              onChanged: (v) => ref
                                  .read(pluginsProvider.notifier)
                                  .setEnabled(plugin.id, v),
                            ),
                          ),
                          IconButton(
                            tooltip: '移除插件',
                            icon: Icon(Icons.delete_outline_rounded,
                                size: 17, color: p.textMuted),
                            onPressed: () => ref
                                .read(pluginsProvider.notifier)
                                .deletePlugin(plugin.id),
                          ),
                        ],
                      ),
                    ),
                    if (!isLast)
                      Divider(
                          color: p.border,
                          height: 1,
                          indent: 16,
                          endIndent: 16),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSubscriptionsTab(PluginsState pluginsState, PrismPalette p) {
    if (pluginsState.subscriptions.isEmpty) {
      return Center(
        child: Text('暂无音源订阅，点击右上角「添加订阅」',
            style: TextStyle(color: p.textSecondary)),
      );
    }

    return PrismSurface(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ListView.separated(
        itemCount: pluginsState.subscriptions.length,
        separatorBuilder: (_, __) => Divider(color: p.border, indent: 16, endIndent: 16),
        itemBuilder: (context, i) {
          final sub = pluginsState.subscriptions[i];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(sub.name,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary)),
                      const SizedBox(height: 2),
                      Text(sub.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: p.textMuted)),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '同步更新订阅',
                  icon: Icon(Icons.sync_rounded,
                      size: 18, color: p.textSecondary),
                  onPressed: () => _refreshSubscription(sub),
                ),
                IconButton(
                  tooltip: '删除订阅及关联插件',
                  icon: Icon(Icons.delete_outline_rounded,
                      size: 18, color: p.textMuted),
                  onPressed: () => ref
                      .read(pluginsProvider.notifier)
                      .deleteSubscription(sub.id),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 22),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 680;
          final header = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 12.5,
                  color: p.textMuted,
                  height: 1.4,
                ),
              ),
            ],
          );

          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                header,
                const SizedBox(height: 14),
                trailing,
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: header),
              const SizedBox(width: 24),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

class _DesktopVersionSection extends StatefulWidget {
  const _DesktopVersionSection();

  @override
  State<_DesktopVersionSection> createState() => _DesktopVersionSectionState();
}

class _DesktopVersionSectionState extends State<_DesktopVersionSection> {
  String _version = '';
  String _rawVersion = '0.0.0';
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (!mounted) return;
      final build = info.buildNumber.trim();
      setState(() {
        _rawVersion = info.version.trim();
        _version = build.isNotEmpty
            ? 'v${info.version} (+$build)'
            : 'v${info.version}';
      });
    }).catchError((_) {});
  }

  Future<void> _checkUpdate() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final service = AppUpdateService();
      final info = await service.checkForUpdate(currentVersion: _rawVersion);
      if (!mounted) return;
      if (!info.hasUpdate) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前已是最新版本 (v${info.currentVersion})')),
        );
        return;
      }
      await _showUpdateDialog(service, info);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('检查更新失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _showUpdateDialog(
    AppUpdateService service,
    AppUpdateInfo info,
  ) async {
    final asset = info.asset;
    var downloading = false;
    var received = 0;
    var total = asset?.sizeBytes ?? 0;
    String? errMsg;
    UpdateCancelToken? cancelToken;

    String fmtMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final p = PrismPalette.of(ctx);
          final progress =
              total > 0 ? (received / total).clamp(0.0, 1.0) : null;
          return AlertDialog(
            title: Text('发现新版本 ${info.tagName}'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '当前版本 v${info.currentVersion} → 最新版本 v${info.latestVersion}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    asset != null
                        ? '安装包：${asset.name}${asset.sizeBytes > 0 ? ' (${fmtMb(asset.sizeBytes)} MB)' : ''}\n下载通道：gh-proxy.com 加速代理'
                        : '当前平台暂无预构建安装包，可前往 GitHub Release 页面查看',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  if (info.releaseNotes.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 160),
                      child: SingleChildScrollView(
                        child: Text(
                          info.releaseNotes,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.45,
                            color: p.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (downloading) ...[
                    const SizedBox(height: 14),
                    LinearProgressIndicator(value: progress),
                    const SizedBox(height: 6),
                    Text(
                      total > 0
                          ? '正在通过 gh-proxy.com 下载：${fmtMb(received)} / ${fmtMb(total)} MB (${((progress ?? 0) * 100).toStringAsFixed(0)}%)'
                          : '正在通过 gh-proxy.com 下载：${fmtMb(received)} MB…',
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                  if (errMsg != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errMsg!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFFEF4444),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              PrismButton(
                label: downloading ? '取消下载' : '稍后',
                compact: true,
                onPressed: () {
                  cancelToken?.cancel();
                  Navigator.pop(ctx);
                },
              ),
              if (!downloading)
                PrismButton(
                  label: asset != null ? '立即下载更新' : '打开 Release 页面',
                  primary: true,
                  compact: true,
                  onPressed: () async {
                    if (asset == null) {
                      if (Platform.isWindows) {
                        await Process.start(
                          'cmd',
                          ['/c', 'start', '', info.releasePageUrl],
                          mode: ProcessStartMode.detached,
                        );
                      } else if (Platform.isMacOS) {
                        await Process.start(
                          'open',
                          [info.releasePageUrl],
                          mode: ProcessStartMode.detached,
                        );
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      return;
                    }
                    final token = UpdateCancelToken();
                    cancelToken = token;
                    setDlg(() {
                      downloading = true;
                      received = 0;
                      errMsg = null;
                    });
                    try {
                      final dir = await getTemporaryDirectory();
                      final savePath =
                          '${dir.path}${Platform.pathSeparator}${asset.name}';
                      final file = await service.downloadAsset(
                        asset,
                        savePath,
                        cancelToken: token,
                        onProgress: (r, t) {
                          if (!ctx.mounted) return;
                          setDlg(() {
                            received = r;
                            if (t > 0) total = t;
                          });
                        },
                      );
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);
                      if (Platform.isWindows &&
                          file.path.toLowerCase().endsWith('.msi')) {
                        await Process.start(
                          'msiexec',
                          ['/i', file.path],
                          mode: ProcessStartMode.detached,
                        );
                      } else if (Platform.isWindows) {
                        await Process.start(
                          'explorer',
                          ['/select,${file.path}'],
                          mode: ProcessStartMode.detached,
                        );
                      } else if (Platform.isMacOS) {
                        await Process.start(
                          'open',
                          [file.path],
                          mode: ProcessStartMode.detached,
                        );
                      }
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('安装包已就绪：${asset.name}')),
                        );
                      }
                    } catch (e) {
                      if (token.isCancelled || !ctx.mounted) return;
                      setDlg(() {
                        downloading = false;
                        errMsg = '下载失败：$e';
                      });
                    }
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: '关于 PrismAura',
      subtitle: 'Pure Lossless Music · ${_version.isEmpty ? '—' : _version}',
      trailing: PrismButton(
        icon: Icons.system_update_alt_rounded,
        label: _checking ? '检查中…' : '检查更新',
        compact: true,
        onPressed: _checking ? null : _checkUpdate,
      ),
    );
  }
}
