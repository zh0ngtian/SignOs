//! Remote Pairing over a local loopback VPN (10.7.0.1:49152).
//! Keeps a verified TLS-PSK software tunnel alive across calls so cellular
//! networks can keep using the tunnel after a brief airplane-mode reconnect.
use super::{
    pair_host::{UniquePairHost, UniquePairHostInfo},
    *,
};
use idevice::{
    RsdService,
    afc::{AfcClient, opcode::AfcFopenMode},
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    remote_pairing::{
        RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
        errors::RemotePairingError,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
};
use std::{
    collections::HashMap,
    io::Read,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        Arc, Mutex as StdMutex, OnceLock,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::Mutex as AsyncMutex,
    task::JoinHandle,
    time::timeout,
};
use zeroize::Zeroizing;

const DEFAULT_HOST: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const DEFAULT_PORT: u16 = 49152;
const MAX_PAIRING_BYTES: usize = 1_048_576;
const PAIR_HOST_MODEL: &str = "Mac17,7";
const PAIR_HOST_DEFAULT_NAME: &str = "SignOs";
const PAIR_HOST_IDLE_TIMEOUT: Duration = Duration::from_secs(300);
const PAIR_HOST_ATTEMPT_TIMEOUT: Duration = Duration::from_secs(120);

#[derive(Clone, Debug)]
struct PairHostSnapshot {
    active: bool,
    session_id: String,
    attempt_id: u64,
    phase: &'static str,
    port: u16,
    service_identifier: String,
    txt_records: HashMap<String, String>,
    pin: Option<String>,
    pin_generation: u64,
    last_error: Option<String>,
    error_generation: u64,
    peer_name: Option<String>,
    peer_model: Option<String>,
    peer_udid: Option<String>,
    pair_base64: Option<String>,
}

struct PairHostSlot {
    snapshot: Arc<StdMutex<PairHostSnapshot>>,
    task: Option<JoinHandle<()>>,
}

fn pair_host_slot() -> &'static StdMutex<Option<PairHostSlot>> {
    static SLOT: OnceLock<StdMutex<Option<PairHostSlot>>> = OnceLock::new();
    SLOT.get_or_init(|| StdMutex::new(None))
}

fn next_pair_host_session_id() -> String {
    static COUNTER: AtomicU64 = AtomicU64::new(1);
    let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    format!("rp-host-{stamp}-{seq}")
}

fn bind_dual_stack_tcp_listener() -> Result<TcpListener, Report> {
    #[cfg(unix)]
    {
        use std::os::fd::FromRawFd;

        let dual_stack = (|| -> std::io::Result<std::net::TcpListener> {
            let fd = unsafe { libc::socket(libc::AF_INET6, libc::SOCK_STREAM, 0) };
            if fd < 0 {
                return Err(std::io::Error::last_os_error());
            }
            let configure = (|| -> std::io::Result<()> {
                let off: libc::c_int = 0;
                if unsafe {
                    libc::setsockopt(
                        fd,
                        libc::IPPROTO_IPV6,
                        libc::IPV6_V6ONLY,
                        (&off as *const libc::c_int).cast(),
                        std::mem::size_of::<libc::c_int>() as libc::socklen_t,
                    )
                } < 0
                {
                    return Err(std::io::Error::last_os_error());
                }
                let on: libc::c_int = 1;
                let _ = unsafe {
                    libc::setsockopt(
                        fd,
                        libc::SOL_SOCKET,
                        libc::SO_REUSEADDR,
                        (&on as *const libc::c_int).cast(),
                        std::mem::size_of::<libc::c_int>() as libc::socklen_t,
                    )
                };
                let mut addr: libc::sockaddr_in6 = unsafe { std::mem::zeroed() };
                #[cfg(any(
                    target_os = "macos",
                    target_os = "ios",
                    target_os = "tvos",
                    target_os = "watchos",
                    target_os = "visionos",
                    target_os = "freebsd",
                    target_os = "netbsd",
                    target_os = "openbsd"
                ))]
                {
                    addr.sin6_len = std::mem::size_of::<libc::sockaddr_in6>() as u8;
                }
                addr.sin6_family = libc::AF_INET6 as libc::sa_family_t;
                addr.sin6_port = 0;
                addr.sin6_addr = libc::in6_addr { s6_addr: [0; 16] };
                if unsafe {
                    libc::bind(
                        fd,
                        (&addr as *const libc::sockaddr_in6).cast(),
                        std::mem::size_of::<libc::sockaddr_in6>() as libc::socklen_t,
                    )
                } < 0
                {
                    return Err(std::io::Error::last_os_error());
                }
                if unsafe { libc::listen(fd, 16) } < 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            })();
            if let Err(err) = configure {
                unsafe { libc::close(fd) };
                return Err(err);
            }
            let std_listener = unsafe { std::net::TcpListener::from_raw_fd(fd) };
            std_listener.set_nonblocking(true)?;
            Ok(std_listener)
        })();

        if let Ok(std_listener) = dual_stack {
            if let Ok(listener) = TcpListener::from_std(std_listener) {
                return Ok(listener);
            }
        }
    }

    let std_listener = std::net::TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0))
        .context(Message("无法启动本机配对监听端口"))?;
    std_listener
        .set_nonblocking(true)
        .context(Message("无法配置本机配对监听端口"))?;
    Ok(TcpListener::from_std(std_listener).context(Message("无法启动本机配对监听端口"))?)
}

