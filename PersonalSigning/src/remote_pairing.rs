//! Remote Pairing over a local loopback VPN (10.7.0.1:49152).
//! Keeps a verified TLS-PSK software tunnel alive across calls so cellular
//! networks can keep using the tunnel after a brief airplane-mode reconnect.
use super::*;
use idevice::{
    RsdService,
    afc::{AfcClient, opcode::AfcFopenMode},
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    remote_pairing::{
        RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use std::{
    io::Read,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::OnceLock,
    time::Duration,
};
use tokio::{net::TcpStream, sync::Mutex as AsyncMutex, time::timeout};
use zeroize::Zeroizing;

const DEFAULT_HOST: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const DEFAULT_PORT: u16 = 49152;
const MAX_PAIRING_BYTES: usize = 1_048_576;

struct RemotePairingSession {
    adapter: AdapterHandle,
    rsd_port: u16,
    handshake: RsdHandshake,
    service_count: usize,
    udid: Option<String>,
    _pairing: RemotePairingClient<RpPairingSocket<TcpStream>>,
}

impl RemotePairingSession {
    async fn refresh_services(&mut self) -> Result<(), Report> {
        let stream = timeout(Duration::from_secs(5), self.adapter.connect(self.rsd_port))
            .await
            .map_err(|_| report!(Message("配对隧道无响应，请重新连接")))?
            .context(Message("配对隧道已断开，请重新连接"))?;
        let handshake = timeout(Duration::from_secs(5), RsdHandshake::new(stream))
            .await
            .map_err(|_| report!(Message("设备服务握手超时，请重新连接")))?
            .context(Message("设备服务握手失败，请重新连接"))?;
        self.service_count = handshake.services.len();
        self.handshake = handshake;
        Ok(())
    }

    async fn verify_service(&mut self) -> Result<Option<String>, Report> {
        let mut lock = timeout(
            Duration::from_secs(5),
            LockdownClient::connect_rsd(&mut self.adapter, &mut self.handshake),
        )
        .await
        .map_err(|_| report!(Message("设备服务启动超时，请重新连接")))?
        .context(Message("无法打开设备服务，请重新连接"))?;

        let version = timeout(
            Duration::from_secs(5),
            lock.get_value(Some("ProductVersion"), None),
        )
        .await
        .map_err(|_| report!(Message("设备服务应答超时，请重新连接")))?
        .context(Message("设备服务已断开，请重新连接"))?;
        if version.as_string().is_none() {
            bail!(Message("设备服务应答无效"));
        }

        let udid = timeout(
            Duration::from_secs(3),
            lock.get_value(Some("UniqueDeviceID"), None),
        )
        .await
        .ok()
        .and_then(|res| res.ok())
        .and_then(|val| val.as_string().map(str::to_owned));
        Ok(udid)
    }
}

fn session_slot() -> &'static AsyncMutex<Option<RemotePairingSession>> {
    static SESSION: OnceLock<AsyncMutex<Option<RemotePairingSession>>> = OnceLock::new();
    SESSION.get_or_init(|| AsyncMutex::new(None))
}

fn parse_remote_pair(encoded: &str, op: &str) -> Result<RpPairingFile, Report> {
    let invalid = if op == "validateRemotePair" {
        "请选择这台设备的 Remote Pairing 配对文件，不能使用传统 Lockdown 配对文件。"
    } else {
        "Remote Pairing 配对文件格式错误"
    };
    let bytes = Zeroizing::new(
        BASE64_STANDARD
            .decode(encoded)
            .map_err(|_| report!(Message(invalid)))?,
    );
    if bytes.is_empty() || bytes.len() >= MAX_PAIRING_BYTES {
        bail!(Message(invalid));
    }
    let record = RpPairingFile::from_bytes(&bytes).map_err(|_| report!(Message(invalid)))?;
    let id = record.identifier();
    if id.is_empty() || id.len() > 128 || id.contains('\0') {
        bail!(Message(invalid));
    }
    Ok(record)
}

fn parse_local_endpoint(q: &Value) -> Result<SocketAddr, Report> {
    let ip: IpAddr = match q["host"].as_str().filter(|s| !s.is_empty()) {
        Some(raw) => raw
            .parse()
            .map_err(|_| report!(Message("本机回环地址无效")))?,
        None => IpAddr::V4(DEFAULT_HOST),
    };
    let allowed = ip.is_loopback() || ip == IpAddr::V4(DEFAULT_HOST);
    if !allowed {
        bail!(Message("只允许连接本机回环 VPN 地址"));
    }
    let port = q["port"]
        .as_u64()
        .and_then(|p| u16::try_from(p).ok())
        .filter(|&p| p > 0)
        .unwrap_or(DEFAULT_PORT);
    Ok(SocketAddr::new(ip, port))
}

async fn connect(q: &Value) -> Result<Value, Report> {
    let mut pairing = parse_remote_pair(field(q, "pair")?, "rpConnect")?;
    let address = parse_local_endpoint(q)?;

    let mut guard = session_slot().lock().await;
    *guard = None;

    let stream = timeout(Duration::from_secs(5), TcpStream::connect(address))
        .await
        .map_err(|_| {
            report!(Message(
                "连接本机 VPN 回环超时，请确认已开启 Quantumult X 或 LocalDevVPN 等回环 VPN"
            ))
        })?
        .context(Message(
            "无法连接本机 VPN 回环（10.7.0.1:49152），请确认已开启 Quantumult X 或 LocalDevVPN 等回环 VPN",
        ))?;

    let mut rpc = RemotePairingClient::new(RpPairingSocket::new(stream), "SignOs");
    timeout(Duration::from_secs(8), async {
        rpc.attempt_pair_verify().await?;
        rpc.validate_pairing(&mut pairing).await?;
        Ok::<(), idevice::IdeviceError>(())
    })
    .await
    .map_err(|_| report!(Message("Remote Pairing 配对验证超时，请检查 VPN 与配对文件")))?
    .context(Message(
        "Remote Pairing 配对验证失败。请确认配对文件有效；纯蜂窝网络下需通过飞行模式重连。",
    ))?;
    drop(pairing);

    let tunnel_port = timeout(Duration::from_secs(5), rpc.create_tcp_listener())
        .await
        .map_err(|_| report!(Message("创建隧道端口超时")))?
        .context(Message("无法创建设备隧道端口"))?;
    let tunnel_stream = timeout(
        Duration::from_secs(5),
        TcpStream::connect(SocketAddr::new(address.ip(), tunnel_port)),
    )
    .await
    .map_err(|_| report!(Message("连接设备隧道端口超时")))?
    .context(Message("无法连接设备隧道端口"))?;
    let tunnel = timeout(
        Duration::from_secs(8),
        connect_tls_psk_tunnel_native(tunnel_stream, rpc.encryption_key()),
    )
    .await
    .map_err(|_| report!(Message("建立 TLS 隧道超时")))?
    .context(Message("无法建立设备 TLS 隧道"))?;

    let client = tunnel
        .info
        .client_address
        .parse()
        .context(Message("隧道客户端地址无效"))?;
    let server = tunnel
        .info
        .server_address
        .parse()
        .context(Message("隧道服务端地址无效"))?;
    let rsd_port = tunnel.info.server_rsd_port;
    let mtu = tunnel.info.mtu as usize;
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), client, server);
    adapter.set_mss(mtu.saturating_sub(60));
    let mut adapter = adapter.to_async_handle();

    let rsd_stream = timeout(Duration::from_secs(5), adapter.connect(rsd_port))
        .await
        .map_err(|_| report!(Message("连接设备 RSD 服务超时")))?
        .context(Message("无法连接设备 RSD 服务"))?;
    let handshake = timeout(Duration::from_secs(5), RsdHandshake::new(rsd_stream))
        .await
        .map_err(|_| report!(Message("设备 RSD 握手超时")))?
        .context(Message("设备 RSD 握手失败"))?;
    let service_count = handshake.services.len();

    let mut session = RemotePairingSession {
        adapter,
        rsd_port,
        handshake,
        service_count,
        udid: None,
        _pairing: rpc,
    };
    session.udid = session.verify_service().await?;

    let reply = json!({
        "connected": true,
        "services": session.service_count,
        "udid": session.udid,
    });
    *guard = Some(session);
    Ok(reply)
}

