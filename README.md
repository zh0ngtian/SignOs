<div align="center">

<img title="SignOs" alt="SignOs" height="180" src="Feather/Resources/Assets.xcassets/AppIcon.appiconset/feather.png">

# SignOs

**The fastest and the best iOS signer.**

Automatic updates. Background signing. App Cloner. Zero effort.

Made By [@ihateios](https://github.com/ihateios) / [@zh0ngtian](https://github.com/zh0ngtian)

[Download latest](../../releases/latest) · [Telegram](https://t.me/ihateios)

</div>

SignOs is an iOS app that signs, installs and updates other apps on your device, the same
way the App Store does it. Tap Get on any app from a repository and that's it — it
downloads in the background, signs itself, installs, and shows up on your home screen.

It's built on top of the open source [Feather](https://github.com/claration/Feather) project.
SignOs is owned and developed by me, @ihateios — huge thanks to clARATION and the Feather
contributors for their work, this wouldn't exist without them.

## Features

### 个人签名和免 VPN 直连（实验性）

1. 免 VPN 直连使用本机的 Lockdown 配对记录。Mac 可用下方的[一键配对命令](#mac-一键配对)，已有配对可直接测试。手动方式见「设置 → 安装与设备连接 → 免 VPN 直连 → 如何生成 Lockdown 配对文件？」。首次用数据线连接电脑并信任，在 Mac 访达或 Windows「Apple 设备」中开启 Wi-Fi 同步。用电脑版 [iLoader](https://iloader.app/) 选中本机，点「管理配对文件 → 导出（不推荐）」，保存 `pairingFile.plist`。通过隔空投送或 USB 文件共享传回本机，导入后开启开发者模式、允许本地网络访问并测试直连。此处不支持 Remote 配对文件。配对文件含有设备凭据，请勿分享或上传。
2. 使用现有 P12 时，可在安装设置选择「免 VPN 直连」。原服务器和 VPN 配对路径仍可选择。个人账号签名使用直连，失败会保留签名包供重试。
3. 登录 Apple 账号，完成双重认证并选择免费或付费团队。登录辅助服务与 iLoader 对齐，固定使用 `https://ani.iloader.app`，不自动切换其他提供方。服务能看到请求来源、随机认证标识及认证配置数据。Apple 账号密码和验证码只用于当次 Apple 登录，账号授权和私钥保存在设备钥匙串。移除账号会删除相应的本机密钥，不能撤销，也不会吊销 Apple 端的证书。
4. 在「应用 → 应用详情」选择使用 Apple 账号签名并安装，或在获取新 App、直接导入 IPA/URL 时按提示选择个人签名。首次使用会在 Apple 注册设备、申请开发证书和 App ID。发生标识符冲突时，请在「软件源 → 软件源设置 → 本机 Bundle ID」中选择可用 ID。新身份可能需要单独安装。遇到证书配额上限时不会自动撤销旧证书。免费团队受每设备 3 个 App、最多 10 个 App ID、描述文件有效期 7 天等限制，见 [Apple 账号说明](https://developer.apple.com/help/account/basics/about-your-developer-account/)。
5. 个人签名续签按原签名记录中的 Bundle ID 核对设备上的应用，只更新描述文件。修改本机 Bundle ID 不影响已有应用的手动或自动续签。团队、签名证书、设备、有效期和实际权限都必须匹配，安装后还会回读设备。无法安全续签时，请在应用详情确认完整重签。当前个人签名仅支持单个应用目标，带有 Widget、Watch、App Clips 或自定义授权的包需要继续使用合适的本地证书。博物女神沿用原共享组校验。
6. 「安装独立的 SignOs 个人版」按团队使用独立 Bundle ID、钥匙串和容器，不改变正式 OTA 身份。请在新副本内重新登录同一团队，导入配对文件，选择「关联本机 SignOs 并开启自身续签」。个人版占一个免费安装名额，完全过期后需使用仍能运行的安装工具恢复。
7. 在没有 Wi-Fi 网络时可从「安装与设备连接」（设备配对安装或免 VPN 直连与热点）分享「SignOs 连接助手」到「文件」，打开添加并保留名称。该快捷指令同时包含个人热点开关（`on` / `off` / `restart`）与设备配对安装所需的飞行模式重连（`reconnect`，开启飞行模式 2 秒后自动关闭）。使用热点需套餐支持个人热点且无线局域网开关保持开启；使用设备配对安装需开启 Quantumult X 或 LocalDevVPN 等回环 VPN 并导入 Remote Pairing 配对文件。用户主动发起任务时才允许跳转快捷指令，返回后检查实际连接。包内资源 [SignOsConnector.shortcut](Feather/Resources/SignOsConnector.shortcut) 分享时恢复中文名。可在 Mac 上用 `python3 PersonalSigning/hotspot.py` 重新生成签名快捷指令。
8. 自动续签在打开 SignOs（启动或回到前台）时触发，不支持 iOS 后台 App 刷新；如需不打开应用定时续签，请配置「快捷指令」自动化。续签受联网、设备解锁、Apple 授权和配对有效性限制，应用锁开启时请在前台手动续签。快捷指令可查询即将到期的应用和剩余天数、测试直连、续签全部或指定应用，且不会主动开关热点。

#### Mac 一键配对

在装有完整 Xcode 26+ 的 Mac 上使用 [signos-pair](scripts/signos-pair)。它需要支持此助手的 SignOs 主应用（`com.signos.app`），无需 iLoader、管理员权限或额外 Python 包。

1. 只用 USB 连接目标 iPhone，解锁并在访达和手机上完成信任。在访达「通用」中勾选「接入 Wi-Fi 时显示此 iPhone」并应用。开启 iPhone 开发者模式，连接 Wi-Fi 或开启个人热点。
2. 从仓库根目录执行 `./scripts/signos-pair`。在手机上保持 SignOs 前台并解锁，若有提示，允许访问本地网络。
3. 终端显示「配对成功」后即可拔线。需要使用该通道时，在「设置 → 安装与设备连接」选择「免 VPN 直连」。助手不会更改安装方式、VPN 或 Remote Pairing 配对。

助手通过 macOS 的 usbmuxd 读取当前 USB 设备的配对记录。SignOs 就绪后，由 Xcode 的 devicectl 写入应用私有临时目录。Mac 的临时副本在传输结束后删除，手机读取后移除临时文件，验证本机身份和实际连接成功后才更新钥匙串。验证失败时保留已有配对。若终端没有收到回应，请检查客户端版本、应用锁和 USB 连接，在手机上点「测试直连」确认状态后再重试。

#### 连接与签名行为

应用页和详情在「设备配对安装」与「免 VPN 直连」模式下按实际 Bundle ID 读取本机安装状态、版本与构建号；没有配对或连接不可用时显示「无法确认安装状态」。在「本地服务器」模式下则沿用本地包状态与版本展示（`已安装 / 待安装 · 版本号`），无需配置 Lockdown 配对文件。本地签名包和历史版本仍可在详情查看。

个人签名会复用所选团队中与本机私钥匹配的有效开发证书。已有私钥时，首次未找到匹配证书会再查询一次。查询失败或证书信息不完整导致无法判断时，签名会停止并提示重试。每次签名最多提交一次证书申请。收到 Apple 7460 后会再次查询可复用的证书，确认没有匹配证书才提示团队证书已达上限。其他开发证书申请错误会显示可用的 Apple 数字错误码。

打开「设置 → Apple 账号与个人签名 → 管理开发证书」可查看当前团队的 iOS 开发证书，核对序列号后逐张确认吊销。吊销会使包含该证书的描述文件失效，相关应用需要重签。设置里的「查询 App ID 配额」查看的是 App ID 名额。注册 App ID 失败时会显示可用的 Apple 错误码。收到 Apple 9401 时，提示会说明在哪里修改本机 Bundle ID，以及独立安装后原 App 的本地数据仍留在原 App。

从软件源获取新 App 或直接导入 IPA / URL 时，若已开启自动签名，而且 Apple 账号个人签名和本地 P12 证书都可用，会先询问本次使用哪种方式。只有一种可用时直接使用。两种都不可用时先下载或保留未签名导入包，之后可手动签名。个人签名需要已选团队和导入的配对文件。本地证书沿用当前选中的有效证书，缺少有效选择时按已有规则选取证书。软件源当前任务的选择随下载进度保存；直接导入 IPA / URL 匹配到已有签名包时，沿用该包的签名身份。

从「应用」更新已签名的应用时，SignOs 沿用所选应用的实际 Bundle ID。即使后来恢复了原始 ID、切换了默认账号或证书，也只使用原 Apple 账号、团队和开发证书，或原本地证书。同一软件源的多个副本各自更新。原包缺失或身份无法核实时停止更新并提示原因。请恢复原账号或证书后重试，需要换证时在应用详情主动操作。更新不会合并已安装的不同副本或迁移它们的数据。

**连接助手返回时**，SignOs 会区分运行成功、取消、运行失败和未收到结果。如果「快捷指令」返回错误详情，对应设置页会显示这条详情。开启热点后会等待本机 Wi-Fi 或热点地址就绪，再用配对文件实际探测连接；设备配对重连会在飞行模式离线窗口建立 Remote Pairing 隧道，恢复蜂窝网络后复核原隧道应答。

如果旧版热点助手提示「请为此操作中的每个参数选取值」、缺少飞行模式重连分支，或在编辑器里把热点动作显示为「切换」，请在「快捷指令」中删除或改名旧副本，再从「文件」添加新版，确保新副本的名称是「SignOs 连接助手」。新版按分支明确「打开」或「关闭」个人热点，并支持 `reconnect` 自动开关飞行模式。

**导入配对文件时**，系统文件选择器会先提供本地副本。SignOs 在本机检查文件格式，弹窗显示结果。取消选择或格式检查失败会保留已有配对。若点选云盘文件后仍停留在选择器中，请先在「文件」App 中下载到「我的 iPhone」，再选取本地文件。导入成功后仍需「测试直连」确认配对有效。

模拟器不能证明 Apple 登录、真机直连、覆盖后的数据保留或原描述文件过期后的可启动性。请先用测试应用在目标设备验证，再用于重要应用。

### App Updates
- Enabled repositories jointly supply the newest version for each app; equal versions prefer the current or explicitly selected source. Manual imports and multiple repositories can share a Bundle ID.
- Repository URL migrations keep existing app update links when the fetched source
  retains the same nonempty repository identifier. Legacy records without an
  identifier continue to require the original URL.
- Manual update checks on demand in the Applications tab, with automatic signing and install prompts after downloaded updates
- Fully silent installs with the paired device (tunnel) method
- Skip This Version and Hold Updates per app
- Live download progress in Notification Center with speed and ETA
- What's New text from the source in each Available Updates card and update notification;
  multiline notes are shown in full, with a localized fallback when no notes are provided
- Update All reuses downloaded source versions and checks signing identity; imported or differently signed packages resume signing, and only missing versions download again
- One Applications tab with All / Available Updates / Pending filters, full release notes, cached-package reuse and a deduplicated home screen badge

### Background Signing
- Serial signing queue — every import or download signs itself automatically
- Existing apps keep their valid certificate; replacement checks the signed package’s actual identity and access groups before re-signing. Changing the default certificate does not re-sign existing apps
- Self-Heal: revoked certificates are detected and apps are re-signed with your
  healthiest certificate automatically
- Certificate Health dashboard with expiry rings, revocation status and Renew All
- Keep Apps Signed: automatic renewal before certificates expire
- Auto-retry when a signing job fails transiently

### Signing Tools
- App Cloner — run two accounts of the same app side by side
- 在软件源列表、搜索结果或源内应用详情点「安装」或「签名并安装」，先确认签名方式和 Bundle ID。每次打开确认页都预填 IPA 的原始 Bundle ID。下载前或旧签名包未保存原始 ID 时，使用软件源声明的 Bundle ID。本机自定义配置和上次输入不会覆盖预填值。可以直接确认，也可以选择可用的本地证书或 Apple 账号个人签名，输入未使用的 ID 另装一份。修改仅用于本次安装和重试，不改变默认配置。列表显示「打开」时，进入源内应用详情仍可点「安装」。
- 已签名包的身份与本次选择一致时可直接安装，修改 ID 或更换签名方式时重新签名。相同 ID 仍需满足覆盖安装的身份兼容要求。「更新」沿用原包的实际 ID 和签名身份。没有可用签名方式或关闭自动签名时，新下载可选「仅下载」，之后再签名。
- 要长期修改默认 Bundle ID，可在「应用 → 应用详情 → 签名身份 → Bundle ID」、签名页或「软件源设置 → 批量配置本机 Bundle ID」保存。配置只保存在本机，同一应用的不同版本和软件源共用。保存不会立即签名或安装，也不会合并其他副本。
- Tweak Vault — save your favorite .deb and .dylib tweaks once, inject them in one tap
- PPQ protection, Liquid Glass patching, appearance changes, minimum iOS version
- Injection path and folder configuration
- ElleKit for tweak injection into extensions
- Existing dylibs and frameworks management

### The Store Experience
- Sources tab with source icons, app counts and last refresh times; tap a source to browse
  all its apps with Install/Update capsule buttons, search, sorting and pull-to-refresh.
  The top-right settings button opens source settings with remote subscription management
  and source removal; configuration backup, management access and local subscription sections are omitted
- Search across every source with recent searches (tab currently hidden; implementation retained)
- Applications combines Library and Updates, groups retained packages by Bundle ID, and exposes version/source/certificate history in app details
- 应用卡片长按「删除」可清除该应用全部本地包和历史版本；详情的「操作 → 删除本地包」支持单独删除手动导入及软件源包。保留软件源订阅，不卸载桌面应用；正在处理的包继续拦截。仅被待安装记录保护时，可二次确认「放弃重试并删除」；取消则保留包与保护，自动清理仍保留待安装包，删除失败显示原因。
- Applications defaults to sorting current source releases by publication date (newest first) across all filters, and supports switching between publication date, app name, and app ID in ascending or descending order; apps without publication dates appear last in publication-date mode
- Pull down Applications to synchronize enabled subscribed sources and check updates from the same fresh data
- 更新检查中的“正在检查更新”显示在应用页顶部下拉刷新图标下方，筛选栏与应用列表之间不再显示重复进度提示。
- Sources can be disabled locally while retaining packages; disabled archives remain visible and are excluded from signing, installation and automatic cleanup
- Single-app and batch certificate replacement reuses local packages without changing app versions
- Simplified Chinese throughout app controls, settings, status messages and notifications; source sync and update actions share Search's capsule style
- OneView install — Get (or Update for a detected source update), download progress with speed, signing and Open on one screen
- Rich app pages with screenshots, What's New, version history and permissions
- App Store-style Settings with icon tiles

### Power Features
- Default launch tab setting
- Import and export folder support
- Storage manager with superseded copy and duplicate cleanup
- Activity timeline — every background action logged with timestamps
- Local diagnostic logs with search, severity filters, full details and UTF-8 text export from Settings
- Backup and restore for sources and preferences
- Face ID lock
- Home screen badge for pending updates
- Shortcuts app actions: Check for Updates, Install Pending Updates
- Certificates manager with revocation checking
- AltStore-compatible sources, `signos://` URL scheme
- Liquid Glass design on iOS 26, clean Apple-style interface everywhere

## 存储空间清理

「设置 → 存储空间 → 清理」提供移除旧版本副本、移除重复导入和清空归档。
三个入口在没有可清理内容时仍可点击并提示「无需清理」；有内容时先确认数量，
完成后显示实际结果并刷新空间统计，失败显示原因且可重试。

旧副本按同 Bundle ID 的签名日期判断，保留最新可用包；重复导入只清理已有
同来源、同订阅、同版本可用签名副本的包，手动导入按相同且非空版本判定。
已启用软件源的包参与清理；禁用来源、正在处理以及持久化待安装记录中的
包继续保留，安装结束信号后解除保护。未知来源版本的历史包不按手动重复包删除。
清空归档仅删除 Documents/Archives 下导出的 IPA 等归档内容，保留目录、证书和应用包，
清理本地包不会卸载桌面应用。

设置页不再展示「自动化」分组，已有自动化偏好值及后台行为继续保留。
清理策略与文件操作回归：

```sh
xcrun swiftc -swift-version 6 -warnings-as-errors \
  Feather/Utilities/StorageCleanup.swift Feather/Utilities/InstallPackageRetention.swift \
  Tests/StorageCleanupRegression.swift \
  -o /tmp/signos-storage-cleanup-regression
/tmp/signos-storage-cleanup-regression
```

## 日志查看与导出

进入「设置 → 日志」查看启动、下载、导入、签名诊断和自动操作记录。列表按最新时间排序，
支持搜索内容、分类和级别，也可通过「日志级别」筛选；点击记录查看完整正文，长按选择文字或
点击「复制」。右上角导出按钮（搜索时使用「导出搜索结果」）通过系统分享菜单发送 `.txt` 文件或存储到「文件」，导出的是
当前搜索与级别筛选结果，文件按时间正序排列，并包含版本、构建号、系统版本和导出时间。

日志仅保存在设备本机，最多 1000 条或 2 MiB；单条正文最多 16 KiB，超限有截断标记。
URL 凭据、查询参数、fragment 和常见 Token / 密码字段先脱敏；证书内容和设备 UDID 不收集。
不截获第三方底层 stdout，所以此页不代表完整系统控制台。已有活动记录迁移一次，原「活动」页
保留。更多操作中的「清空日志」需要确认，清空全部日志但不清空活动页或应用文件。
损坏的日志文件保留副本；读写失败会显示提示，不把日志写入失败当成业务失败。

日志核心回归可在 macOS 运行：

```sh
xcrun swiftc -swift-version 6 -warnings-as-errors \
  Feather/Utilities/AppLogStore.swift Feather/Utilities/LogExportFile.swift \
  Tests/AppLogRegression.swift -o /tmp/signos-log-regression
/tmp/signos-log-regression
```

## Install

Download `SignOs.ipa` from [Releases](../../releases/latest) and sign
it with SideStore, Sideloadly, AltStore, TrollStore or SignOs itself. Changes are verified locally.
[iOS Build Check](../../actions/workflows/ios-build.yml) runs only on manual request.
GitHub Release packages require separate signing before installation.
`app-repo.json` describes the upstream public 1.0.0 channel and is not updated
by this build-check workflow.

## 安装后返回界面

Semi Local 安装中的 `127.0.0.1` Safari 页面用于触发系统安装确认。
自动安装与手动安装都会在系统开始取包后关闭该中转页；退出到后台再返回 SignOs 时，
残留安装页也会关闭并恢复原生页面。系统确认弹窗造成的短暂失焦不会单独触发关闭。
关闭网页不代表安装成功，不停止本地取包服务，也不触发旧包清理；安装重试入口保留。

生产关闭逻辑、UIKit 自动入口与 SwiftUI 手动 sheet 的模拟器回归：

```sh
python3 -B scripts/test_install_browser_simulator.py <booted-simulator-udid> \
  --evidence /tmp/signos-install-browser-evidence
```

回归使用真实生产会话与页面呈现、受控安装状态及生命周期通知，不在模拟器中执行 OTA 安装。
证据见 [安装页返回验收](docs/plans/evidence/install-browser-20261014/verification.json)。

2026-10-14：该修复已随 **1.1.16（构建号 38）** 完成 GitHub Release 与固定 OTA 发布，
正式 main / 标签流程、完整 HTTPS 下载与独立验签通过，见
[共同批次凭证](docs/plans/evidence/release-batch-1.1.16-20261014.json)。
本次真机不可用；页面生命周期按上述模拟器范围验收，未证明真机覆盖安装及数据保留。

## Building

Install [rustup](https://rustup.rs/) for the Rust component in `PersonalSigning/`.
The Xcode target invokes [build.sh](PersonalSigning/build.sh) with the pinned
[toolchain](PersonalSigning/rust-toolchain.toml) and Cargo lockfile. The first
build needs network access for the toolchain, iOS target and dependencies.
Run the independent offline-input tests with the following commands.

```sh
(cd PersonalSigning && cargo test --release --locked)
xcrun swiftc Feather/Personal/PersonalPolicy.swift Tests/PersonalPolicyRegression.swift -o /tmp/signos-personal-policy
/tmp/signos-personal-policy
```

```
make iphoneos
```

That produces packages/SignOs.ipa. You need Xcode 26 or newer on macOS.
Initialize both Git submodules with `git submodule update --init --recursive` first.
Project workflow and post-test delivery requirements are in [AGENTS.md](AGENTS.md).

### App 图标

主图标使用白底黑色签名与对号，原图保存在 `artwork/signos-app-icon.png`。
安装 Pillow 后运行 `python3 make_icon.py`，可从原图重新生成 1024×1024、
无透明通道的浅色、深色、着色图标及 Icon Composer 图层；各外观保留同一幅白底图案。
既有替代图标与 IPA 文档图标仍使用原有样式。

2026-10-17：新图标已随 **1.1.17（构建号 39）** 完成 GitHub Release 与固定 OTA 发布。
构建、模拟器启动及桌面浅色 / 深色图标验收通过，见
[图标验收记录](docs/plans/evidence/signature-app-icon-20261017/verification.json)与
[共同批次凭证](docs/plans/evidence/release-batch-1.1.17-20261017.json)。

### 多任务协调与合批发布

默认交付为完成本地必要验证、合入 `main`、提交并 push，核对远端 SHA；默认不发布。
开始修改前同步并记录 `origin/main` 的 SHA，合入前再次 fetch 比较：开发期间主分支
没有新增提交时，无须合入后重复回归；有新增提交时，先整合最新主分支，再对整合后的
代码完成必要回归，通过后提交并推送。推送前主分支再次前进时，重新整合并回归。
完整交付规则以 [AGENTS.md](AGENTS.md#测试后的交付规则) 为准。

仅在用户明确要求发布时，由同一发布作用域的协调负责人统一整合、分配版本、推进
`main` 并完成发布。合批窗口、冻结、锁与恢复的通用策略以当前生效的 canonical 全局
`AGENTS.md` 为准；项目只补充[发布目标、接入状态和具体改造项](docs/release-coordination.md)。

本机统一入口为 `~/.local/bin/releasectl`；协调器独立维护在
[release-coordinator](https://github.com/zh0ngtian/release-coordinator)，通过 Python / SQLite
和 owner-only Unix socket 在各 worktree 间共享状态。不同项目独立队列和锁，可并行；
SignOs 使用 `signos-production` 配置，适配器为 `scripts/signos_release_adapter.py`。
运行时不依赖开发 worktree，状态、心跳、CI 进度和共同凭证在仓库外持久保存。
启动模式以本机安装凭证为准：LaunchAgent 是登录启动，LaunchDaemon 才是登录前开机启动。

已获发布授权的任务登记、维持心跳、完成验证并 push 开发分支后提交就绪；后台服务自动
推进兼容批次。普通代码交付不登记发布任务、不提交 `ready`，不递增版本或构建号，
不打标签、不创建 Release、不更新 OTA 或部署服务。本节后续标签和 OTA 命令是发布
适配器的底层步骤，不由各任务分别执行。常用命令和
恢复方式见[发布协调说明](docs/release-coordination.md)。

### GitHub Actions 构建检查

日常交付在本机验证，正式发布使用本机冻结构建。分支推送、PR、冻结提交和标签均不会自动触发远程构建。
需要远程检查时，在 GitHub 的 [iOS Build Check](../../actions/workflows/ios-build.yml) 页面选择
**Run workflow**，选定分支后运行。[工作流](.github/workflows/ios-build.yml) 只接受 `workflow_dispatch`。

工作流使用 `macos-26` 与 Xcode 26+，递归检出子模块，检查 Xcode 和 iOS SDK，
按 `Package.resolved` 锁定依赖，执行一次 `generic/platform=iOS` 的 Release 构建。
构建设置 `CODE_SIGNING_ALLOWED=NO`，无需私有 `TLS_DIR` 或分发签名材料。

- `main` 使用 `--package-ipa` 打包并校验 IPA，上传包含 IPA 和构建元数据的 `SignOs-ci-<commit>`，保留 14 天，仅供检查。
- 其他分支只编译和链接，不上传成功产物。
- 构建失败时尝试上传构建日志和 Xcode result bundle，保留 7 天。

构建工作流不运行回归或模拟器。功能按改动范围在本地完成回归与运行验收。

本地复现 `main` 的构建和打包步骤时可运行以下命令。仅检查编译和链接时，去掉 `--package-ipa`。

```sh
git submodule sync --recursive
git submodule update --init --recursive
bash scripts/check_ios_build.sh "$(mktemp -d /tmp/signos-ios-build.XXXXXX)" --package-ipa
```

### 手动按需完整回归

[Full iOS Regression](.github/workflows/ios-regression.yml) 只通过 `workflow_dispatch`
按需运行，与日常构建及标签发布独立。它运行 `Tests/test_*.py` 的 Python 回归、
`GitHubReleaseRegression.py` 发布工具回归、`OneViewPhase`、`SourceRepositoryIdentity`、
`SourceSubscriptionIdentity`、`SourceMigrationReadiness` Swift 回归，以及更新管理器、签名安装队列、
下载管理器与安装清理的 iOS 模拟器回归；需要时在 Actions 页面选择分支并点击 Run workflow，或运行：

```sh
gh workflow run ios-regression.yml --repo zh0ngtian/SignOs --ref main
```

该手动入口不替代改动所需的本地功能验收，也不包含依赖真机或私有配置的 OTA 验收。

添加软件源统一使用公开的 AltStore 格式 URL，无须管理 Token。需要管理时，进入已添加的
软件源，点击右上角“软件源设置”齿轮，再填写管理 Token 并连接；Token 成功连接后保存在
钥匙串。管理入口先识别管理服务的 HTTPS 源地址（`/source.json`、`/appstore` 或
`/sources/<id>.json`），再通过公开 `/health` 返回的 `signos-source-aggregator` 服务标志
确认管理能力，无须发送 Token；普通静态源不显示设置齿轮。服务无法确认时暂不显示，重新
进入该源会再次检查。管理页不再提供“订阅到 SignOs”、“分享软件源地址”或二级
“软件源设置”。软件源列表卡片可长按选择“启用软件源”或“禁用软件源”，菜单根据当前本机状态切换；重新启用会自动检查更新。禁用保留本地包，不影响其他源。长按菜单也保留“移除软件源”，确认后移除，普通源也可使用。

管理能力识别可单独回归：

```sh
xcrun swiftc Feather/Backend/CloudSource/CloudSourceModels.swift \
  Tests/CloudSourceManagementRegression.swift -o /tmp/signos-management-regression
/tmp/signos-management-regression
```

私有 GitHub 仓库也可按仓库订阅：软件源服务使用具有仓库读取权限的服务端 GitHub Token 解析，确认发布后通过公开代理提供 IPA，持有源地址的人可匿名下载。管理 Token 仅用于管理，不是下载凭据；现有客户端无需更新。该服务能力已于 2026-10-20 部署；配置、代理范围与线上验收见 [Cloudflare 软件源](distribution/source-aggregator/README.md)。

远端软件源的“添加订阅”支持一次选择同一 GitHub Release 的多个 IPA。每个附件都有独立的
匹配规则、订阅 ID、同步状态和版本历史。点击“解析”后，弹窗会自动更新每个 IPA 的解析状态，
成功后可直接核对应用信息并逐项点击“确认添加到软件源”，失败时可在原处重试。关闭弹窗不会
自动发布，稍后仍可从订阅详情继续确认。同 Bundle ID 的
不同变体继续按订阅 ID 区分。自动生成的规则若会命中其他附件，则保留精确文件名，需按实际
命名方式调整后续匹配规则。

支持批量接口的软件源会一次校验并创建所有选中的订阅。配置无效或超过订阅上限时整批不写入。
解析期间只查询仍在处理的订阅，首次间隔 300 毫秒，之后依次为 500、800、1200 毫秒，最长 2 秒。
其他设备修改目录时会重新拉取完整清单。旧服务仍逐项添加并刷新完整清单，部分失败时保留已成功的项目，
重试只提交剩余选择。请求超时后会尝试刷新目录，按新增订阅和配置核对创建结果。

手动完整回归还包含 `CloudSourceSubscriptionRegression`，覆盖批量创建、按 ID 查询状态、旧服务修订号连续写入、
目录重排后的逐项确认、部分失败重试、响应丢失和目录刷新失败。可单独运行：

```sh
xcrun swiftc Feather/Utilities/CloudSourceAssetRule.swift \
  Feather/Backend/CloudSource/CloudSourceModels.swift \
  Feather/Backend/CloudSource/CloudSourceStore.swift \
  Feather/Backend/CloudSource/CloudSourceCredentials.swift \
  Feather/Backend/CloudSource/CloudSourceAuth.swift \
  Tests/CloudSourceSubscriptionRegression.swift -o /tmp/signos-subscription-regression
/tmp/signos-subscription-regression
rm /tmp/signos-subscription-regression
```

更新管理器回归还验证已下载版本复用、来源与订阅匹配、签名包优先及文件缺失回退。
签名队列回归使用生产 `AutoSignManager.swift`，以可控签名与安装替身验证已有签名包
直接安装、连续点击去重、串行安装及已导入包继续签名：

```sh
python3 scripts/test_auto_sign_manager.py <SIMULATOR_UDID>
```

客户端下载最多使用 4 路分段请求，所有任务共用 4 路并发上限。断点和分段文件保存在
Application Support，暂停、网络中断或进程结束后保留；重新打开 App 后由用户手动继续。
继续前核对文件长度和强 ETag（或符合强校验条件的 Last-Modified），每段校验响应范围，
完成后合并并计算 SHA-256，再进入原有导入流程。软件源归属、目标 App 身份及首次安装选择的签名方式一并保存。
服务器不支持 Range、无法确认文件身份或远端文件变化时，先提示用户；只有确认重新下载
才清除旧进度，必要时改用单路下载。单路下载中断后也须确认才能从头开始。取消下载会
删除该任务的缓存；暂停保留缓存。系统是否允许 App 在后台继续运行不影响已保存断点。

传输核心回归使用真实 HTTP 请求，覆盖四路并发、全局并发上限、故障重试、精确续传范围、
文件变化、异常响应、SHA-256 和缓存恢复：

```sh
python3 scripts/test_segmented_download.py
```

下载管理器模拟器回归使用生产核心和 `DownloadManager.swift`，实际强制结束测试进程后
重新启动，验证保留进度且不自动联网、手动继续、来源和目标身份、重复调用去重、提示前不
重新下载、取消清理及完整文件只导入一次。签名、导入和后台任务集成使用测试替身，不更改
已安装的 SignOs 数据。在已启动的模拟器运行：

```sh
python3 scripts/test_download_manager_simulator.py <SIMULATOR_UDID>
```

测试结束会移除临时 App 和文件。续传使用软件源提供的固定下载入口，不保存 GitHub
临时签名跳转地址。并发下载效果取决于服务器和网络带宽，不能保证固定倍数提速。

常规交付按上文完成验证、合入及条件回归，提交并 push 后核对远端提交即可，客户端
改动也默认不发布。纯文档、规则、服务和其他非客户端改动不额外触发客户端构建。
普通 `main` 构建不继承旧批次的发布资格。冻结提交及标签仍严格校验批次，不能为了通过
流水线自动生成发布批次或发版，失败时按实际原因报告。

用户明确要求发布后，任务才登记就绪，由协调负责人整合并完成必要检查、统一分配
版本、冻结批次及最终提交。协调器在干净的冻结工作树完成本机构建与校验，再推进 `main`。

### GitHub Release 标准发布流程

1. 协调器整合参与提交，递增版本与构建号，运行回归和 `make iphoneos`。此预检包保留在本机。
2. 冻结后核对提交、批次清单与中文日志，设置 `RELEASE_TAG=vX.Y.Z` 并执行
   `bash scripts/check_ios_build.sh <独立输出目录> --package-ipa`。使用独立 DerivedData，只共享 Swift 包缓存。
   校验 IPA 身份、版本、构建号、大小、散列及私有资源排除规则。排除 `__MACOSX` 元数据，并在推送前执行 OTA `--plan`。
3. 将冻结提交推至 `main`，验证标签指向同一提交。协调器通过本机已授权的 `gh release create --verify-tag`
   上传未分发签名的 `SignOs.ipa`、`build-metadata.json`、`SHA256SUMS`，下载回验原始附件和中文日志。
   已发布标签不可移动，不覆盖已有附件。普通 CI 产物不参与发布。
4. 对同一份本机 IPA 执行 OTA 计划检查、签名、固定渠道更新及完整下载回验。
5. GitHub Release 与 OTA 回验均通过后，协调器立即同步 Yao App Source 中已有的 SignOs 订阅。
   普通和兼容清单都显示本批版本、构建号、附件及中文日志后，保存共同发布凭证。

After pulling a change to `.gitmodules`, run `git submodule sync --recursive`
before updating submodules. Zsign is pinned to the project-maintained fork for
the certificate-import crash fix in 1.0.4 (5). The OCSP response decoder now
allocates its output safely and returns unknown for malformed, truncated or
unsuccessful responses. Certificate imports insert into Core Data on the main
actor. The previous decoder could crash both after import and on the next launch;
the six-hour self-heal throttle only hid later attempts, rather than fixing it.

The decoder regression covers good/revoked/unknown responses, repeated decoding,
all truncated lengths, trailing bytes and server errors. On a Mac with Homebrew
OpenSSL 3, run it with memory and undefined-behavior checks:

```sh
clang++ -std=c++17 -fsanitize=address,undefined -g \
  -I Zsign/src -I /opt/homebrew/opt/openssl@3/include \
  Zsign/Tests/OCSPResponseRegression.cpp \
  -L /opt/homebrew/opt/openssl@3/lib -lcrypto -o /tmp/signos-ocsp-regression
/tmp/signos-ocsp-regression
rm /tmp/signos-ocsp-regression
```

Fully Local installation needs a TLS certificate trusted by the target device.
`make` reads `server.crt` (certificate), `server.pem` (leaf private key), and
`commonName.txt` (concrete hostname) from `TLS_DIR`. Its local default is
`~/Library/Application Support/IOSAdHocOTA/signos/local-install-tls`; override it
with `make iphoneos TLS_DIR="/private/path/to/tls"` on another machine. Keep the
CA private key outside the app and repository. SignOs also supports these three
files in its Documents directory, which takes precedence over bundled files.

The tested local configuration uses `signos.backloop.dev` with a leaf certificate
issued by the device-trusted local CA. Use a concrete hostname: the device rejected
a literal `127.0.0.1` manifest URL, and `*.backloop.dev` must not be used as a hostname.
The 2026-10-10 device verification of SignOs 1.0.1 is retained locally in
`packages/SignOs-1.0.1-device-check.txt`; the phone's Documents TLS overrides take
precedence over a newly installed package. The Settings **Update SSL Certificates**
button still targets the legacy `https://backloop.dev/pack.json` endpoint and is not
the provisioning path for this local CA setup.

### Install without a private CA

For the tested device, select **Settings → Installation → Server → Semi Local**
and enable **Only use localhost address**. SignOs serves the signed IPA over HTTP
on the phone's `127.0.0.1`; `https://api.palera.in/genPlist` supplies only the HTTPS
manifest. Signing stays on the phone, and the signed IPA is not uploaded to that
service. Safari and iOS still require installation confirmation.

Starting with 1.0.3 (build 4), **Semi Local** and **Only use localhost address**
are the defaults whenever those preferences have not been saved. Installation Type
continues to default to **Server**. Settings, manual installation and background
installation share the same fallback values in `InstallationDefaults`; explicit
existing choices (including Fully Local or a disabled localhost switch) are preserved.

On 2026-10-10, SignOs 1.0.2 (3) on iPhone 17 Pro / iOS 27.0 completed manual
MuseumMuse installation and the Get → download → automatic signing → installation
prompt flow for a 183 MB Bilibili IPA without the local CA. Both apps opened after
covering their existing installations; their preference files were byte-identical
before and after installation, checked before the first new launch. System logs
confirmed both IPA downloads used `http://127.0.0.1:<port>/…ipa`.
The 183 MB source download took about 15 seconds; local delivery and installation
took about 15 seconds after confirmation, excluding signing and confirmation delays.
The automatic flow's Safari page remained blank after success and was closed manually.
Evidence is retained locally in `packages/SignOs-1.0.2-semilocal-device-check.txt`.
This does not verify background/locked-screen installation, interruption recovery,
all app data or keychain persistence, or all IPA sizes.

Fully Local still requires its trusted CA. A missing CA caused the observed
`MissingIntermediate` / TLS `-1200` failure and a stalled Ready screen. The public
CA downloads temporarily placed on Cloudflare were removed at the user's request;
the private local CA materials remain intact.

### Local Ad Hoc OTA release

`make iphoneos` produces a device build with a temporary ad-hoc code signature;
it still needs distribution signing before OTA installation. The local release
configuration lives outside this repository at
`~/Library/Application Support/IOSAdHocOTA/signos/release.local.json` and references
the shared signing materials without copying them into the project.

`scripts/serve_ios_ota.py` serves the isolated SignOs channel using the installed
`ios-adhoc-ota` skill's allowlisted handler and the existing LAN TLS certificate.
The local launch agent is `local.ios-adhoc-ota.signos`.

The batch coordinator uses the skill's `release_ipa.py` with the private configuration,
the verified IPA built locally from the frozen commit, and its actual version and build number. The publisher runs `--plan` before publishing,
verifies signing, stages versioned resources, checks HTTPS downloads, and then
switches the fixed `current` entry.

默认代码交付不发布 App。用户明确要求发布后，协调器在本机完成正式构建，用同一份
已验证产物发布 GitHub Release 和 Ad Hoc 签名 IPA，保持两者版本一致、构建号递增。
两处回验通过后立即同步现有 SignOs 软件源订阅并校验公开清单。最终回复须附上可点击的固定
OTA 安装页链接和实际版本、构建号。
固定安装页为 `https://192.168.123.79:8769/channels/signos/current/install.html`；
每次发布交付前从私有配置和在线探针核对当前地址及版本。

2026-10-11 用户曾明确要求双渠道正式发包：同一 OTA 签名包通过
`scripts/publish_signos.py` 归档到 GitHub，并加入 Cloudflare 软件源；发布前执行 `--plan`，
两端完整下载 SHA-256 必须相同。软件源管理、最新包迁移与兼容入口见
[Cloudflare 软件源](distribution/source-aggregator/README.md)。该按需操作独立于获授权的 GitHub Release / OTA 发布流程。

The fixed release metadata endpoint is
`https://192.168.123.79:8769/channels/signos/current/latest-ios.json`; its sibling
`manifest.plist` identifies the active IPA. On 2026-10-11, SignOs 1.0.10 (build 11,
minimum iOS 17) was distribution-signed and published to both local OTA and the
Cloudflare source. Both channels serve the same 16,866,467-byte IPA with SHA-256
`c62e46c9618196410041c109b05ba3e756e7c1669ca12b4a79b8155987827933`.
The fixed manifest points to the versioned IPA. The migration imported only each
app's latest package; subsequent new releases retain normal version records.
The old HTTPS source aliases redirect to the four
original default variants, and old IPA URLs remain available. See the
[publication evidence](docs/plans/evidence/dual-channel-publication-20261011.json).
This is a dated server-side snapshot. Simulator startup and source migration were
verified on iOS 26.5; physical upgrade installation and data retention were not
tested. Recheck the live endpoints after every deployment.

2026-10-11 后续已将 Cloudflare 中的 SignOs 主订阅切换到 `zh0ngtian/SignOs` 的正式 Release，
核验 1.0.11（12）未签名 IPA；原 1.0.10 签名包保留在软件源历史中。本地 OTA 渠道未切换。
除哔哩哔哩的固定 IPA URL 外，其他应用也均订阅各自的正式仓库，每小时检查更新。
订阅规则与在线验收见 [Cloudflare 软件源](distribution/source-aggregator/README.md)。

2026-10-12 按用户要求将本地 OTA 固定入口升级到 1.0.14（15），使用已通过 GitHub Actions
的正式 Release 产物进行 Ad Hoc 签名，保留 1.0.0 兼容基线及原升级身份。
已核对 HTTPS 固定入口、manifest、安装页和完整 IPA 下载；签名包为 14,839,527 字节，
SHA-256 为 `5c328d245e765930ff5ad38f46f66e51a82e0939cdbc8e9378112c11d277350e`。
GitHub Release 保留原未签名产物。真机覆盖安装与数据保留未在本次验证；
实测记录见 [OTA 发布凭证](docs/plans/evidence/ota-publication-20261012.json)。

2026-10-12 后续发布 1.0.15（16）：软件源同步及更新操作统一为搜索页的胶囊样式，
隐藏搜索标签但保留实现；补齐 523 条简体中文翻译，覆盖界面、动态提示、通知和快捷指令。
最终提交通过本地构建、中文更新管理器回归及模拟器界面验收（含深色和最大辅助字体），
GitHub Actions 构建与标签发布均成功。相同 CI 产物完成 Ad Hoc 签名及 OTA 发布，
固定入口、manifest、安装页和完整 IPA 下载核验通过。签名包为 14,855,845 字节，
SHA-256 为 `f3ed710e2c1a071a573885d12dde37abf428fb571b5c7ddadff7bfa3529cc7bd`。真机覆盖安装未在本次验证；
实测记录见 [1.0.15 发布凭证](docs/plans/evidence/ota-publication-1.0.15-20261012.json)。

2026-10-12 后续发布 1.0.16（17）：旧签名包与未签名包改为在安装结束时一起清理，
服务器安装以进度出现后消失或归零为清理信号，配对安装以成功返回为信号；
待安装或明确报错时保留文件，最新签名包始终保留供重试。手动签名的原包删除也延后，
待清理记录支持重启后重试及重新签名。安装清理模拟器回归、OneView 回归与本地构建通过，
GitHub Actions 构建及标签发布成功，同一 CI 产物完成 Ad Hoc 签名和固定 OTA 发布。
已核对 Release 附件、固定入口、manifest、版本及完整 IPA 下载；签名包为 14,861,457 字节，
SHA-256 为 `57b2262cf2d0ec0847930473fe1db18a2e98ba327eeedb4728df0422567bcfbc`。
进度消失仍不能证明新版实际安装成功；真机覆盖安装未在本次验证。
实测记录见 [1.0.16 发布凭证](docs/plans/evidence/ota-publication-1.0.16-20261012.json)。

2026-10-12 后续发布 1.0.17（18）：单个更新与 Update All 复用已下载的同一软件源订阅版本，
优先直接安装签名包，未签名包继续签名安装，仅缺少对应文件时重新下载。
安装任务按队列串行执行并去重；安装未完成时仍保留包和重试入口。
更新包匹配、生产签名安装队列与 OneView 模拟器回归及本地构建通过，
GitHub Actions 构建和标签发布成功。Release 下载校验通过，同一 CI 产物完成 Ad Hoc
签名和固定 OTA 发布；固定入口、manifest、包内版本及完整下载 SHA-256 核验通过。
签名包为 14,865,380 字节，SHA-256 为
`3607856cc350848a501bd355423d1288cc1346e74d9baeef43ac69c553084074`。
真机覆盖安装与数据保留未在本次验证；
实测记录见 [1.0.17 发布凭证](docs/plans/evidence/ota-publication-1.0.17-20261012.json)。

2026-10-12 后续发布 1.0.18（19）：可用更新中的每个 App 卡片显示软件源当前版本的完整更新说明，
保留多行内容和段落；缺失或仅空白时显示“暂无更新说明”。版本变化位于卡片底部，
辅助大字体下更新按钮移到应用信息下方。生产卡片的 375pt 布局、深色模式及最大辅助字体验收通过，
完整应用完成隔离的模拟器构建与启动，本地 iOS Release 构建通过。
GitHub Actions 构建和标签发布成功，同一 CI 产物完成 Ad Hoc 签名与固定 OTA 更新；
已核对 Release 附件、固定入口、manifest、包内版本和完整 IPA 下载。签名包为 14,869,358 字节，
SHA-256 为 `ab263bb87817b2e0b9d39710fecc4b75441b982ac719099c4fec882bbcdf47fc`。
真机覆盖安装与数据保留未在本次验证。
实测记录见 [1.0.18 发布凭证](docs/plans/evidence/ota-publication-1.0.18-20261012.json)。

2026-10-12 后续发布 1.0.19（20）：添加 GitHub 订阅支持多选同仓库的 IPA，每个附件分别配置
后续匹配规则并建立独立订阅、同步状态和版本历史。宽泛规则匹配多个附件时禁止解析；
批量添加途中失败可只重试剩余项目，订阅列表显示规则以区分同仓库的变体。
批量订阅、订阅身份和更新管理器回归通过；生产表单的多选、规则编辑、冲突提示及两个订阅的
创建完成模拟器验收，完整应用模拟器构建与启动、本地 iOS Release 构建通过。
GitHub Actions 构建和标签发布成功，Release 附件与校验和通过核验，同一产物完成 Ad Hoc
签名及固定 OTA 发布。固定入口、manifest、包内版本与完整 IPA 下载核验通过；签名包为
14,888,534 字节，SHA-256 为 `19aa8ebc277b09a71a19d1a1541616715c35d7864c1c3e0e348f97b2e0b39fb1`。
真机覆盖安装与数据保留未在本次验证。
实测记录见 [1.0.19 发布凭证](docs/plans/evidence/ota-publication-1.0.19-20261012.json)。

2026-10-12 后续发布 1.0.20（21）：移除更新页检查按钮和软件源卡片上的同步胶囊，
保留两个页面的下拉刷新及软件源管理入口，清理按钮留白并将重试提示改为下拉操作。
完整应用模拟器构建与启动、两个页面截图验收、深色大字号软件源布局核验、
更新管理器回归及本地 iOS Release 构建通过。
GitHub Actions 构建和标签发布成功，Release 附件及校验和通过核验，同一 CI 产物完成
Ad Hoc 签名与固定 OTA 发布。固定入口、manifest、包内版本及完整 IPA 下载核验通过；
签名包为 14,871,080 字节，SHA-256 为 `b7676c2e6f89f943a4e70ee6ea8ea0c176a5428c51069a927f387570a8596dc3`。
真机覆盖安装与数据保留未在本次验证。
实测记录见 [1.0.20 发布凭证](docs/plans/evidence/ota-publication-1.0.20-20261012.json)。

The installed 1.0.0 release is this project's upgrade baseline. The private
configuration now uses `compatibilityIpa` plus `compatibilityIpaSha256`, with
`firstInstall` removed. Preserve that signed IPA and do not reuse another app's
installation baseline.

OneView keeps a signed archive in the Install state until an installation is
confirmed. Server-based OTA requests cannot confirm completion and keep the
retry action available. The state regression checks can be run on macOS with:

```sh
xcrun swiftc Feather/Utilities/OneViewPhase.swift Tests/OneViewPhaseRegression.swift -o /tmp/signos-phase-regression
/tmp/signos-phase-regression
xcrun swiftc Feather/Utilities/DeviceInstallationSnapshot.swift Tests/DeviceInstallationSnapshotRegression.swift -o /tmp/signos-device-status-regression
/tmp/signos-device-status-regression
rm /tmp/signos-phase-regression /tmp/signos-device-status-regression
```

Installation cleanup regression uses the production retention policy and storage
deletion code with isolated Core Data and temporary package files. It verifies
retention before progress starts and while it is active, cleanup on disappearance
or zero after progress starts, persisted retry plans, removal of package files and
metadata, and both automatic replacement and manual imported-package deletion:

```sh
python3 scripts/test_install_cleanup_simulator.py <SIMULATOR_UDID>
```

**Replace Old Versions** now cleans up the old signed package and its imported
package together at installation end, rather than at signing completion. Paired
installation uses its successful return; server installation uses observed
progress disappearing. The latter does not verify the installed version. Failed
or pending attempts retain packages until that signal, and the new signed package
remains available for retry after cleanup. **Delete After Installation** replaces
the manual signing option's former immediate deletion behavior.

The source identity regression covers URL migrations, unrelated sources and
legacy URL-only metadata, including the official Yao source move. During update
checks, URL-only records are linked to the source's stable ID and subscription ID
while retaining their **local** version. This repair also runs for devices whose
`cloudSourceMigration.v2` flag is already set. Only the known official old/new
URLs and official repository ID are accepted without stored identity.

Updates reports source fetch, missing association and ambiguous subscription
failures as an incomplete check; it does not show or notify “All Apps Up to Date”
for an incomplete check. Pulling down on the Updates tab synchronizes all subscribed sources with uncached HTTP 200
responses, publishes the source browsing cache, then compares versions from that same snapshot.
For sources with saved management credentials, this update check first starts remote synchronization and
clears GitHub release caches and waits for parsing to finish; remote failures remain visible
as an incomplete check.
Cancelled checks retain pending updates and leave the source cache and completed-check date
unchanged; they do not start automatic downloads and can be retried by pulling down again.
The Updates tab has no separate Check button. Source cards have no Sync capsule.
Pull down on the Sources tab to immediately synchronize enabled sources with saved management
credentials, wait for remote parsing, then reload the catalogs without the local HTTP cache.
Static sources and sources without management credentials reload their published catalogs directly.
Synchronization and catalog errors appear on the Sources page; failed catalog requests retain the
last successful data. Repeated pulls share the active task, which continues across tab changes.
This action refreshes source browsing data without starting automatic app downloads or signing.
Open a source card to manage its source.

The source refresh regression runs the production view model, synchronization and HTTP clients
with isolated Core Data, in-memory credentials and controlled HTTP responses. It covers ordering,
enabled/credential rules, cancelled waiters, repeated pulls, errors, retained data, deletion and retry:

```sh
python3 -B scripts/test_source_refresh_simulator.py <SIMULATOR_UDID>
```

Source fetch failures report their actual error (including HTTP status) without treating the source as removed.

The production update manager and Core Data metadata writer regression covers
the museum 1.1.2 → 1.1.3 case, repeated checks, subscription variants, holds/skips,
all-source synchronization before comparison without duplicate requests, request/task
cancellation, HTTP/JSON failures, removed sources and successful retry:

```sh
python3 scripts/test_update_manager.py <SIMULATOR_UDID>
```

The pure repository identity regression runs with:

```sh
xcrun swiftc Feather/Utilities/SourceRepositoryIdentity.swift Tests/SourceRepositoryIdentityRegression.swift -o /tmp/signos-source-regression
/tmp/signos-source-regression
rm /tmp/signos-source-regression
```

## Contact

Questions, feature ideas, anything else: **[@ihateios on Telegram](https://t.me/ihateios)**

## Thanks

This fork is maintained by [@zh0ngtian](https://github.com/zh0ngtian), based on
SignOs by [@ihateios](https://github.com/ihateios). It's built over the open source
[Feather](https://github.com/claration/Feather) project, so special thanks to
[claration](https://github.com/claration), [Nyasami](https://github.com/Nyasami) and
[llsc12](https://github.com/llsc12) for the foundation they built.

### 应用页合并与跨源更新（1.1.0 / 22）

资源库与更新合并为应用页，每个 Bundle ID 一张卡片，按最近成功签名包展示当前版本。
启用源共同选择较新版本，同版本优先当前或已选择来源；手动包和源包可共存。
软件源开关保留本地包，禁用立即重算候选并取消该源排队与下载任务；签名中的任务
保留结果且不继续安装，已发起安装保留既有流程与重试。删除远端订阅仅清理该订阅
对应包，正在使用的包延后清理。更换证书提供单个与批量入口，核对实际签名身份，
不改变版本计数；移除证书资料前保存可验证身份。详细规则和验收见
[应用页合并方案](docs/plans/application-tab-merge.md)。

新增纯 Swift 回归可按手动回归工作流执行：AppVersion、SigningIdentity、
MachOEntitlements、SourceAccess 和 SignedSchemaMigration；现有更新、签名队列、
下载和安装清理回归已扩展到跨源、禁用与缓存场景。

博物女神的 App 与 Widget 通过共享组交换刷新结果；重签时还须同步两端运行配置，
仅向签名中加入权限不足以保证小组件可用。具体规则见
[共享组适配](docs/plans/museummuse-shared-group.md)。本地回归：

```sh
xcrun swiftc Feather/Utilities/MachOEntitlements.swift \
  Feather/Utilities/MuseumMuseAppGroupSigning.swift \
  Tests/MuseumMuseSigningRegression.swift -o /tmp/signos-museum-group-regression
/tmp/signos-museum-group-regression
```

2026-10-12 发布完成 1.1.0（22）：实现提交 `bf1cc03a4a62c4a0ac429ed7b8e128934cad8d8d`
的 [iOS Build Check](https://github.com/zh0ngtian/SignOs/actions/runs/38251330899) 与
[标签发布工作流](https://github.com/zh0ngtian/SignOs/actions/runs/38252981196) 均成功，
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.0) 三个附件完整，
元数据与 SHA256SUMS 与该提交的 CI 产物一致。同一产物完成 Ad Hoc 签名及固定 OTA 更新，
保留 SignOs 自身 Bundle ID、实际签名 App ID 和钥匙串权限兼容基线。固定安装页、JSON、
manifest（构建号 22）、HEAD 及完整下载 SHA-256 验收通过。签名包大小为
14939371 字节，SHA-256 为 `9029841f440053c5a3ec81b46b235aecdd42a97c531da1ab3f9ea7dcfbcc7872`。
本次真机不可用，本地功能和界面在模拟器验收，未证明真机覆盖安装及数据、钥匙串保留。
发布凭证见 [1.1.0 OTA 核验](docs/plans/evidence/ota-publication-1.1.0-20261012.json)，
界面验收见 [模拟器记录](docs/plans/evidence/apps-merge-ui-20261012/verification.json)。

### 发布协调本机部署与批次恢复（1.1.2 / 24）

2026-10-13：独立协调器 0.1.3 已部署为本机登录启动的 LaunchAgent；通用规则继续维护在
canonical 全局 AGENTS.md，项目配置和恢复命令见 [发布协调说明](docs/release-coordination.md)。
不同仓库、应用或服务、环境独立协调；SignOs 批次统一完成 GitHub Release 和固定 OTA。

原 1.1.1（23）冻结批次在 CI 成功后因 `gh run download` 不支持 `--clobber` 失败，
保留原批次、提交、构建与诊断。关联修复批次 `bcf7951a-fc48-41bc-aaf3-3ea101335ad8`
继承原任务，修复产物下载并分配 1.1.2（24），最终提交为
`3884f1f38e844d506d0b121bb94ee262f845984f`。
[main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38287059977) 和
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38288244949) 均成功；
本批只做一次合并后的本地构建及一次正式 main 构建，标签复用同一 IPA。
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.2) 三个附件已逐字节
核对同批次 CI 产物；同一未签名 IPA 完成 Ad Hoc 签名并更新
[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)。
固定入口、manifest 构建号 24、包身份、完整 HTTPS 下载及 SHA-256 独立回验通过。
签名 IPA 大小 14939279 字节，SHA-256 为
`2a0177b93024a6ef7bebac161557dc55bd6be42c3a578a4a7e2a1a1626cf3694`。

原任务为 `recovered`，修复任务为 `complete`，共同读取成功子批次的凭证；原批次仍为
failed。公开字段、CI run、产物散列及耗时分布见
[共同发布凭证](docs/plans/evidence/release-batch-1.1.2-20261013.json)。
本次改动为发布基础设施及其验证输入，未执行真机覆盖安装与数据保留验收。

### 软件源安装按钮统一（1.1.3 / 25）

2026-10-13：未下载与已有签名包待安装的“安装”按钮共用灰底、主题色文字的胶囊，
颜色、内边距和至少 44pt 点击高度一致；点击仍分别执行获取包与直接安装。
浅色、深色及大字号的生产组件模拟器截图验收和 6 项安装状态回归已通过。

原始开发提交 `0edc9c3039b8b553a1816522bcc3f4c60862f20f` 经协调器整合后，
因本机 LicensePlist 和 IDevice 缓存缺失产生两次 prepare 失败；按原固定依赖校验和
恢复后，关联子批次 `e0ee500e-cc0d-4ec7-ba7d-dae6e30a35a8` 完成本地 Release
构建与发布回归，冻结提交 `a63cba491b3d2ac611f7de9cb15a7aec07d8d312`。
[main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38331953189)与
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38332679878)均成功，
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.3)附件与同批次 CI
产物校验通过，同一产物完成 Ad Hoc 签名和固定 OTA 发布。

[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、
manifest、版本 / 构建号、完整下载和独立验签通过；签名包 14,939,189 字节，SHA-256 为
`67f9e1157501914f3adcd48888278aa0783cb6c33a7e9f66b4e7ec1a63484e53`。
原始任务为 recovered，两次失败批次及诊断保留。真机覆盖安装与数据保留未验证。
[共同发布凭证](docs/plans/evidence/release-batch-1.1.3-20261013.json)记录参与提交、
恢复链、冻结提交、两个 workflow run 和双渠道验收结果。

### 可更新页跨版本日志与发布时间（1.1.5 / 27）

2026-10-13：可更新卡片列出当前来源版本之后、目标版本以内的全部来源日志，
按版本从新到旧排列，沿用现有分隔线；每条软件源右侧显示该版本发布时间。
缺失日期或日志有明确占位，旧格式单版本源保持可用。软件源页面发起更新时复用
匹配的已检查候选，保留跨版本日志。更新管理器回归、完整模拟器构建及浅色、深色、
大字号界面验收通过，记录见 [界面验收](docs/plans/evidence/update-history-20261013/verification.json)
和 [入口回归](docs/plans/evidence/update-history-20261013/candidate-preservation.json)。

初版 1.1.4（26）与入口修复 1.1.5（27）由协调器分别冻结并完成双渠道发布，
凭证见 [1.1.4](docs/plans/evidence/release-batch-1.1.4-20261013.json)
和 [1.1.5](docs/plans/evidence/release-batch-1.1.5-20261013.json)。最终冻结提交
`b1a460ba3b65632d62b951ab61264c76f39a7ba4` 的
[main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38371208139)、
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38372584110)均成功，
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.5)附件与同提交的 CI 产物一致；
[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、manifest、包版本与构建号、
完整 HTTPS IPA 下载及 SHA-256 校验通过。签名包 14945639 字节，SHA-256 为
`45b6c92b00c75ea70db146a380ae8cbe990ce5f1e30e7e0820570d246af68462`。本次功能按模拟器范围验收，未验证真机覆盖安装及数据保留。


### 软件源添加与管理入口收敛（1.1.7 / 29）

2026-10-13：添加页仅负责通过公开 URL、导入或推荐源添加；需要管理时进入已添加源的
设置填写 Token。普通静态源通过公开健康接口识别后隐藏齿轮；管理页移除“订阅到 SignOs”、
“分享软件源地址”和二级“软件源设置”。源卡片可长按移除并二次确认。管理能力识别、订阅、
源访问回归与浅色/深色/最大辅助字号的完整模拟器界面验收通过，见
[界面记录](docs/plans/evidence/source-management-entry-20261013/verification.json)。

错误 SHA 登记通过协调器 0.1.4 的显式更正恢复，原记录保持不变；1.1.6（28）的正式构建
实际成功，但查询 GitHub 状态时遇到 EOF 导致批次停止。关联修复增加只读查询的有限重试，
25 项发布回归与独立复查通过，以更高版本 1.1.7（29）交付。冻结提交
`f8db33d0e87feee4bac4bfbdbc4408d43b561137` 的
[main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38379410304)与
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38380555679)均成功；
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.7)的 IPA、元数据和
SHA256SUMS 核对通过，更新日志已使用中文列出本版实际变化。

[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、manifest、
包版本/构建号及完整 HTTPS IPA 独立回验通过。签名包 14,938,624 字节，SHA-256 为
`6a895c075c342c091317886876556479b270df9c2813032ab78084f452c11ee3`。
四个关联任务共用 [成功子批次凭证](docs/plans/evidence/release-batch-1.1.7-20261013.json)，
历史失败批次和产物保留。验收范围为本地回归与模拟器，未执行真机覆盖安装及数据保留验收。


### 日志查看与导出发布核验（1.1.8 / 30）

2026-10-13：新增「设置 → 日志」，支持诊断与活动记录查看、搜索、级别筛选、完整详情复制和
当前结果文本导出。日志本机限量保存，凭据脱敏，旧活动只迁移一次，清空操作保留原活动页。
日志核心严格 Swift 6 回归、真实下载管理器回归、完整模拟器构建和页面验收通过。
[正式 main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38396474062) 与
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38397939670) 均成功，
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.8) 三个附件已核对并填写具体中文更新说明。
固定 OTA 页面、manifest、完整 IPA 的版本 1.1.8、构建号 30 与 SHA-256 已在线回验。
[共同批次凭证](docs/plans/evidence/release-batch-1.1.8-20261013.json) 记录冻结提交及两渠道结果。
功能验收使用 iPhone 17e / iOS 26.5 模拟器；本次没有进行真机覆盖安装或数据保留验收。


### 应用页下拉刷新取消修复（1.1.9 / 31）

修复应用页下拉检查更新时，页面检查状态变化导致刷新任务被取消、显示「更新检查已取消」并保留旧版本结果的问题。
刷新动作直接引用原有共享管理器，继续等待现有检查流程；进度显示、同步顺序和取消传播保留。
最新代码在 iOS 27 模拟器完成修复前/后对照，并以合成本地 1.1.3 记录取得真实软件源中的 1.1.8 候选；
更新管理器回归、Debug 与设备 Release 构建、发布合同检查及独立审查通过。

协调器以 1.1.9（31）完成双渠道交付：冻结提交 `7017b01af342d386e13c4556ffbfd2c6d1c856ed` 的
[main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38430616460)与
[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38432787151)均成功，
[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.9)附件匹配同提交的 CI 产物。
[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、manifest 及完整 IPA 已回验；
Ad Hoc 签名包为 14,986,999 字节，SHA-256 `c5e2c277869a8f1276d906ec1da7f39452aa19d8f401d30bbe9148db4c394a1a`。
现有软件源已同步到 1.1.9（31），使用中文更新说明，未新增签名包归档渠道。
[发布凭证](docs/plans/evidence/release-batch-1.1.9-20261014.json)记录实际验收范围；未进行真机覆盖安装和数据保留验收。


### 2026-10-14 应用刷新任务归属修复

1.1.11（构建 33）将更新检查交给管理器持有，页面重绘或切到软件源、设置后仍会完成检查。
连续下拉等待同一次检查；普通后台检查进行时的手动刷新会在结束后补做远端同步。
在 iOS 27 模拟器的 SDK 26.5 兼容控制场景中验证连续下拉与切页，三个场景均成功完成 7 个远端同步任务。
正式 Xcode 26.6 / iOS 26.5 SDK 的 main 与标签工作流成功，GitHub Release 和固定 OTA（1.1.11/33）共同交付，完整下载及签名回验通过。
软件源同包同步现会更新已编辑的日志，40 项服务回归及真实 HTTPS 中文日志回验通过；历史和已验证包散列保留。
详情与实际范围见[实施及验收记录](docs/plans/owned-update-refresh.md)和[共享发布凭证](docs/plans/evidence/release-batch-1.1.11-20261014.json)。

### 2026-10-14 应用按软件源更新时间排序

1.1.12（构建 34）将应用 Tab 改为按软件源当前版本的发布时间从新到旧排列，全部、可更新、待安装和搜索结果共用顺序。多源应用取启用且未删除订阅的当前候选中最新的发布时间；不使用本地导入、重新签名或历史旧版本日期。缺少日期的应用置后，同日期按名称和 Bundle ID 稳定排列。
模拟器完整应用构建、启动及真实更新管理器排序回归通过，覆盖已是最新版、暂停更新、多源刷新、来源关闭和删除订阅。
冻结提交 `1697e4fcc63020597e0a95662a8244f45344c3ec` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/38503192501)与[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/38503970102)均成功；[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.12)附件与同提交 CI 产物一致。
[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、manifest、版本与完整签名 IPA HTTPS 下载回验通过，签名包为 14,991,846 字节，SHA-256 `0d35f323fab3dd09a99ff1ea591e15c842b5a8d6d33aefa14696f298c3eef2b2`。
现有软件源同步到 1.1.12（34），本版具体中文日志和原 CI IPA 完整散列已通过实际客户端 User-Agent 的 HTTPS 回验。
[共同发布凭证](docs/plans/evidence/release-batch-1.1.12-20261014.json)保留实际验证结果；本次未进行真机覆盖安装和数据保留验收。

### 2026-10-14 软件源主动启用与禁用

1.1.13（构建 35）补齐软件源卡片长按菜单的“启用软件源”／“禁用软件源”，菜单根据当前本机状态切换。已有禁用状态保留，升级后可直接长按启用，无须删除后重加；重新启用自动检查更新，禁用保留本地包，移除确认入口仍在。辅助功能提示补充了长按操作说明。

本地模拟器和 iphoneos Release 构建、SourceAccess 与安装阶段回归、独立复核通过；iOS 27.0 模拟器验收了两向切换、状态提示和重启持久化。批次 `bebb8e35-503f-4094-a455-40275d736f19` 的冻结提交 `769df76610e881971fa3a974a3caa24e39c80db0` 已通过 main 构建与整个标签工作流，并完成 GitHub Release / OTA 同产物发布、完整下载及独立验签。固定入口、manifest 和 Release 附件再次回验一致；真机覆盖安装与数据保留未验证。详见 [1.1.13 批次发布凭证](docs/plans/evidence/release-batch-1.1.13-20261014.json) 和 [菜单验收记录](docs/plans/evidence/source-enable-menu-20261014/verification.json)。

2026-10-14 补齐 1.1.13 的具体中文更新说明：原自动发布只有英文模板与 OTA 批次说明，中文变更未同步到发布渠道。现已修改本版 GitHub Release 正文并同步现有软件源订阅，普通与兼容清单的客户端 User-Agent 回验通过；原 IPA 摘要、下载地址、应用元信息和验包信息保留，版本与标签未变。OTA 批次说明本次未修改，日志输入及发布校验机制待确认后调整。

### 中文更新日志发布门槛

SignOs 发布任务必须在 ready 的验证 JSON 中填写具体中文 releaseNotes；所有参与任务都需要提供，缺失、纯英文或已知笼统占位会在版本分配和构建前报错。日志随冻结提交保存在 .release-notes.json，CI 产物与 build-metadata.json 绑定其 SHA-256。GitHub Release、OTA 共用同一变更日志，软件源从 Release 同步；实际日志不符时，即使 IPA 校验命中缓存，也不能验收完成。暂存包恢复同样在渠道激活前校验日志。填写格式与验证命令见 [发布协调说明](docs/release-coordination.md#中文日志必填与冻结)。

### 2026-10-14 中文日志强制发布验收

1.1.15（构建 37）启用具体中文日志必填门槛：所有参与任务必须提供 releaseNotes，缺失、纯英文或已知占位在版本分配与构建前阻止发布。冻结日志与任务、版本和 CI 散列绑定，GitHub / OTA 共用中文变更，实际日志不符不能借助 IPA 缓存通过；暂存恢复先校验日志再激活固定渠道。

41 项回归及独立复核通过；批次 ec25ba0f-26fd-4afe-b621-f0447a203647 的冻结提交 e0d40bebb4688199a220572ad61ae54262f1f189 已完成本地 Release、main 构建、整个标签工作流及同产物 GitHub Release / OTA 发布。发布的 build-metadata.json 日志散列与冻结文件相同，实际 Release、OTA 和普通/兼容软件源日志均回验一致，软件源继续使用原正式仓库订阅。通用协调器服务未升级；本次未修改客户端运行行为，真机覆盖安装与数据保留未验证。详见 [1.1.15 批次凭证](docs/plans/evidence/release-batch-1.1.15-20261014.json)。

### 2026-10-17 应用页更新检查提示位置

1.1.18（构建 40）移除应用页筛选栏下方重复的进度提示，将“正在检查更新”显示在顶部下拉刷新图标下方，检查结束后一起收起。使用应用页局部刷新控件中的标签显示文字，避免 SwiftUI 隐藏原生标题；更新检查任务与刷新结束时机保持原有流程。

模拟器构建、设备版 Release 构建、更新检查调度回归、41 项发布相关回归和独立复查通过。iOS 26.5 模拟器通过受控原生刷新事件验证顶部文字可见及真实检查完成后收起；当前自动手势未触发下拉，未据此声称真实手势、真机覆盖安装或数据保留验收。具体范围见[控件验收记录](docs/plans/evidence/refresh-caption-20261017.json)。

冻结提交 `0037cfb7b2eb5dec2460e03560c91605bd292991` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39033872449)与[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/39034635357)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.18)附件与同提交 CI 产物一致。[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)、manifest、版本、中文日志及完整签名 IPA 的 HTTPS 下载与 SHA-256 回验通过。签名包为 15,748,420 字节，SHA-256 `8c87bf4d597719ee562b4562034bc3b4f17d0feb393abb918b7e9756b98b21a2`；详见[共同发布凭证](docs/plans/evidence/release-batch-1.1.18-20261017.json)。

### 2026-10-20 博物女神重签共享组修复

已发布 **1.1.19（构建 41）**，修复通过 SignOs 重签博物女神后 App 与 Widget 运行共享组不匹配、桌面持续显示占位的问题。适配仅作用于博物女神，签名前对齐两目标的授权共享组，保留既有签名包使用的组号，签名后拒绝共享配置不一致的包；具体合同见[共享组适配](docs/plans/museummuse-shared-group.md)。

冻结提交 `7caa5a8a47360c594a684b2e9b447e6b7e2ef9ff` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39353194554)与[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/39354106392)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.19)三个附件与同提交 CI 产物一致。同一产物完成 SignOs 自身的 Ad Hoc 签名、独立验签及[固定 OTA 发布](https://192.168.123.79:8769/channels/signos/current/install.html)，完整 HTTPS 下载、版本、manifest 与中文说明回验通过。签名包为 15,758,619 字节，SHA-256 `a02652bb53b59c4cf364c4008a7eb4a75820b0042ff788de53909010a3e197f4`；软件源普通与兼容 JSON 均已同步新版。详见[发布凭证](docs/plans/evidence/release-batch-1.1.19-20261020.json)。

本地回归、设备版构建和模拟器真实桌面刷新通过；真机测试服务认证被取消，用户明确要求继续发布，未将真机安装或桌面结果写成通过。更新 SignOs 后，需要重新签名并覆盖安装博物女神以应用修复；本次没有修改或发布博物女神客户端。

### 2026-10-21 每应用 Bundle ID、断点下载及本地包删除发布

已发布 **1.1.20（构建 42）**。应用详情支持本机保存 Bundle ID，默认原始标识符并可恢复；手动签名、自动导入、更新及换证书重签共用配置，克隆独立，手动自定义 ID 后仍按原始 ID 匹配软件源。此版本同时发布四路分段下载、暂停与持久化断点续传，以及应用页长按删除全部本地包、详情删除单个包；无法安全续传时需确认重新下载，待完成安装的包继续保留。

冻结提交 `59f743b291f3cc952d508ebbc86ea1d07a230f81` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39454887221)和[标签发布](https://github.com/zh0ngtian/SignOs/actions/runs/39456788042)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.20)三个附件与同提交 CI 产物一致。同一产物经 `--plan` 检查后完成 Ad Hoc 签名、独立验签及[固定 OTA 发布](https://192.168.123.79:8769/channels/signos/current/install.html)。固定安装页、manifest、版本、中文日志、完整 HTTPS 下载和 SHA-256 回验通过；签名包为 15,865,220 字节，SHA-256 为 `b183a2a19b5b28be5bb40b9e096123cb1951d6bc437e9aeb30f93478b5256edb`。现有软件源普通与兼容 JSON 均已同步新版及中文日志，订阅配置未更改，未上传签名包归档。详见[共同发布凭证](docs/plans/evidence/release-batch-1.1.20-20261021.json)。

功能验收覆盖完整应用模拟器中的默认值、编辑保存、重启恢复、手动签名读取与恢复原始值，生产签名/更新队列、数据库迁移、下载进程重启及本地包清理回归通过。本次未验证真机覆盖安装及数据、钥匙串保留。

### 2026-10-21 待安装本地包删除修复发布

已发布 **1.1.21（构建 43）**，修复列表显示“已安装”、但待安装保护记录导致无法手动删除本地包的问题。没有任务占用时，在普通删除确认后追加「放弃安装重试并删除？」；取消保留包和记录，明确确认且再次检查通过后才删除，并在删除成功后清理对应记录。其他应用、安装计划、软件源订阅和配置保留；下载、签名或安装任务占用时仍拦截，自动清理继续保护待完成安装的包。

冻结提交 `1fa5589ce8a174053db1808085872ea5da1d2c5f` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39461497023)和[标签工作流](https://github.com/zh0ngtian/SignOs/actions/runs/39463158030)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.21)附件与同提交 CI 产物一致。同一产物经 `--plan`、Ad Hoc 签名及独立验签后更新[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)。固定页面、manifest、中文日志及完整 HTTPS 下载回验通过；签名包为 15,873,297 字节，SHA-256 为 `07fd386c1a629d7ce84e55b3a328ce8e16f4b5363e07a7bf4d2533a746ea62f0`。现有软件源普通与兼容清单均同步到 1.1.21（43），订阅配置未更改，未上传签名包归档。详见[共同发布凭证](docs/plans/evidence/release-batch-1.1.21-20261021.json)。

生产保留策略、Core Data/文件回归、6 项 OneView 状态检查及完整应用模拟器验收通过，覆盖取消、任务重新开始、旧确认失效、共享输入隔离和失败重试。本次未执行或取消系统安装，未验证真机覆盖安装及数据、钥匙串保留。

### 2026-10-21 软件源签名安装与本机 Bundle ID 设置发布

已发布 **1.1.22（构建 44）**。每应用 Bundle ID 的唯一编辑入口统一到「软件源 → 软件源设置 → 本机 Bundle ID」，无需管理 Token，仅保存在本机，不修改远端软件源。签名页只展示目标 ID，签名成功关闭页面后继续安装本次输出包；原始下载包归入目标应用的本地包，避免重复待安装卡片。不同签名身份和克隆继续独立展示，原有软件源更新关联及安装重试保护保留。

冻结提交 `b6ac7fc8c0572825779c878f3e3d710064456ad8` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39558168058)和[标签工作流](https://github.com/zh0ngtian/SignOs/actions/runs/39559115253)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.22)附件与同提交 CI 产物一致。同一产物经 `--plan`、Ad Hoc 签名和独立验签后更新[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)。固定页面、manifest、版本、构建号、中文日志和完整 HTTPS 下载回验通过；签名包为 15,883,941 字节，SHA-256 为 `c2ef2dccbf4cee181e6b9c8a38168dcb2769c2b26fb3608e52b923f3db77c1ae`。软件源普通与兼容清单同步新版，未更改订阅配置或上传签名包归档。详见[共同发布凭证](docs/plans/evidence/release-batch-1.1.22-20261021.json)。

本地生产队列、更新、保留与删除、偏好及安装状态回归和完整模拟器验收通过；未验证真机覆盖安装及数据、钥匙串保留。首次预构建因不完整依赖缓存失败，原记录保留；缓存修复并通过标准构建后，由关联子批次完成发布，原任务状态为 recovered。

### 2026-10-21 软件源下拉立即同步发布

已发布 **1.1.23（构建 45）**。软件源页下拉现会先同步已启用且保存管理 Token 的远端软件源，等待解析完成后重新获取清单；静态源和无管理凭据的源直接读取已发布清单。页面显示同步进度与失败原因，清单失败保留上次成功数据；重复下拉共用同一任务，切页后继续执行。此操作只刷新浏览数据，不启动自动下载或签名。

冻结提交 `aea264e482ac02006a7e1a47b808a51919ead7af` 的 [main 构建](https://github.com/zh0ngtian/SignOs/actions/runs/39587727778)和[标签工作流](https://github.com/zh0ngtian/SignOs/actions/runs/39588859072)均成功，[GitHub Release](https://github.com/zh0ngtian/SignOs/releases/tag/v1.1.23)附件与同提交 CI 产物一致。同一产物经 `--plan`、Ad Hoc 签名及独立验签后更新[固定 OTA 安装页](https://192.168.123.79:8769/channels/signos/current/install.html)。固定页面、manifest、版本、中文日志和完整 HTTPS 下载回验通过；签名包为 15,888,128 字节，SHA-256 为 `956629ad28f6ec1310759d7d448de48316782f8ac6a7fec401828ef06954e5c7`。软件源普通与兼容清单均同步到新版，订阅配置保持一致。共同凭证见[发布验收记录](docs/plans/evidence/release-batch-1.1.23-20261021.json)。

生产软件源刷新、更新检查和调度回归、设备版 Release 与完整模拟器构建通过；完整应用通过受控原生刷新事件验证清单刷新完成。自动手势未证明真实下拉触发，本次未验证真机覆盖安装及数据、钥匙串保留。