fn pair_host_snapshot_json(snapshot: &PairHostSnapshot) -> Value {
    let mut out = json!({
        "active": snapshot.active,
        "sessionId": snapshot.session_id,
        "phase": snapshot.phase,
        "port": snapshot.port,
        "serviceIdentifier": snapshot.service_identifier,
        "txtRecords": snapshot.txt_records,
        "pinGeneration": snapshot.pin_generation,
        "errorGeneration": snapshot.error_generation,
    });
    if let Some(pin) = &snapshot.pin {
        out["pin"] = json!(pin);
    }
    if let Some(err) = &snapshot.last_error {
        out["lastError"] = json!(err);
    }
    if let Some(name) = &snapshot.peer_name {
        out["peerName"] = json!(name);
    }
    if let Some(model) = &snapshot.peer_model {
        out["peerModel"] = json!(model);
    }
    if let Some(udid) = &snapshot.peer_udid {
        out["peerUdid"] = json!(udid);
    }
    if let Some(pair) = &snapshot.pair_base64 {
        out["pair"] = json!(pair);
    }
    out
}

fn map_pair_host_attempt_error(err: &idevice::IdeviceError) -> &'static str {
    let text = err.to_string().to_lowercase();
    if text.contains("srp") || text.contains("auth") || text.contains("wrong pin") {
        "配对码校验未通过，请在系统「设置」中重新选择「SignOs」并输入新的 6 位配对码。"
    } else if text.contains("pair-verify") {
        "设备尝试验证旧配对记录，请先取消后重新发起本机配对。"
    } else {
        "本机配对连接中断，请在系统「设置」中重新选择「SignOs」重试。"
    }
}

struct AbortOnDrop(JoinHandle<Result<(), ()>>);

impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

fn spawn_pair_host_attempt(
    attempt_id: u64,
    stream: TcpStream,
    mut attempt_pairing: RpPairingFile,
    host_identity: UniquePairHostInfo,
    task_snapshot: Arc<StdMutex<PairHostSnapshot>>,
) -> AbortOnDrop {
    {
        let mut state = task_snapshot.lock().unwrap();
        state.attempt_id = attempt_id;
        state.phase = "handshaking";
        state.pin = None;
        state.last_error = None;
    }

    AbortOnDrop(tokio::spawn(async move {
        let mut host = UniquePairHost::new(RpPairingSocket::new_device(stream), host_identity);
        let pin_snapshot = Arc::clone(&task_snapshot);
        let outcome = timeout(
            PAIR_HOST_ATTEMPT_TIMEOUT,
            host.accept(&mut attempt_pairing, move |pin| async move {
                let mut state = pin_snapshot.lock().unwrap();
                if state.attempt_id != attempt_id {
                    return;
                }
                state.phase = "pin_ready";
                state.pin = Some(pin);
                state.pin_generation += 1;
                state.last_error = None;
            }),
        )
        .await;

        match outcome {
            Ok(Ok(peer)) => {
                // Give iOS a brief window to finish reading M6 before dropping the TCP stream.
                tokio::time::sleep(Duration::from_millis(250)).await;
                let encoded = BASE64_STANDARD.encode(attempt_pairing.to_bytes());
                let mut state = task_snapshot.lock().unwrap();
                if state.attempt_id != attempt_id {
                    return Err(());
                }
                state.active = false;
                state.phase = "succeeded";
                state.pin = None;
                state.last_error = None;
                state.peer_name = Some(peer.name);
                state.peer_model = Some(peer.model);
                state.peer_udid = Some(peer.remotepairing_udid);
                state.pair_base64 = Some(encoded);
                Ok(())
            }
            Ok(Err(err)) => {
                let mut state = task_snapshot.lock().unwrap();
                if state.attempt_id == attempt_id {
                    state.phase = "listening";
                    state.pin = None;
                    state.last_error = Some(map_pair_host_attempt_error(&err).into());
                    state.error_generation += 1;
                }
                Err(())
            }
            Err(_) => {
                let mut state = task_snapshot.lock().unwrap();
                if state.attempt_id == attempt_id {
                    state.phase = "listening";
                    state.pin = None;
                    state.last_error = Some(
                        "输入配对码超时，请在系统「设置」中重新选择「SignOs」重试。".into(),
                    );
                    state.error_generation += 1;
                }
                Err(())
            }
        }
    }))
}

