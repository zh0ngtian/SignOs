import SwiftUI
import UniformTypeIdentifiers

struct PersonalSettings: View {
    @ObservedObject private var model = PersonalSigning.shared
    @AppStorage("personal.default") private var automatic = false
    @AppStorage("SignOs.autoRenewEnabled") private var renew = true
    @AppStorage("SignOs.renewThresholdDays") private var days = 3
    @State private var email = ""
    @State private var password = ""
    @State private var remove = false
    @State private var bootstrap = false

    var body: some View {
        Form {
            if !model.accounts.isEmpty {
                Section {
                    Picker("Apple 账号", selection: Binding(get: { model.selected }, set: { model.select($0) })) {
                        Text("请选择").tag("")
                        ForEach(model.accounts) { Text($0.id).tag($0.id) }
                    }
                    Picker("开发者团队", selection: $model.team) {
                        Text("请选择").tag("")
                        ForEach(model.teams) { team in
                            Text([team.name, team.kind, team.id].compactMap { $0 }.joined(separator: " · ")).tag(
                                team.id)
                        }
                    }
                    Button("查询 App ID 配额") { Task { await model.loadQuota() } }.disabled(!model.configured)
                    if !model.quota.isEmpty { LabeledContent("App ID", value: model.quota) }
                    Toggle("新应用默认用个人签名", isOn: $automatic).disabled(!model.configured)
                    Button("移除此账号", role: .destructive) { remove = true }.disabled(model.selected.isEmpty)
                } header: {
                    Text("签名身份")
                } footer: {
                    Text("个人签名使用免 VPN 直连。首次签名会向 Apple 注册设备、申请开发证书和 App ID。免费账号每台设备可安装 3 个应用，描述文件有效期 7 天。")
                }
                .disabled(model.busy)
            }
            Section {
                TextField("Apple 账号", text: $email).keyboardType(.emailAddress)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码", text: $password).textContentType(.password)
                Button("登录并获取开发者团队") {
                    let secret = password
                    password = ""
                    Task { await model.login(email, password: secret) }
                }.disabled(email.isEmpty || password.isEmpty || model.busy)
            } header: {
                Text("添加账号或重新登录")
            } footer: {
                Text("使用 iLoader 的 ani.iloader.app 生成登录辅助数据。该服务会收到认证标识和配置数据，不接收账号密码、验证码或签名私钥。设备钥匙串保存开发者授权与签名密钥。")
            }
            if model.busy || !model.message.isEmpty {
                Section {
                    if model.busy { ProgressView() }
                    Text(model.message).font(.footnote)
                }
            }
            DirectSettings()
            Section("续签") {
                Toggle("自动续签", isOn: $renew)
                Stepper("提前 \(days) 天检查", value: $days, in: 1...6)
                if !model.records.isEmpty {
                    Button("全部续签") { Task { await model.renew(Array(model.records.values), interactive: true) } }
                    ForEach(model.records.values.sorted { $0.expires < $1.expires }) { item in
                        PersonalRow(record: item)
                            .swipeActions {
                                Button("停止续签", role: .destructive) { model.stopManaging(item.id) }
                            }
                    }
                }
                Text("每个应用的开关控制自动续签，可左滑停止管理。系统决定后台运行时间。启用应用锁或需要开启热点时，请在前台续签。").font(.footnote).foregroundStyle(
                    .secondary)
            }.disabled(model.busy)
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
}

struct DirectSettings: View {
    @ObservedObject private var direct = DirectInstallation.shared
    @AppStorage("personal.hotspot") private var assist = false
    @AppStorage("personal.reminder") private var reminder = true
    @State private var importing = false
    @State private var running = false
    @State private var info = ""
    @State private var restart = false
    @State private var shareURL: URL?
    @State private var remove = false

    var body: some View {
        Section {
            Button("导入 Lockdown 配对文件") { importing = true }
            if direct.hasImportedPair {
                Button("移除直连配对文件", role: .destructive) { remove = true }
            }
            Button("测试直连") { run { _ = try await direct.connect(interactive: true) } }
            if running { ProgressView() }
            if !info.isEmpty { Text(info).font(.footnote) }
        } header: {
            Text("免 VPN 直连")
        } footer: {
            Text("首次请用电脑信任此设备，打开 Finder 的 Wi-Fi 同步并导出配对文件。请开启开发者模式，允许本地网络访问。已有的本机配对可直接测试。")
        }
        .disabled(running)
        .confirmationDialog("仅移除单独导入的直连配对文件，原 VPN 配对文件会保留。", isPresented: $remove, titleVisibility: .visible) {
            Button("移除配对文件", role: .destructive) { run { try direct.removePair() } }
        }
        .task {
            // Keep the packaged path ASCII for IPA tools and share the exact name used for callbacks.
            guard let resource = Bundle.main.url(forResource: "SignOsHotspot", withExtension: "shortcut") else {
                info = "未找到热点助手资源"
                return
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(HotspotLink.name + ".shortcut")
            do {
                try Data(contentsOf: resource).write(to: url, options: .atomic)
                shareURL = url
            } catch { info = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            do {
                try direct.importPair(result.get())
                info = direct.status
            } catch { info = error.localizedDescription }
        }
        Section {
            Toggle("蜂窝网络下调用热点助手", isOn: $assist)
            Toggle("结束后提醒关闭热点", isOn: $reminder)
            if let url = shareURL {
                ShareLink(item: url) { Label("获取 SignOs 热点助手", systemImage: "square.and.arrow.up") }
            }
            Button("测试开启热点") {
                run {
                    try await direct.shortcut(.on)
                    _ = try await direct.connect(interactive: false)
                }
            }
            Button("关闭热点") { run { try await direct.shortcut(.off) } }
            Button("重启热点", role: .destructive) { restart = true }
        } header: {
            Text("个人热点")
        } footer: {
            Text("将助手存储到“文件”并打开添加，保留原名。套餐需支持个人热点，Wi-Fi 开关需保持开启。仅在前台主动操作时调用，不会自动关闭现有热点。")
        }
        .disabled(running)
        .confirmationDialog("重启将中断其他设备的热点连接", isPresented: $restart, titleVisibility: .visible) {
            Button("重启", role: .destructive) { run { try await direct.shortcut(.restart) } }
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
            } catch { info = error.localizedDescription }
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
