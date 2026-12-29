import SwiftUI
import CoreData
import AltSourceKit

struct SourcesView: View {
    @StateObject private var viewModel = SourcesViewModel.shared
    @State private var isAdding = false
    @State private var sourceToRemove: AltSource?
    @State private var confirmsRemoval = false
    @State private var searchText = ""
    @ObservedObject private var access = SourceAccessManager.shared
    @State private var refreshDates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @FetchRequest(entity: AltSource.entity(), sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)], animation: .snappy)
    private var sources: FetchedResults<AltSource>

    private struct SearchMatch: Identifiable {
        let source: AltSource
        let repository: ASRepository
        let app: ASRepository.App
        var id: String { "\(source.identifier ?? source.sourceURL?.absoluteString ?? "")|\(app.currentUniqueId)" }
    }

    private var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchMatches: [SearchMatch] {
        guard !trimmedSearch.isEmpty else { return [] }
        var matches: [SearchMatch] = []
        for source in sources {
            guard let repository = viewModel.sources[source] else { continue }
            for app in repository.apps {
                if app.currentName.localizedCaseInsensitiveContains(trimmedSearch)
                    || (app.id?.localizedCaseInsensitiveContains(trimmedSearch) ?? false)
                    || (app.developer?.localizedCaseInsensitiveContains(trimmedSearch) ?? false)
                    || (app.currentDescription?.localizedCaseInsensitiveContains(trimmedSearch) ?? false)
                {
                    matches.append(SearchMatch(source: source, repository: repository, app: app))
                }
            }
        }
        return matches
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: WSSpacing.sectionGap) {
                    HStack(alignment: .bottom, spacing: 12) {
                        WSHeroHeader(eyebrow: "SignOs", title: .localized("Sources"))
                        Button { isAdding = true } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(WSSurface.card))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(.localized("Add Source"))
                        .accessibilityIdentifier("sources-add-button")
                    }
                    if !sources.isEmpty {
                        searchBar
                    }
                    if viewModel.isSynchronizingSources {
                        ProgressView("正在同步软件源…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !viewModel.sourceRefreshIssues.isEmpty {
                        Label(viewModel.sourceRefreshIssues.joined(separator: "\n"), systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !trimmedSearch.isEmpty {
                        searchResultsSection
                    } else if sources.isEmpty {
                        WSEmptyState(
                            icon: "externaldrive.badge.plus",
                            title: "暂无软件源",
                            message: "添加软件源后即可浏览、搜索并安装应用。"
                        )
                        Button { isAdding = true } label: {
                            Label(.localized("Add Source"), systemImage: "plus.circle.fill")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(WSSpacing.lg)
                                .background(WSRadius.continuous(WSRadius.lg).fill(WSSurface.cardFaded))
                        }
                        .buttonStyle(.borderless)
                    } else {
                        VStack(spacing: WSSpacing.md) {
                            ForEach(sources) { source in sourceCard(source) }
                        }
                    }
                }
                .padding(.horizontal, WSSpacing.screenPadding)
                .padding(.top, WSSpacing.xs)
                .padding(.bottom, WSSpacing.xxl + 8)
            }
            .background(WSSurface.background)
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await SourcesViewModel.shared.synchronizeAndRefreshSources() }
            .sheet(isPresented: $isAdding) { SourcesAddView() }
            .confirmationDialog("移除软件源？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("移除软件源", role: .destructive) {
                    guard let source = sourceToRemove, !source.isDeleted else { return }
                    access.setEnabled(false, for: source)
                    Storage.shared.deleteSource(for: source)
                    sourceToRemove = nil
                }
            }
        }
        .task(id: Array(sources)) { await viewModel.fetchSources(sources) }
        .onReceive(viewModel.$sources) { _ in
            refreshDates = UserDefaults.standard.dictionary(forKey: "SignOs.sourceRefreshDates") as? [String: Date] ?? [:]
        }
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索全部软件源中的应用", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("sources-search-field")
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(12)
        .background(WSRadius.continuous(12).fill(WSSurface.card))
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        let matches = searchMatches
        if matches.isEmpty {
            WSEmptyState(
                icon: "magnifyingglass",
                title: "没有匹配的应用",
                message: "未在已加载的软件源中找到“\(trimmedSearch)”。"
            )
        } else {
            VStack(alignment: .leading, spacing: WSSpacing.md) {
                Text("找到 \(matches.count) 个应用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LazyVStack(spacing: WSSpacing.md) {
                    ForEach(matches.prefix(80)) { match in
                        NavigationLink {
                            SourceAppsDetailView(
                                sourceURL: match.source.sourceURL,
                                source: match.repository,
                                app: match.app
                            )
                        } label: {
                            HStack(spacing: WSSpacing.md) {
                                WSAppIcon(url: match.app.iconURL, size: 52, cornerRadius: 12)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(match.app.currentName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                    Text(verbatim: [
                                        match.app.currentVersion,
                                        match.source.name
                                    ].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                WSOneViewGetButton(
                                    sourceURL: match.source.sourceURL,
                                    source: match.repository,
                                    app: match.app,
                                    idleTitle: "Install"
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(WSSpacing.cardPadding)
                            .background(WSRadius.continuous(WSRadius.lg).fill(WSSurface.card))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func sourceCard(_ source: AltSource) -> some View {
        NavigationLink { SourceAppsView(object: [source], viewModel: viewModel) } label: {
            HStack(spacing: WSSpacing.lg) {
                WSAppIcon(url: source.iconURL, size: 48, cornerRadius: 11)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.name ?? .localized("Source"))
                        .font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text((access.isEnabled(source) ? "" : "已禁用 · ") + caption(source)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("浏览此软件源的全部应用，长按可启用、禁用或移除软件源")
        .padding(WSSpacing.lg)
        .background(WSRadius.continuous(WSRadius.xl).fill(WSSurface.card))
        .contextMenu {
            Button(access.isEnabled(source) ? "禁用软件源" : "启用软件源",
                   systemImage: access.isEnabled(source) ? "pause.circle" : "play.circle") {
                access.setEnabled(!access.isEnabled(source), for: source)
            }
            .accessibilityIdentifier("source-toggle-enabled")
            Button("移除软件源", systemImage: "trash", role: .destructive) {
                sourceToRemove = source
                confirmsRemoval = true
            }
        }
    }

    private func caption(_ source: AltSource) -> String {
        guard let repository = viewModel.sources[source] else {
            return viewModel.isFinished ? "无法刷新，下拉重试" : "正在刷新…"
        }
        let count = repository.apps.count
        let base = String.localized("%lld apps", arguments: count)
        guard let date = refreshDates[source.identifier ?? ""] else { return base }
        return base + " · " + date.formatted(.relative(presentation: .named))
    }
}

struct SourceManagementSection: View {
    @ObservedObject var source: AltSource
    @ObservedObject var viewModel: SourcesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false
    @ObservedObject private var access = SourceAccessManager.shared

    var body: some View {
        Section {
            Button("移除软件源", role: .destructive) { confirmsRemoval = true }
                .accessibilityIdentifier("source-remove")
        }
        .confirmationDialog("移除软件源？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("移除软件源", role: .destructive) { access.setEnabled(false, for: source); Storage.shared.deleteSource(for: source); dismiss() }
        }
    }
}
