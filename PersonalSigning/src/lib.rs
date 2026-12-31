//! C boundary used only from SignOs's serial worker. Never log input or service responses.
use base64::prelude::*;
use isideload::{
    SideloadError,
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{AppleAccount, TwoFactorCallbackResponse},
    dev::{certificates::CertificatesApi, developer_session::*, teams::DeveloperTeam},
    util::storage::SideloadingStorage,
};
use rootcause::prelude::*;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use x509_cert::der::Encode;
mod certificate;
mod device;
mod pair_host;
mod remote_pairing;

#[derive(Debug)]
struct Message(&'static str);
impl std::fmt::Display for Message {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}

#[derive(Debug)]
enum DeveloperRequestFailure {
    Certificate(Option<i64>),
    RegisterAppId(Option<i64>),
}

impl DeveloperRequestFailure {
    fn developer_code(error: &Report) -> Option<i64> {
        error.iter_reports().find_map(|node| {
            match node.downcast_current_context::<SideloadError>() {
                Some(SideloadError::DeveloperError(code, _)) => Some(*code),
                _ => None,
            }
        })
    }

    fn certificate(error: Report) -> Report {
        let code = Self::developer_code(&error);
        error.context(Self::Certificate(code)).into()
    }

    fn register_app_id(error: Report) -> Report {
        let code = Self::developer_code(&error);
        error.context(Self::RegisterAppId(code)).into()
    }
}

impl std::fmt::Display for DeveloperRequestFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            // The pinned signing library identifies this Apple code as the certificate limit.
            Self::Certificate(Some(7460)) => {
                f.write_str("此团队的开发证书已达到上限（Apple 7460）。已有证书未被吊销。")
            }
            Self::Certificate(Some(code)) => write!(f, "读取或申请开发证书失败（Apple 错误码 {code}）。"),
            Self::Certificate(None) => f.write_str("无法读取或申请开发证书。请检查网络和所选开发者团队后重试。"),
            Self::RegisterAppId(Some(9401)) => f.write_str(concat!(
                "当前 Apple 开发团队无法注册这个 App 原来的 Bundle ID（Apple 9401）。\n\n",
                "要继续，请打开该应用的「应用详情」，在「Bundle ID」中设置一个新标识（本机 Bundle ID），再点「签名并安装」继续个人签名。\n\n",
                "iPhone 会把它当作独立 App 安装。原 App 的本地数据会留在原 App 里。",
            )),
            Self::RegisterAppId(Some(9416)) => {
                f.write_str("Apple 拒绝了 App ID 的注册名称（Apple 9416）。")
            }
            Self::RegisterAppId(Some(code)) => write!(f, "注册 App ID 失败（Apple 错误码 {code}）。"),
            Self::RegisterAppId(None) => f.write_str("无法注册 App ID。请检查网络和所选开发者团队后重试。"),
        }
    }
}

fn public_error(error: &Report) -> String {
    if let Some(failure) = error.downcast_current_context::<DeveloperRequestFailure>() {
        return failure.to_string();
    }
    error
        .downcast_current_context::<Message>()
        .map(|message| message.0)
        .unwrap_or("操作失败，请检查授权和网络")
        .to_owned()
}

#[derive(Clone)]
struct Vault(Arc<Mutex<HashMap<String, String>>>);
impl SideloadingStorage for Vault {
    fn store(&self, k: &str, v: &str) -> Result<(), Report> {
        self.0.lock().unwrap().insert(k.into(), v.into());
        Ok(())
    }
    fn retrieve(&self, k: &str) -> Result<Option<String>, Report> {
        Ok(self.0.lock().unwrap().get(k).cloned())
    }
    fn delete(&self, k: &str) -> Result<bool, Report> {
        Ok(self.0.lock().unwrap().remove(k).is_some())
    }
}
type Prompt = extern "C" fn() -> i32;
fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str, Report> {
    Ok(v[key]
        .as_str()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| report!(Message("缺少必要参数")))?)
}

