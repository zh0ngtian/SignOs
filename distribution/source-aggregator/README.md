# Cloudflare IPA 软件源

免费 Worker + SQLite Durable Object 保存订阅、版本、提取的应用图标及任务；Cron 每小时检查一次。解析 IPA 只读取 Range 片段。公开来源的用户下载直达原站；私有 GitHub 订阅的清单条目、受保护图标与代理下载均强制要求软件源管理 Token。客户端最低 iOS 17。

```sh
cd distribution/source-aggregator
npm ci
npm test
cd ../..
python3 scripts/cloud_source.py deploy --plan
python3 scripts/cloud_source.py deploy
python3 scripts/cloud_source.py status
```

部署复用本机 Wrangler 登录，私有管理凭据保存到 `~/.config/signos-source-aggregator/credentials.json`（0600）。不要提交此文件。管理 Token 写入 Worker Secret。默认使用公开 GitHub API；需要增加 GitHub 限额时，应另行授权并配置专用的只读 GitHub Token，不能自动上传本机登录凭据。用户明确授权后，可运行 `python3 scripts/cloud_source.py configure-github` 将本机 GitHub Token 写入这个 Worker 的 Secret，解决匿名 API 限流。

私有 GitHub 仓库订阅复用 Worker Secret 中既有的 `GITHUB_TOKEN`，该凭据须有目标仓库的读取权限。服务先读取仓库可见性，再通过 GitHub 附件 API 鉴权解析 IPA。缓存保存仓库可见性，旧缓存会在下次读取时补齐；手动同步仍会重新检查 Release，未变化的 IPA 复用已验证的解析结果。GitHub Token 只发往 `api.github.com`，CDN 跳转在服务端跟随且不带 Token；临时签名地址仅留在本次传输内存中，不写入订阅、备份或公开清单。

私有订阅首次解析后仍需管理员确认发布。**所有私有 GitHub 仓库订阅均强制仅编辑权限（管理 Token）可见**：
- **软件源清单**（`/sources/<id>.json`、`/source.json`、`/appstore`）：匿名请求仅返回公开应用（`Cache-Control: public, max-age=60`，`Vary: Authorization`）；携带有效 `Authorization: Bearer <管理 Token>` 时返回完整清单（`Cache-Control: private, no-store`，`Vary: Authorization`）；携带无效或已轮换 Token 时返回 200 公开清单并附带 `X-SignOs-Auth: invalid`（`Cache-Control: private, no-store`，不返回 304）。`?legacy=1` 兼容清单始终不包含私有应用。
- **私有代理下载**（`/downloads/<订阅 ID>/<附件 ID>/<文件名>`）：强制校验 `Authorization: Bearer <管理 Token>`，未带或无效 Token 一律返回 401（不泄露订阅存在性）。此接口只代理已发布订阅记录中的对应 IPA，不接受自定义仓库、附件或目标 URL；未确认、已删除订阅以及未保留的附件返回 404。
- **私有应用图标**（`/app-icons/<PNG-SHA256>.png`）：被已发布公开版本引用的图标保持匿名公开可读（`public, max-age=31536000, immutable`）；仅被私有或待确认订阅引用的图标须携带有效管理 Token 才返回（`Cache-Control: private, no-store`，`Vary: Authorization`），未授权返回 404。
- **客户端配合与上线顺序**：新版 SignOs 客户端在拉源、检查更新、分段下载与加载受保护图标时，仅对已保存管理 Token 域名的 HTTPS 受控路径附加 `Authorization`（跨域/降级重定向自动剥离），私有图标不写入持久化磁盘缓存，退出管理或 Token 失效时自动清理缓存并刷新清单。上线时须先发布新版 SignOs 客户端，再部署此 Worker 服务。

代理支持 GET、HEAD、单区段 Range、If-Range 和条件请求，直接流式传输而不缓存完整 IPA；解析所用的尾部 Range 按附件大小换算为明确起止字节，兼容 GitHub CDN 的 501 限制。每次下载重新获取 CDN 地址，支持后续重试与续传。响应不公开临时 Location、Token 或上游 Cookie，且使用 `Cache-Control: private, no-store` 与 `Vary: Authorization`。私有 IPA 下载流量经过 Worker。公开仓库及直接 IPA URL 保留原下载路径。以下为 2026-10-20 初版公开代理方案的历史验收快照；当前生效契约为上述强制管理 Token 权限模式。

