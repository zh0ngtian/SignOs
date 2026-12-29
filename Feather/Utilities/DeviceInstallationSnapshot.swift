import Foundation

struct DeviceInstalledApplication: Decodable, Equatable {
    let version: String?
    let build: String?
}

struct DeviceInstallationSnapshot {
    var queriedIdentifiers: Set<String> = []
    var applications: [String: DeviceInstalledApplication] = [:]

    enum Status: Equatable {
        case unknown
        case notInstalled
        case installed(DeviceInstalledApplication)

        var isInstalled: Bool {
            if case .installed = self { return true }
            return false
        }

        var label: String {
            switch self {
            case .unknown: return "无法确认安装状态"
            case .notInstalled: return "未安装"
            case .installed(let app):
                let version = app.version.flatMap { $0.isEmpty ? nil : $0 } ?? "版本未知"
                let build = app.build.flatMap { $0.isEmpty ? nil : "（构建 \($0)）" } ?? ""
                return "已安装 · \(version)\(build)"
            }
        }
    }

    func status(for identifier: String) -> Status {
        guard queriedIdentifiers.contains(identifier) else { return .unknown }
        return applications[identifier].map(Status.installed) ?? .notInstalled
    }

    func displayLabel(
        for identifier: String,
        installationMethod: Int,
        hasSignedPackage: Bool,
        localVersion: String?
    ) -> String {
        if installationMethod == 0 {
            let version = localVersion.flatMap { $0.isEmpty ? nil : $0 } ?? "未知版本"
            return "\(hasSignedPackage ? "已安装" : "待安装") · \(version)"
        }
        return status(for: identifier).label
    }
}
