import Foundation

enum ApplicationSortOption: String, CaseIterable, Identifiable {
    case releaseDate
    case name
    case identifier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .releaseDate: "发布时间"
        case .name: "应用名称"
        case .identifier: "应用 ID"
        }
    }

    var defaultAscending: Bool {
        switch self {
        case .releaseDate: false
        case .name, .identifier: true
        }
    }
}

struct ManagedApplication: Identifiable {
    let id: String
    let packages: [any AppInfoPresentable]
    var latestSigned: (any AppInfoPresentable)? { packages.first { $0.isSigned } }
    var primary: any AppInfoPresentable { latestSigned ?? packages[0] }
    var deviceIdentifier: String? { primary.identifier.map { _ in id } }
}

@MainActor
enum AppInventory {
    static func groupIdentifier(for app: any AppInfoPresentable) -> String {
        if !app.isSigned, let identifier = app.identifier {
            return AppBundleIdentifierPreferences.shared.identifier(for: identifier)
        }
        return app.identifier ?? app.uuid ?? "unknown"
    }

    static func applications(
        _ packages: [any AppInfoPresentable],
        sourceUpdateDates: [String: Date] = [:],
        sortOption: ApplicationSortOption = .releaseDate,
        sortAscending: Bool? = nil
    ) -> [ManagedApplication] {
        let ascending = sortAscending ?? sortOption.defaultAscending
        return Dictionary(grouping: packages, by: groupIdentifier)
            .map { key, values in
                ManagedApplication(id: key, packages: values.sorted {
                    if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                    return ($0.uuid ?? "") < ($1.uuid ?? "")
                })
            }
            .sorted { lhs, rhs in
                switch sortOption {
                case .releaseDate:
                    let leftDate = sourceUpdateDates[lhs.id]
                    let rightDate = sourceUpdateDates[rhs.id]
                    if leftDate != rightDate {
                        if let leftDate, let rightDate {
                            return ascending ? leftDate < rightDate : leftDate > rightDate
                        }
                        return leftDate != nil
                    }
                    return compareNamesAscending(lhs, rhs)
                case .name:
                    let comparison = (lhs.primary.name ?? lhs.id).localizedStandardCompare(rhs.primary.name ?? rhs.id)
                    if comparison != .orderedSame {
                        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
                    }
                    return compareIdentifiers(lhs.id, rhs.id, ascending: ascending)
                case .identifier:
                    return compareIdentifiers(lhs.id, rhs.id, ascending: ascending)
                }
            }
    }

    private static func compareNamesAscending(_ lhs: ManagedApplication, _ rhs: ManagedApplication) -> Bool {
        let comparison = (lhs.primary.name ?? lhs.id).localizedStandardCompare(rhs.primary.name ?? rhs.id)
        return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
    }

    private static func compareIdentifiers(_ lhs: String, _ rhs: String, ascending: Bool) -> Bool {
        let comparison = lhs.localizedStandardCompare(rhs)
        if comparison != .orderedSame {
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        if lhs != rhs {
            return ascending ? lhs < rhs : lhs > rhs
        }
        return false
    }
}