2026-10-20 本地隔离 workerd 连接真实 `Roxbili/dilidili` 仓库完成验收：49 项回归与 Worker 打包预检通过；三轮首次同步 5.623～14.778 秒，同包手动同步 1.174～1.916 秒。元信息与图标解析共 8 个 Range、565,132 字节，原 IPA 为 278,097,777 字节；通过匿名代理分段下载的完整 SHA-256 与 GitHub Release 一致。此为本机网络测量，不是线上部署后的客户端耗时；该次本地验收未部署、未修改现有订阅，未改动或构建客户端。

下载超时的 `details` 只记录请求阶段、主机名、字节区段及耗时，区分 GitHub 附件 API、CDN 连接与区段正文读取；不保存签名查询参数、Token 或上游错误原文。

2026-10-20 已部署私有附件公开代理与安全超时诊断，代码提交为 `ff05eadf33416392ce07b687fadb236d4e619a31`，Worker 版本为 `1ce8a782-7b62-4f42-8ab1-ada538eb3dd2`，每小时 Cron 保持不变。51 项服务回归通过。线上重测首次解析 7.187 秒（服务端任务 6.326 秒）；同包同步的服务端任务为 0.995～1.114 秒，本机 HTTPS 请求与公开软件源读取合计 8.235～9.265 秒，不能直接当作 iPhone UI 耗时。首次回验的下载超时记录保留，后续重测成功。

线上匿名 GET、HEAD、尾部 Range 和所有公开清单入口通过；经代理分段下载的 278,097,777 字节完整 IPA 与 GitHub Release 的 SHA-256 一致。临时订阅已清理，原 7 项订阅的配置、当前版本、历史及展示信息完整保留。本次仅部署服务，未构建或发布 App，客户端无需更新。详见 [线上部署验收](../../docs/plans/evidence/private-source-proxy-deployment-20261020.json)及[首次超时记录](../../docs/plans/evidence/private-source-proxy-deployment-20261020-attempt-1.json)。

新服务不使用旧 `yao-app-source` Worker 或 R2。

公开入口为 `/sources/yao.json`，兼容 `/source.json`、`/appstore`；`/health` 为探针。管理接口使用 `Authorization: Bearer <管理 Token>`。新增与配置编辑需携带 `/api/catalog` 的当前 `revision`；冲突返回 409。Token 轮换后旧 Token 立即失效，CLI 的私有凭据也需更新。

GitHub 订阅按 Release 发布时间从新到旧查找，在 tag 前缀、预发布及 IPA 文件名匹配规则内选择最新含匹配 IPA 的 Release。`tagPrefix` 沿用字符串格式，支持用 `|` 分隔多个字面前缀，例如 `build-|v` 接受这两种标签；留空接受所有标签，非空规则不允许出现空分段。正式版和预发布版在允许范围内统一按发布时间排序，不按版本号或标签类型优先。只有 APK、没有附件或 IPA 文件名不匹配的版本会跳过；选定版本包含多个匹配 IPA 时仍要求选择或收紧规则，不会退到更旧版本。扫描最多 10 页、每页 100 条；超出扫描或响应限额仍明确报错。

`/api/discover` 在未指定 `assetPattern` 时会按 Release Tag 的应用前缀分族，返回每个 tag 族最新一条含 IPA 的 Release 附件，并在候选条目上附带推导出的 `suggestedTagPrefix`（如 `quantumult-x-v1.9.0-b973` → `quantumult-x-`，纯版本号 tag 如 `v1.98.26` 返回空字符串）；客户端多选勾选后自动为每条独立订阅填充各自的 `tagPrefix` 与 `assetPattern`（并可手动调整）。同步任务仍使用单订阅精确匹配逻辑，互不影响。

GitHub 订阅的公开清单、兼容清单和管理接口优先使用各版本自己的 Release Tag。例如 iCTRL 的 `v1.98.26` 显示为 `1.98.26`，即使 IPA 内部版本一直为 `1.0.0`。支持带 `v` 或 `V` 的版本、点分数字版本、常见项目或平台前缀（如 `u4-v2.6.2.7`），保留预发布和构建后缀。缺少可解析版本的标签（如 `latest`、`build-<提交散列>`、纯构建序号）沿用 IPA 的 `CFBundleShortVersionString`。直接 IPA 地址订阅始终使用包内版本，构建号始终取自 IPA。

服务在生成响应时计算版本，已有订阅无需重新添加。当前版本和历史版本分别解析，已校验的 GitHub 历史导入记录缺少 Tag 时从附件地址读取。原始 IPA 版本保留在 `inspection.metadata.version` 和导出备份中。此规则不修改安装包、历史记录或本机已保存的来源版本。若仓库 Tag 版本低于旧的本地来源版本，客户端仍按版本大小判断更新。

