import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/mobile_qr_launcher.dart';
import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

class QrLoginDialog extends ConsumerStatefulWidget {
  const QrLoginDialog({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  ConsumerState<QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends ConsumerState<QrLoginDialog>
    with WidgetsBindingObserver {
  static const Duration _pollInterval = Duration(seconds: 3);

  String _selectedMethod = '';
  ScanSession? _session;
  Uint8List? _cachedQrImageBytes;
  String? _cachedQrImageBase64;
  QrLoginAction? _action;
  DateTime? _deadline;
  String _statusText = '正在获取登录二维码…';
  bool _loading = true;
  bool _actionBusy = false;
  bool _pollInFlight = false;
  bool _inBackground = false;
  bool _terminal = false;
  bool _disposed = false;
  int _loopGeneration = 0;

  String? get _selectedMethodName {
    for (final m in widget.plugin.meta.loginMethods) {
      if (m.key == _selectedMethod) return m.name;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final methods = widget.plugin.meta.loginMethods;
    _selectedMethod = methods.isNotEmpty ? methods.first.key : '';
    _startSession();
  }

  @override
  void dispose() {
    _disposed = true;
    _loopGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _inBackground = true;
      return;
    }
    if (state == AppLifecycleState.resumed) {
      _inBackground = false;
      if (!_disposed && !_loading && !_terminal && _session != null) {
        // Returning from WeChat / QQ / NetEase: poll once immediately so login completes fast.
        unawaited(_pollOnce(_loopGeneration));
      }
    }
  }

  void _syncCachedQrBytes(String? rawBase64) {
    if (rawBase64 == _cachedQrImageBase64) return;
    _cachedQrImageBase64 = rawBase64;
    _cachedQrImageBytes = decodeBase64Image(rawBase64);
  }

  Future<void> _startSession() async {
    final gen = ++_loopGeneration;
    setState(() {
      _loading = true;
      _terminal = false;
      _statusText = '正在获取登录二维码…';
      _session = null;
      _cachedQrImageBase64 = null;
      _cachedQrImageBytes = null;
      _action = null;
      _deadline = null;
    });
    try {
      // Clear stale/expired cookies before generating a fresh QR session when
      // not currently authenticated so old qrsig/pt_login_sig cookies never
      // cause the very first QR code to report expired on scan.
      final account = ref.read(pluginsProvider).accounts[widget.plugin.id];
      if (account?.status != AccountStatus.authenticated) {
        ref.read(pluginsProvider.notifier).clearPluginCookies(widget.plugin.id);
      }
      final manager = ref.read(pluginManagerProvider);
      final session = await manager.getLoginSession(
        widget.plugin,
        method: _selectedMethod,
      );
      if (_disposed || gen != _loopGeneration) return;
      final deadline = session.expiresInSec != null
          ? DateTime.now().add(Duration(seconds: session.expiresInSec!))
          : null;
      final action = resolveQrLoginAction(
        platform: widget.plugin.platform,
        method: _selectedMethod,
        methodName: _selectedMethodName,
        qrText: session.qrText,
      );
      _syncCachedQrBytes(session.qrImageBase64);
      setState(() {
        _session = session;
        _action = action;
        _deadline = deadline;
        _loading = false;
        _statusText = action.hint;
      });
      unawaited(_pollLoop(gen));
    } catch (e) {
      if (_disposed || gen != _loopGeneration) return;
      setState(() {
        _loading = false;
        _terminal = true;
        _statusText = '获取二维码失败：$e';
      });
    }
  }

  Future<void> _pollLoop(int gen) async {
    while (!_disposed && gen == _loopGeneration && !_terminal) {
      await Future<void>.delayed(_pollInterval);
      if (_disposed || gen != _loopGeneration || _terminal) return;
      if (_inBackground) continue;
      await _pollOnce(gen);
    }
  }

  Future<void> _pollOnce(int gen) async {
    if (_pollInFlight || _disposed || gen != _loopGeneration || _terminal) return;
    final current = _session;
    if (current == null) return;
    if (_deadline != null && DateTime.now().isAfter(_deadline!)) {
      _terminal = true;
      if (mounted && _statusText != '二维码已过期，请点击刷新重试') {
        setState(() => _statusText = '二维码已过期，请点击刷新重试');
      }
      return;
    }

    _pollInFlight = true;
    try {
      final manager = ref.read(pluginManagerProvider);
      final status = await manager.pollLoginStatus(
        widget.plugin,
        current.session,
      );
      if (_disposed || gen != _loopGeneration) return;

      if (status.state == ScanPollState.confirmed) {
        _terminal = true;
        if (status.variables != null && status.variables!.isNotEmpty) {
          ref
              .read(pluginsProvider.notifier)
              .updateUserVariables(widget.plugin.id, status.variables!);
        } else {
          ref.read(pluginManagerProvider).invalidatePluginCaches(widget.plugin.id);
        }
        await ref
            .read(pluginsProvider.notifier)
            .refreshAccountInfo(widget.plugin.id);
        if (mounted) Navigator.of(context).pop(true);
        return;
      }

      if (status.state == ScanPollState.expired ||
          status.state == ScanPollState.failed) {
        _terminal = true;
        final msg = status.message ?? '扫码失败或已过期，请刷新重试';
        if (_statusText != msg) setState(() => _statusText = msg);
        return;
      }

      final nextSessionId = status.session ?? current.session;
      final nextQrText = status.qrText ?? current.qrText;
      final nextQrImage = status.qrImageBase64 ?? current.qrImageBase64;
      final sessionChanged = nextSessionId != current.session ||
          nextQrText != current.qrText ||
          nextQrImage != current.qrImageBase64;
      final nextMsg =
          (status.message != null && status.message!.trim().isNotEmpty)
              ? status.message!.trim()
              : null;
      final messageChanged = nextMsg != null && nextMsg != _statusText;

      if (sessionChanged || messageChanged) {
        setState(() {
          if (sessionChanged) {
            final next = ScanSession(
              session: nextSessionId,
              qrText: nextQrText,
              qrImageBase64: nextQrImage,
              expiresInSec: status.expiresInSec ?? current.expiresInSec,
              hint: current.hint,
            );
            _session = next;
            _syncCachedQrBytes(next.qrImageBase64);
            _action = resolveQrLoginAction(
              platform: widget.plugin.platform,
              method: _selectedMethod,
              methodName: _selectedMethodName,
              qrText: next.qrText,
            );
            if (status.expiresInSec != null) {
              _deadline =
                  DateTime.now().add(Duration(seconds: status.expiresInSec!));
            }
          }
          if (messageChanged) {
            _statusText = nextMsg;
          }
        });
      }
    } catch (e) {
      if (_disposed || gen != _loopGeneration) return;
      _terminal = true;
      setState(() => _statusText = '轮询异常：$e');
    } finally {
      _pollInFlight = false;
    }
  }

  Future<void> _runPrimaryAction() async {
    final session = _session;
    final action = _action;
    if (session == null || action == null || _actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final result = await executeQrLoginAction(
        action: action,
        session: session,
        platform: widget.plugin.platform,
        methodLabel: _selectedMethodName,
      );
      if (!mounted || _disposed) return;
      setState(() => _statusText = result.message);
    } finally {
      if (mounted && !_disposed) setState(() => _actionBusy = false);
    }
  }

  Future<void> _saveOnly() async {
    final session = _session;
    final action = _action;
    if (session == null || _actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final ok = await saveQrCardToGallery(
        session: session,
        platform: widget.plugin.platform,
        footerHint: action?.cardFooterHint ?? '扫一扫从相册选取此卡片登录',
        methodLabel: _selectedMethodName,
      );
      if (!mounted || _disposed) return;
      setState(() {
        _statusText = ok ? '二维码卡片已保存到相册' : '保存相册失败，请检查相册权限';
      });
    } catch (_) {
      if (!mounted || _disposed) return;
      setState(() => _statusText = '保存相册失败，请检查相册权限');
    } finally {
      if (mounted && !_disposed) setState(() => _actionBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final methods = widget.plugin.meta.loginMethods;
    final action = _action;
    final primaryIcon = switch (action?.kind) {
      QrLoginActionKind.saveAndOpenScanner => CupertinoIcons.qrcode_viewfinder,
      QrLoginActionKind.saveAndOpenApp => CupertinoIcons.arrow_up_right_square,
      QrLoginActionKind.saveOnly || null => CupertinoIcons.arrow_down_to_line,
    };

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: p.dialogBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: p.border),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${widget.plugin.platform} 账号登录',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (methods.length > 1) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final m in methods)
                          PrismTagPill(
                            label: m.name,
                            selected: _selectedMethod == m.key,
                            onTap: () {
                              setState(() => _selectedMethod = m.key);
                              _startSession();
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  Container(
                    width: 204,
                    height: 204,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFFFF),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: _loading
                        ? CupertinoActivityIndicator(color: p.accent)
                        : _buildQrWidget(),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _statusText,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: p.textSecondary,
                    ),
                  ),
                  if (!_loading && _session != null && action != null) ...[
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: PrismButton(
                        icon: _actionBusy ? null : primaryIcon,
                        label: _actionBusy ? '正在生成卡片…' : action.buttonLabel,
                        primary: true,
                        onPressed: _actionBusy ? null : _runPrimaryAction,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (!_loading &&
                          _session != null &&
                          action?.kind != QrLoginActionKind.saveOnly) ...[
                        PrismButton(
                          label: '仅存卡片',
                          compact: true,
                          onPressed: _actionBusy ? null : _saveOnly,
                        ),
                        const SizedBox(width: 8),
                      ],
                      PrismButton(
                        label: '刷新',
                        compact: true,
                        onPressed: _startSession,
                      ),
                      const SizedBox(width: 8),
                      PrismButton(
                        label: '关闭',
                        compact: true,
                        onPressed: () => Navigator.of(context).pop(false),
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
  }

  Widget _buildQrWidget() {
    final s = _session;
    if (s == null) {
      return const Icon(CupertinoIcons.qrcode, size: 72, color: Color(0xFF8E8E93));
    }
    if (s.qrText != null && s.qrText!.isNotEmpty) {
      return QrImageView(data: s.qrText!, size: 186);
    }
    final bytes = _cachedQrImageBytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        width: 186,
        height: 186,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    }
    return const Text(
      '无可用二维码数据',
      style: TextStyle(color: Color(0x8A000000)),
    );
  }
}

Future<bool?> showQrLogin(BuildContext context, InstalledPlugin plugin) {
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: const Color(0x66000000),
    pageBuilder: (_, __, ___) => QrLoginDialog(plugin: plugin),
  );
}
