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
        print("PASS: live installation status, version, missing metadata, and unavailable lookup")
    }
}