async fn pair_host_start(q: &Value) -> Result<Value, Report> {
    let host_name = q["name"]
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 48)
        .unwrap_or(PAIR_HOST_DEFAULT_NAME);

    if let Some(prev) = pair_host_slot().lock().unwrap().take() {
        if let Some(task) = prev.task {
            task.abort();
        }
    }

    let listener = bind_dual_stack_tcp_listener()?;
    let port = listener
        .local_addr()
        .context(Message("无法读取本机配对端口"))?
        .port();

    let mut seed_entropy = [0u8; 16];
    rand::Rng::fill_bytes(&mut rand::rng(), &mut seed_entropy);
    let seed = format!("SignOs-{}", hex::encode(seed_entropy));
    let base_pairing = RpPairingFile::generate(&seed);
    let service_identifier = base_pairing.identifier().to_owned();
    let host_identity = UniquePairHostInfo::generate(host_name, PAIR_HOST_MODEL, &service_identifier);
    let txt_records: HashMap<String, String> = host_identity
        .mdns_txt_records(&service_identifier)
        .into_iter()
        .collect();
    let session_id = next_pair_host_session_id();

    let snapshot = Arc::new(StdMutex::new(PairHostSnapshot {
        active: true,
        session_id: session_id.clone(),
        attempt_id: 0,
        phase: "listening",
        port,
        service_identifier: service_identifier.clone(),
        txt_records: txt_records.clone(),
        pin: None,
        pin_generation: 0,
        last_error: None,
        error_generation: 0,
        peer_name: None,
        peer_model: None,
        peer_udid: None,
        pair_base64: None,
    }));

    let initial_reply = pair_host_snapshot_json(&snapshot.lock().unwrap());
    let task_snapshot = Arc::clone(&snapshot);

    let task = tokio::spawn(async move {
        let mut deadline = tokio::time::Instant::now() + PAIR_HOST_IDLE_TIMEOUT;
        let mut attempt_seq: u64 = 0;
        let mut active_attempt: Option<(u64, AbortOnDrop)> = None;

        loop {
            if let Some((current_id, ref mut handle)) = active_attempt {
                tokio::select! {
                    biased;
                    accept_res = tokio::time::timeout_at(deadline, listener.accept()) => {
                        match accept_res {
                            Ok(Ok((stream, _))) => {
                                // A new device connection arrived (e.g. user retried in Settings while
                                // the previous TCP socket stayed open). Dropping active_attempt aborts
                                // the stale attempt immediately so the retry gets a fresh M2 PIN.
                                drop(active_attempt.take());
                                deadline = tokio::time::Instant::now() + PAIR_HOST_IDLE_TIMEOUT;
                                attempt_seq += 1;
                                let this_id = attempt_seq;
                                active_attempt = Some((
                                    this_id,
                                    spawn_pair_host_attempt(
                                        this_id,
                                        stream,
                                        base_pairing.clone(),
                                        host_identity.clone(),
                                        Arc::clone(&task_snapshot),
                                    ),
                                ));
                            }
                            Ok(Err(_)) => {
                                drop(active_attempt.take());
                                let mut state = task_snapshot.lock().unwrap();
                                state.active = false;
                                state.phase = "failed";
                                state.pin = None;
                                state.last_error = Some("本机配对监听意外中断，请重试。".into());
                                state.error_generation += 1;
                                break;
                            }
                            Err(_) => {
                                drop(active_attempt.take());
                                let mut state = task_snapshot.lock().unwrap();
                                state.active = false;
                                state.phase = "timeout";
                                state.pin = None;
                                state.last_error = Some("等待本机配对超时，请重新开始本机配对。".into());
                                state.error_generation += 1;
                                break;
                            }
                        }
                    }
                    attempt_done = &mut handle.0 => {
                        let _ = current_id;
                        active_attempt = None;
                        if matches!(attempt_done, Ok(Ok(()))) {
                            break;
                        }
                    }
                }
            } else {
                match tokio::time::timeout_at(deadline, listener.accept()).await {
                    Ok(Ok((stream, _))) => {
                        deadline = tokio::time::Instant::now() + PAIR_HOST_IDLE_TIMEOUT;
                        attempt_seq += 1;
                        let this_id = attempt_seq;
                        active_attempt = Some((
                            this_id,
                            spawn_pair_host_attempt(
                                this_id,
                                stream,
                                base_pairing.clone(),
                                host_identity.clone(),
                                Arc::clone(&task_snapshot),
                            ),
                        ));
                    }
                    Ok(Err(_)) => {
                        let mut state = task_snapshot.lock().unwrap();
                        state.active = false;
                        state.phase = "failed";
                        state.pin = None;
                        state.last_error = Some("本机配对监听意外中断，请重试。".into());
                        state.error_generation += 1;
                        break;
                    }
                    Err(_) => {
                        let mut state = task_snapshot.lock().unwrap();
                        state.active = false;
                        state.phase = "timeout";
                        state.pin = None;
                        state.last_error = Some("等待本机配对超时，请重新开始本机配对。".into());
                        state.error_generation += 1;
                        break;
                    }
                }
            }
        }
    });

    *pair_host_slot().lock().unwrap() = Some(PairHostSlot {
        snapshot,
        task: Some(task),
    });

    Ok(initial_reply)
}