async fn probe() -> Result<Value, Report> {
    let mut guard = session_slot().lock().await;
    let Some(session) = guard.as_mut() else {
        return Ok(json!({"connected": false}));
    };
    if session.refresh_services().await.is_err() {
        *guard = None;
        return Ok(json!({"connected": false}));
    }
    match session.verify_service().await {
        Ok(udid) => {
            if udid.is_some() {
                session.udid = udid;
            }
            Ok(json!({
                "connected": true,
                "services": session.service_count,
                "udid": session.udid,
            }))
        }
        Err(_) => {
            *guard = None;
            Ok(json!({"connected": false}))
        }
    }
}

async fn disconnect() -> Result<Value, Report> {
    let mut guard = session_slot().lock().await;
    *guard = None;
    Ok(json!({"connected": false}))
}

async fn installed_apps(q: &Value) -> Result<Value, Report> {
    let bundles: Vec<String> = serde_json::from_value(q["bundles"].clone())
        .context(Message("缺少要查询的应用列表"))?;
    let mut guard = session_slot().lock().await;
    let Some(session) = guard.as_mut() else {
        return Ok(json!({"connected": false}));
    };
    if session.refresh_services().await.is_err() {
        *guard = None;
        return Ok(json!({"connected": false}));
    }
    let installer = timeout(
        Duration::from_secs(5),
        InstallationProxyClient::connect_rsd(&mut session.adapter, &mut session.handshake),
    )
    .await;
    let Ok(Ok(mut installer)) = installer else {
        *guard = None;
        return Ok(json!({"connected": false}));
    };
    let apps = timeout(
        Duration::from_secs(8),
        installer.get_apps(Some("User"), Some(bundles.clone())),
    )
    .await
    .map_err(|_| report!(Message("查询已安装应用超时")))?
    .context(Message("查询已安装应用失败"))?;
    Ok(json!({
        "connected": true,
        "services": session.service_count,
        "udid": session.udid,
        "installedApps": device::installed_versions(&bundles, &apps)?,
    }))
}

