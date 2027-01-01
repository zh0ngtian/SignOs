import NimbleViews
import SwiftUI
import UniformTypeIdentifiers

struct PersonalSettings: View {
    @ObservedObject private var model = PersonalSigning.shared
    @ObservedObject private var direct = DirectInstallation.shared
    @ObservedObject private var remote = RemotePairingInstallation.shared
    @AppStorage("Feather.installationMethod") private var installationMethod = 0
    @State private var email = ""
    @State private var password = ""
    @State private var remove = false
    @State private var bootstrap = false
    @State private var showAddAccount = false

    var body: some View {
        Form {
            if !model.accounts.isEmpty {
                Section {
                    Picker("Apple 账号", selection: Binding(get: { model.selected }, set: { model.select($0) })) {
                        Text("请选择").tag("")
                        ForEach(model.accounts) { Text($0.id).tag($0.id) }
                    }
                    teamPicker
                    Button("查询 App ID 配额") { Task { await model.loadQuota() } }.disabled(!model.configured)
                    if !model.quota.isEmpty { LabeledContent("App ID", value: model.quota) }
                    if let team = model.teams.first(where: { $0.id == model.team }) {
                        NavigationLink("管理开发证书") {
                            PersonalCertificatesView(email: model.selected, team: team)
                        }
                    }
                    Button("移除此账号", role: .destructive) { remove = true }.disabled(model.selected.isEmpty)
                } header: {
                    Text("签名身份")
                } footer: {
                    Text("个人签名会复用当前设备连接通道（本地回环或免 VPN 直连）。首次签名会向 Apple 注册设备、申请开发证书和 App ID。免费账号每台设备可安装 3 个应用，描述文件有效期 7 天。")
                }
                .disabled(model.busy)
            }

            Section {
                if model.preferredTransport(for: installationMethod) == .remotePairing {
                    NavigationLink {
                        InstallationView()
                    } label: {
                        LabeledContent("本地回环（Remote Pairing）") {
                            Text(remote.connected ? "已连接" : remote.hasImportedPair ? "已配对" : "未配对")
                                .font(.caption)
                                .foregroundStyle((remote.connected || remote.hasImportedPair) ? Color.green : Color.secondary)
                        }
                    }
                } else {
                    NavigationLink {
                        DirectConnectionSettingsView()
                    } label: {
                        LabeledContent("免 VPN 直连与热点") {
                            Text(direct.hasImportedPair ? "已导入配对文件" : "未导入配对文件")
                                .font(.caption)
                                .foregroundStyle(direct.hasImportedPair ? Color.green : Color.secondary)
                        }
                    }
                }
            } header: {
                Text("设备连接")
            } footer: {
                if model.preferredTransport(for: installationMethod) == .remotePairing {
                    Text("个人签名与 7 天续签将复用「设置 → 安装与设备连接」中的 Remote Pairing 持久隧道，无需单独导入 Lockdown 配对文件。")
                } else {
                    Text("个人签名依赖设备连接配对文件；此配置与「设置 → 安装与设备连接」共用。切换为「本地回环」后会自动复用 Remote Pairing 隧道。")
                }
            }

            if model.busy || !model.message.isEmpty {
                Section {
                    if model.busy { ProgressView() }
                    Text(model.message).font(.footnote)
                }
            }

            Section {
                Toggle("个人签名自动续签", isOn: Binding(
                    get: { model.isAutoRenewEnabled },
                    set: { model.isAutoRenewEnabled = $0 }
                ))
                Stepper("提前 \(model.renewThresholdDays) 天检查", value: Binding(
                    get: { model.renewThresholdDays },
                    set: { model.renewThresholdDays = $0 }
                ), in: 1...6)
                .disabled(!model.isAutoRenewEnabled)
                if !model.records.isEmpty {
                    Button("全部续签") { Task { await model.renew(Array(model.records.values), interactive: true) } }
                    ForEach(model.records.values.sorted { $0.expires < $1.expires }) { item in
                        PersonalRow(record: item)
                            .swipeActions {
                                Button("停止续签", role: .destructive) { model.stopManaging(item.id) }
                            }
                    }
                }
            } header: {
                Text("7 天续签")
            } footer: {
                Text("仅控制 Apple 账号个人签名（7 天有效期）在打开 SignOs 时的自动续签，独立于证书自动续签。每个应用的开关控制自动续签，可左滑停止管理；如需不打开应用定时续签请配合「快捷指令」自动化，启用应用锁或蜂窝下需要连接助手时请在前台续签。")
            }
            .disabled(model.busy)

            if model.accounts.isEmpty {
                Section {
                    accountLoginFields
                } header: {
                    Text("登录 Apple 账号")
                } footer: {
                    Text("使用 iLoader 的 ani.iloader.app 生成登录辅助数据。该服务会收到认证标识和配置数据，不接收账号密码、验证码或签名私钥。设备钥匙串保存开发者授权与签名密钥。")
                }
            } else {
                Section {
                    DisclosureGroup("添加其他账号或重新登录", isExpanded: $showAddAccount) {
                        accountLoginFields
                    }
                } footer: {
                    Text("使用 iLoader 的 ani.iloader.app 生成登录辅助数据，不上传账号密码、验证码或签名私钥。")
                }
            }

            Section {
                if model.isPersonalCopy {
                    Button("关联本机 SignOs 并开启自身续签") {
                        do { try model.bindSelf() } catch { model.message = error.localizedDescription }
                    }
                }
                Button(model.isPersonalCopy ? "完整重签个人版" : "安装独立的 SignOs 个人版") { bootstrap = true }
            } header: {
                Text("SignOs 自身")
            } footer: {
                Text("个人版独立安装，不覆盖正式 OTA 版，也不复制账号、配对或应用数据。首次打开请重新登录、配对并关联自身。过期后需从有效的安装工具重新安装。")
            }.disabled(!model.configured || model.busy)
        }
        .navigationTitle("个人签名").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("移除本机登录授权和签名私钥？此操作无法撤销，Apple 端的证书会保留。", isPresented: $remove, titleVisibility: .visible) {
            Button("移除账号和密钥", role: .destructive) { model.logout() }
        }
        .confirmationDialog(
            "将使用所选团队注册设备和个人版 App ID。覆盖个人版本身时应用可能退出。", isPresented: $bootstrap, titleVisibility: .visible
        ) {
            Button("继续签名并安装") { Task { await model.signSelf() } }
        }
    }

