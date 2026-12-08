import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_player/prismaura_player.dart';

import '../state/app_providers.dart';
import '../widgets/prism_ui.dart';

class MvPlayerPage extends ConsumerStatefulWidget {
  const MvPlayerPage({super.key, required this.track});

  final MusicItem track;

  @override
  ConsumerState<MvPlayerPage> createState() => _MvPlayerPageState();
}

class _MvPlayerPageState extends ConsumerState<MvPlayerPage> {
  late final PrismauraPlayerEngine _engine;
  MvSource? _mv;
  String? _selectedQuality;
  bool _loading = true;
  String? _error;
  bool _wasAudioPlaying = false;
  bool _disposed = false;
  bool _cleanedUp = false;

  @override
  void initState() {
    super.initState();
    _engine = ref.read(playerEngineProvider);
    _wasAudioPlaying = _engine.isPlaying;
    if (_wasAudioPlaying) unawaited(_engine.pause());
    _loadMv();
  }

  void _cleanupMv() {
    if (_cleanedUp) return;
    _cleanedUp = true;
    unawaited(_engine.stopMv().then((_) {
      if (_wasAudioPlaying) unawaited(_engine.play());
    }));
  }

  @override
  void dispose() {
    _disposed = true;
    _cleanupMv();
    super.dispose();
  }

  Future<void> _loadMv({String? quality}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final plugin = ref.read(pluginsProvider).byId(widget.track.pluginId);
      if (plugin == null) throw StateError('未找到对应音源插件');
      final mv = await ref.read(pluginManagerProvider).getMvSource(
            plugin,
            widget.track,
            quality: quality ?? '1080p',
          );
      if (_disposed || !mounted) return;
      if (mv == null) throw StateError('未解析到 MV 视频地址');
      await _engine.playMvSource(mv);
      if (_disposed || !mounted) {
        unawaited(_engine.stopMv());
        return;
      }
      setState(() {
        _mv = mv;
        _selectedQuality = mv.quality ?? quality;
        _loading = false;
      });
    } catch (e) {
      if (_disposed || !mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final qualities = _mv?.availableVideoQualities ?? const <String>[];
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _disposed = true;
          _cleanupMv();
        }
      },
      child: ColoredBox(
        color: const Color(0xFF000000),
        child: SafeArea(
          child: Column(
            children: [
              SizedBox(
                height: 44,
                child: Row(
                  children: [
                    PrismIconButton(
                      icon: CupertinoIcons.back,
                      color: const Color(0xFFFFFFFF),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Text(
                        '${widget.track.title} · MV',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFFFFFFF),
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (qualities.length > 1)
                      PrismMenuButton<String>(
                        menuWidth: 140,
                        onSelected: (q) => _loadMv(quality: q),
                        entriesBuilder: () => [
                          for (final q in qualities)
                            PrismMenuEntry.item(
                              value: q,
                              label: q,
                              selected: q == _selectedQuality,
                            ),
                        ],
                        child: const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            '清晰度',
                            style: TextStyle(color: Color(0xFFFFFFFF), fontSize: 13),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: Center(
                  child: _loading
                      ? const CupertinoActivityIndicator(color: Color(0xFFFFFFFF))
                      : _error != null
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(prismErrorText(_error),
                                    style: const TextStyle(color: Color(0xB3FFFFFF))),
                                const SizedBox(height: 16),
                                PrismButton(
                                  label: '重试',
                                  primary: true,
                                  onPressed: () => _loadMv(quality: _selectedQuality),
                                ),
                              ],
                            )
                          : MaterialVideoControlsTheme(
                              normal: const MaterialVideoControlsThemeData(
                                bottomButtonBar: [
                                  MaterialPositionIndicator(),
                                  Spacer(),
                                  MaterialFullscreenButton(
                                    icon: Icon(
                                      CupertinoIcons
                                          .arrow_up_left_arrow_down_right,
                                      color: Color(0xFFFFFFFF),
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                              fullscreen: const MaterialVideoControlsThemeData(
                                bottomButtonBar: [
                                  MaterialPositionIndicator(),
                                  Spacer(),
                                  MaterialFullscreenButton(
                                    icon: Icon(
                                      CupertinoIcons
                                          .arrow_down_right_arrow_up_left,
                                      color: Color(0xFFFFFFFF),
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                              child: Video(controller: _engine.mvVideoController),
                            ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