async fn verify_expected_device(
    session: &mut RemotePairingSession,
    q: &Value,
    require_udid: bool,
) -> Result<(), Report> {
    if session.udid.is_none() && (require_udid || q["device"].as_str().is_some_and(|s| !s.is_empty())) {
        session.udid = session.verify_service().await?;
    }
    if require_udid && session.udid.is_none() {
        bail!(Message("无法确认设备"));
    }
    if let Some(expected) = q["device"].as_str().filter(|s| !s.is_empty()) {
        if session.udid.as_deref() != Some(expected) {
            bail!(Message("配对设备已改变，请重新连接"));
        }
    }
    Ok(())
}

async fn inspect_or_refresh(q: &Value, op: &str) -> Result<Value, Report> {
    let bundle = field(q, "bundle")?;
    let profile = if op == "refresh" {
        Some(field(q, "profile")?)
    } else {
        None
    };

    let mut guard = session_slot().lock().await;
    let Some(session) = guard.as_mut() else {
        bail!(Message("配对隧道未连接"));
    };
    if let Err(err) = session.refresh_services().await {
        *guard = None;
        return Err(err);
    }
    if let Err(err) = verify_expected_device(session, q, true).await {
        if session.refresh_services().await.is_err() {
            *guard = None;
        }
        return Err(err);
    }

    let mut result = json!({
        "connected": true,
        "services": session.service_count,
        "udid": session.udid,
    });
    if let Err(err) = device::inspect_or_refresh_rsd(
        &mut session.adapter,
        &mut session.handshake,
        op,
        bundle,
        profile,
        &mut result,
    )
    .await
    {
        if session.refresh_services().await.is_err() {
            *guard = None;
        }
        return Err(err);
    }

    Ok(result)
}

async fn install(q: &Value) -> Result<Value, Report> {
    let archive = field(q, "archive")?;
    let job = field(q, "job")?;

    let mut guard = session_slot().lock().await;
    let Some(session) = guard.as_mut() else {
        bail!(Message("配对隧道未连接"));
    };
    if let Err(err) = session.refresh_services().await {
        *guard = None;
        return Err(err);
    }
    if let Err(err) = verify_expected_device(session, q, false).await {
        if session.refresh_services().await.is_err() {
            *guard = None;
        }
        return Err(err);
    }

    let mut afc = AfcClient::connect_rsd(&mut session.adapter, &mut session.handshake)
        .await
        .context(Message("无法访问安装暂存区"))?;
    let mut input = std::fs::File::open(archive).context(Message("无法读取安装包"))?;
    let remote = format!("PublicStaging/SignOs-{job}.ipa");
    if afc.get_file_info("PublicStaging").await.is_err() {
        afc.mk_dir("PublicStaging")
            .await
            .context(Message("无法创建安装暂存目录"))?;
    }

    let response = async {
        let mut file = afc
            .open(&remote, AfcFopenMode::WrOnly)
            .await
            .context(Message("无法写入安装暂存区"))?;
        let mut chunk = vec![0; 512 * 1024];
        loop {
            let n = input.read(&mut chunk).context(Message("读取安装包失败"))?;
            if n == 0 {
                break;
            }
            file.write_entire(&chunk[..n])
                .await
                .context(Message("传输安装包失败"))?;
        }
        file.close().await.context(Message("结束传输安装包失败"))?;

        let mut installer =
            InstallationProxyClient::connect_rsd(&mut session.adapter, &mut session.handshake)
                .await
                .context(Message("无法连接系统安装服务"))?;
        installer
            .install(&remote, None)
            .await
            .context(Message("安装未确认，请检查签名、设备配额和开发者模式"))?;
        Ok::<(), Report>(())
    }
    .await;
    let _ = afc.remove(&remote).await;

    if let Err(err) = response {
        if session.refresh_services().await.is_err() {
            *guard = None;
        }
        return Err(err);
    }

    Ok(json!({
        "connected": true,
        "services": session.service_count,
        "udid": session.udid,
    }))
}

