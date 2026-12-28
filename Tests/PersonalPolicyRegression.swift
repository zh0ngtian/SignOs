import Foundation

@main enum PersonalPolicyRegression {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let grants: [String: Any] = [
            "com.apple.developer.team-identifier": "TEAM",
            "application-identifier": "TEAM.example.app",
            "keychain-access-groups": ["TEAM.*"],
            "com.apple.security.application-groups": ["group.alpha"],
            "get-task-allow": true,
        ]
        func profile(_ id: String, _ delta: Double, _ certs: [String] = ["cert"], team: String = "TEAM") throws
            -> PersonalProfile
        {
            let fields: [String: Any] = [
                "UUID": id, "TeamIdentifier": [team], "Entitlements": grants,
                "DeveloperCertificates": certs.map { Data($0.utf8) },
                "ExpirationDate": now.addingTimeInterval(delta), "ProvisionedDevices": ["device"],
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
            let parsed = PersonalProfile(Data([0, 3]) + data + Data([255, 11]))
            return parsed!
        }
        let old = try profile("a", 100)
        let new = try profile("b", 200)
        var installed = grants
        installed["keychain-access-groups"] = ["TEAM.example.app"]
        precondition(new.matches(team: "TEAM", bundle: "example.app", device: "DEVICE"))
        precondition(!new.matches(team: "TEAM", bundle: "other", device: "device"))
        precondition(!new.matches(team: "TEAM", bundle: "example.app", device: "other"))
        precondition(new.canExtend(old, installed: installed, now: now))
        for invalid in try [
            profile("a", 200), profile("b", 99), profile("b", 100), profile("b", -20),
            profile("b", 200, ["other"]), profile("b", 200, team: "OTHER"),
        ] {
            precondition(!invalid.canExtend(old, installed: installed, now: now))
        }
        for key in ["com.apple.security.application-groups", "keychain-access-groups", "com.apple.developer.unknown"] {
            var changed = installed
            changed[key] = ["ungranted"]
            precondition(!new.canExtend(old, installed: changed, now: now))
        }
        precondition(!new.permits([:]) && PersonalProfile(Data("not a profile".utf8)) == nil)

        for scheme in ["signos", "signospersonal"] {
            for action: HotspotLink.Action in [.on, .off, .restart] {
                let token = UUID()
                let link = HotspotLink.url(action, token: token, scheme: scheme)!
                let items = URLComponents(url: link, resolvingAgainstBaseURL: false)!.queryItems!
                func value(_ name: String) -> String { items.first { $0.name == name }!.value! }
                precondition(
                    link.scheme == "shortcuts" && value("text") == action.rawValue && value("name") == HotspotLink.name)
                for reply in HotspotLink.Reply.allCases {
                    let callback = URL(string: value("x-" + reply.rawValue) + "?result=done")!
                    precondition(HotspotLink.reply(callback, token: token, scheme: scheme) == reply)
                    precondition(HotspotLink.reply(callback, token: UUID(), scheme: scheme) == nil)
                    precondition(HotspotLink.reply(callback, token: token, scheme: "other") == nil)
                }
            }
        }
        print("PersonalPolicyRegression passed: device, team, expiry, certificate, permissions, shortcut routing")
    }
}
