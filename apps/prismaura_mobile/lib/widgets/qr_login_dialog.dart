import 'dart:async';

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
  String _selectedMethod = '';
  ScanSession? _session;
  QrLoginAction? _action;
  DateTime? _deadline;
  String _statusText = '正在获取登录二维码…';
  bool _loading = true;
  bool _actionBusy = false;
  bool _pollInFlight = false;
  bool _terminal = false;
  bool _disposed = false;
  int _loopGeneration = 0;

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
    // When returning from NetEase / QQ / Bilibili / WeChat, poll immediately
    // instead of waiting for the next 2s timer tick.
    if (state == AppLifecycleState.resumed &&
        !_disposed &&
        !_loading &&
        !_terminal &&
        _session != null) {
      unawaited(_pollOnce(_loopGeneration));
    }
  }

  Future<void> _resolveAction(ScanSession session, int gen) async {
    final payload = await extractQrPayload(session);
    if (_disposed || gen != _loopGeneration) return;
    final resolved = resolveQrLoginAction(
      platform: widget.plugin.platform,
      method: _selectedMethod,
      qrPayload: payload,
    );
    setState(() {
      _action = resolved;
      if (_statusText == (session.hint ?? '请使用对应 App 扫描二维码登录') ||
          _statusText == '正在获取登录二维码…') {
        _statusText = resolved.hint;
      }
    });
  }

  Future<void> _startSession() async {
    final gen = ++_loopGeneration;
    setState(() {
      _loading = true;
      _terminal = false;
      _statusText = '正在获取登录二维码…';
      _session = null;
      _action = null;
      _deadline = null;
    });
    try {
      final manager = ref.read(pluginManagerProvider);
      final session = await manager.getLoginSession(
        widget.plugin,
        method: _selectedMethod,
      );
      if (_disposed || gen != _loopGeneration) return;
      final deadline = session.expiresInSec != null
          ? DateTime.now().add(Duration(seconds: session.expiresInSec!))
          : null;
      setState(() {
        _session = session;
        _deadline = deadline;
        _loading = false;
        _statusText = session.hint ?? '请使用对应 App 扫描二维码登录';
      });
      unawaited(_resolveAction(session, gen));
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
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_disposed || gen != _loopGeneration || _terminal) return;
      await _pollOnce(gen);
    }
  }

  Future<void> _pollOnce(int gen) async {
    if (_pollInFlight || _disposed || gen != _loopGeneration || _terminal) return;
    final current = _session;
    if (current == null) return;
    if (_deadline != null && DateTime.now().isAfter(_deadline!)) {
      _terminal = true;
      if (mounted) {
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
          ref.read(pluginsProvider.notifier).refreshAccountInfo(widget.plugin.id);
        }
        if (mounted) Navigator.of(context).pop(true);
        return;
      }

      if (status.state == ScanPollState.expired ||
          status.state == ScanPollState.failed) {
        _terminal = true;
        setState(() => _statusText = status.message ?? '扫码失败或已过期，请刷新重试');
        return;
      }

      if (status.session != null ||
          status.qrText != null ||
          status.qrImageBase64 != null) {
        final next = ScanSession(
          session: status.session ?? current.session,
          qrText: status.qrText ?? current.qrText,
          qrImageBase64: status.qrImageBase64 ?? current.qrImageBase64,
          expiresInSec: status.expiresInSec ?? current.expiresInSec,
          hint: current.hint,
        );
        final qrChanged = next.qrText != current.qrText ||
            next.qrImageBase64 != current.qrImageBase64;
        setState(() {
          _session = next;
          if (status.expiresInSec != null) {
            _deadline = DateTime.now().add(Duration(seconds: status.expiresInSec!));
          }
        });
        if (qrChanged) {
          unawaited(_resolveAction(next, gen));
        }
      }
      if (status.message != null && status.message!.trim().isNotEmpty) {
        setState(() => _statusText = status.message!);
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
      final result = await executeQrLoginAction(action, session);
      if (!mounted || _disposed) return;
      setState(() => _statusText = result.message);
    } finally {
      if (mounted && !_disposed) setState(() => _actionBusy = false);
    }
  }

  Future<void> _saveOnly() async {
    final session = _session;
    if (session == null || _actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final ok = await saveQrToGallery(session);
      if (!mounted || _disposed) return;
      setState(() {
        _statusText = ok ? '高清二维码已保存到相册' : '保存相册失败，请检查相册权限';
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
      QrLoginActionKind.directLaunch => CupertinoIcons.arrow_up_right_square,
      QrLoginActionKind.saveAndOpenScanner => CupertinoIcons.qrcode_viewfinder,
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
                        label: _actionBusy ? '正在处理…' : action.buttonLabel,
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
                          label: '保存原图',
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
    final bytes = decodeBase64Image(s.qrImageBase64);
    if (bytes != null) {
      return Image.memory(bytes, width: 186, height: 186, fit: BoxFit.contain);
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
