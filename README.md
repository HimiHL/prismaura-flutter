# PrismAura Desktop

基于 [shellvon/prismaura-tv](https://github.com/shellvon/prismaura-tv)（MIT License）打造的 **Windows / macOS** 桌面端开源音乐播放器，采用 **Dart 3 Pub Workspace（Monorepo）+ Package 优先**架构，核心能力完全抽离，方便后续直接扩展手机端（`apps/prismaura_mobile`）实现核心代码两端同步。

## 架构概览

```text
e:\music\
├── pubspec.yaml                  # Dart 3 Pub Workspace 根配置
├── packages/
│   ├── prismaura_core/           # 纯 Dart 核心包（零 Flutter 依赖）
│   │   ├── models/               # 曲目/实体/插件元数据/队列快照/备份模型
│   │   ├── plugin/               # MusicFree 1.0 & Prism v1 协议、Dio+Cookie 桥接、maxAge 缓存、SemVer 保护
│   │   ├── crypto/               # QMC2 Map/RC4 解密、CENC ClearKey 归一化、支持 Range 的本地 HTTP 流式代理
│   │   ├── lyrics/               # LRC / 增强 LRC / YRC / QRC 明文 / TTML 解析与 150ms 双语合并
│   │   └── playback/             # 队列状态机与私人雷达 15 首滑动窗口
│   ├── prismaura_js_engine/      # QuickJS(Win/Linux/Android) + JSC(macOS/iOS) 插件运行时 + plugin-runtime.js
│   ├── prismaura_storage/        # SQLite 本地存储（插件/订阅/曲库/歌单/历史/续播快照/备份恢复）
│   └── prismaura_player/         # media_kit 音频 + MV 音视频合流 + QMC2/CENC 播放引擎
└── apps/
    └── prismaura_desktop/        # Windows / macOS 桌面端 UI（4 套极光主题、逐字流光歌词、MV 播放）
```

## 本地运行与构建

```bash
# 1. 安装 Workspace 依赖
cd apps/prismaura_desktop
flutter pub get

# 2. 运行核心包测试
cd ../../packages/prismaura_core && dart test
cd ../prismaura_storage && flutter test

# 3. 运行桌面端
cd ../../apps/prismaura_desktop
flutter run -d windows   # 或 -d macos

# 4. 打包 Windows 发布版
flutter build windows --release
```

## 注意事项

- 本应用不内置任何音源，请在「音源与设置」中导入你信任的 MusicFree / PrismAura `.js` 插件或订阅地址。
- 本项目遵循 MIT 协议并保留了上游与第三方组件声明（见 `THIRD_PARTY_NOTICES.txt` 与 `QMC2_NOTICES.txt`）。
