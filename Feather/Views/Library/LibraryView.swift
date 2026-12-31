import SwiftUI
import UIKit
import CoreData
import NimbleViews

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var personal = PersonalSigning.shared
    @ObservedObject private var direct = DirectInstallation.shared
    @ObservedObject private var remote = RemotePairingInstallation.shared
    @ObservedObject private var updates = UpdateManager.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var signer = AutoSignManager.shared
    @ObservedObject private var access = SourceAccessManager.shared
    @ObservedObject private var checker = AutoUpdateManager.shared
    @ObservedObject private var retention = InstallPackageRetention.shared
    @AppStorage("Feather.installationMethod") private var installationMethod = 0
    @AppStorage("SignOs.applicationScope") private var scope = "all"
    @AppStorage("SignOs.applicationSortOption") private var sortOptionRaw = ApplicationSortOption.releaseDate.rawValue
    @AppStorage("SignOs.applicationSortAscending") private var sortAscending = false
    @State private var search = ""
    @State private var importing = false
    @State private var importingURL = false
    @State private var urlText = ""
    @State private var replacement: CertificateReplacementRequest?
    @State private var deletion: AppPackageDeletion.Request?
    @State private var installationRefreshID = UUID()
    @FetchRequest(entity: Signed.entity(), sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)], animation: .snappy)
    private var signed: FetchedResults<Signed>
    @FetchRequest(entity: Imported.entity(), sortDescriptors: [NSSortDescriptor(keyPath: \Imported.date, ascending: false)], animation: .snappy)
    private var imported: FetchedResults<Imported>

    private var sortOption: ApplicationSortOption {
        ApplicationSortOption(rawValue: sortOptionRaw) ?? .releaseDate
    }

    private var sortDirectionTitle: String {
        sortAscending ? "升序" : "降序"
    }

    private var isCustomSort: Bool {
        sortOption != .releaseDate || sortAscending != ApplicationSortOption.releaseDate.defaultAscending
    }

    private var applications: [ManagedApplication] {
        AppInventory.applications(signed.map { $0 as any AppInfoPresentable } + imported.map { $0 as any AppInfoPresentable },
            sourceUpdateDates: updates.sourceUpdateDates,
            sortOption: sortOption,
            sortAscending: sortAscending)
    }
    private var usesDeviceStatusQuery: Bool { installationMethod != 0 }

    private func isPending(_ application: ManagedApplication) -> Bool {
        if !usesDeviceStatusQuery {
            return application.latestSigned == nil
        }
        let status = direct.installedApplications.status(for: application.id)
        return status == .notInstalled || (status == .unknown && application.latestSigned == nil)
    }

    private var effectiveScope: String {
        (scope == "expiring" && personal.records.isEmpty) ? "all" : scope
    }

    private var pending: Int { applications.filter(isPending).count }
    private var filtered: [ManagedApplication] {
        let activeScope = effectiveScope
        return applications.filter {
            (activeScope != "updates" || updates.update(for: $0.primary) != nil) &&
            (activeScope != "expiring" || personal.due.map(\.id).contains($0.id)) &&
            (activeScope != "pending" || isPending($0)) &&
            (search.isEmpty || ($0.primary.name ?? "").localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search))
        }
    }
    private var unknownDownloads: [Download] {
        downloads.downloads.filter { download in
            guard let origin = download.sourceProvenance else { return true }
            let bundle = SourceSubscriptionIdentity.bundleIdentifier(from: origin.sourceAppIdentifier)
            return !applications.contains { $0.id == AppBundleIdentifierPreferences.shared.identifier(for: bundle) }
        }
    }

    var body: some View {
        let filtered = self.filtered
        let query = InstallationQuery(identifiers: Set(applications.compactMap(\.deviceIdentifier)),
            canQuery: usesDeviceStatusQuery && scenePhase == .active && !direct.installing && !remote.installing && !remote.busy,
            installationMethod: installationMethod,
            remoteConnected: remote.connected,
            refreshID: installationRefreshID)
        NavigationStack {
            ScrollView {
                let replaceable = applications.compactMap(\.latestSigned).filter(AppOperations.isAllowed)
                VStack(alignment: .leading, spacing: WSSpacing.sectionGap) {
                    HStack(alignment: .bottom, spacing: 10) {
                        WSHeroHeader(eyebrow: "\(applications.count) 个应用 · \(sortOption.title) \(sortDirectionTitle)", title: "应用")
                        sortMenu
                        Menu {
                            Button("从文件导入", systemImage: "folder") { importing = true }
                            Button("从 URL 导入", systemImage: "link") { importingURL = true }
                        } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(WSSurface.card))
                        }
                        .accessibilityLabel("添加应用")
                        .accessibilityIdentifier("library-add-button")
                        if !replaceable.isEmpty {
                            Menu {
                                Button("批量更换证书并重新签名", systemImage: "checkmark.seal") {
                                    replacement = CertificateReplacementRequest(apps: replaceable)
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(WSSurface.card))
                            }
                            .accessibilityLabel("更多应用操作")
                            .accessibilityIdentifier("library-more-button")
                        }
                    }
                    searchBar
                    if !personal.records.isEmpty {
                        HStack {
                            NavigationLink("个人签名 · \(personal.due.count) 个即将到期") { PersonalSettings() }
                            Spacer()
                            Button("全部续签") { Task { await personal.renew(Array(personal.records.values), interactive: true) } }
                                .disabled(personal.busy)
                        }.font(.subheadline)
                        if !personal.message.isEmpty { Text(personal.message).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if filtered.isEmpty {
                        WSEmptyState(icon: effectiveScope == "updates" ? "checkmark.seal" : "square.stack.3d.up",
                            title: emptyTitle,
                            message: search.isEmpty ? "导入应用，或从软件源下载。下拉可检查更新。" : "没有匹配的应用。")
                            // The segmented picker draws 1 pt below its layout bounds.
                            .padding(.top, 1)
                    } else {
                        if effectiveScope == "updates" {
                            HStack {
                                Text("可更新 \(filtered.count) 个应用").font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                WSSearchCapsuleButton(title: "Update All") {
                                    for app in filtered { if let update = updates.update(for: app.primary) { AppOperations.update(update) } }
                                }
                            }
                        }
                        LazyVStack(spacing: WSSpacing.md) {
                            ForEach(filtered) { application in
                                NavigationLink { ApplicationDetailView(identifier: application.id, packageUUID: application.primary.uuid) } label: {
                                    applicationCard(application)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if let signed = application.latestSigned as? Signed {
                                        if AppOperations.isAllowed(signed) {
                                            Button("安装", systemImage: "square.and.arrow.down") {
                                                signer.enqueueInstall(app: signed)
                                            }
                                        }
                                        Button("打开应用", systemImage: "arrow.up.forward.app") {
                                            UIApplication.openApp(with: application.id)
                                        }
                                        Divider()
                                    }
                                    Button("删除", systemImage: "trash", role: .destructive) {
                                        deletion = AppPackageDeletion.Request(application: application)
                                    }
                                }
                            }
                        }
                    }
                    if !updates.checkIssues.isEmpty {
                        WSCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("检查结果", systemImage: "exclamationmark.circle").font(.subheadline.weight(.semibold))
                                ForEach(updates.checkIssues, id: \.self) { Text(verbatim: $0).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    ForEach(unknownDownloads) { WSDownloadCard(download: $0) }
                    if applications.isEmpty {
                        addApp
                    }
                }
                .padding(.horizontal, WSSpacing.screenPadding).padding(.top, 4).padding(.bottom, 28)
                .background { LibraryRefreshCaption().allowsHitTesting(false) }
            }
            .background(WSSurface.background)
            .toolbar(.hidden, for: .navigationBar)
            // The manager owns the check; refresh-task cancellation only affects this waiter.
            .refreshable {
                installationRefreshID = UUID()
                await AutoUpdateManager.shared.checkNow(notifyWhenClean: false, syncManagedSources: true)
            }
            .sheet(isPresented: $importing) {
                FileImporterRepresentableView(allowedContentTypes: [.ipa, .tipa], allowsMultipleSelection: true, onDocumentsPicked: { urls in
                    for url in urls {
                        let download = downloads.startArchive(from: url, id: "FeatherManualDownload_\(UUID().uuidString)")
                        try? downloads.handlePachageFile(url: url, dl: download)
                    }
                }).ignoresSafeArea()
            }
            .alert("从 URL 导入", isPresented: $importingURL) {
                TextField("URL", text: $urlText).textInputAutocapitalization(.never)
                Button("取消", role: .cancel) { urlText = "" }
                Button("导入") {
                    let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                    urlText = ""
                    if let url = URL(string: trimmed),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "http" || scheme == "https" {
                        _ = downloads.startDownload(from: url, id: "FeatherManualDownload_\(UUID().uuidString)")
                    } else {
                        AppOperations.showError("请输入有效的 http 或 https 下载地址。")
                    }
                }
            }
            .sheet(item: $replacement) { CertificateReplacementView(apps: $0.apps) }
            .packageDeletionConfirmation($deletion)
            .task { access.cleanupDeletedSubscriptions() }
            .onAppear {
                if scope == "expiring" && personal.records.isEmpty { scope = "all" }
                installationRefreshID = UUID()
            }
            .onChange(of: personal.records.isEmpty) { _, isEmpty in
                if isEmpty && scope == "expiring" { scope = "all" }
            }
        }
        .task(id: query) {
            if query.canQuery { await direct.refreshInstalledApplications(for: query.identifiers) }
        }
    }

    private struct InstallationQuery: Equatable {
        let identifiers: Set<String>
        let canQuery: Bool
        let installationMethod: Int
        let remoteConnected: Bool
        let refreshID: UUID
    }

    private var emptyTitle: String {
        let activeScope = effectiveScope
        if !search.isEmpty { return "没有匹配的应用" }
        if activeScope == "expiring" { return "暂无即将到期的应用" }
        if activeScope == "pending" { return "暂无待安装应用" }
        guard activeScope == "updates" else { return "暂无应用" }
        if checker.isAutoChecking || updates.isChecking { return "正在检查更新" }
        if !updates.checkIssues.isEmpty { return "更新检查未完成" }
        if updates.lastCheckedDate == nil { return "尚未检查更新" }
        return "All Apps Up to Date"
    }

    private func selectSortOption(_ option: ApplicationSortOption) {
        if sortOption == option {
            sortAscending.toggle()
        } else {
            sortOptionRaw = option.rawValue
            sortAscending = option.defaultAscending
        }
    }

    private var sortMenu: some View {
        Menu {
            Section("排序方式") {
                Picker("排序方式", selection: Binding(
                    get: { sortOption },
                    set: { selectSortOption($0) }
                )) {
                    ForEach(ApplicationSortOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
            }
            Section("排序方向") {
                Picker("排序方向", selection: $sortAscending) {
                    Text("降序").tag(false)
                    Text("升序").tag(true)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(isCustomSort ? Color.accentColor : Color.secondary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(WSSurface.card))
        }
        .accessibilityLabel("排序方式：\(sortOption.title) \(sortDirectionTitle)")
        .accessibilityIdentifier("library-sort-button")
    }

    private var searchBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索应用", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("清除搜索") }
            }
            .padding(12).background(WSRadius.continuous(12).fill(WSSurface.card))
            Picker("筛选应用", selection: Binding(get: { effectiveScope }, set: { scope = $0 })) {
                Text("全部").tag("all")
                Text("可更新 \(updates.updates.count)").tag("updates")
                Text("待安装 \(pending)").tag("pending")
                if !personal.records.isEmpty { Text("即将到期").tag("expiring") }
            }.pickerStyle(.segmented).accessibilityIdentifier("applications-filter")
        }
    }

    private func applicationCard(_ application: ManagedApplication) -> some View {
        let app = application.primary
        let update = updates.update(for: app)
        let status: DeviceInstallationSnapshot.Status = usesDeviceStatusQuery
            ? direct.installedApplications.status(for: application.id)
            : .unknown
        let statusLabel = direct.installedApplications.displayLabel(
            for: application.id,
            installationMethod: installationMethod,
            hasSignedPackage: application.latestSigned != nil,
            localVersion: app.version
        )
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                FRAppIconView(app: app, size: 57)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name ?? application.id).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    if let record = personal.records[application.id] {
                        Text("个人签名 · \(record.expires.formatted(date: .abbreviated, time: .omitted)) 到期")
                            .font(.caption).foregroundStyle(record.expires.timeIntervalSinceNow < personal.threshold ? Color.orange : Color.secondary)
                    }
                    Text(statusLabel)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("application-installation-status-\(application.id)")
                    Text(AppOperations.sourceName(app) + (AppOperations.sourceStatus(app).map { " · " + $0 } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if let update {
                        if usesDeviceStatusQuery {
                            Text("软件源版本 \(update.remoteVersion) · \(update.sourceProvenance.sourceRepositoryName ?? "软件源")")
                                .font(.caption).foregroundStyle(Color.accentColor)
                        } else {
                            Text("\(app.version ?? "") → \(update.remoteVersion) · \(update.sourceProvenance.sourceRepositoryName ?? "软件源")")
                                .font(.caption).foregroundStyle(Color.accentColor)
                        }
                        if cached(update) { Text("新版已下载").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let cert = Storage.shared.getCertificate(from: app), !AppOperations.isValid(cert) {
                        Label("需重新签名", systemImage: "signature").font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 4)
                action(application, status: status, update: update)
            }
            if let error = signer.installErrors[application.id] { Text(error).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let download = download(for: application) { WSDownloadCard(download: download) }
            if effectiveScope == "updates", let update {
                UpdateReleaseNotesView(releases: update.releaseHistory,
                    sourceName: update.sourceProvenance.sourceRepositoryName ?? "软件源")
            }
        }
        .padding(WSSpacing.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WSRadius.continuous(WSRadius.lg).fill(WSSurface.card))
        .accessibilityIdentifier("application-\(application.id)")
    }

    @ViewBuilder private func action(_ application: ManagedApplication, status: DeviceInstallationSnapshot.Status, update: AppUpdate?) -> some View {
        if let job = signer.currentJob, job.appIdentifier == application.id {
            VStack(spacing: 5) { ProgressView(); Text(signer.currentPhase).font(.caption2).foregroundStyle(.secondary) }
        } else if access.hasActiveApplication(application.id) {
            VStack(spacing: 5) { ProgressView(); Text("安装处理中").font(.caption2).foregroundStyle(.secondary) }
        } else if signer.queue.contains(where: { $0.appIdentifier == application.id }) {
            Text("等待处理").font(.caption).foregroundStyle(.secondary)
        } else if let download = download(for: application) {
            DownloadCompactProgressView(download: download)
        } else if let update {
            let title = status == .notInstalled ? "安装新版" : "Update"
            WSSearchCapsuleButton(title: signer.installErrors[application.id] == nil ? title : "重试更新") { AppOperations.update(update) }
        } else if let signed = application.latestSigned as? Signed {
            let needsPendingInstall = status == .unknown
                && retention.hasPendingInstallation(for: signed.uuid)
                && !(signed.uuid.map(signer.confirmedInstallUUIDs.contains) ?? false)
            if signer.installErrors[application.id] != nil, AppOperations.isAllowed(signed) {
                WSSearchCapsuleButton(title: "重试安装") { signer.enqueueInstall(app: signed) }
            } else if let cert = Storage.shared.getCertificate(from: signed), !AppOperations.isValid(cert), AppOperations.isAllowed(signed) {
                WSSearchCapsuleButton(title: "重新签名") { replacement = CertificateReplacementRequest(apps: [signed]) }
            } else if status == .notInstalled || needsPendingInstall {
                if AppOperations.isAllowed(signed) {
                    WSSearchCapsuleButton(title: "Install") { signer.enqueueInstall(app: signed) }
                } else {
                    Image(systemName: "pause.circle").foregroundStyle(.secondary)
                }
            } else {
                WSSearchCapsuleButton(title: "Open") { UIApplication.openApp(with: application.id) }
            }
        } else if status.isInstalled {
            WSSearchCapsuleButton(title: "Open") { UIApplication.openApp(with: application.id) }
        } else if AppOperations.isAllowed(application.primary) {
            WSSearchCapsuleButton(title: "Install") { signer.requestSignAndInstall(app: application.primary) }
        } else {
            Image(systemName: "pause.circle").foregroundStyle(.secondary)
        }
    }

    private func cached(_ update: AppUpdate) -> Bool {
        UpdateManager.shared.downloadedApp(for: update, among: applications.flatMap(\.packages), isPackageAvailable: {
            guard let directory = Storage.shared.getAppDirectory(for: $0) else { return false }
            return FileManager.default.fileExists(atPath: directory.appendingPathComponent("Info.plist").path)
        }) != nil
    }

    private func download(for application: ManagedApplication) -> Download? {
        downloads.downloads.first { download in
            if let target = download.targetAppUUID { return application.packages.contains { $0.uuid == target } }
            return download.sourceProvenance.map {
                AppBundleIdentifierPreferences.shared.identifier(for: SourceSubscriptionIdentity.bundleIdentifier(from: $0.sourceAppIdentifier)) == application.id
            } == true
        }
    }

    private var addApp: some View {
        Menu {
            Button("从文件导入") { importing = true }
            Button("从 URL 导入") { importingURL = true }
        } label: {
            Label("添加应用", systemImage: "plus.circle.fill").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(14)
                .background(WSRadius.continuous(WSRadius.lg).fill(WSSurface.cardFaded))
        }
    }
}

/// Keep the caption with this screen's native pull-to-refresh indicator.
private struct LibraryRefreshCaption: UIViewRepresentable {
    func makeUIView(context: Context) -> CaptionView { CaptionView() }

    func updateUIView(_ uiView: CaptionView, context: Context) {
        uiView.setNeedsLayout()
    }

    final class CaptionView: UIView {
        private let captionLabel = UILabel()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // SwiftUI installs the refresh control after attaching the content.
            DispatchQueue.main.async { [weak self] in self?.applyCaption() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyCaption()
        }

        private func applyCaption() {
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView, let refreshControl = scrollView.refreshControl {
                    let font = UIFont.preferredFont(forTextStyle: .footnote)
                    // Reserve the native title's space. SwiftUI can hide that title
                    // during refresh, so render the caption in our own label.
                    let spacingTitle = NSAttributedString(string: " ", attributes: [.font: font])
                    if refreshControl.attributedTitle != spacingTitle {
                        refreshControl.attributedTitle = spacingTitle
                    }
                    captionLabel.font = font
                    if captionLabel.superview !== refreshControl {
                        captionLabel.removeFromSuperview()
                        captionLabel.text = "正在检查更新"
                        captionLabel.textColor = .secondaryLabel
                        captionLabel.adjustsFontForContentSizeCategory = true
                        captionLabel.translatesAutoresizingMaskIntoConstraints = false
                        refreshControl.addSubview(captionLabel)
                        NSLayoutConstraint.activate([
                            captionLabel.centerXAnchor.constraint(equalTo: refreshControl.centerXAnchor),
                            captionLabel.bottomAnchor.constraint(equalTo: refreshControl.bottomAnchor, constant: -8),
                            captionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: refreshControl.leadingAnchor, constant: 16),
                            captionLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshControl.trailingAnchor, constant: -16)
                        ])
                    }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