2026-12-28 已部署 Tag 优先规则，代码提交为 `f305d6ffe079adda7942b696cb11f59c0e21f4d3`，Worker 版本为 `9d3173a8-badb-4027-9bea-1270d2a53579`。53 项本地回归通过。线上普通清单的 12 个应用、兼容清单的 4 个应用和管理接口一致，当前及历史共核对 86 条版本记录。iCTRL 显示为 `1.98.26`，IPA 内部版本仍为 `1.0.0`，完整下载的 SHA-256 与 GitHub 附件一致。图标、私有附件 Range 下载和健康检查通过，原订阅、历史及每小时调度保留。

直接 IPA 地址订阅首次成功解析后，地址未变的手动同步、重试和每小时自动同步只检查文件是否可访问：优先 `HEAD`，服务器返回 405/501 时改用 `GET Range: bytes=0-0`，收到响应后立即取消正文，兼容忽略 Range 的文件服务器。不会比较 ETag 或文件大小来重新解析，现有版本、图标、SHA-256 和历史保持不变；文件失效时报告失败并保留已发布包，临时故障沿用重试机制。首次订阅或当前包地址与配置地址不同，仍完整解析元信息与图标。同一地址的内容替换不会自动更新源中的版本信息。

2026-10-11 已部署此行为，40 项服务回归通过；线上立即同步后，哔哩哔哩检查成功且原解析记录、当前包和历史完整保留，其余仓库同步也成功。真实 HTTPS 清单、IPA HEAD 与单字节 Range 下载的结果见 [验收记录](../../docs/plans/evidence/url-availability-sync-20261011.json)。

软件源使用 iOS 27 App Store 图标；公开清单中的图标 URL 带资源版本，客户端刷新源时会更新已保存的图标 URL。资源出处及更新方式见 [assets/README.md](assets/README.md)。

旧客户端使用 `/sources/yao.json?legacy=1`，只返回标记为默认的原有应用变体，避免同 Bundle ID 的签名/未签名包被混用。旧家中 HTTPS 入口在迁移验收后以 302 指向这份兼容清单，旧文件留存用于回退。

最新包迁移使用 `python3 scripts/migrate_cloud_source.py --plan` 和对应实际命令，每个应用只读 `versions[0]`，不导入原历史记录。该工具是原始归档迁移工具；当前仓库订阅已建立，重跑迁移时加 `--skip-bundle com.signos.app --skip-bundle vip.loock.codexmobile --skip-bundle tech.zh0ngtian.MuseumMuse`，避免另建归档订阅。图片和展示信息保留，元信息始终由 Range 解析产生。

2026-10-11 按用户要求，除哔哩哔哩保留固定 IPA URL 外，其余应用均订阅各自的正式 GitHub 仓库，沿用每小时 Cron：

下表为当前订阅配置；博物女神的双前缀规则于 2026-10-20 更新。

| 应用 | 仓库 / 来源 | tag 前缀 | IPA 匹配 | 包含预发布 |
| --- | --- | --- | --- | --- |
| SignOs | `zh0ngtian/SignOs` | `v` | `SignOs.ipa` | 否 |
| Codex Mobile | `zh0ngtian/codex-mobile` | 无 | `CodexMobile-*-unsigned.ipa` | 否 |
| 博物女神 | `zh0ngtian/DailyMusuem` | `build-` 或 `v`（配置值 `build-\|v`） | `MuseumMuse-unsigned.ipa` | 是 |
| Bangumi | `czy0729/Bangumi` | 无 | `bangumi_*.ipa` | 否 |
| 哔哩哔哩 | 原固定 IPA URL，`kind=url` | — | — | — |

SignOs 原订阅已就地从 `ipa-archive` 切换到正式仓库，当前版本为 1.0.11（12）；保留订阅 ID、旧客户端默认标记和原 1.0.10 签名包历史。正式仓库的 IPA 未经分发签名，安装前由客户端签名。其他三个仓库订阅已核对最新匹配附件，哔哩哔哩的配置、当前包和历史均保持原样。普通/兼容清单、图标 HTTPS 接口与 SignOs 全包 SHA-256 验收见 [记录](../../docs/plans/evidence/repository-subscriptions-20261011.json)。固定本地 OTA 渠道独立于正式仓库订阅。

