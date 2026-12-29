import Foundation

@main
struct DeviceInstallationSnapshotRegression {
    static func main() throws {
        let fixture = Data(#"{"example.clone":{"version":"1.2.3","build":"45"},"example.no-version":{}}"#.utf8)
        let apps = try JSONDecoder().decode([String: DeviceInstalledApplication].self, from: fixture)
        let snapshot = DeviceInstallationSnapshot(queriedIdentifiers: ["example.clone", "example.no-version", "example.missing"], applications: apps)
        precondition(snapshot.status(for: "example.clone").label == "已安装 · 1.2.3（构建 45）")
        precondition(snapshot.status(for: "example.no-version").isInstalled)
        precondition(snapshot.status(for: "example.no-version").label == "已安装 · 版本未知")
        precondition(snapshot.status(for: "example.missing") == .notInstalled)
        precondition(snapshot.status(for: "example.new") == .unknown)
        precondition(DeviceInstallationSnapshot().status(for: "example.clone") == .unknown)

        // Local server mode (method == 0) uses local signed package state & version instead of device queries.
        precondition(
            DeviceInstallationSnapshot().displayLabel(
                for: "example.clone",
                installationMethod: 0,
                hasSignedPackage: true,
                localVersion: "2.0.1"
            ) == "已安装 · 2.0.1"
        )
        precondition(
            DeviceInstallationSnapshot().displayLabel(
                for: "example.clone",
                installationMethod: 0,
                hasSignedPackage: false,
                localVersion: "2.0.1"
            ) == "待安装 · 2.0.1"
        )
        precondition(
            DeviceInstallationSnapshot().displayLabel(
                for: "example.clone",
                installationMethod: 0,
                hasSignedPackage: true,
                localVersion: ""
            ) == "已安装 · 未知版本"
        )
        precondition(
            snapshot.displayLabel(
                for: "example.clone",
                installationMethod: 1,
                hasSignedPackage: false,
                localVersion: "2.0.1"
            ) == "已安装 · 1.2.3（构建 45）"
        )
        precondition(
            DeviceInstallationSnapshot().displayLabel(
                for: "example.clone",
                installationMethod: 2,
                hasSignedPackage: true,
                localVersion: "2.0.1"
            ) == "无法确认安装状态"
        )
        print("PASS: live installation status, version, missing metadata, local server fallback, and unavailable lookup")
    }
}