    private var teamPicker: some View {
        let selectionLabel = model.teams.first(where: { $0.id == model.team }).map(teamTitle) ?? "请选择"
        return Menu {
            Picker("开发者团队", selection: $model.team) {
                Text("请选择").tag("")
                ForEach(model.teams) { team in
                    Text(teamTitle(team)).tag(team.id)
                }
            }
            .labelsHidden()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text("开发者团队").foregroundStyle(.primary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(selectionLabel).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("开发者团队")
        .accessibilityValue(selectionLabel)
    }

    @ViewBuilder
    private var accountLoginFields: some View {
        TextField("Apple 账号", text: $email).keyboardType(.emailAddress)
            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
        SecureField("密码", text: $password).textContentType(.password)
        Button("登录并获取开发者团队") {
            let secret = password
            password = ""
            Task { await model.login(email, password: secret) }
        }.disabled(email.isEmpty || password.isEmpty || model.busy)
    }

    private func teamTitle(_ team: PersonalTeam) -> String {
        [team.name, team.kind, team.id].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct PersonalCertificatesView: View {
    let email: String
    let team: PersonalTeam

    @ObservedObject private var model = PersonalSigning.shared
    @State private var certificates: [PersonalDevelopmentCertificate]?
    @State private var confirmation: PersonalDevelopmentCertificate?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Apple 账号", value: email)
                LabeledContent("开发者团队", value: [team.name, team.id].compactMap { $0 }.joined(separator: " · "))
            }
            Section {
                if let certificates {
                    if certificates.isEmpty {
                        Text("此团队没有可吊销的 iOS 开发证书").foregroundStyle(.secondary)
                    }
                    ForEach(certificates) { certificate in
                        Button {
                            confirmation = certificate
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(certificate.name ?? "iOS 开发证书").foregroundStyle(.primary)
                                    if let machineName = certificate.machineName { Text(machineName) }
                                    Text("序列号 \(certificate.serial)")
                                    if let expiry = certificate.expires {
                                        let date = Date(timeIntervalSince1970: expiry)
                                        Text("到期日期 \(date.formatted(date: .abbreviated, time: .omitted))")
                                    }
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                Spacer()
                                Text("吊销").foregroundStyle(.red)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if model.busy { ProgressView() }
                if let message { Text(message).font(.footnote) }
                Button("刷新证书列表") { Task { await updateCertificates() } }
            } header: {
                Text("iOS 开发证书")
            } footer: {
                Text("吊销会使包含该证书的描述文件失效。使用该证书签名的应用可能无法打开，需要重新签名。")
            }
            .disabled(model.busy)
        }
        .navigationTitle("管理开发证书")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task { await updateCertificates() }
        .alert(
            "吊销这张开发证书？",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { certificate in
            Button("取消", role: .cancel) {}
            Button("确认吊销", role: .destructive) {
                Task { await updateCertificates(revoking: certificate.serial) }
            }
        } message: { certificate in
            Text("序列号 \(certificate.serial)。吊销后无法恢复，使用它签名的应用需要重新签名。")
        }
    }

    private func updateCertificates(revoking serial: String? = nil) async {
        message = nil
        do {
            certificates = try await model.developmentCertificates(email: email, team: team.id, revoking: serial)
            if serial != nil { message = "开发证书已吊销，可以返回重试个人签名。" }
        } catch {
            certificates = nil
            message = error.localizedDescription
        }
    }
}

private struct LockdownPairingGuide: View {
    var body: some View {
        DisclosureGroup("如何生成 Lockdown 配对文件？") {
            step("1. 用数据线连接电脑", "解锁这台设备，按提示轻点“信任”并输入设备密码。")
            step("2. 开启 Wi-Fi 同步", "在 Mac 的“访达”或 Windows 的“Apple 设备”中选择这台设备。打开“通用”或“常规”，勾选“接入 Wi-Fi 时显示此设备”，再点“应用”。")
            VStack(alignment: .leading, spacing: 8) {
                step("方式一 · Mac 一键配对", "适用于 SignOs 主应用，无需 iLoader。Mac 需安装完整的 Xcode 26 或更高版本。只连接要配对的设备，开启设备的开发者模式，连接 Wi-Fi 或开启个人热点。")
                Text("在 Mac 终端进入 SignOs 仓库根目录，运行以下命令。如果已安装 `signos-pair` 命令，可在任意目录直接运行它。")
                    .foregroundStyle(.secondary)
                Text(verbatim: "./scripts/signos-pair")
                    .font(.body.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Text("保持 SignOs 在前台并解锁，允许访问本地网络。终端显示“配对成功”后即可拔线，配对已保存到钥匙串，无需手动导入。可轻点下方的“测试直连”再次验证。")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            step("方式二 · 手动导出并导入", "从官网下载并打开 iLoader，选择这台设备。点“管理配对文件” → “导出（不推荐）”，确认后保存 pairingFile.plist。这里仅支持 Lockdown 配对文件，无法使用 Remote 配对文件。")
            Link("iLoader 官网 · iloader.app", destination: URL(string: "https://iloader.app/")!)
            step("传回这台设备", "用隔空投送存到“文件”App，或通过 USB 文件共享将文件拷贝到 SignOs 文件夹。文件含有设备凭据，请勿发给他人或上传到网站。")
            step("导入并测试", "轻点下方的“导入 Lockdown 配对文件”，选择刚保存的文件。连接 Wi-Fi，开启开发者模式并允许 SignOs 访问本地网络，然后轻点“测试直连”。")
        }
    }

    private func step(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct DirectConnectionSettingsView: View {
    var body: some View {
        Form {
            DirectSettings()
        }
        .navigationTitle("免 VPN 直连与热点")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DirectSettings: View {
    @ObservedObject private var direct = DirectInstallation.shared
    @AppStorage("personal.hotspot") private var assist = false
    @AppStorage("personal.reminder") private var reminder = true
    @State private var importing = false
    @State private var showingImportResult = false
    @State private var running = false
    @State private var info = ""
    @State private var restart = false
    @State private var remove = false

    var body: some View {
        Section {
            Toggle("蜂窝网络下调用连接助手开启热点", isOn: $assist)
            Toggle("结束后提醒关闭热点", isOn: $reminder)
            Button("获取 \(HotspotLink.name)") {
                do {
                    let url = try HotspotLink.shareableShortcutURL()
                    UIActivityViewController.show(activityItems: [url])
                } catch { info = error.localizedDescription }
            }
            Button("测试开启热点") {
                run {
                    try await direct.shortcut(.on)
                    _ = try await direct.connect(interactive: false, afterHotspot: true)
                }
            }
            Button("关闭热点") { run { try await direct.shortcut(.off) } }
            Button("重启热点", role: .destructive) { restart = true }
        } header: {
            Text("个人热点与连接助手")
        } footer: {
            Text("「\(HotspotLink.name)」同时支持个人热点控制、本地回环的蜂窝数据重连与直达开发者模式跳转。将助手存储到“文件”并打开添加，保留原名。套餐需支持个人热点，Wi-Fi 开关需保持开启。仅在前台主动操作时调用，不会自动关闭现有热点。")
        }
        .disabled(running)
        .confirmationDialog("重启将中断其他设备的热点连接", isPresented: $restart, titleVisibility: .visible) {
            Button("重启", role: .destructive) { run { try await direct.shortcut(.restart) } }
        }
        Section {
            LockdownPairingGuide()
            Button("导入 Lockdown 配对文件") { importing = true }
                .sheet(isPresented: $importing) {
                    FileImporterRepresentableView(allowedContentTypes: [.data], asCopy: true) { urls in
                        importing = false
                        if let url = urls.first { importPickedPair(url) }
                    }
                    .ignoresSafeArea()
                }
                .alert("Lockdown 配对文件", isPresented: $showingImportResult) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(info)
                }
            if direct.hasImportedPair {
                Button("移除直连配对文件", role: .destructive) { remove = true }
            }
            Button("测试直连") { run { _ = try await direct.connect(interactive: true) } }
            if running { ProgressView() }
            if !info.isEmpty { Text(info).font(.footnote) }
        } header: {
            Text("免 VPN 直连")
        } footer: {
            Text("首次生成配对文件需要电脑。已有本机配对可直接测试。请开启开发者模式并允许本地网络访问。")
        }
        .disabled(running)
        .confirmationDialog("仅移除单独导入的直连配对文件，原 VPN 配对文件会保留。", isPresented: $remove, titleVisibility: .visible) {
            Button("移除配对文件", role: .destructive) { run { try direct.removePair() } }
        }
    }

    private func importPickedPair(_ url: URL) {
        running = true
        info = "正在读取并检查配对文件…"
        Task {
            defer { running = false }
            do {
                try await direct.importPairCopy(url)
                info = direct.status
            } catch {
                info = "导入失败。\(error.localizedDescription)"
            }
            showingImportResult = true
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            do {
                try await work()
                info = "操作完成"
            } catch {
                info = error.localizedDescription
                AppOperations.showError(info)
            }
        }
    }
}

struct PersonalRow: View {
    @ObservedObject private var model = PersonalSigning.shared
    let record: PersonalSigning.Record
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(record.name, isOn: Binding(get: { record.automatic }, set: { model.setAutomatic(record.id, $0) }))
                .accessibilityLabel("\(record.name) 自动续签")
            Text("\(record.team) · \(record.expires.formatted()) 到期").font(.caption).foregroundStyle(.secondary)
            if let date = record.lastRefresh { Text("上次续签 \(date.formatted())").font(.caption) }
            if let issue = record.issue { Text(issue).font(.footnote).foregroundStyle(.orange) }
            Button("立即续签") { Task { await model.renew([record], interactive: true) } }.buttonStyle(.borderless)
        }.disabled(model.busy)
    }
}

struct PersonalActions: View {
    let app: any AppInfoPresentable
    let id: String
    @ObservedObject private var model = PersonalSigning.shared
    @State private var confirm = false
    var body: some View {
        Section("个人签名") {
            if let record = model.records[id] { PersonalRow(record: record) }
            if model.configured {
                Button("使用 Apple 账号签名并安装") { confirm = true }
                    .disabled(!AppOperations.isAllowed(app) || model.busy)
            }
            NavigationLink("账号、配对与续签设置") { PersonalSettings() }
        }
        .confirmationDialog(
            "使用团队 \(model.team) 为 \(id) 注册设备、申请签名并直连安装？", isPresented: $confirm, titleVisibility: .visible
        ) {
            Button("签名并安装") {
                AutoSignManager.shared.enqueue(
                    app: app, options: AppOperations.signingOptions(for: app, base: .defaultOptions),
                    force: true, personal: true)
            }
        }
    }
}