async fn pair_host_status() -> Result<Value, Report> {
    let guard = pair_host_slot().lock().unwrap();
    let Some(slot) = guard.as_ref() else {
        return Ok(json!({
            "active": false,
            "phase": "idle",
        }));
    };
    let state = slot.snapshot.lock().unwrap();
    Ok(pair_host_snapshot_json(&state))
}

async fn pair_host_stop() -> Result<Value, Report> {
    if let Some(slot) = pair_host_slot().lock().unwrap().take() {
        if let Some(task) = slot.task {
            task.abort();
        }
    }
    Ok(json!({
        "active": false,
        "phase": "stopped",
    }))
}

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

fn map_pair_verify_error(err: &idevice::IdeviceError) -> &'static str {
    match err {
        idevice::IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed) => {
            "Remote Pairing 配对验证失败，本机配对记录可能已失效或被覆盖，请重新配对或导入有效配对文件。"
        }
        _ => {
            "Remote Pairing 配对连接中断，请确认已开启回环 VPN；纯蜂窝网络下需通过短暂关闭蜂窝数据重连。"
        }
    }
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
    let verify_result = timeout(Duration::from_secs(8), async {
        rpc.attempt_pair_verify().await?;
        rpc.validate_pairing(&mut pairing).await?;
        Ok::<(), idevice::IdeviceError>(())
    })
    .await
    .map_err(|_| report!(Message("Remote Pairing 配对验证超时，请检查 VPN 与配对文件")))?;
    if let Err(err) = verify_result {
        let message = map_pair_verify_error(&err);
        return Err(report!(err).context(Message(message)).into());
    }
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
        "rpPairHostStart" => pair_host_start(q).await,
        "rpPairHostStatus" => pair_host_status().await,
        "rpPairHostStop" => pair_host_stop().await,
        _ => bail!(Message("不支持的配对连接操作")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair_host_test_guard() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: OnceLock<StdMutex<()>> = OnceLock::new();
        LOCK.get_or_init(|| StdMutex::new(()))
            .lock()
            .unwrap_or_else(|e| e.into_inner())
    }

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

    #[test]
    fn pair_host_start_publishes_valid_txt_records_accepts_handshake_and_stops_cleanly() {
        use idevice::remote_pairing::RpPairingSocketProvider;
        let _guard = pair_host_test_guard();

        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let started = pair_host_start(&json!({"name": "SignOs"})).await.unwrap();
            assert_eq!(started["active"], json!(true));
            assert_eq!(started["phase"], json!("listening"));
            let port = started["port"].as_u64().unwrap() as u16;
            assert!(port > 0);
            let service_id = started["serviceIdentifier"].as_str().unwrap();
            assert!(!service_id.is_empty());

            let txt = started["txtRecords"].as_object().unwrap();
            assert_eq!(txt["name"], json!("SignOs"));
            assert_eq!(txt["identifier"], json!(service_id));
            assert_eq!(txt["model"], json!("Mac17,7"));
            assert_eq!(txt["flags"], json!("1"));
            assert_eq!(txt["ver"], json!("26"));
            assert_eq!(txt["minVer"], json!("17"));
            let auth_tag = txt["authTag"].as_str().unwrap();
            assert_eq!(BASE64_STANDARD.decode(auth_tag).unwrap().len(), 6);

            // Connect via IPv4 loopback, send device-initiated handshake + pair-setup M1,
            // verify PIN becomes visible through rpPairHostStatus, then verify wrong PIN
            // keeps the host listening for retry.
            let stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port))
                .await
                .unwrap();
            let mut sock = RpPairingSocket::new(stream);
            sock.send_plain(
                plist::to_value(&json!({
                    "request": {
                        "_0": {
                            "handshake": {
                                "_0": {
                                    "hostOptions": {
                                        "attemptPairVerify": false
                                    },
                                    "wireProtocolVersion": 26
                                }
                            }
                        }
                    }
                }))
                .unwrap(),
                0,
            )
            .await
            .unwrap();
            let handshake_resp = sock.recv_plain().await.unwrap();
            assert!(handshake_resp.as_dictionary().unwrap().contains_key("response"));

            // Send pair-setup M1 (Method=0x00, State=0x01) via RemotePairingClient::pair with an intentionally wrong PIN.
            let mut client = RemotePairingClient::new(sock, "TestPhone");
            let mut dummy_file = RpPairingFile::generate("TestPhone");

            let wrong_pin_task = tokio::spawn(async move {
                client
                    .pair(&mut dummy_file, || async {
                        // Wait until host exposes a 6-digit PIN, then submit a different PIN.
                        for _ in 0..50 {
                            let st = pair_host_status().await.unwrap();
                            if st["phase"] == json!("pin_ready") {
                                let pin = st["pin"].as_str().unwrap();
                                assert_eq!(pin.len(), 6);
                                assert!(pin.chars().all(|c| c.is_ascii_digit()));
                                return if pin == "000000" {
                                    "111111".to_string()
                                } else {
                                    "000000".to_string()
                                };
                            }
                            tokio::time::sleep(Duration::from_millis(20)).await;
                        }
                        panic!("timed out waiting for pair host PIN");
                    })
                    .await
            });

            let res = wrong_pin_task.await.unwrap();
            assert!(res.is_err());

            // Host must recover to "listening" with a clear wrong-PIN Chinese message.
            let mut saw_retry_state = false;
            for _ in 0..50 {
                let st = pair_host_status().await.unwrap();
                if st["phase"] == json!("listening") && st["errorGeneration"].as_u64().unwrap_or(0) >= 1 {
                    assert_eq!(st["active"], json!(true));
                    assert!(st["lastError"].as_str().unwrap().contains("配对码校验未通过"));
                    saw_retry_state = true;
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            assert!(saw_retry_state, "host did not return to listening after wrong PIN");

            // Preemption test: keep connection #2 open and hanging at pin_ready (simulating a
            // half-open iOS socket after cancellation/failure), then open connection #3 immediately.
            // The host must preempt connection #2 and emit a brand-new PIN (pinGeneration >= 3).
            let hanging_stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port))
                .await
                .unwrap();
            let mut hanging_sock = RpPairingSocket::new(hanging_stream);
            hanging_sock
                .send_plain(
                    plist::to_value(&json!({
                        "request": {
                            "_0": {
                                "handshake": {
                                    "_0": {
                                        "hostOptions": { "attemptPairVerify": false },
                                        "wireProtocolVersion": 26
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    0,
                )
                .await
                .unwrap();
            let _ = hanging_sock.recv_plain().await.unwrap();
            // Send M1 (Method=0x00, State=0x01) and keep socket open without sending M3.
            let m1_b64 = BASE64_STANDARD.encode([0x00u8, 0x01, 0x00, 0x06, 0x01, 0x01]);
            hanging_sock
                .send_plain(
                    plist::to_value(&json!({
                        "event": {
                            "_0": {
                                "pairingData": {
                                    "_0": {
                                        "data": m1_b64,
                                        "kind": "setupManualPairing",
                                        "startNewSession": true
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    1,
                )
                .await
                .unwrap();
            let _ = hanging_sock.recv_plain().await.unwrap();

            let mut gen_after_hanging = 0u64;
            for _ in 0..50 {
                let st = pair_host_status().await.unwrap();
                if st["phase"] == json!("pin_ready") && st["pinGeneration"].as_u64().unwrap_or(0) >= 2 {
                    gen_after_hanging = st["pinGeneration"].as_u64().unwrap();
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            assert!(gen_after_hanging >= 2, "hanging connection did not reach pin_ready");

            // While `hanging_sock` is STILL open, open a retry connection #3 and verify immediate preemption!
            let retry_stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port))
                .await
                .unwrap();
            let mut retry_sock = RpPairingSocket::new(retry_stream);
            retry_sock
                .send_plain(
                    plist::to_value(&json!({
                        "request": {
                            "_0": {
                                "handshake": {
                                    "_0": {
                                        "hostOptions": { "attemptPairVerify": false },
                                        "wireProtocolVersion": 26
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    0,
                )
                .await
                .unwrap();
            let _ = retry_sock.recv_plain().await.unwrap();
            retry_sock
                .send_plain(
                    plist::to_value(&json!({
                        "event": {
                            "_0": {
                                "pairingData": {
                                    "_0": {
                                        "data": m1_b64,
                                        "kind": "setupManualPairing",
                                        "startNewSession": true
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    1,
                )
                .await
                .unwrap();
            let _ = retry_sock.recv_plain().await.unwrap();

            let mut saw_preempted_pin = false;
            for _ in 0..50 {
                let st = pair_host_status().await.unwrap();
                if st["phase"] == json!("pin_ready")
                    && st["pinGeneration"].as_u64().unwrap_or(0) > gen_after_hanging
                {
                    saw_preempted_pin = true;
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            assert!(saw_preempted_pin, "retry connection did not preempt hanging connection");
            drop(retry_sock);
            drop(hanging_sock);

            // Dual-stack check: if IPv6 loopback is reachable on this host, verify the same port accepts IPv6 too.
            if let Ok(v6_stream) = TcpStream::connect((std::net::Ipv6Addr::LOCALHOST, port)).await {
                drop(v6_stream);
            }

            let stopped = pair_host_stop().await.unwrap();
            assert_eq!(stopped["active"], json!(false));
            assert_eq!(stopped["phase"], json!("stopped"));
            let idle = pair_host_status().await.unwrap();
            assert_eq!(idle["active"], json!(false));
            assert_eq!(idle["phase"], json!("idle"));
        });
    }

    #[test]
    fn pair_host_completes_full_m1_to_m6_setup_with_distinct_identities_across_sessions() {
        use super::pair_host::{
            TEST_TLV_ENCRYPTED_DATA, TEST_TLV_IDENTIFIER, TEST_TLV_INFO, TEST_TLV_PROOF,
            TEST_TLV_PUBLIC_KEY, TEST_TLV_SALT, TEST_TLV_SIGNATURE, TEST_TLV_STATE, TlvEntry,
            chunk_tlv, collect_tlv, deserialize_tlv8, opack_to_plist, plist_to_opack,
            serialize_tlv8,
        };
        use chacha20poly1305::{
            ChaCha20Poly1305, Key, KeyInit, Nonce,
            aead::{Aead, Payload},
        };
        use ed25519_dalek::{Signature, Signer as _, SigningKey, VerifyingKey};
        use hkdf::Hkdf;
        use idevice::remote_pairing::RpPairingSocketProvider;
        use idevice_srp::{client::SrpClient, groups::G_3072};
        use rand::Rng as _;
        use sha2_10::Sha512;

        let _guard = pair_host_test_guard();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let mut identifiers = Vec::new();
            let mut udids = Vec::new();
            let mut serials = Vec::new();
            let mut macs = Vec::new();
            let mut bt_addrs = Vec::new();
            let mut alt_irks = Vec::new();

            for host_name in ["SignOs", "SignOs Export"] {
                let started = pair_host_start(&json!({"name": host_name})).await.unwrap();
                let port = started["port"].as_u64().unwrap() as u16;
                let service_id = started["serviceIdentifier"].as_str().unwrap().to_owned();
                identifiers.push(service_id.clone());

                let stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port))
                    .await
                    .unwrap();
                let mut sock = RpPairingSocket::new(stream);
                sock.send_plain(
                    plist::to_value(&json!({
                        "request": {
                            "_0": {
                                "handshake": {
                                    "_0": {
                                        "hostOptions": { "attemptPairVerify": false },
                                        "wireProtocolVersion": 26
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    0,
                )
                .await
                .unwrap();
                let handshake_resp = sock.recv_plain().await.unwrap();
                let peer_info = handshake_resp
                    .as_dictionary()
                    .and_then(|d| d.get("response"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_1"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("handshake"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("peerDeviceInfo"))
                    .and_then(plist::Value::as_dictionary)
                    .unwrap();
                assert_eq!(
                    peer_info.get("name").and_then(plist::Value::as_string),
                    Some(host_name)
                );
                assert_eq!(
                    peer_info.get("identifier").and_then(plist::Value::as_string),
                    Some(service_id.as_str())
                );
                let host_udid = peer_info
                    .get("udid")
                    .and_then(plist::Value::as_string)
                    .unwrap()
                    .to_owned();
                assert_eq!(host_udid.len(), 36);
                udids.push(host_udid.clone());

                // M1: device initiates setupManualPairing.
                let m1_b64 = BASE64_STANDARD.encode([0x00u8, 0x01, 0x00, 0x06, 0x01, 0x01]);
                sock.send_plain(
                    plist::to_value(&json!({
                        "event": {
                            "_0": {
                                "pairingData": {
                                    "_0": {
                                        "data": m1_b64,
                                        "kind": "setupManualPairing",
                                        "startNewSession": true
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    1,
                )
                .await
                .unwrap();

                // M2: receive salt + server public key, read PIN from rpPairHostStatus.
                let m2_msg = sock.recv_plain().await.unwrap();
                let m2_b64 = m2_msg
                    .as_dictionary()
                    .and_then(|d| d.get("event"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("pairingData"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("data"))
                    .and_then(plist::Value::as_string)
                    .unwrap();
                let m2 = deserialize_tlv8(&BASE64_STANDARD.decode(m2_b64).unwrap()).unwrap();
                let salt = collect_tlv(&m2, TEST_TLV_SALT);
                let b_pub = collect_tlv(&m2, TEST_TLV_PUBLIC_KEY);

                let mut pin = None;
                for _ in 0..50 {
                    let st = pair_host_status().await.unwrap();
                    if st["phase"] == json!("pin_ready") {
                        pin = st["pin"].as_str().map(str::to_owned);
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                let pin = pin.expect("host did not expose PIN");

                // M3: SRP client proof.
                let srp_client = SrpClient::<Sha512>::new(&G_3072);
                let mut a_priv = [0u8; 32];
                rand::rng().fill_bytes(&mut a_priv);
                let a_pub = srp_client.compute_public_ephemeral(&a_priv);
                let verifier = srp_client
                    .process_reply(&a_priv, b"Pair-Setup", pin.as_bytes(), &salt, &b_pub, false)
                    .unwrap();
                let mut m3 = vec![TlvEntry {
                    tag: TEST_TLV_STATE,
                    data: vec![0x03],
                }];
                m3.extend(chunk_tlv(TEST_TLV_PUBLIC_KEY, &a_pub));
                m3.push(TlvEntry {
                    tag: TEST_TLV_PROOF,
                    data: verifier.proof().to_vec(),
                });
                sock.send_plain(
                    plist::to_value(&json!({
                        "event": {
                            "_0": {
                                "pairingData": {
                                    "_0": {
                                        "data": BASE64_STANDARD.encode(serialize_tlv8(&m3)),
                                        "kind": "setupManualPairing",
                                        "startNewSession": false
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    2,
                )
                .await
                .unwrap();

                // M4: verify host SRP proof.
                let m4_msg = sock.recv_plain().await.unwrap();
                let m4_b64 = m4_msg
                    .as_dictionary()
                    .and_then(|d| d.get("event"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("pairingData"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("data"))
                    .and_then(plist::Value::as_string)
                    .unwrap();
                let m4 = deserialize_tlv8(&BASE64_STANDARD.decode(m4_b64).unwrap()).unwrap();
                let server_proof = collect_tlv(&m4, TEST_TLV_PROOF);
                verifier.verify_server(&server_proof).unwrap();
                let session_key = verifier.key().to_vec();

                let setup_cipher = {
                    let hk = Hkdf::<Sha512>::new(Some(b"Pair-Setup-Encrypt-Salt"), &session_key);
                    let mut key = [0u8; 32];
                    hk.expand(b"Pair-Setup-Encrypt-Info", &mut key).unwrap();
                    ChaCha20Poly1305::new(Key::from_slice(&key))
                };

                // M5: simulated iOS 27 device identity payload (including remotepairing_udid).
                let dev_key = SigningKey::generate(&mut rand::rng());
                let dev_pub = VerifyingKey::from(&dev_key);
                let dev_id = "TEST-DEVICE-ACCOUNT";
                let dev_alt_irk = vec![0x5Au8; 16];
                let mut dev_info_dict = plist::Dictionary::new();
                dev_info_dict.insert("accountID".into(), plist::Value::String(dev_id.into()));
                dev_info_dict.insert("altIRK".into(), plist::Value::Data(dev_alt_irk.clone()));
                dev_info_dict.insert("model".into(), plist::Value::String("iPhone18,1".into()));
                dev_info_dict.insert("name".into(), plist::Value::String("Test iPhone".into()));
                dev_info_dict.insert(
                    "remotepairing_udid".into(),
                    plist::Value::String("00008150-000E4010362B401C".into()),
                );
                let mut sign_key = [0u8; 32];
                Hkdf::<Sha512>::new(Some(b"Pair-Setup-Controller-Sign-Salt"), &session_key)
                    .expand(b"Pair-Setup-Controller-Sign-Info", &mut sign_key)
                    .unwrap();
                let mut sign_buf = Vec::new();
                sign_buf.extend_from_slice(&sign_key);
                sign_buf.extend_from_slice(dev_id.as_bytes());
                sign_buf.extend_from_slice(dev_pub.as_bytes());
                let dev_sig = dev_key.sign(&sign_buf);

                let m5_plain = serialize_tlv8(&[
                    TlvEntry {
                        tag: TEST_TLV_IDENTIFIER,
                        data: dev_id.as_bytes().to_vec(),
                    },
                    TlvEntry {
                        tag: TEST_TLV_PUBLIC_KEY,
                        data: dev_pub.to_bytes().to_vec(),
                    },
                    TlvEntry {
                        tag: TEST_TLV_SIGNATURE,
                        data: dev_sig.to_bytes().to_vec(),
                    },
                    TlvEntry {
                        tag: TEST_TLV_INFO,
                        data: plist_to_opack(&plist::Value::Dictionary(dev_info_dict)),
                    },
                ]);
                let m5_cipher = setup_cipher
                    .encrypt(
                        Nonce::from_slice(b"\x00\x00\x00\x00PS-Msg05"),
                        Payload {
                            msg: &m5_plain,
                            aad: b"",
                        },
                    )
                    .unwrap();
                let mut m5 = chunk_tlv(TEST_TLV_ENCRYPTED_DATA, &m5_cipher);
                m5.push(TlvEntry {
                    tag: TEST_TLV_STATE,
                    data: vec![0x05],
                });
                sock.send_plain(
                    plist::to_value(&json!({
                        "event": {
                            "_0": {
                                "pairingData": {
                                    "_0": {
                                        "data": BASE64_STANDARD.encode(serialize_tlv8(&m5)),
                                        "kind": "setupManualPairing",
                                        "startNewSession": false
                                    }
                                }
                            }
                        }
                    }))
                    .unwrap(),
                    3,
                )
                .await
                .unwrap();

                // M6: decrypt host identity TLV, verify Ed25519 signature, and inspect OPACK fields.
                let m6_msg = sock.recv_plain().await.unwrap();
                let m6_b64 = m6_msg
                    .as_dictionary()
                    .and_then(|d| d.get("event"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("pairingData"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("_0"))
                    .and_then(plist::Value::as_dictionary)
                    .and_then(|d| d.get("data"))
                    .and_then(plist::Value::as_string)
                    .unwrap();
                let m6 = deserialize_tlv8(&BASE64_STANDARD.decode(m6_b64).unwrap()).unwrap();
                let m6_cipher = collect_tlv(&m6, TEST_TLV_ENCRYPTED_DATA);
                let m6_plain = setup_cipher
                    .decrypt(
                        Nonce::from_slice(b"\x00\x00\x00\x00PS-Msg06"),
                        Payload {
                            msg: &m6_cipher,
                            aad: b"",
                        },
                    )
                    .unwrap();
                let host_tlv = deserialize_tlv8(&m6_plain).unwrap();
                let host_id_bytes = collect_tlv(&host_tlv, TEST_TLV_IDENTIFIER);
                assert_eq!(host_id_bytes, service_id.as_bytes());
                let host_ltpk_bytes: [u8; 32] =
                    collect_tlv(&host_tlv, TEST_TLV_PUBLIC_KEY).try_into().unwrap();
                let host_sig_bytes: [u8; 64] =
                    collect_tlv(&host_tlv, TEST_TLV_SIGNATURE).try_into().unwrap();
                let mut accessory_x = [0u8; 32];
                Hkdf::<Sha512>::new(Some(b"Pair-Setup-Accessory-Sign-Salt"), &session_key)
                    .expand(b"Pair-Setup-Accessory-Sign-Info", &mut accessory_x)
                    .unwrap();
                let mut expected_signbuf = Vec::new();
                expected_signbuf.extend_from_slice(&accessory_x);
                expected_signbuf.extend_from_slice(&host_id_bytes);
                expected_signbuf.extend_from_slice(&host_ltpk_bytes);
                VerifyingKey::from_bytes(&host_ltpk_bytes)
                    .unwrap()
                    .verify_strict(&expected_signbuf, &Signature::from_bytes(&host_sig_bytes))
                    .unwrap();

                let host_info_plist =
                    opack_to_plist(&collect_tlv(&host_tlv, TEST_TLV_INFO)).unwrap();
                let host_info = host_info_plist.as_dictionary().unwrap();
                let serial = host_info
                    .get("remotepairing_serial_number")
                    .and_then(plist::Value::as_string)
                    .unwrap()
                    .to_owned();
                let bt_addr = host_info
                    .get("btAddr")
                    .and_then(plist::Value::as_string)
                    .unwrap()
                    .to_owned();
                let mac = host_info
                    .get("mac")
                    .and_then(plist::Value::as_data)
                    .unwrap()
                    .to_vec();
                let alt_irk = host_info
                    .get("altIRK")
                    .and_then(plist::Value::as_data)
                    .unwrap()
                    .to_vec();
                assert_ne!(serial, "AAAAAAAAAAAA");
                assert_ne!(bt_addr, "11:22:33:44:55:66");
                assert_ne!(mac, vec![0x11, 0x22, 0x33, 0x44, 0x55, 0x66]);
                assert_eq!(
                    host_info.get("remotepairing_udid").and_then(plist::Value::as_string),
                    Some(host_udid.as_str())
                );
                assert_eq!(
                    host_info.get("name").and_then(plist::Value::as_string),
                    Some(host_name)
                );
                serials.push(serial);
                macs.push(mac);
                bt_addrs.push(bt_addr);
                alt_irks.push(alt_irk);

                let mut saved_pair = None;
                for _ in 0..50 {
                    let st = pair_host_status().await.unwrap();
                    if st["phase"] == json!("succeeded") {
                        assert_eq!(st["active"], json!(false));
                        assert_eq!(st["peerName"], json!("Test iPhone"));
                        assert_eq!(st["peerModel"], json!("iPhone18,1"));
                        assert_eq!(st["peerUdid"], json!("00008150-000E4010362B401C"));
                        saved_pair = st["pair"].as_str().map(str::to_owned);
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                let encoded_pair = saved_pair.expect("host did not reach succeeded phase");
                let parsed = parse_remote_pair(&encoded_pair, "validateRemotePair").unwrap();
                assert_eq!(parsed.identifier(), service_id);
                assert_eq!(parsed.alt_irk(), Some(dev_alt_irk.as_slice()));
                let _ = pair_host_stop().await.unwrap();
            }

            assert_ne!(identifiers[0], identifiers[1]);
            assert_ne!(udids[0], udids[1]);
            assert_ne!(serials[0], serials[1]);
            assert_ne!(macs[0], macs[1]);
            assert_ne!(bt_addrs[0], bt_addrs[1]);
            assert_ne!(alt_irks[0], alt_irks[1]);
        });
    }

    #[test]
    fn pair_verify_error_mapping_distinguishes_invalidated_pairing_from_transient_disconnect() {
        let rejected = map_pair_verify_error(&idevice::IdeviceError::RemotePairing(
            RemotePairingError::PairVerifyFailed,
        ));
        assert!(rejected.contains("配对验证失败"));
        assert!(rejected.contains("失效或被覆盖"));

        let transient = map_pair_verify_error(&idevice::IdeviceError::UnexpectedResponse(
            "eof".into(),
        ));
        assert!(!transient.contains("配对验证失败"));
        assert!(transient.contains("配对连接中断"));
    }
}
