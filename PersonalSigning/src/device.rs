//! Device-local connections only. Swift supplies an address of the current phone,
//! never a remote target or a URL parameter. Require a trusted Lockdown pairing.
use super::*;
use idevice::{
    Idevice, IdeviceError, IdeviceService, RsdService,
    afc::{AfcClient, opcode::AfcFopenMode},
    core_device_proxy::CoreDeviceProxy,
    heartbeat::HeartbeatClient,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    misagent::MisagentClient,
    pairing_file::PairingFile,
    provider::IdeviceProvider,
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
};
use std::{
    io::Read,
    net::{Ipv4Addr, SocketAddr},
    os::fd::AsRawFd,
    pin::Pin,
};
use tokio::net::TcpSocket;
struct LocalPhone(Ipv4Addr, PairingFile);
impl std::fmt::Debug for LocalPhone {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("LocalPhone")
    }
}
impl IdeviceProvider for LocalPhone {
    fn label(&self) -> &str {
        "SignOs"
    }
    fn get_pairing_file(
        &self,
    ) -> Pin<Box<dyn Future<Output = Result<PairingFile, IdeviceError>> + Send>> {
        let record = self.1.clone();
        Box::pin(async move { Ok(record) })
    }
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        let ip = self.0;
        Box::pin(async move {
            let socket = TcpSocket::new_v6()?;
            let loopback = unsafe { libc::if_nametoindex(c"lo0".as_ptr()) };
            if loopback == 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            for (key, val) in [(libc::IPV6_V6ONLY, 0u32), (libc::IPV6_BOUND_IF, loopback)] {
                let rc = unsafe {
                    libc::setsockopt(
                        socket.as_raw_fd(),
                        libc::IPPROTO_IPV6,
                        key,
                        (&val as *const u32).cast(),
                        4,
                    )
                };
                if rc != 0 {
                    return Err(std::io::Error::last_os_error().into());
                }
            }
            let addr = SocketAddr::new(ip.to_ipv6_mapped().into(), port);
            let tcp = socket.connect(addr).await?;
            Ok(Idevice::new(Box::new(tcp), "SignOs"))
        })
    }
}
pub async fn perform(q: &Value) -> Result<Value, Report> {
    let op = field(q, "op")?;
    let record = PairingFile::from_bytes(&BASE64_STANDARD.decode(field(q, "pair")?)?).context(
        Message(if op == "validatePair" {
            "请选择这台设备的完整 Lockdown 配对文件，不能使用 Remote 配对文件。"
        } else {
            "配对文件格式错误"
        }),
    )?;
    if op == "validatePair" {
        return Ok(json!({}));
    }
    let phone = LocalPhone(field(q, "host")?.parse()?, record);
    let mut lock = LockdownClient::connect(&phone)
        .await
        .context(Message("本机直连不可用，请检查无线局域网权限和网络"))?;
    lock.start_session(&phone.1)
        .await
        .context(Message("配对失效，请重新配对"))?;
    let device = lock.get_value(Some("UniqueDeviceID"), None).await?;
    let udid = device
        .as_string()
        .ok_or_else(|| report!(Message("无法确认设备")))?;
    if op != "probe" && field(q, "device")? != udid {
        bail!(Message("配对设备已改变，请重新连接"))
    }
    if phone
        .1
        .udid
        .as_deref()
        .is_some_and(|v| !v.eq_ignore_ascii_case(udid))
    {
        bail!(Message("配对文件属于其他设备"))
    }
    let mut hb = HeartbeatClient::connect(&phone)
        .await
        .context(Message("无法建立设备心跳"))?;
    tokio::spawn(async move {
        let mut interval = 15;
        while let Ok(next) = hb.get_marco(interval).await {
            if hb.send_polo().await.is_err() {
                break;
            }
            interval = next;
        }
    });
    let proxy = CoreDeviceProxy::connect(&phone)
        .await
        .context(Message("无法建立设备直连，请检查 Wi-Fi 同步和配对"))?;
    let port = proxy.tunnel_info().server_rsd_port;
    let mut tunnel = proxy.create_software_tunnel()?.to_async_handle();
    let mut rsd = RsdHandshake::new(tunnel.connect(port).await?)
        .await
        .context(Message("设备服务连接失败"))?;
    let mut result = json!({"udid":udid});
    if op == "probe" {
        return Ok(result);
    }
    if op == "installedApps" {
        let bundles: Vec<String> = serde_json::from_value(q["bundles"].clone())?;
        let mut installer = InstallationProxyClient::connect_rsd(&mut tunnel, &mut rsd).await?;
        let apps = installer
            .get_apps(Some("User"), Some(bundles.clone()))
            .await
            .context(Message("查询已安装应用失败"))?;
        result["installedApps"] = installed_versions(&bundles, &apps)?;
        return Ok(result);
    }
    let bundle = field(q, "bundle")?;
    if op == "install" {
        let mut afc = AfcClient::connect_rsd(&mut tunnel, &mut rsd)
            .await
            .context(Message("无法访问安装暂存区"))?;
        let mut input = std::fs::File::open(field(q, "archive")?)?;
        let remote = format!("PublicStaging/SignOs-{}.ipa", field(q, "job")?);
        if afc.get_file_info("PublicStaging").await.is_err() {
            afc.mk_dir("PublicStaging").await?
        }
        let response = async {
            let mut file = afc.open(&remote, AfcFopenMode::WrOnly).await?;
            let mut chunk = vec![0; 512 * 1024];
            loop {
                let n = input.read(&mut chunk)?;
                if n == 0 {
                    break;
                }
                file.write_entire(&chunk[..n])
                    .await
                    .context(Message("传输安装包失败"))?;
            }
            file.close().await?;
            let mut installer = InstallationProxyClient::connect_rsd(&mut tunnel, &mut rsd).await?;
            installer
                .install(&remote, None)
                .await
                .context(Message("安装未确认，请检查签名、设备配额和开发者模式"))?;
            Ok::<(), Report>(())
        }
        .await;
        let _ = afc.remove(&remote).await;
        response?;
        return Ok(result);
    }
    let profile = if op == "refresh" {
        Some(field(q, "profile")?)
    } else {
        None
    };
    inspect_or_refresh_rsd(&mut tunnel, &mut rsd, op, bundle, profile, &mut result).await?;
    Ok(result)
}

