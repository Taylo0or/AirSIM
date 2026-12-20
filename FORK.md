# Taylent fork

基于上游 [kai-wu-cortex/AirSIM](https://github.com/kai-wu-cortex/AirSIM)：从 `v0.9.8.25` 分出，已合并到 `v0.9.12`（develop `fa53a1d`）。分支 `taylent`。

## 改动

| 部分 | 改动 |
| --- | --- |
| Android | Root/Shizuku 发短信前关闭 AppOps 运行时采样（`AppOpsSamplingGuard`）。HyperOS 上发送成功后会抛 NPE，结果变成“未确认”，iPhone 不保存发送记录 |
| Android | Android 13+ 短信能力检测：出厂 API < 33 的升级机型只声明 `android.hardware.telephony` 也算支持 |
| Relay | `sim_account` 与 SIM 槽 id 允许 `\n`（安卓 PhoneAccountHandle 键用换行拼接） |
| iOS | 包名 `com.taylent.airsim`，中转 `https://airsim.taylent.com`，去掉需审批的默认通话/短信 entitlement 和 App Group |
| Relay | 短信事件可带 `attachments`（≤3 个 https 附件：彩信图片 / 语音留言），`send_sms` 可带 `media_ids`（有图时正文可空） |
| iOS | voip.ms 线路（agent_kind `voipms`，桥接在 `~/airsim-voipms`）：气泡内显示彩信图片（QuickLook 预览）和语音留言播放；会话输入栏可选图发彩信，图片先上传到 `<relay>/voipms/media` |
| iOS | 界面换成新外壳（首页 / 通话 / 短信 / 我的，`WarmShellViews.swift`），设计稿由 Codex 出（`docs/design/warm-2026-11-20/`），2026-11-25 视觉改为中性系统灰、首页改为线路表（`REVISION-2026-11-25.md`）；原上游五标签界面已删除。主题（暖橙 / 墨绿 / 天蓝）只切换这套界面的强调色 |
| iOS | voip.ms 来电接听不再等本地路由（云端专用线路直接走 Relay 媒体） |
| Android | 远端静默模式来电不亮屏（不再发全屏 intent / turnScreenOn）；通话期间的应用唤醒由 root/Shizuku 助手熄回（需 `dumpsys power` 有 `mLastWakeReason`，K40 的 Android 13 没有，按设计不动作）。移植自 2020cqyd 的 PR `codex/300-network-call-sms-followup` |
| iOS | 短信会话行带头像（联系人照片 › 服务号图标 › 姓名首字 › 人形）。服务号图标与号码表自 v0.9.8.26 起用上游的 `SMSCarrierBrand` / `SMSServiceAssets`（来源见 `docs/SMSCarrierIcons.md`），本仓库只加了中文品牌名给 VoiceOver |
| iOS | 网络诊断页（我的 › 网络诊断）：本机网络 / VPN、Relay 往返延迟、各线路 Relay 心跳、局域网直连、通知权限、最近来电 / 短信推送及短信到达耗时，一键重连并同步短信（参考同一 PR，基于本仓库已有接口重写） |
| Relay + iOS | 推送（替代 Bark App，2026-12-03，Relay 镜像 0.1.11）。Relay 的 `push-keys.mjs` 提供 Bark 兼容地址 `/bark/<key>`，写法同 Bark：POST JSON 或表单、GET 路径、`/bark/push` 带 `device_key`，返回 `{"code":200}`。一台 iPhone 可以一次建多个地址，每个带用途备注，可单独改名、删除，单个地址每分钟最多 60 条。`/v1/push-keys/*` 管理地址，用设备密钥鉴权；最近 200 条记录存在 Relay。iOS 在 我的 › 推送 管理地址、发测试推送、看记录；点带链接的通知会打开链接。`level=critical` 没有苹果的重要警告权限，降为时效性通知，配 App 生成的 `alarm.caf` 铃声。时效性通知权限要先在 Xcode 图形界面里加上 Time Sensitive Notifications 能力，签名才会通过 |

## 上游同步记录

- 2026-11-21 合并上游 develop `1a97137`（= v0.9.8.26 + PR #46 同网 VoWLAN 优先）。冲突处理：
  - Relay SIM 标识校验改用上游更严格的 `validSIMAccountID`（与本仓库之前放开 `\n` 的修复等价，voip.ms 单行 id 照常通过）。
  - PushKit 回调采用上游同步上报 CallKit 的崩溃修复，只补回网络诊断的推送计时。
  - 上游改的旧版拨号盘 / 最近通话 / 短信列表在本仓库已删除，保留删除；上游的通话界面（蓝灰）和“收起通话 / 返回通话”接进新外壳，返回条改为把页面下推而不是盖住标题。
  - 小组件保留本仓库“小/中尺寸不放切换按钮”，加上上游的分卡信号条。
  - Root 发短信改为上游的逐段系统回执确认；`AppOpsSamplingGuard`（HyperOS NPE）仍在 `RootSmsMain` 中生效。
  - 上游 `android-standalone/test.sh` 的版本断言没跟着改（仍是 140），这里改成 141 / 0.9.8.26。

## 合并上游 / 改路由后的验收（必须做完才算完成）

本仓库同时跑两类线路：安卓 Agent（K40，局域网 / 蓝牙 / 云端）和纯云端线路（voip.ms）。上游只测单台安卓，凡是“只认当前绑定设备”或“局域网可用就跳过云端”的逻辑，都会让 voip.ms 线路静默失效（2026-11-21：合并 PR #46 后 voip.ms 的通话、短信不再进记录）。

1. 自动测试：`sh android-standalone/test.sh`、`cd push-relay-worker && npm test`、iOS `AirSIMTests` 全量 + `AirSIMUITests`（已知失败见下）。`CloudCatchUpPolicyTests` 锁定“每条线路都要能补拉”的规则。
2. 真机：iPhone 在家（与 K40 同一 Wi-Fi）时，分别对 **K40 线路** 和 **voip.ms 线路** 各打一通电话、收一条短信，然后跑 `sh ~/.config/airsim/tools/airsim_history_check.sh`，确认两条线路都有新记录。
3. 改了云端 / 局域网路由选择的，再在蜂窝网络（离开家里 Wi-Fi）下重复第 2 步。
4. 发短信走 Root 的改动：用 `python3 -I ~/.config/airsim/tools/k40_sms_test.py <号码> <内容>` 经 Relay 让 K40 发一条到自己的 voip.ms 号码，看 K40 日志 `sms_privileged_resolved result=ok` 且 iPhone 收到。

已知与本仓库无关的失败：`testBLEPushAdoptionPreservesPresentationAndUsesOnlyBLEBackend`、`testWatchDialOwnsSourceAndBlocksSecondPhoneDial`、`testLiveActivityCarriesAllAgentRowsAndMarksSelectedOne`（上游基线）、`testOverlayControlAndPCMUseSystemRoutingNotWiFiOrWiredEthernet`、`testFreshSameAgentAddressOutranksUnverifiedPairingTimeManualRoute`（Mac 在 192.168.1.x 网段时）。

- 2026-11-24 合并上游 develop `0be80a0`（v0.9.8.27）。冲突处理：
  - 上游按其用户要求把 PhoneViews／RootView／SMSNavigationUITests 整份回退到 `991162c`（撤回 PR #47 界面，删掉收起通话和服务号图标）。核对后这三个文件在上游只有回退、没有功能改动，全部保留本仓库版本；上游删除的 `SMSServiceArtwork.swift` 与 `SMSServiceAssets.xcassets` 及其工程引用恢复。
  - 设置页同时保留本仓库的设备备注名和上游新增的“删除端点”。
  - 上游让设备列表保留本机保存过的已配对设备（离线也显示），导致按设备数计数的测试互相污染：`PairedDeviceRecordsIsolation` 隔离两个单元测试，界面测试夹具每次启动清空已保存设备。
  - 采纳：端点管理、IMS SIP/TEL 来电号码规范化、按 SIM 显示号码和信号、设备数量不设上限、PR #46 日期比较的运行时兼容修复。
- 2026-11-25 上游无新版本（仍是 v0.9.8.27）。合并社区 PR #52（Mr-KIDBK，上游未合并）：
  - 在 iPhone 上接听后，Watch 立即收起响铃。
  - 自动模式在确知没有 Wi-Fi 时不再空等局域网。Tailscale（100.64/10）、TLS 域名和走 VPN 验证过的地址仍算候选，所以存着 K40 的 Tailscale 地址时照旧会等。
  - 冲突只在 `AppModel` 接听处：保留本仓库"纯云端线路（voip.ms）不等局域网"的条件，同时采用 PR 的新等待参数。
  - 作者没有 Xcode。在本仓库补跑了全部单元测试，含 PR 新增的 8 项；Watch 脚本测试分别为 359、8、155 项断言；局域网优先脚本测试 13 项。
  - `testWatchDialOwnsSourceAndBlocksSecondPhoneDial` 合并前后都时过时不过，与 PR 无关。
- 2026-12-08 合并上游 develop `441aa6f`（v0.9.8.28 → v0.9.8.29 → v0.9.9，iOS 0.9.9 (215)，Android 0.9.9 (150)）。
  - 合并前先撤销了 PR #52（`5ad04ca`）。上游关掉了这个 PR，在 0.9.8.28 / 0.9.8.29 里自己实现了同样的功能，这里改用上游版本：
    - iPhone 接听后 Watch 停止响铃（`answeredOnPhone`）。
    - 自动模式没有已验证的本地线路时，直接走云端接听（`IncomingAnswerRouteResolver`）。
    - 本仓库"纯云端线路（voip.ms）不等局域网"的条件，接在 `IncomingAnswerRouteResolver.localRoute` 前面。
  - 收起通话改用上游的 `CallBrowsingState` / `MinimizedCallBar`（`call.return`），本仓库原来的收起条删除。返回条放在外壳上方，会把外壳往下推。
  - `PhoneViews.swift` 整份采用上游版本，再补回本仓库的改动：
    - 会话线路选择（`SMSAccountPicker` 带 `agentID`）。
    - 选图发彩信，有图时可以只发图。
    - 服务号头像。
    - 走 `enqueueSMS` / `enqueueMMS` 的发送与重发。
    - `MessageComposer` 改为非私有，外壳的新建短信要用它。
    - 上游旧的标签页视图留在文件里，但不再使用。
  - 短信会话：
    - 采用上游新的标题栏（`sms.conversationInfo`）和发送保护窗口（`SMSSubmissionFeedback`，运营商忙或结果不确定时，短时间内不让重复发送）。
    - 保护窗口接进本仓库的排队发送流程（`deliverPendingSMS`）：已进入云端队列、结果不明的保留发送令牌，留给补拉核对；运营商忙或不确定的标为"未确认"。
    - 本仓库的彩信与语音留言播放保留。
  - Android：
    - 上游新增 Binder 事务 12、13（隔离租约、SIM 元数据），和本仓库的"熄屏恢复"撞号，本仓库的改为 101。
    - 云端接听外呼改用上游网关的媒体准备（`executeCloudAnswer`），本仓库原来的短路删除，`android-standalone/test.sh` 的断言改为检查网关。
  - 采纳：
    - 上游的短信通知去重和迟到副本对账，以及多卡短信身份分离。
    - Standalone 的本地电话与短信界面。
    - Android 来电音频隔离（PR #55，默认关）。
    - 云端接听进度（PR #54）。
    - 来电身份恢复。
    - Live Activity 设备分页。
    - 分发渠道。本仓库设为 `AIRSIM_DISTRIBUTION_CHANNEL = sideload`，包名、团队、App Group 不变。
  - Relay 只有一处改动：心跳信号值加了范围校验，并新增 `signal_observed_at_ms`。
  - 界面测试：
    - 上游新增的会话返回测试和通话中切换标签测试，改成用本仓库外壳的标签栏和搜索框。
    - `shell()` 查找时跳过 `call.return` 和返回按钮，因为"通话中…"返回条和标题为"短信"的返回按钮会被当成标签。
  - 新的上游基线失败：`testLiveActivityCarriesAllAgentRowsAndMarksSelectedOne`。代码与测试都和上游一致：代码每页放 4 到 6 台，测试仍按每页 2 台写。
- 2026-12-13 合并上游 develop `b259ccb`（v0.9.10，iOS 217，Android 156）。只有 6 个冲突。
  - Android `CallScreenActivity` 被上游整份重写成新的本机通话界面，采用上游版本，再补回本仓库的一行：`setTurnScreenOn(BridgeNotification.wakesForCalls(…))`，远端静默模式来电不亮屏。
  - Binder 事务号：上游新增 14（免提许可），本仓库的熄屏恢复仍是 101，两者都保留。
  - iOS 前台通知：采用上游的 `claimRemotePresentation`，只认真正的推送触发，并和本地通知去重；再补回网络诊断的短信推送计时。
  - 挂断清理 `clearLockedTransport`：本仓库"云端通话挂断后补拉对应线路的通话记录"（voip.ms 不在绑定的安卓上），加上上游的 VoWLAN 重连状态清理，两者都保留。
  - 工程文件：13 处冲突上游都只改了版本号。保留本仓库的包名和团队，版本号改为 217 / 0.9.10。上游新增的 `test-xcode-project-integrity.sh` 检查通过。
  - 采纳：
    - Android 本机拨号与默认短信 App。必须由用户在系统里选中才接管，不会自动改变 K40 现在的 Root 收发方式。
    - 通话中 VoWLAN 重连（PR #61）。
    - Shizuku PCM 采集按 shell UID 归属。
    - 配对和延迟推送不再丢失云端短信密钥。
    - 诊断改为以文件分享。
  - Relay：
    - 来电时 iPhone 只保留一个响铃入口：VoIP 推送送达后，不再补发普通提醒。
    - 短信推送加 `mutable-content`，交给通知扩展处理。
  - 测试环境：
    - 上游的 `test-native-messaging.sh` 写 javac 参数文件时没给路径加引号，所以工作目录路径里不能有空格（可以借道 `/tmp` 下的软链接）。
    - `~/.zshrc` 把 `JAVA_HOME` 设成了 Java 8，跑安卓测试前要临时指向 `/opt/homebrew/opt/openjdk`。
    - 跑测试前先确认模拟器已启动，再卸载 App（`xcrun simctl bootstatus <id> -b`）。模拟器关着时卸载会失败，上次的数据会留下来污染测试。
  - 界面测试隔离（本仓库的问题，这次才暴露出来）：
    - 夹具启动时清掉"已听语音留言"记录，否则之前任何一次"全部标为已读"都会让 `testMarkAllReadAndSwipeToDelete` 失败。
    - 设置测试类每项开始前转回竖屏。横屏测试失败时会直接中止，`defer` 里的复位不执行，后面的测试就会跟着在横屏下跑。
    - 设置页查找辅助函数 `open()`：目标行只露出一部分时，用短距离慢速拖动把它拉进视野。原来的大幅滑动在横屏加超大字号下会直接滑过这一行。
  - 新的环境相关失败：`testFreshSameAgentAddressOutranksUnverifiedPairingTimeManualRoute`（上游 PR #61）。测试里的旧地址是 192.168.1.10，Mac 在 192.168.1.x 网段时会把它当成同网段地址优先选用，和 `testOverlayControl…` 是同一类问题。
- 2026-12-20 合并上游 develop `fa53a1d`（v0.9.11 + v0.9.12，iOS 220，Android 160）。8 个冲突。
  - Relay `receiveSMS`：
    - 上游把短信去重改成 `claimSMSDelivery`：先占用、成功后标为已发；并发重复返回 503，让安卓重试。
    - 超过提醒窗口的积压短信只发静默推送。
    - 本仓库保留彩信和语音留言附件、voip.ms 线路名（`simLineLabel`）和 `logSMS` 日志。后者在新流程里补了 `duplicate` 和 `pushed` / `pushed_background` 三个阶段。
  - `SMSMessage`：上游新增 `receivedAtMS`，本仓库的发送状态、发送令牌和附件都保留。上游去掉短信尾部 NUL 填充的 `withoutSMSPadding` 补上了 `attachments`，免得丢掉附件。
  - 前台短信通知：采用上游的运营商副本判断（`carrier:`），以及对已撤回横幅的 `.passive` 处理；网络诊断计时保留。
  - 设备列表副标题：本仓库的"原名 · "前缀，加上上游的"已配对 / 离线"。
  - `StandaloneSMSStore`：本仓库的 `hasBroadcastCopy` / `syncMessages`（`sms_sync` 用）和上游的 `bindLegacyCloudRecipient` 都保留。
  - 工程文件：13 处冲突上游都只改了版本号，改为 220 / 0.9.12。
  - 通话录音（上游 0.9.12）：上游从自己的"最近通话"页打开录音库，本仓库外壳不用那一页。所以在 通话 页标题右侧加了波形按钮（`recents.recordings`），打开上游的 `CallRecordingLibraryView`。上游的界面测试 `testCallRecordingsOpenFromRecents` 改成走外壳。
  - 采纳：
    - 配对回执后立即保存设备。
    - 安卓同时监听 Wi-Fi 和热点地址。
    - 短信通知预览和系统短信去重，并用真实发件号码。
    - 联网恢复或重启后补收短信。
    - 云端双向语音恢复，上行无声诊断（N7 / N8）。
    - Relay 分方向的媒体统计。
    - 局域网检测可以重复启动。
  - 本机环境：Xcode 12-15 自动更新到 27.3 后，模拟器组件没跟着更新（报 CoreSimulator is out of date），要先跑一次 `xcodebuild -runFirstLaunch`。

## 构建

```sh
sh android-standalone/test.sh                      # 全量测试
set -a; . ~/.config/airsim/android-release.env; set +a
AIRSIM_ANDROID_BUILD_VARIANT=release sh android-standalone/build.sh
# 产物: android-standalone/build/android/AirSIM-Android-Standalone-release.apk
```

签名密钥与官方不同，安装前需先卸载官方版。Relay 与 App 必须用同一个版本的源码。

## 同步上游

```sh
git fetch upstream --tags
git rebase <新tag>   # 在 taylent 分支上
```
