# PrismAura Flutter

一个基于 Flutter 打造的跨平台开源插件化音乐播放器，支持 **Android / iOS / Windows / macOS**。

本项目深受开源项目 **[shellvon/prismaura-tv](https://github.com/shellvon/prismaura-tv)**（MIT License）启发并参考其插件协议、播放与解密架构实现，在此向原作者 [@shellvon](https://github.com/shellvon) 及社区贡献者致以诚挚感谢！

---

## 核心特性

- **全平台 Monorepo 架构**：基于 Dart 3 Pub Workspace，`packages/` 核心包完全与 UI 解耦，桌面端（`apps/prismaura_desktop`）与移动端（`apps/prismaura_mobile`）共享同一套插件运行时、播放引擎、流式解密代理与本地存储逻辑。
- **插件化音源生态**：兼容 MusicFree 1.0 与 Prism v1 插件协议，支持 `.js` 插件导入与订阅源管理，内置 QuickJS（Windows / Android）与 JavaScriptCore（macOS / iOS）运行时。
- **流畅播放与预加载**：基于 `media_kit` 音频与 MV 播放引擎，支持 QMC2（Map / RC4）与 CENC ClearKey 本地 HTTP Range 流式解密代理；前后曲目智能预解析与 512 KiB 音频头内存预取，实现切歌秒开。
- **精致 Apple 风格 UI**：
  - 移动端：纯 Cupertino 风格界面、磨砂玻璃悬浮底栏与胶囊 Tab、可左右滑动切歌的迷你播放器（含实时音质微标）、系统媒体控制中心与锁屏联动、支持“播完当前歌曲”的定时关闭。
  - 桌面端：极光主题、系统托盘集成、逐字流光歌词与 MV 播放。
- **完整歌词与本地曲库**：支持 LRC / 增强 LRC / YRC / QRC 明文 / TTML 解析及双语合并；SQLite 本地持久化收藏、歌单、历史、续播快照与数据备份恢复。

---

## 项目结构

```text
prismaura-flutter/
├── pubspec.yaml                  # Dart 3 Pub Workspace 根配置
├── packages/
│   ├── prismaura_core/           # 纯 Dart 核心包（零 Flutter 依赖）
│   │   ├── models/               # 曲目 / 实体 / 插件元数据 / 队列快照 / 备份模型
│   │   ├── plugin/               # MusicFree 1.0 & Prism v1 协议、Dio + Cookie 桥接、缓存与 SemVer 保护
│   │   ├── crypto/               # QMC2 解密、CENC ClearKey、Range 本地 HTTP 流式代理与音频头缓存
│   │   ├── lyrics/               # LRC / YRC / QRC / TTML 歌词解析与双语合并
│   │   └── playback/             # 队列状态机与私人雷达滑动窗口
│   ├── prismaura_js_engine/      # QuickJS + JSC 插件运行时与 plugin-runtime.js
│   ├── prismaura_storage/        # SQLite 本地存储（插件 / 订阅 / 曲库 / 歌单 / 历史 / 备份）
│   └── prismaura_player/         # media_kit 音频 + MV 播放引擎
└── apps/
    ├── prismaura_mobile/         # Android / iOS 移动端应用
    └── prismaura_desktop/        # Windows / macOS 桌面端应用
```

---

## 本地运行与构建

> 环境要求：Flutter SDK（Dart >= 3.10.0）

### 1. 安装依赖

```bash
# 在任意子应用目录执行即可安装 Workspace 全部依赖
cd apps/prismaura_mobile
flutter pub get
```

### 2. 运行测试

```bash
# 核心包测试
cd packages/prismaura_core && dart test
cd ../prismaura_storage && flutter test

# 移动端与桌面端测试
cd ../../apps/prismaura_mobile && flutter test
cd ../prismaura_desktop && flutter test
```

### 3. 运行与打包

```bash
# 移动端
cd apps/prismaura_mobile
flutter run                     # 运行到已连接的 Android / iOS 设备
flutter build apk --release --target-platform android-arm,android-arm64  # 构建 Android Release APK（真机 ARM）

# 桌面端
cd apps/prismaura_desktop
flutter run -d windows          # 或 -d macos
flutter build windows --release # 构建 Windows Release
```

---

## 致谢（Acknowledgements）

- 特别感谢 **[shellvon/prismaura-tv](https://github.com/shellvon/prismaura-tv)**（MIT License）——本项目在插件协议设计、播放链路、歌词解析与 QMC2/CENC 方案上高度参考并借鉴了该项目的优秀架构与实现。
- 感谢 **[qmc2-rust / qmc-dec](https://github.com/bczhc/qmc-dec)**（Jixun Wu）提供的 QMC2 解密算法参考（详见 `QMC2_NOTICES.txt`）。
- 感谢 **[media_kit](https://github.com/media-kit/media-kit)**、**[Riverpod](https://github.com/rrousselGit/riverpod)** 等优秀开源项目与社区。

---

## 免责声明与协议

- 本项目为纯开源播放器客户端，**不内置任何音乐音源或受版权保护的媒体内容**。请仅导入并合法使用您信任的插件或自有音源。
- 本项目遵循 **MIT License** 开源，并保留上游及第三方组件版权声明（见 `THIRD_PARTY_NOTICES.txt` 与 `QMC2_NOTICES.txt`）。