pub(crate) async fn inspect_or_refresh_rsd(
    tunnel: &mut AdapterHandle,
    rsd: &mut RsdHandshake,
    op: &str,
    bundle: &str,
    profile: Option<&str>,
    result: &mut Value,
) -> Result<(), Report> {
    let mut installer = InstallationProxyClient::connect_rsd(tunnel, rsd).await?;
    let apps = installer
        .get_apps(Some("User"), Some(vec![bundle.into()]))
        .await
        .context(Message("查询已安装应用失败"))?;
    let app = apps.get(bundle).and_then(|x| x.as_dictionary());
    result["installed"] = json!(app.is_some());
    if let Some(info) = app {
        if let Some(v) = info.get("Entitlements") {
            let mut bytes = vec![];
            plist::to_writer_binary(&mut bytes, v)?;
            result["entitlements"] = json!(BASE64_STANDARD.encode(bytes));
        }
    }
    if op == "refresh" && app.is_none() {
        bail!(Message("未找到已安装应用"))
    }
    let mut agent = MisagentClient::connect_rsd(tunnel, rsd)
        .await
        .context(Message("无法连接描述文件服务"))?;
    if op == "refresh" {
        let encoded = profile.ok_or_else(|| report!(Message("缺少必要参数")))?;
        let profile = BASE64_STANDARD.decode(encoded)?;
        agent
            .install(profile)
            .await
            .context(Message("更新描述文件失败，请完整重签"))?;
    }
    result["profiles"] = json!(
        agent
            .copy_all()
            .await
            .context(Message("无法确认描述文件状态"))?
            .iter()
            .map(|p| BASE64_STANDARD.encode(p))
            .collect::<Vec<_>>()
    );
    Ok(())
}

pub(crate) fn installed_versions(
    bundles: &[String],
    apps: &HashMap<String, plist::Value>,
) -> Result<Value, Report> {
    let mut versions = serde_json::Map::new();
    for bundle in bundles {
        let Some(app) = apps.get(bundle) else {
            continue;
        };
        let info = app
            .as_dictionary()
            .ok_or_else(|| report!(Message("设备返回的应用信息无法识别")))?;
        let read = |key| info.get(key).and_then(plist::Value::as_string);
        versions.insert(
            bundle.clone(),
            json!({"version": read("CFBundleShortVersionString"), "build": read("CFBundleVersion")}),
        );
    }
    Ok(Value::Object(versions))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installed_versions_report_device_metadata_for_requested_bundle_ids() {
        let dictionary =
            |fields: &[(&str, &str)]| plist::Value::Dictionary(fields.iter().copied().collect());
        let apps = HashMap::from([
            (
                "example.clone".into(),
                dictionary(&[
                    ("CFBundleShortVersionString", "1.0"),
                    ("CFBundleVersion", "12"),
                ]),
            ),
            ("example.no-version".into(), dictionary(&[])),
            (
                "example.original".into(),
                dictionary(&[("CFBundleShortVersionString", "2.0")]),
            ),
        ]);
        let bundles = [
            "example.clone".into(),
            "example.no-version".into(),
            "example.absent".into(),
        ];
        assert_eq!(
            installed_versions(&bundles, &apps).unwrap(),
            json!({
                "example.clone": {"version":"1.0", "build":"12"},
                "example.no-version": {"version":null, "build":null},
            })
        );
        assert!(
            installed_versions(
                &["example.clone".into()],
                &HashMap::from([("example.clone".into(), plist::Value::Boolean(false)),])
            )
            .is_err()
        );
    }
}
