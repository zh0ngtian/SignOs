## How does it work?

SignOs retains Feather's server and pairing installation methods. Build, TLS configuration and distribution instructions live in [README.md](README.md#building).

To start off, we need a validly signed IPA. We can achieve this with Zsign, using a provided IPA using a `.p12` and `.mobileprovision` pair.

#### Install (Server)

- Use a locally hosted server for hosting the IPA files used for installation, including other assets such as icons, etc.
  - On iOS 18, we need a few entitlements: `Associated Domains`, `Custom Network Protocol`, `MDM Managed Associated Domains`, `Network Extensions`
- Fully Local requires a TLS certificate trusted by the device and a concrete hostname in `commonName.txt`. The app reads `server.crt`, `server.pem` and `commonName.txt` from Documents first, falling back to bundled resources. See README for the current local configuration; a wildcard certificate name is not a valid installation hostname.
- We then use `itms-services://?action=download-manifest&url=<PLIST_URL>` to attempt to initiate an install, by using `UIApplication.open`.

However, due to the changes with iOS 18 with entitlements we will need to provide an alternative way of installing. We have two options here, a way to install locally fully using the local server (the one I have just shown) or use an external HTTPS server that serves as our middle man for our `PLIST_URL`, while having the files still local to us. Lets show the latter.

- This time, lets not include https SSL certificates, rather just have a plain insecure local server.
- Instead of a locally hosting our `PLIST_URL`, we use [plistserver](https://github.com/nekohaxx/plistserver) to host a server online specifically for retrieving it. This still requires a valid HTTPS connection.
- Now, to even initiate the install (due to lack of entitlements from the former) we need to trick iOS into opening the `itms-services://` URL, we can do this by summoning a Safari webview to a locally hosted HTML page with a script to forcefully redirect us to that itms-services URL.

The current Semi Local implementation uses `https://api.palera.in/genPlist`, passing
the bundle identifier, name, version and local IPA URL as query parameters. It does
not upload the IPA. With **Only use localhost address** enabled, iOS fetches the
signed IPA from `http://127.0.0.1:<port>/…ipa` on the same phone. The remote service
only returns an HTTPS manifest and therefore does not need access to that loopback
address. This path was verified on iOS 27.0 with 2.7 MB and 183 MB source packages;
see [device verification and limitations](README.md#install-without-a-private-ca).
The remote manifest service must remain reachable, and system confirmation is
still required; automatic signing and prompting do not mean silent installation.

Opening `itms-services` requests an installation; it does not confirm success. Streaming progress only measures IPA delivery. OneView therefore keeps the signed archive actionable as Install until installation is confirmed, and server-based OTA retains the retry action.

For Semi Local installation, the Safari page is only a trampoline to the system
installation prompt. Both automatic and manual installs close it when the system
starts fetching the IPA, enters installation, or reports a terminal status. If the
user backgrounds SignOs and returns, any remaining installation page closes and
the original native screen is restored. Temporary inactivity from a system prompt
alone does not close the page. Dismissal does not change installation status, stop
the local server, clean up packages, or remove the retry action.

Signing no longer deletes the previous signed archive or its imported package.
With **Replace Old Versions** enabled, cleanup runs after server installation
progress has appeared and then disappears (or returns to zero), or after a paired
installation returns successfully. The imported package is deleted in the same
cleanup step. Ready/prompt-only states and explicit installation errors retain
both packages. Cleanup plans persist across app restarts and also apply to manual
retries. Progress disappearing is a cleanup heuristic, not verification of the
installed version; server-based OTA keeps the Install retry action. The newest
signed archive remains available even after cleanup.
The manual signing option **Delete After Installation** likewise defers deletion
of its imported package until the same installation-end signal.

#### Install (Remote Pairing over loopback VPN)
- Connect to `10.7.0.1:49152` over a local loopback VPN (such as Quantumult X or [LocalDevVPN](https://apps.apple.com/us/app/localdevvpn/id6755608044)) using a stored Remote Pairing record (`public_key`, `private_key`, `identifier`, optional `alt_irk`) kept in Keychain separately from the direct Lockdown pairing file.
- Verify the pairing record (`attempt_pair_verify` + `validate_pairing`), request a TCP listener port, establish a TLS-PSK tunnel with a software TCP adapter, and run an RSD handshake (`RsdHandshake`) plus a live `LockdownClient` probe.
- The verified tunnel is kept alive across operations so subsequent installs, installed-app status queries, and personal signing/renewal (`Lockdown` UDID lookup, `InstallationProxy`, `Misagent` provisioning profiles, and `AfcClient`) reuse the same tunnel (refreshing RSD services on demand without triggering Airplane Mode) and upload staged IPAs to `/PublicStaging/` via `AfcClient` before invoking `InstallationProxyClient`. In **本地服务器** mode, Applications displays local package status and versions without running device queries; **设备配对安装** queries over the Remote Pairing tunnel and **免 VPN 直连** queries over direct Lockdown.
- On Wi-Fi, SignOs silently attempts to establish or reuse the tunnel on foreground entry, Wi-Fi switch, or installed-app status queries (with a short failure cooldown and without altering cellular state). On cellular-only networks where `remotepairingdeviced` rejects cellular loopback handshakes, when **设备配对安装** is selected and the app is active (cold launch, foreground return, unlock, or switch to cellular), SignOs checks `CXCallObserver` first: if a voice/VoIP call is active it skips auto-reconnect; otherwise it automatically invokes the merged **SignOs 连接助手** shortcut (`reconnect`: Airplane Mode on → 3s wait → Airplane Mode off), builds the tunnel inside the offline window, and re-verifies the tunnel once cellular service returns (with a failure/cancel cooldown to prevent redirect loops). Background tasks never toggle Airplane Mode.

This method uses a loopback VPN and a Remote Pairing file. The separate direct method below uses a traditional Lockdown pairing file over local Wi-Fi or Personal Hotspot without a VPN.

#### Direct installation and personal signing

Personal signing uses the active device connection route: Remote Pairing when **设备配对安装** is selected (or when Remote Pairing is the configured/active tunnel in **本地服务器** mode), and the direct Lockdown route otherwise. The direct route uses a local Wi-Fi or Personal Hotspot address of the phone and a trusted pairing record. A probe authenticates the device and establishes a service connection. The installer transfers a staged IPA with AFC, waits for the installation service to finish, and keeps the existing retry and cleanup rules. A shortcut callback only resumes the matching foreground request. No credentials or pairing data are passed to Shortcuts.

The [Rust component](PersonalSigning/src/lib.rs) uses isideload for Apple account and provisioning operations and idevice for paired device operations. The Swift [account bridge](Feather/Personal/PersonalBridge.swift) serializes calls, handles interactive verification and stores per-account state in the Keychain. Zsign receives a temporary encrypted key archive and the profile for the selected target. SignOs compares the certificate and signed entitlements before recording the signed package.

[Personal renewal](Feather/Personal/PersonalSigning.swift) tracks confirmed installs separately from the library display. It checks installed entitlements and existing profiles, then installs a compatible replacement and verifies its UUID and later expiry on the device. Quick renewal does not create a new signed package, change a source version, or clean up an installation plan. For setup, constraints and device verification see the [README](README.md).