SignOs 正式发布会在 GitHub Release 与固定 OTA 回验通过后，通过[发布协调器](../../docs/release-coordination.md#批次与适配器)立即同步此订阅。发布者使用已有管理配置执行单项同步，普通客户端下拉可直接取得同步后的清单。

博物女神的持续订阅已于 2026-10-11 从迁移归档切换到公开仓库
`zh0ngtian/DailyMusuem`，当时的 tag 前缀为 `build-`，附件精确匹配
`MuseumMuse-unsigned.ipa`，包含预发布，保持启用。现有每小时 Cron 继续检查
该仓库的新 Release；原订阅 ID、旧版兼容标记与 1.1.2 历史包保留。
当次已核验 1.1.3（9）的公开下载、完整 SHA-256 和普通/兼容软件源入口，见
[验收记录](../../docs/plans/evidence/museum-release-tracking-20261011.json)。
`migrate_cloud_source.py` 是原始迁移工具，仍使用归档规则；重跑旧源迁移时应加
`--skip-bundle tech.zh0ngtian.MuseumMuse`，避免另外创建归档订阅。

2026-10-20 已将博物女神的规则扩展为 `tagPrefix: "build-|v"`，同时接收
`build-` 和 `v` 标签，包含预发布，并统一按 Release 发布时间取最新匹配 IPA。
现有订阅已同步到 1.1.4（10）；订阅 ID、旧版兼容标记及 1.1.3、1.1.2
历史记录完整保留。42 项服务回归、四个公开清单入口、图标 HTTPS、IPA
匿名完整下载及 SHA-256、HEAD 和单字节 Range 验收通过，其他六项订阅未改动。
本次仅部署软件源服务，记录见
[双前缀验收](../../docs/plans/evidence/museum-dual-release-prefixes-20261020.json)。

`scripts/publish_signos.py` 是原有双渠道签名包发布工具，仍会创建或更新 `ipa-archive` 订阅，不用于当前正式仓库主订阅的更新。仅在用户另行明确要求新增签名包渠道时，由对应批次的协调负责人执行：先按项目 OTA 流程发布正式签名包，再用 `scripts/publish_signos.py --ipa <同一签名包> --release-json <OTA凭证> --plan` 预检后执行实际发布。工具公开归档到 GitHub，再核对 Cloudflare 的版本、构建号、URL、大小和全包 SHA-256；GitHub 完整 GET 也必须匹配 OTA 凭证。软件源服务和 SignOs 客户端改动默认按[项目代码交付规则](../../AGENTS.md#测试后的交付规则)完成验证、合入及推送，不自动部署或发布。用户明确要求部署服务时，完成对应部署与接口验收，不触发客户端构建或 App 发布；明确要求发布 SignOs 时，按[项目合批发布流程](../../README.md#多任务协调与合批发布)完成 GitHub Release 与 OTA。此工具不是统一任务协调入口。

| 接口 | 功能 |
| --- | --- |
| GET/HEAD `/downloads/<entry>/<asset>/<name>` | 已确认发布的私有 IPA 鉴权代理下载（需管理 Token） |
| GET `/api/catalog` | 订阅、配置修订号、任务和失败原因 |
| POST `/api/discover` | 读取 GitHub IPA 附件候选 |
| POST `/api/entries` | 创建订阅并排队解析 |
| POST `/api/entries/batch` | 提交 `revision` 和 `configs`，按选择顺序返回新建的 `entries` 与一次递增后的修订号 |
| POST `/api/entries/status` | 提交 `revision` 和 `ids`，仅返回所选订阅的状态、当前版本摘要和修订号 |
| PATCH/DELETE `/api/entries/<id>` | 修改/删除订阅 |
| POST `/api/entries/<id>/confirm` | 确认首次解析结果后公开 |
| POST `/api/entries/<id>/sync`、`/api/sync` | 主动同步（`/api/sync` 传入 `{"force": true}` 时保留 ETag 做条件重查并批量入队） |
| PATCH `/api/settings` | 软件源名称、简介 |
| GET `/api/export`、POST `/api/restore` | 配置及历史备份/恢复 |
| POST `/api/token` | 轮换 Token |
| POST `/api/entries/<id>/presentation` | 迁移开发者、简介、图标 |
| POST `/api/entries/<id>/attest` | 校验 GitHub 全包散列证明 |
| POST `/api/entries/<id>/history` | 独立解析并导入历史 IPA |

管理清单的 `supportsBatchSubscriptions: true` 表示同时支持批量创建和按 ID 查询。两接口均要求管理 Token。创建前校验整批配置、修订号和 200 项总上限，全部通过才写入。状态响应省略任务、历史内容和 Range 明细，客户端保留本地历史。若订阅已删除或修订号变化无法全部由所查任务解释，服务返回 `{"refresh":true}`，客户端重新读取管理清单。旧客户端仍可使用单项创建接口。

备份含完整性签名，不含 Token。在同一持久实例恢复时保留已验证版本、历史和 ID；文件被修改会拒绝恢复。全新存储实例不能验证旧签名时，仅恢复配置和 ID，重新解析后确认发布；历史版本可通过 `history` 接口重新校验导入。远端发布的应用名称、Bundle ID、版本等不允许手填。客户端「软件源设置 → 本机 Bundle ID」可在无管理 Token 时设置本机签名目标，仅写入设备偏好，不修改远端发布身份，也不进入远端备份。

Range 支持 ZIP64、binary/XML plist、Store/Deflate、最大 ZIP 注释和中央目录补读；限制中央目录 4 MiB、plist 解压 512 KiB。忽略 Range 的响应会立即取消。CRC-32 只证明 plist 完整性；公开全包 SHA-256 必须与 GitHub Release 附件的 `digest`、大小一致。

解析器复用文件尾部已读取的内容。对尾部以外的 `Info.plist` 和图标，按 ZIP 中央目录记录的长度合并读取本地文件头、文件名和压缩数据，每个条目最多预留 256 字节给扩展字段。扩展字段更长时只补读缺少的压缩数据。仍校验本地文件头、文件名、数据边界、解压长度及 CRC-32。

首次解析与后续更新直接从同一 IPA 提取主应用图标，优先读取 plist 指定的独立 PNG，支持 iOS CgBI；否则读取主应用的 `Assets.car`。CAR 按逻辑主图标名称选择正常 iPhone 变体，支持 ARGB/GA8 的未压缩、gzip、LZFSE 和 KCBC 分块，解码器与构建方式见 [vendor/lzfse/README.md](vendor/lzfse/README.md)。不会把扩展、备用图标或无关大图当作应用图标。

图标转换为最长 256 像素、至多 96 KiB 的标准 PNG，保存在 Durable Object，以 `/app-icons/<PNG-SHA256>.png` 提供公开 GET/HEAD 和条件缓存。提取图标优先于旧展示配置；应用图标不会改动软件源自身的 App Store 图标。已存在 GitHub 订阅在下一次同步补齐提取结果；同一 IPA 的补齐不增加历史版本、不丢失已验证全包 SHA-256。直接 IPA 地址未变时只检查可访问性，不补解析图标。首次图标解析失败不公开，更新失败保留原版本并报告 `ICON_EXTRACTION_FAILED`；无需旧源迁移或本机提取服务。

PNG/CgBI 解压在预期扫描行长度之外保留 64 KiB 的有界缓冲余量，兼容 Workers 同步 zlib 的缓冲增长；解压后仍严格校验实际长度，拒绝多余像素数据。图标失败的 `details` 分别保留 PNG 和 CAR 原因，避免 CAR 限额覆盖最初的 PNG 错误。`npm test` 包含真实 workerd 运行时的多 IDAT、120/256 像素 PNG/CgBI 与超长输出回归。

2026-10-11 已部署并核验哔哩哔哩 3.20.1（82300200）恢复同步成功，直接提取 `icon.png`，原 IPA SHA-256 与历史保持不变；普通/兼容清单、HTTPS 图标 GET/HEAD/条件缓存及手机同步状态均通过。部署版本与当次结果见 [验收记录](../../docs/plans/evidence/bilibili-icon-fix-20261011.json)。

独立 PNG 的 ZIP 压缩输入限制为 2 MiB、解压后 4 MiB；CAR 分别为 8 MiB、16 MiB。位图最大 2048×2048。IPA 主图标超过限额或所有候选编码均不支持时会明确失败。回归覆盖独立 PNG、CgBI、CAR 逻辑图标选择、分块 LZFSE、损坏输入、首次公开、HTTPS 图标路由、更新失败保留，以及不变 IPA 的图标补齐。

每次 Alarm 最多启动 48 个任务，同时执行最多 6 个不同订阅的任务。同仓库共用进行中的 Release 列表和可见性查询。同一订阅的任务串行执行。新任务入队或已有任务结束时，有空位就继续调度就绪任务。每项完成后独立保存结果，首次解析成功即可确认。临时故障最多尝试三次。订阅修改会使旧修订任务失效。首次失败不公开；更新失败保留旧版本。每个订阅最多保存当前版本和 20 个历史版本。暂停不会删除已发布数据。
