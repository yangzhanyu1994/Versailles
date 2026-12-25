# Versailles 交接说明（简体中文）

给接手本仓库的开发者（反重力 / Antigravity）。内容按当前分支源码核对，不含任何真实密钥。

日期：2026-12-25  
仓库：[`yangzhanyu1994/Versailles`](https://github.com/yangzhanyu1994/Versailles)（fork 自 [`graseeel/Versailles`](https://github.com/graseeel/Versailles)）  
基准分支：`dev/zh-cn-models`  
当前开发分支：`cursor/minicpm-o-55-realtime-098f`  
Pull request：[PR #1](https://github.com/yangzhanyu1994/Versailles/pull/1)

---

## 1. 项目与分支状态

Versailles 是只面向 Mac 的语音助手：听指令、读屏幕、再操作桌面。本轮工作把面壁智能 **MiniCPM-o 5.5** 接成可选的前台全双工语音 / 全模态模式。桌面动作仍走本地动作引擎、安全门和确认，不把执行权交给模型。

### 1.1 本轮提交（相对 `dev/zh-cn-models` 的 `52ff2c6`）

按时间从旧到新：

| 提交 | 作用 |
|---|---|
| `73eece1` | 初始接入 MiniCPM-o 5.5 全双工：WebSocket 客户端、前台会话、设置页、桌面工具、单元测试。 |
| `ade7653` | `VersaillesApp` 不能读 `ShellModel` 的 internal `defaults`。改为公开方法 `ShellModel.loadedMiniCPMSettings()`。 |
| `3748bcc` | MiniCPM 测试改用 `NSLock`。`Synchronization.Mutex` 需要 macOS 15，项目要兼容 macOS 14。 |
| `919742c` | MiniCPM 桌面工具调用原先用默认 `Transcript.origin == .openMicrophone`，路由会以 `notAddressed` 搁置。改为 `MiniCPMDesktopTools.addressedTranscript`，`origin: .shortcut`。 |
| `1c00954` | 服务商列表显示「已启用 / 已停用」和「当前使用中」。MiniCPM 开启时，语音分区说明下列语音服务商不负责这次实时对话。 |
| `f7a4fc0` | 「当前使用中」跳过缺密钥或其它阻塞的服务商。编辑页切换「已启用」立即保存。判定逻辑在 `ProviderRowPresentation`。语音行在无问题时不显示测试状态徽章。 |
| `1f93623` | Gemini 模型列表只保留以 `gemini-` 开头、且（在页面声明了方法时）支持 `generateContent` 的项。编辑页可移除服务商，不删钥匙串密钥。「+」菜单可把内置预设加回来。 |
| `5e74dbf` | MiniCPM 会话期间暂停唤醒词麦克风；插话需约 250 ms 连续人声；截图关闭 `capturesAudio`；桌面工具解析后走 `SessionCoordinator.runTurn`。 |
| `02c8493` | 设置页补齐 zh-Hans。关闭设置后 Versailles 在前台、自身无障碍树为空时，`InvokedRouter.externalSnapshot` 不再返回 `nil`，避免规划器约 4 ms 直接拒绝。补「谷歌浏览器 / 谷歌」别名。插话后丢弃被打断轮次的迟到 PCM。 |
| 本次编译修复 | `02c8493` 删掉了 `ProviderList` 里的 `let pt = SpokenMessages.isPortuguese()`，但两处文案仍写 `pt ? … : …`，macOS 编译报 `cannot find 'pt' in scope`。已改为 `appText`，并补上中文。 |

`02c8493` 还改了这些设置相关文件的中文文案：`ActionStyleSettingsView`、`ChatGPTSignIn`、`ClaudeCodeSettings`、`DecisionKeyHelp`、`FailureReportingViews`、`FirstOpenNotes`、`ModelPicker`、`ParakeetCard`、`PersonalWordsEditor`、`ProviderList`、`ReduceNoiseRow`、`SharedKeyEditor`、`ShellView`、`ShortcutEditor`、`ShortcutRecorder`、`VoiceAlwaysReadyRow`、`WakeSettingsView`、`PillThemePicker`、`UpdateViews`，以及运行时字符串 `ProviderGroups`、`PillThemeSettings`、`SecretAccessProblem`、`FailureReportStrings`、`WakeSettingsText`、`ClaudeCodeSubscriptionSupport`。

### 1.2 当前已知编译状态

- Linux 上的 `scripts/check-portable.sh` 与 `scripts/test.sh` 只覆盖可移植目标，**不会编译** `VersaillesMac` / `VersaillesApp`。
- `02c8493` 的 macOS 编译失败点就是上面那两处残留 `pt`。修完后必须在 Mac 上再编一次。
- 本交接写入时：Linux 上 `scripts/check-portable.sh` 通过；`scripts/test.sh` 通过（898 tests / 111 suites）。这不能代替 Mac 编译。

---

## 2. 整体架构与关键模块

`Package.swift`：Swift tools 6.0，平台 `macOS(.v14)`。`VersaillesMac`、`VersaillesApp`、`VersaillesMacTests` 只在 macOS 上加入包。

### 2.1 `Sources/` 职责

| 目标 | 路径 | 职责 | 能否在 Linux 编译 |
|---|---|---|---|
| Core | `Sources/VersaillesCore` | 共享类型、`FastPath` 语法、安全门、事件、日志 | 是 |
| Platform | `Sources/VersaillesPlatform` | 屏幕、输入、应用、音频、浮层、密钥的协议 | 是 |
| Providers | `Sources/VersaillesProviders` | 决策 / 文本 / 语音模型客户端，含 MiniCPM 协议与 WebSocket 客户端 | 是 |
| Runtime | `Sources/VersaillesRuntime` | 会话循环、规划、路由、执行、设置、引导 | 是 |
| Mac | `Sources/VersaillesMac` | 辅助功能、截屏、输入、音频、语音、浮层、窗口、设置界面 | 否 |
| App | `Sources/VersaillesApp` | 入口、菜单栏、`AppComposition` 组装 | 否 |

其它目录：`relay/` 把「报告问题」转成 issue；`bench/`、`spikes/` 不进根包和 CI。`docs/zh-CN/` 是中文任务书与审计材料，不是运行时资源。

硬规则见根目录 `AGENTS.md`：不加第三方依赖；Swift 6 并发检查保持干净；可移植代码不 import Apple 框架；界面与朗读文案用 `appText` / `localizedText`；安全门不能放宽；空闲时不加轮询；日志里不写用户原话、屏幕文字或按键。

### 2.2 MiniCPM-o 5.5 全双工

协议与客户端（可移植）：

- `Sources/VersaillesProviders/Speech/MiniCPMRealtimeProtocol.swift`  
  官方地址 `wss://api.modelbest.cn/v1/realtime`，模型 `MiniCPM-o-5.5`。查询参数 `model`、`mode=omni|audio`。握手头 `Authorization: Bearer …`。  
  上行：`session.init`（`fc_duplex: true`、`system.segments`、`system.tools`、`generate_audio`，omni 另有 `max_slice_nums`）、`input.append`（`audio_base64`，omni 再加恰好一张 JPEG）、`input.tool_result`、`input.standalone_event`、`session.close`。  
  音频：输入 16 kHz float32，输出 24 kHz float32。`ws://` 只允许本机回环。
- `Sources/VersaillesProviders/Speech/MiniCPMRealtimeClient.swift`  
  建连、收发、解码事件。`MiniCPMRealtimeProbe` 做设置页的连接诊断。

会话与设置（可移植）：

- `Sources/VersaillesRuntime/Voice/MiniCPMRealtimeSession.swift`  
  前台会话：采集麦克风（omni 再截屏）、播放模型语音、插话时立刻停本地播放、工具调用交给 `MiniCPMToolExecuting`。`generate_audio == true` 时不再开本地 TTS。
- 设置类型：`Sources/VersaillesRuntime/Voice/MiniCPMRealtimeSettings.swift`。  
  UserDefaults 键：`Versailles.minicpmRealtime.enabled` / `.mode` / `.endpoint` / `.maxSliceNums` / `.generateAudio` / `.diagnostic`。  
  密钥引用名：`provider.minicpm-realtime.apiKey`（只存钥匙串，不进 JSON）。  
  桌面工具：`perform_desktop_request`，现场也曾出现 `run_desktop_action`，二者都当作同一交接。

Mac / App 组装：

- `Sources/VersaillesMac/AppShell/MiniCPMRealtimeSettingsView.swift`：设置 → 语音页，完成引导后显示。
- `Sources/VersaillesMac/AppShell/ShellModel.swift`：加载 / 保存 / 测试 / 清除 MiniCPM 设置与密钥。
- `Sources/VersaillesApp/AppComposition.swift`：`startMiniCPM` / `stopMiniCPM`。快捷键在 MiniCPM 会话中再次按下会结束会话。omni 需要屏幕录制权限。桌面工具把请求编成 `origin: .shortcut` 的 `Transcript`，调用已启动的 `SessionCoordinator.runTurn`，再把日志摘要作为 `input.tool_result` 回传。

采集与播放走现有端口：`SessionAssembly.listening.requests`、`SessionAssembly.speakers`、`SessionAssembly.screen`、`SessionAssembly.overlay`。截屏实现：`Sources/VersaillesMac/Screen/ScreenCaptureKitSource.swift`，`capturesAudio = false`，避免 ScreenCaptureKit 另开设备时钟。

### 2.3 唤醒词麦克风交接

唤醒监听在 `Sources/VersaillesMac/AppShell/WakeController.swift`。普通快捷键路径在 `AppComposition.toggleInvocation` 里调用 `wake?.requestStarted(opensMicrophone:)`，结束后 `requestEnded`。

MiniCPM 启动时同样调用 `wake?.requestStarted(opensMicrophone: true)`，让 MiniCPM 成为唯一采集方；`stopMiniCPM` 再 `requestEnded`。这样唤醒词麦克风不会和 MiniCPM 抢同一路输入，也避免播放声被再次送进模型造成卡顿。

### 2.4 `InvokedRouter` 与桌面截图 / 规划器

- 路由包装：`Sources/VersaillesMac/AppShell/SessionAssembly.swift` 中的 `InvokedRouter`。
- 规划与决策引擎：`Sources/VersaillesRuntime/Routing/TurnRouterEngine.swift`。
- 截屏：`ScreenCaptureKitSource`。观察循环：`Sources/VersaillesRuntime/Observation/ScreenObserver.swift`。
- 动作执行：`Sources/VersaillesRuntime/Loop/SessionCoordinator.swift`，安全门在 `Sources/VersaillesCore/Safety/`。

`InvokedRouter.externalSnapshot` 会去掉 Versailles 自己的控件，避免规划器对着助手界面下手。`02c8493` 之前：若前台应用就是 Versailles，函数返回 `nil`。关掉设置后前台往往是 Versailles、自身树为空，规划器立刻以「没有可读窗口」失败，MiniCPM 侧表现为桌面动作没跑、大约 4 ms 结束。现在改为保留一份清空后的 snapshot（元素、焦点、窗口标题去掉），自身窗口仍不进截图，规划器可以按画面继续。对应测试在 `Tests/VersaillesMacTests/AppShell/AppShellTests.swift` 与 `Tests/VersaillesRuntimeTests/Voice/MiniCPMDesktopTurnTests.swift`。

本地快捷命令别名：`Sources/VersaillesCore/FastPath/FastPathDecision.swift` 与 `SessionAssembly` 的 `RoutingServices` 都把「谷歌浏览器」「谷歌」指到 `Google Chrome`。中文命令测试：`Tests/VersaillesCoreTests/FastPath/ChineseCommandsTests.swift`。

### 2.5 服务商页与设置

- 列表与编辑：`Sources/VersaillesMac/AppShell/ProviderList.swift`
- 共用密钥表单：`Sources/VersaillesMac/AppShell/SharedKeyEditor.swift`
- 设置壳：`Sources/VersaillesMac/AppShell/ShellView.swift`、`ShellModel.swift`
- 行状态判定：`Sources/VersaillesRuntime/Configuration/ProviderRowPresentation.swift`
- Gemini 列表过滤：`Sources/VersaillesRuntime/Configuration/ProviderConnectionTester.swift`

服务商配置写在 `providers.json`，密钥不进该文件。

### 2.6 简体中文本地化

仓库里**没有** `.xcstrings`、`.strings` 或 `.lproj`。文案是源码内三语字符串：

- 可移植层：`Sources/VersaillesCore/Model/LocalizedText.swift` 的 `localizedText(_:_:_:chinese:)`
- 运行时入口：`Sources/VersaillesRuntime/Configuration/AppText.swift` 的 `appText(_:_:chinese:preferredLanguages:)`
- 判定：首选语言为 `zh-Hans` / `zh-CN` / 无脚本的 `zh` 时用中文；`zh-Hant` / `zh-TW` / `zh-HK` / `zh-MO` 不走简体。否则首选语言以 `pt` 开头用葡语，其余用英语。

设置页辅助类型：`FailureCopy`（`FailureReportingViews.swift`）、`PersonalWordsCopy`（`PersonalWordsEditor.swift`）、`UpdateText`（`UpdateViews.swift`）都转到 `appText`。新增界面字符串必须带 `chinese:`。不要再写 `pt ? 葡语 : 英语` 这种只覆盖两种语言的分支。

`docs/zh-CN/README.md` 是产品任务书，其中「建立资源文件」尚未做成独立资源包；当前实现仍是 `appText`。

---

## 3. 本地构建、测试、签名与配置

需要完整 **Xcode 27 或更新**（文档按 27.3 写）。支持 **macOS 14+**。不要直接运行裸可执行文件：macOS 会把权限记到终端上。

### 3.1 命令

```sh
scripts/check-portable.sh          # 数秒；可移植目标禁止的 import / 陷阱
scripts/test.sh                    # 警告视为错误；跳过需要权限或屏幕的测试
scripts/test.sh --filter MiniCPM   # MiniCPM 相关套件
scripts/package-app.sh             # 签名 .app，首次大约数分钟
scripts/package-app.sh --install   # 安装到 ~/Applications/Versailles.app
```

`scripts/test.sh` 才是项目规定的测试入口，不要用裸 `swift test` 代替（脚本会跳过需要 TCC / 屏幕的用例）。无图形会话时部分测试仍会失败，应如实报告，不要改测试去迁就。

Mac 上验证 UI 编译，至少要能编过 `VersaillesMac` 与 `VersaillesApp`，例如：

```sh
swift build -Xswiftc -warnings-as-errors
scripts/package-app.sh
```

### 3.2 产物路径

| 用途 | 路径 |
|---|---|
| 本地签名产物 | `~/.versailles-build/app-local/Versailles.app`（可用 `VERSAILLES_SCRATCH_PATH` 改） |
| 安装位置 | `~/Applications/Versailles.app` |
| 打开 | `open ~/Applications/Versailles.app` |

无 Apple 开发者身份时，`scripts/package-app.sh` 使用本机专用签名身份和钥匙串 `~/Library/Keychains/versailles-signing.keychain-db`。Gatekeeper 显示 rejected 是预期，因为本地包未公证。可用 `VERSAILLES_SIGN_IDENTITY` 或 `~/.config/versailles/signing.env` 指定 Apple Development / Developer ID。

安装前先退出正在运行的 `~/Applications/Versailles.app`。`--install` 会在替换前做钥匙串交接（`KeychainHandoff`），把旧构建能读的密钥交给新构建。交接失败时，到设置里把密钥再填一次即可。

### 3.3 配置与钥匙串

| 项目 | 位置 |
|---|---|
| 服务商列表 | `~/Library/Application Support/Versailles/providers.json` |
| 引导进度 | `~/Library/Application Support/Versailles/onboarding.json` |
| UserDefaults 域 | `dev.versailles.app`（`defaults read dev.versailles.app`） |
| 钥匙串服务名 | `dev.versailles.secrets` |
| MiniCPM 密钥账户名 | `provider.minicpm-realtime.apiKey` |
| 统一日志子系统 | `dev.versailles.app` |

**严禁**覆盖、清空或导出用户已保存的密钥。**严禁**把任何真实 API key、token、密码写进仓库、测试、日志、issue 或这份文档。测试只用虚构数据。

MiniCPM 设置在「设置 → 语音」。官方默认端点是 `wss://api.modelbest.cn/v1/realtime`。自建服务可改地址；非本机必须用 `wss`。

启动诊断日志示例：

```sh
log show --predicate 'subsystem == "dev.versailles.app"' --last 10m
```

### 3.4 CI

`.github/workflows/ci.yml`：

- `linux-portable`：只编可移植目标并 `swift test`。**不编译** `VersaillesMac`。
- `macos`：`swift build` + `scripts/test.sh`。fork 上来的 PR 是否真正跑起来，还取决于仓库对外部 PR 的批准策略。

因此：改了 `Sources/VersaillesMac/` 或 `Sources/VersaillesApp/` 之后，Linux 绿灯不能当作 Mac 能编过。

---

## 4. 已知问题与注意事项

1. **本地重签与钥匙串弹窗**  
   无 Team ID 的本地签名按 CDHash 绑定登录钥匙串条目。重新 `package-app.sh` 后 CDHash 会变。首次启动可能弹出 macOS 钥匙串授权。在点「始终允许」之前，启动可能读不到已保存状态，日志会出现：  
   `load: shortcut not registered: onboarding before the shortcut step`  
   （字符串在 `Sources/VersaillesMac/AppShell/ShellModel.swift`。）这通常表示引导进度还没读到「快捷键」步骤，快捷键因此未注册。先处理钥匙串弹窗，必要时退出再打开；不要为此去改 TCC，也不要清空 `dev.versailles.secrets`。

2. **Linux 不编译 Mac 目标**  
   改 `ProviderList.swift` 或其它设置视图后，必须在 Mac 上编译。`02c8493` 的 `pt` 漏改就是这类问题。扫残留时查：未定义的 `pt`、改过签名却漏改的调用点（例如 `FailureCopy.text`、`UpdateText.say`、`ClaudeCodeLabels.status`）。

3. **MiniCPM 插话没有 `response.cancel`**  
   当前 FC 全双工协议没有文档化的 `response.cancel`。实现是：连续约 250 ms 人声后停止本地播放，并设置 `dropInterruptedSpeech`，丢掉该轮后续 `.spokenDelta` 的文本和 PCM，直到 `.thinkBegin` 或该轮 `.spokenEnd`。旧音频块因此不会在插话后继续排队播放。这是本地丢弃，服务端仍可能继续吐出被打断轮次的数据。

4. **保持 macOS 14**  
   不要在会于 macOS 14 编译的代码里用 `Synchronization.Mutex`（macOS 15+）。MiniCPM 测试已改用 `NSLock`。更新的 API 必须放在 `#available` 后面。

5. **其它现场注意**  
   - 不要运行裸 `VersaillesApp` 可执行文件。  
   - 不要改 TCC，不要点系统权限对话框，不要动用户钥匙串。  
   - 安全门（`Sources/VersaillesCore/Safety/`）有最后决定权：密码、卡号、证件与银行号码、以及页面文字对助手发号施令，始终拦截。  
   - 空闲时不要加循环、定时器、轮询或采集。  
   - MiniCPM 桌面工具必须继续使用 `origin: .shortcut`，否则路由会再次把请求当成未点名的旁听。  
   - 关闭设置后的桌面回合依赖 `externalSnapshot` 在自身前台时仍返回空 snapshot；不要改回 `nil`。

---

## 5. 下一步开发建议

按接手后能直接开工的顺序：

1. **在 Mac 上验收 PR #1**  
   拉 `cursor/minicpm-o-55-realtime-098f`，用 Xcode 27+ 执行 `swift build -Xswiftc -warnings-as-errors` 和 `scripts/package-app.sh --install`。确认设置页能打开、服务商列表能编译、MiniCPM 能保存密钥并做连接诊断。钥匙串弹窗选「始终允许」后再测快捷键。

2. **按现场路径做功能验收后再合入 `dev/zh-cn-models`**  
   建议至少覆盖：  
   - 设置 → 语音打开 MiniCPM，omni / audio 各连一次；  
   - 中文说「打开计算器」「打开谷歌浏览器」；  
   - 先打开再关闭设置，确认桌面动作仍会规划，而不是几毫秒失败；  
   - 模型说话时插话，确认旧语音停止且不再续播；  
   - 服务商页启用开关、当前使用中、移除后再从「+」加回；  
   - 系统语言为简体中文时，设置各页不再整页掉回英文。

3. **补 Mac 编译门禁**  
   Linux CI 发现不了 `VersaillesMac` 错误。在 Mac 上把 `swift build` 当作改 UI 后的必做步骤。若以后改 workflow，那是单独议题，不要顺手改 `.github/workflows`。

4. **继续打磨 MiniCPM 语音体验**  
   在现有「本地丢弃旧 PCM」之上，观察长回复插话、工具调用期间插话、以及 omni 截图节奏。协议若日后提供取消接口，再换成服务端取消。保持唤醒麦克风与 MiniCPM 采集互斥。

5. **扩大中文快捷命令覆盖**  
   在 `FastPath` 写通用机制，不要为单句写死答案。新说法要有中文、英文测试，外加一条不应触发的近似句。应用别名继续放在 `FastPathDecision.defaultAppAliases`（Mac 侧 `SessionAssembly` 还有一份运行时别名，两处要一起看）。

6. **汉化扫尾**  
   用 `appText` 查仍只有葡/英两参的调用。优先设置页、权限说明、失败报告、更新菜单。不要引入第三方本地化库。

7. **合并与密钥**  
   合并前再确认 diff 里没有密钥、没有用户屏幕或语音原文。服务商密钥只留在本机钥匙串 `dev.versailles.secrets`。

相关文档：`AGENTS.md`、`CONTRIBUTING.md`、`docs/PLANO.md`、`docs/arquitetura/contratos.md`、`docs/arquitetura/ciclo.md`、`docs/zh-CN/README.md`。

本文由 Grok 4.7 根据当前分支源码整理。