async fn development_certificates(
    dev: &mut (impl CertificatesApi + Send),
    team: &DeveloperTeam,
    revoke_serial: Option<&str>,
) -> Result<Value, Report> {
    let mut certificates = dev
        .list_ios_certs(team)
        .await
        .context(Message("读取开发证书失败，请检查网络或重新登录"))?;
    if let Some(serial) = revoke_serial {
        let index = certificates
            .iter()
            .position(|certificate| certificate.serial_number.as_deref() == Some(serial))
            .ok_or_else(|| report!(Message("此证书已不在当前团队的列表中，请刷新")))?;
        dev.revoke_development_cert(team, serial, None)
            .await
            .context(Message("无法确认吊销结果，请刷新证书列表核对"))?;
        certificates.remove(index);
    }
    let entries: Vec<_> = certificates
        .into_iter()
        .filter_map(|certificate| {
            let serial = certificate
                .serial_number
                .filter(|value| !value.is_empty())?;
            let expires = certificate
                .expiration_date
                .and_then(|date| SystemTime::from(date).duration_since(UNIX_EPOCH).ok())
                .map(|duration| duration.as_secs());
            Some(json!({
                "serial": serial,
                "name": certificate.name.filter(|value| !value.is_empty()),
                "machineName": certificate.machine_name.filter(|value| !value.is_empty()),
                "expires": expires,
            }))
        })
        .collect();
    Ok(json!({"developmentCertificates": entries}))
}

