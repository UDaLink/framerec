# FrameRec

**一个把光标当作数据、而不是像素的 macOS 屏幕录制器。**

FrameRec 用原生管线录屏——ScreenCaptureKit 采集，VideoToolbox 编码——并且保留
普通录制器通常会丢掉的东西：指针轨迹、独立的麦克风音轨。摄像头是一个真实的置顶
窗口，由 ScreenCaptureKit 就地采进画面：你在屏幕上怎么摆，文件里就是什么样，没有
录制后的二次合成。你按下停止，干净的 MP4 立刻落盘；几秒后，一条 GPU 渲染的带光标
版本随之出现。

没有 Electron，没有时间线编辑器，没有账号。

<p align="center">
  <img src="docs/images/onboarding.png" width="380" alt="FrameRec 权限引导" />
  <img src="docs/images/settings.png" width="380" alt="FrameRec 设置窗口" />
</p>

---

## 为什么再造一个录屏工具

大多数录制器会做同样的三个妥协，FrameRec 不做。

| 常见做法 | FrameRec 的做法 |
| --- | --- |
| 把光标烧进像素 | 录成 JSONL 轨迹，事后用 Metal 合成——不用重录就能重渲染 |
| 系统声与麦克风混成一条 | 两条独立 AAC 音轨，各自独立电平 |
| 文件先放内存、结束才写盘 | 分片 MP4，1 秒一片，manifest 记录字节偏移——崩溃只丢 1 秒 |
| 用 Electron 壳做界面 | 状态栏与 HUD 用 AppKit，SwiftUI 只负责冷路径 |
| 5 秒倒计时挡住你要录的内容 | 3-2-1 覆盖层，被排除在录制之外 |

### 关于「100 倍」

项目立项时的要求是「性能与交互体验比成熟方案好 100 倍」。这个数字无法跨机器、
跨「好」的定义去验证，所以本项目改为守住一组可测量、进 CI 的预算：

| 预算项 | 目标 | 检查方式 |
| --- | --- | --- |
| 冷启动到状态栏可点 | < 250 ms | `Benchmarks` |
| 空闲常驻内存 | < 45 MB | `Benchmarks` |
| 1080p60 录制期间内存增量 | < 150 MB | `Benchmarks` |
| 1080p60 录制 CPU | < 单核 8% | `Benchmarks` |
| 首帧延迟 | < 150 ms | `Benchmarks` |
| 点击响应 | < 50 ms | 手动 + Instruments |
| 导出速度 | ≥ 6× 实时 | `Benchmarks` |
| 30 分钟丢帧 | 0 | manifest `stats.droppedFrames` |
| 8 小时音画漂移 | < 5% | manifest 分片时间戳 |

诚实的结论：比 Electron 方案内存低一个数量级；热路径比保留解码帧队列的原生方案
再低一档。上面的数字都能用 `make bench` 复现，某个版本达不到就是 bug。

## v1 功能

- **采集**：全屏 / 单窗口 / 拖拽选区；30 / 60 / 120 fps
- **视频**：默认 H.264 High，可选 HEVC（约省 35%）；三档码率
- **音频**：系统声与麦克风分轨；麦克风语音处理（降噪 / 自动增益 / 回声消除）可关闭
- **光标**：离屏记录为带时间戳的轨迹，事后 Metal 合成；可选点击涟漪
- **摄像头**：真实的置顶摄像头窗口被就地采集——全屏、右下角圆形或可缩放的矩形；
  录制中随时开关，布局、尺寸、比例实时可改。默认镜像、2pt 白描边、轻阴影；普通
  录制默认不开摄像头
- **HUD**：时长、体积、码率、丢帧——默认关闭、不进入录制画面，可在 设置 → 通用 打开
- **完全不用快捷键**：开始、暂停、停止都在菜单栏里，没有菜单快捷键，也没有全局
  热键，FrameRec 不会抢走别的应用的组合键
- **崩溃安全**：分片 MP4 + manifest；中断的录制会在下次启动时恢复并改名
- **导出**：MP4 与 GIF（12fps / 720px），历史窗口带缩略图
- **历史**：每次录制是一个文件夹，含视频、光标轨迹与 manifest

## 安装

### 下载