pub async fn perform(q: &Value) -> Result<Value, Report> {
    let op = field(q, "op")?;
    match op {
        "validateRemotePair" => {
            let _ = parse_remote_pair(field(q, "pair")?, op)?;
            Ok(json!({}))
        }
        "rpConnect" => connect(q).await,
        "rpProbe" => probe().await,
        "rpDisconnect" => disconnect().await,
        "rpInstalledApps" => installed_apps(q).await,
        "rpInspect" => inspect_or_refresh(q, "inspect").await,
        "rpRefresh" => inspect_or_refresh(q, "refresh").await,
        "rpInstall" => install(q).await,
        _ => bail!(Message("不支持的配对连接操作")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_remote_pair_accepts_generated_rp_file_and_rejects_lockdown_plist() {
        let valid = RpPairingFile::generate("SignOs-Test").to_bytes();
        let encoded = BASE64_STANDARD.encode(&valid);
        assert!(parse_remote_pair(&encoded, "validateRemotePair").is_ok());

        let lockdown_like = b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>HostID</key><string>ABC</string></dict></plist>";
        let err = parse_remote_pair(&BASE64_STANDARD.encode(lockdown_like), "validateRemotePair")
            .unwrap_err();
        assert_eq!(
            public_error(&err),
            "请选择这台设备的 Remote Pairing 配对文件，不能使用传统 Lockdown 配对文件。"
        );
    }

    #[test]
    fn endpoint_validation_restricts_to_loopback_or_vpn_loopback() {
        let default = parse_local_endpoint(&json!({})).unwrap();
        assert_eq!(default, SocketAddr::new(IpAddr::V4(DEFAULT_HOST), DEFAULT_PORT));

        let loopback = parse_local_endpoint(&json!({"host": "127.0.0.1", "port": 12345})).unwrap();
        assert_eq!(loopback.port(), 12345);

        let rejected = parse_local_endpoint(&json!({"host": "192.168.1.10"})).unwrap_err();
        assert_eq!(public_error(&rejected), "只允许连接本机回环 VPN 地址");
    }

    #[test]
    fn probe_and_disconnect_work_when_no_session_is_active() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let d = disconnect().await.unwrap();
            assert_eq!(d["connected"], json!(false));
            let p = probe().await.unwrap();
            assert_eq!(p["connected"], json!(false));
            let apps = installed_apps(&json!({"bundles": ["example.app"]}))
                .await
                .unwrap();
            assert_eq!(apps["connected"], json!(false));
            assert!(apps.get("installedApps").is_none());
            let err = install(&json!({"archive": "/nonexistent.ipa", "job": "1"}))
                .await
                .unwrap_err();
            assert_eq!(public_error(&err), "配对隧道未连接");
            let inspect_err = inspect_or_refresh(&json!({"bundle": "example.app"}), "inspect")
                .await
                .unwrap_err();
            assert_eq!(public_error(&inspect_err), "配对隧道未连接");
            let refresh_err = inspect_or_refresh(
                &json!({"bundle": "example.app", "profile": "AQI="}),
                "refresh",
            )
            .await
            .unwrap_err();
            assert_eq!(public_error(&refresh_err), "配对隧道未连接");
            let missing_bundle = inspect_or_refresh(&json!({}), "inspect")
                .await
                .unwrap_err();
            assert_eq!(public_error(&missing_bundle), "缺少必要参数");
            let missing_profile = inspect_or_refresh(&json!({"bundle": "example.app"}), "refresh")
                .await
                .unwrap_err();
            assert_eq!(public_error(&missing_profile), "缺少必要参数");
        });
    }
}