async fn account(q: &Value, vault: Vault, prompt: Prompt) -> Result<Value, Report> {
    let email = field(q, "email")?;
    let provider = RemoteV3AnisetteProvider::new(
        "https://ani.iloader.app",
        Box::new(vault.clone()),
        "0".into(),
    )?;
    let builder = AppleAccount::builder(email).anisette_provider(provider);
    let op = field(q, "op")?;
    let mut dev = if op == "login" {
        let mut a = builder
            .login(field(q, "password")?, move |_| async move {
                let n = prompt();
                Ok(if (0..=999999).contains(&n) {
                    TwoFactorCallbackResponse::SubmitCode(format!("{n:06}"))
                } else {
                    TwoFactorCallbackResponse::Abort
                })
            })
            .await
            .context(Message("登录失败，请检查账号、验证码及 iLoader 服务"))?;
        let s = DeveloperSession::from_account(&mut a)
            .await
            .context(Message("无法获取开发者授权"))?;
        vault.store("developer", &serde_json::to_string(&(&s.token, &s.adsid))?)?;
        s
    } else {
        let (token, adsid) = serde_json::from_str(
            &vault
                .retrieve("developer")?
                .ok_or_else(|| report!(Message("请先登录 Apple 账号")))?,
        )?;
        let a = builder.build().await.context(Message("无法连接 Apple"))?;
        DeveloperSession::new(token, adsid, a.grandslam_client, a.anisette_generator)
    };
    let teams = dev
        .list_teams()
        .await
        .context(Message("无法读取团队，请检查网络或重新登录"))?;
    if op == "login" {
        return Ok(
            json!({"teams":teams.iter().map(|t|json!({"id":t.team_id,"name":t.name,"kind":t.r#type})).collect::<Vec<_>>()}),
        );
    }
    let id = field(q, "team")?;
    let team = teams
        .iter()
        .find(|x| x.team_id == id)
        .ok_or_else(|| report!(Message("此账号不再属于所选团队")))?;
    match op {
        "listDevelopmentCertificates" => {
            return development_certificates(&mut dev, team, None).await;
        }
        "revokeDevelopmentCertificate" => {
            let serial = field(q, "serial")?;
            return development_certificates(&mut dev, team, Some(serial)).await;
        }
        _ => {}
    }
    let ids = dev
        .list_app_ids(team, None)
        .await
        .context(Message("读取 App ID 失败"))?;
    if op == "quota" {
        return Ok(
            json!({"used":ids.app_ids.len(),"max":ids.max_quantity,"remaining":ids.available_quantity}),
        );
    }
    let bundle = field(q, "bundle")?;
    let mut result = json!({});
    let existing = ids.app_ids.iter().find(|x| x.identifier == bundle);
    if op == "prepare" {
        if existing.is_none() && ids.available_quantity.is_some_and(|x| x <= 0) {
            bail!(Message("App ID 名额不足"))
        }
        dev.ensure_device_registered(team, "SignOs", field(q, "udid")?, None)
            .await
            .context(Message("注册设备失败，请检查设备配额"))?;
        let cert = if q.get("certificateSHA256").is_some() {
            let fingerprint = BASE64_STANDARD.decode(field(q, "certificateSHA256")?)?;
            certificate::existing(&mut dev, team, email, &vault, &fingerprint).await?
        } else {
            certificate::prepare(&mut dev, team, email, &vault).await?
        };
        result["certificate"] = json!(BASE64_STANDARD.encode(cert.certificate.to_der()?));
        result["p12"] = json!(
            BASE64_STANDARD.encode(
                cert.as_p12(field(q, "passphrase")?)
                    .await
                    .context(Message("导出签名证书失败"))?
            )
        );
    }
    let app = match existing {
        Some(a) => a.clone(),
        None if op == "prepare" => dev
            .add_app_id(team, field(q, "name")?, bundle, None)
            .await
            .map_err(DeveloperRequestFailure::register_app_id)?,
        _ => bail!(Message("团队中没有此 App ID，需完整重签")),
    };
    let p = dev
        .download_team_provisioning_profile(team, &app, None)
        .await
        .context(Message("获取描述文件失败"))?;
    let data: Vec<u8> = p.encoded_profile.into();
    result["profile"] = json!(BASE64_STANDARD.encode(data));
    Ok(result)
}
fn shared_runtime() -> Result<&'static tokio::runtime::Runtime, Report> {
    static RUNTIME: std::sync::OnceLock<tokio::runtime::Runtime> = std::sync::OnceLock::new();
    if let Some(rt) = RUNTIME.get() {
        return Ok(rt);
    }
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_stack_size(8 * 1024 * 1024)
        .enable_all()
        .build()?;
    Ok(RUNTIME.get_or_init(|| rt))
}

fn run(q: Value, prompt: Prompt) -> Result<Value, Report> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let rt = shared_runtime()?;
    let op = field(&q, "op")?.to_owned();
    let has_vault = !q["vault"].is_null();
    let vault = Vault(Arc::new(Mutex::new(if q["vault"].is_object() {
        serde_json::from_value(q["vault"].clone())?
    } else {
        HashMap::new()
    })));
    let seconds = match op.as_str() {
        "probe" | "installedApps" | "validateRemotePair" | "rpProbe" | "rpDisconnect"
        | "rpInstalledApps" | "rpPairHostStart" | "rpPairHostStatus" | "rpPairHostStop" => 10,
        "rpConnect" => 25,
        "install" | "rpInstall" => 1200,
        "login" => 240,
        _ => 90,
    };
    let task_vault = vault.clone();
    // Run the async state machine on the 8 MiB Tokio worker stack instead of the caller's 512 KiB GCD stack.
    let res = rt.block_on(async move {
        let handle = rt.spawn(async move {
            tokio::time::timeout(Duration::from_secs(seconds), async move {
                match op.as_str() {
                    "login"
                    | "quota"
                    | "prepare"
                    | "renew"
                    | "listDevelopmentCertificates"
                    | "revokeDevelopmentCertificate" => {
                        Box::pin(account(&q, task_vault, prompt)).await
                    }
                    "validatePair" | "probe" | "installedApps" | "inspect" | "install"
                    | "refresh" => Box::pin(device::perform(&q)).await,
                    "validateRemotePair" | "rpConnect" | "rpProbe" | "rpDisconnect"
                    | "rpInstalledApps" | "rpInspect" | "rpRefresh" | "rpInstall"
                    | "rpPairHostStart" | "rpPairHostStatus" | "rpPairHostStop" => {
                        Box::pin(remote_pairing::perform(&q)).await
                    }
                    _ => bail!(Message("不支持的操作")),
                }
            })
            .await
        });
        handle
            .await
            .map_err(|_| report!(Message("签名服务任务异常中断")))
    })?;
    let mut out = match res {
        Ok(Ok(v)) => v,
        // Report only our own messages and numeric developer codes. Remote text may contain credentials.
        Ok(Err(e)) => json!({"error": public_error(&e)}),
        Err(_) => json!({"error":"请求超时，请检查连接并核对设备状态"}),
    };
    if has_vault {
        out["vault"] = json!(*vault.0.lock().unwrap())
    }
    Ok(out)
}
/// # Safety
/// The caller supplies a live NUL-terminated UTF-8 request and a synchronous callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signos_personal_run(input: *const c_char, prompt: Prompt) -> *mut c_char {
    let value = std::panic::catch_unwind(|| {
        let q = serde_json::from_slice(unsafe { CStr::from_ptr(input) }.to_bytes()).ok()?;
        run(q, prompt).ok()
    })
    .ok()
    .flatten()
    .unwrap_or_else(|| json!({"error":"签名服务无法完成请求"}));
    CString::new(value.to_string()).unwrap().into_raw()
}
/// # Safety
/// Pass exactly one live allocation returned by signos_personal_run.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signos_personal_free(ptr: *mut c_char) {
    drop(unsafe { CString::from_raw(ptr) })
}

#[cfg(test)]
mod tests {
    use super::*;
    use isideload::dev::{certificates::DevelopmentCertificate, device_type::DeveloperDeviceType};

    extern "C" fn abort() -> i32 {
        -1
    }

    #[derive(Default)]
    struct TestCertificateService {
        revocations: Vec<(String, String)>,
    }

    #[async_trait::async_trait]
    impl CertificatesApi for TestCertificateService {
        fn developer_session(&mut self) -> &mut DeveloperSession {
            unreachable!("certificate tests use no developer session")
        }

        async fn list_ios_certs(
            &mut self,
            _: &DeveloperTeam,
        ) -> Result<Vec<DevelopmentCertificate>, Report> {
            ["ABC", "DEF"]
                .into_iter()
                .map(|serial| {
                    Ok(serde_json::from_value(
                        json!({"name":"iOS Development", "serialNumber":serial}),
                    )?)
                })
                .collect()
        }

        async fn revoke_development_cert(
            &mut self,
            team: &DeveloperTeam,
            serial: &str,
            _: impl Into<Option<DeveloperDeviceType>> + Send,
        ) -> Result<(), Report> {
            self.revocations.push((team.team_id.clone(), serial.into()));
            Ok(())
        }
    }

    #[test]
    fn certificate_management_revokes_only_a_matching_serial_in_the_team() {
        let team = serde_json::from_value(json!({"teamId":"TEAM1"})).unwrap();
        let mut dev = TestCertificateService::default();
        tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap()
            .block_on(async {
                let listed = development_certificates(&mut dev, &team, None)
                    .await
                    .unwrap();
                assert_eq!(
                    listed["developmentCertificates"].as_array().unwrap().len(),
                    2
                );
                assert!(
                    development_certificates(&mut dev, &team, Some("UNKNOWN"))
                        .await
                        .is_err()
                );
                assert!(dev.revocations.is_empty());

                let remaining = development_certificates(&mut dev, &team, Some("DEF"))
                    .await
                    .unwrap();
                assert_eq!(
                    remaining["developmentCertificates"]
                        .as_array()
                        .unwrap()
                        .len(),
                    1
                );
                assert_eq!(remaining["developmentCertificates"][0]["serial"], "ABC");
                assert_eq!(dev.revocations, [("TEAM1".into(), "DEF".into())]);
            });
    }

    #[test]
    fn certificate_failures_distinguish_quota_and_non_quota_errors_without_exposing_details() {
        let developer_error = |code| {
            DeveloperRequestFailure::certificate(
                report!(SideloadError::DeveloperError(
                    code,
                    "fixture-sensitive-response".into()
                ))
                .context("fixture-sensitive-request")
                .into(),
            )
        };

        let quota = public_error(&developer_error(7460));
        assert!(quota.contains("已达到上限") && quota.contains("7460"));
        let rejected = public_error(&developer_error(1234));
        assert!(rejected.contains("1234") && !rejected.contains("上限"));
        let unavailable = public_error(&DeveloperRequestFailure::certificate(report!(
            "fixture-sensitive-network-error"
        )));
        assert!(!unavailable.contains("上限"));
        assert!(
            [quota, rejected, unavailable]
                .iter()
                .all(|message| !message.contains("fixture-sensitive"))
        );
    }

    #[test]
    fn app_id_registration_errors_only_suggest_a_new_identifier_when_unavailable() {
        let message = |code| {
            public_error(&DeveloperRequestFailure::register_app_id(
                report!(SideloadError::DeveloperError(
                    code,
                    "private response".into()
                ))
                .context("private request")
                .into(),
            ))
        };
        let conflict = message(9401);
        assert!(conflict.contains("9401") && conflict.contains("本机 Bundle ID"));
        assert!(conflict.contains("应用详情") && conflict.contains("独立 App 安装"));
        assert!(conflict.contains("原 App 的本地数据会留在原 App 里"));
        let invalid_name = message(9416);
        assert!(invalid_name.contains("9416") && invalid_name.contains("注册名称"));
        let other = message(1234);
        assert!(other.contains("1234") && !other.contains("本机 Bundle ID"));
        let connection = public_error(&DeveloperRequestFailure::register_app_id(report!(
            "private network error"
        )));
        assert!(connection.contains("检查网络") && !connection.contains("本机 Bundle ID"));
        assert!(
            [conflict, invalid_name, other, connection]
                .iter()
                .all(|message| !message.contains("private"))
        );
    }

    #[test]
    fn import_rejects_non_lockdown_plist_before_connecting() {
        let bytes = b"<plist version=\"1.0\"><dict/></plist>";
        let answer = run(
            json!({"op":"validatePair","pair":BASE64_STANDARD.encode(bytes)}),
            abort,
        )
        .unwrap();
        assert_eq!(
            answer["error"],
            "请选择这台设备的完整 Lockdown 配对文件，不能使用 Remote 配对文件。"
        );
    }

    #[test]
    fn malformed_pair_never_starts_network_request() {
        let answer = run(json!({"op":"probe", "pair":"AQI="}), abort).unwrap();
        assert_eq!(answer["error"], "配对文件格式错误");
        assert!(answer.get("udid").is_none());
    }

    #[test]
    fn no_account_never_contacts_the_provider() {
        let answer = run(
            json!({"op":"renew","email":"fixture@example.invalid","vault":{}}),
            abort,
        )
        .unwrap();
        assert_eq!(answer["error"], "请先登录 Apple 账号");
        assert_eq!(answer["vault"], json!({}));
    }

    #[test]
    fn vaults_are_independent() {
        let a = Vault(Arc::default());
        let b = Vault(Arc::default());
        a.store("key", "fixture").unwrap();
        assert_eq!(
            a.clone().retrieve("key").unwrap().as_deref(),
            Some("fixture")
        );
        assert!(b.retrieve("key").unwrap().is_none());
        assert!(a.delete("key").unwrap());
    }
}