从 [Releases](https://github.com/udalink/framerec/releases) 取最新的
`FrameRec-x.y.z.dmg`。未配置 Developer ID 时构建为 ad-hoc 签名，首次启动会被
macOS 拦下：

```sh
xattr -dr com.apple.quarantine /Applications/FrameRec.app
```

然后在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 FrameRec，并**退出后重新打开**
FrameRec。macOS 只对新启动的进程应用这项权限。

### 从源码构建

```sh
git clone https://github.com/udalink/framerec.git
cd framerec
brew install xcodegen
make bootstrap   # 由 project.yml 生成 FrameRec.xcodeproj
make run
```

需要 macOS 14 (Sonoma) 及以上、Xcode 16 及以上。

## 使用

FrameRec 常驻菜单栏，点击录制图标开始。

- **Record → Display / Window** 从实时列表里选目标
- **录制摄像头 → 全屏 / 右下角圆形 / 矩形小窗** 先把真实摄像头窗口摆好，再开始
  录制显示器。摄像头窗口作为屏幕的一部分被采集，没有第二次编码，也不会漂移
- **摄像头布局** 可实时改形状、尺寸（12 / 18 / 25% 预设或自定义百分比）和矩形
  比例（16:9、4:3、1:1、9:16、3:4、自由），录制中也能改；圆形始终是正圆，圆形和
  矩形都能拖动、缩放
- 录制菜单里的 **打开摄像头 / 关闭摄像头** 随时开关叠加层，不打断录制。摄像头旁
  会浮出一条小控制条（停止、暂停、关闭、计时），它不进入录制画面。窗口录制不支持
  摄像头叠加
- **Record Region…** 压暗屏幕，拖拽选择；`Esc` 取消。选区录制中打开摄像头时，它
  会待在选区内部右下角
- 打开悬浮 HUD（设置 → 通用）后，录制中屏幕底部会显示实时数据，可暂停、停止；菜单里始终可以操作
- 停止后 `<名称>.mp4` 一秒内定稿；若存在光标轨迹，后台 Metal 会写出
  `<名称> (cursor).mp4`。后台合成会让位给新的录制，不会和新 take 抢编码

文件位于 `~/Movies/FrameRec/<时间戳>-<来源>/`：

```
2026-12-12-1042-display/
├── recording.json          # manifest：配置、统计、分片偏移
├── 2026-12-12-1042-display.mp4        # 可直接分享
├── 2026-12-12-1042-display.cursortrack.jsonl
└── raw/                    # 无光标的原始文件，默认保留
```

## 架构

四个 Swift 包，依赖单向，录制内核可被编辑器、CLI 或其它平台复用：

```
FrameRecUI ──────────────┐
                         ├──> FrameRecPlatformMac ──> FrameRecCore
FrameRecEngine ──────────┘              │
        └───────────────────────────────┘
```

- **FrameRecCore** — 模型、设置、录制状态机，以及所有协议接缝。不依赖任何平台框架；
  一旦 AppKit / AVFoundation / ScreenCaptureKit 出现在这里，`make lint` 直接失败。
- **FrameRecEngine** — 编排：会话目录、帧泵、暂停感知的时间戳折叠、码率统计、
  manifest 刷写、崩溃恢复扫描。
- **FrameRecPlatformMac** — macOS 实现：ScreenCaptureKit 采集、带语音处理的
  AVAudioEngine 麦克风、AVAssetWriter 落盘、Metal 光标合成、实时摄像头窗口
  （`FrameRecCamera` target）、GIF 导出、权限。
- **FrameRecUI** — 设计系统，以及 SwiftUI 的设置、历史与引导。

线程模型与恢复算法的细节见 [docs/architecture.md](docs/architecture.md)，决策记录见
[docs/adr](docs/adr)。

### 增加一个平台

实现 `FrameRecCore/Contracts` 里的九个协议——`CaptureBackend`、`AudioFrameSource`、
`MediaSink`、`Compositor`、`CursorTrackRecorder`、`PermissionService`、
`DeviceCatalog`、`MonotonicClock`——再装进一个 `RecordingDependencies`。引擎、
文件格式、恢复逻辑都不用动。实时摄像头是平台视图而不是采集协议：Windows 后端
只需要提供自己的置顶摄像头窗口，再让对应的屏幕采集 API 把它采进去。

## 开发

```sh
make test     # 51 个包测试 + App 冒烟测试
make lint     # 分层守卫
make bench    # 性能预算
make dmg      # dist/FrameRec-x.y.z.dmg
```

`project.yml` 是 Xcode 工程的唯一真相；`FrameRec.xcodeproj` 由它生成且不入库。
新增文件后跑一次 `make bootstrap` 即可。

## 路线图

- [x] macOS v1——采集、双音轨、光标合成、摄像头、历史
- [ ] Windows 后端（`FrameRecPlatformWin`），沿用同一套协议
- [ ] 基于引擎的时间线裁剪与标注
- [ ] Sparkle 自动更新（等 Developer ID 就位）

## 许可

Apache-2.0，见 [LICENSE](LICENSE)。
