import SwiftUI
import AltSourceKit

struct CloudSourceManagerView: View {
    let source: AltSource
    let managementAddress: String?
    @ObservedObject private var sources = SourcesViewModel.shared
    @ObservedObject private var access = SourceAccessManager.shared
    @State private var store = CloudSourceStore()
    @State private var token = ""
    @State private var isAdding = false
    @State private var isDisconnecting = false
    @State private var resolvedManagementAddress: String?
    @State private var isProbingManagement = false
    @State private var copiedAddress = false

    private var activeManagementAddress: String? { managementAddress ?? resolvedManagementAddress }
    private var repository: ASRepository? { sources.sources[source] }

    var body: some View {
        Form {
            sourceOverviewSection
            if let activeManagementAddress {
                if let snapshot = store.snapshot {
                    Section {
                        LabeledContent("软件源", value: snapshot.settings.name)
                        Button { Task { await store.synchronize() } } label: { Label("立即同步", systemImage: "arrow.triangle.2.circlepath") }
                            .disabled(store.isBusy)
                        Button(role: .destructive) { isDisconnecting = true } label: {
                            Label("退出管理", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .disabled(store.isBusy)
                        .accessibilityIdentifier("cloud-source-disconnect")
                    } footer: {
                        Text("公开应用从原始地址直接下载；私有 GitHub 仓库应用与图标仅对持有管理 Token 的设备可见并经服务端代理下载。退出管理会清除本机 Token 并立即隐藏私有应用。")
                    }
                    subscriptionSection(snapshot)
                } else {
                    Section {
                        LabeledContent("服务 HTTPS 地址") { Text(activeManagementAddress).font(.caption).textSelection(.enabled) }
                        if CloudSourceAuth.isAuthInvalid(for: source.sourceURL) {
                            Label("本机已保存的管理 Token 已失效，私有应用已隐藏，请重新输入管理 Token。", systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        SecureField("管理 Token", text: $token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("cloud-source-token")
                        Button("连接") { Task { await store.connect(address: activeManagementAddress, token: token, expectedIdentifier: source.identifier) } }
                            .disabled(store.isBusy || token.isEmpty)
                            .accessibilityIdentifier("cloud-source-connect")
                    } header: { Text("连接远端软件源") } footer: {
                        Text("输入管理 Token 后，可以管理订阅、查看同步结果，并显示此软件源中的私有仓库应用。")
                    }
                }
            } else if isProbingManagement {
                Section("远端软件源") {
                    ProgressView("正在检查是否支持远端管理…")
                }
            }
            localBundleIdentifierEntrySection
            SourceManagementSection(source: source, viewModel: SourcesViewModel.shared)
            if let error = store.errorMessage {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange).textSelection(.enabled) }
            }
            if store.isBusy { Section { ProgressView("正在连接软件源…") } }
        }
        .navigationTitle("软件源设置")
        .toolbar(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            try? await sources.refreshSource(source)
            if activeManagementAddress == nil {
                resolvedManagementAddress = await CloudSourceEndpoint.verifiedManagementURL(for: source.sourceURL)?.absoluteString
            }
            if store.snapshot != nil { await store.refresh() }
        }
        .sheet(isPresented: $isAdding) { NavigationStack { CloudSourceSubscriptionForm(store: store) } }
        .confirmationDialog("退出软件源管理并隐藏私有应用？", isPresented: $isDisconnecting, titleVisibility: .visible) {
            Button("退出管理", role: .destructive) {
                store.disconnect()
                token = ""
            }
        } message: {
            Text("将从本机钥匙串清除此软件源的管理 Token，并立即隐藏所有来自私有仓库的应用与图标。")
        }
        .task(id: source.sourceURL) {
            guard managementAddress == nil, !source.isDeleted else { return }
            isProbingManagement = true
            defer { isProbingManagement = false }
            let endpoint = await CloudSourceEndpoint.verifiedManagementURL(for: source.sourceURL)
            guard !Task.isCancelled, !source.isDeleted else { return }
            resolvedManagementAddress = endpoint?.absoluteString
        }
        .task(id: activeManagementAddress) {
            guard let activeManagementAddress else { return }
            store.onEntryDeleted = { [weak store] entry, url, identifier in
                if let url {
                    let bundle = entry.current?.metadata.bundleIdentifier ?? entry.history.first?.metadata.bundleIdentifier
                    let count = store?.snapshot?.entries.filter { ($0.current?.metadata.bundleIdentifier ?? $0.history.first?.metadata.bundleIdentifier) == bundle }.count ?? 0
                    SourceAccessManager.shared.deleteSubscription(url: url, identifier: identifier, bundle: bundle, subscriptionID: entry.id, allowLegacy: bundle != nil && count == 1)
                }
            }
            store.onBackupRestored = { url, identifier in
                if let url { SourceAccessManager.shared.clearDeletedSubscriptions(url: url, identifier: identifier) }
            }
            store.onAuthChanged = { [source] in
                Task { @MainActor in
                    try? await SourcesViewModel.shared.refreshSource(source)
                    await AutoUpdateManager.shared.checkNow(notifyWhenClean: false, syncManagedSources: false)
                }
            }
            if let endpoint = try? CloudSourceEndpoint.baseURL(activeManagementAddress), let saved = CloudSourceCredentials.read(for: endpoint) {
                token = saved
                await store.connect(address: activeManagementAddress, token: saved, expectedIdentifier: source.identifier)
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if store.snapshot?.entries.contains(where: \.isWorking) == true { await store.refresh() }
            }
        }
    }

    private var sourceOverviewSection: some View {
        Section {
            Toggle("启用此软件源", isOn: Binding(
                get: { access.isEnabled(source) },
                set: { access.setEnabled($0, for: source) }
            ))
            .accessibilityIdentifier("source-settings-toggle-enabled")

            if let url = source.sourceURL?.absoluteString, !url.isEmpty {
                LabeledContent("软件源地址") {
                    Text(url)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                Button {
                    UIPasteboard.general.string = url
                    copiedAddress = true
                } label: {
                    Label(copiedAddress ? "已复制软件源地址" : "复制软件源地址", systemImage: copiedAddress ? "checkmark" : "doc.on.doc")
                }
            }
            if let website = repository?.website {
                Button {
                    UIApplication.open(website)
                } label: {
                    Label("访问软件源网站", systemImage: "globe")
                }
            }
        } header: {
            Text("软件源状态")
        } footer: {
            Text("禁用后不再检查更新，也不允许从此源继续下载、签名或安装应用；已有本地记录会保留。")
        }
    }

    private var localApps: [ASRepository.App] {
        let apps = sources.sources[source]?.apps ?? []
        var seen = Set<String>()
        return apps.filter { app in app.id.map { seen.insert($0).inserted } ?? false }
            .sorted { $0.currentName.localizedStandardCompare($1.currentName) == .orderedAscending }
    }

    private var localBundleIdentifierEntrySection: some View {
        Section {
            NavigationLink {
                SourceBundleIdentifiersView(source: source)
            } label: {
                LabeledContent("批量配置本机 Bundle ID") {
                    Text("\(localApps.count) 个应用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("source.bundleIdentifiers.entry")
        } header: {
            Text("高级配置")
        } footer: {
            Text("也可以直接在「应用详情」或「签名」页面单独修改某个应用的本机 Bundle ID。")
        }
    }

    private func subscriptionSection(_ snapshot: CloudSourceSnapshot) -> some View {
        Section("订阅项目") {
            if snapshot.entries.isEmpty { Text("添加 GitHub 仓库或 IPA 下载地址。").foregroundStyle(.secondary) }
            ForEach(snapshot.entries) { entry in
                NavigationLink(destination: CloudSourceEntryView(store: store, entryID: entry.id)) {
                    CloudSourceEntryRow(entry: entry, endpoint: store.endpoint)
                }
            }
            Button { isAdding = true } label: { Label("添加订阅", systemImage: "plus.circle.fill") }
        }
    }

}

private struct CloudSourceEntryRow: View {
    let entry: CloudSourceEntry
    let endpoint: URL?
    var body: some View {
        HStack(spacing: 12) {
            WSAppIcon(url: entry.iconURL(relativeTo: endpoint), size: 48, cornerRadius: 11)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(entry.title).font(.headline).lineLimit(2)
                    if entry.isPrivate {
                        Label("仅管理员可见", systemImage: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(entry.versionText).font(.subheadline).foregroundStyle(.secondary)
                if let pattern = entry.config.assetPattern, !pattern.isEmpty {
                    Text(pattern).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(entry.statusText).font(.caption).foregroundStyle(entry.error == nil ? Color.secondary : Color.orange)
                if let error = entry.error { Text(error.message).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if entry.isWorking { ProgressView().accessibilityLabel("正在同步") }
        }
        .padding(.vertical, 3)
    }
}

struct SourceBundleIdentifiersView: View {
    let source: AltSource
    @ObservedObject private var sources = SourcesViewModel.shared
    @State private var revision = 0

    private var localApps: [ASRepository.App] {
        let apps = sources.sources[source]?.apps ?? []
        var seen = Set<String>()
        return apps.filter { app in app.id.map { seen.insert($0).inserted } ?? false }
            .sorted { $0.currentName.localizedStandardCompare($1.currentName) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section {
                ForEach(localApps, id: \.id) { app in
                    if let identifier = app.id {
                        NavigationLink {
                            ApplicationBundleIdentifierView(originalIdentifier: identifier)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(app.currentName)
                                Text(AppBundleIdentifierPreferences.shared.identifier(for: identifier))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("source.bundleIdentifier.\(identifier)")
                    }
                }
                if localApps.isEmpty {
                    Text("加载软件源应用后即可配置 Bundle ID，请返回下拉刷新软件源。")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("无需管理 Token。默认使用原始 ID，修改仅保存在本机，不会更改软件源。相同应用的不同版本和软件源共用此配置。")
            }
            .id(revision)
        }
        .navigationTitle("本机 Bundle ID")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { revision += 1 }
    }
}
