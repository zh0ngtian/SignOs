use super::{DeveloperRequestFailure, Message, Vault};
use isideload::{
    dev::{certificates::CertificatesApi, teams::DeveloperTeam},
    sideload::cert_identity::CertificateIdentity,
    util::storage::SideloadingStorage,
};
use rcgen::{CertificateParams, DistinguishedName, DnType, KeyPair, PKCS_RSA_SHA256};
use rootcause::prelude::*;
use rsa::{
    RsaPrivateKey,
    pkcs1::EncodeRsaPublicKey,
    pkcs8::{DecodePrivateKey, EncodePrivateKey},
    rand_core::OsRng,
};
use sha2::{Digest, Sha256};
use std::time::SystemTime;
use x509_cert::{Certificate, der::Decode};

// Keep the storage key used by isideload so upgrades can reuse existing identities.
fn key_path(email: &str, team: &DeveloperTeam) -> String {
    let digest = Sha256::digest(format!("{email}-{}", team.team_id));
    format!("{}/key", hex::encode(digest))
}

async fn lookup(
    dev: &mut (impl CertificatesApi + Send),
    team: &DeveloperTeam,
    key: &RsaPrivateKey,
    fingerprint: Option<&[u8]>,
) -> Result<Option<CertificateIdentity>, Report> {
    let public = key.to_public_key().to_pkcs1_der()?;
    let certificates = dev.list_ios_certs(team).await.context(Message(
        "查询开发证书失败，未能确认可用证书。请检查网络后重试。",
    ))?;
    let now = SystemTime::now();
    let mut incomplete = false;
    for entry in certificates {
        if entry.status.as_deref().is_some_and(|status| {
            status.eq_ignore_ascii_case("revoked") || status.eq_ignore_ascii_case("expired")
        }) {
            continue;
        }
        let Some(data) = entry.cert_content.as_ref() else {
            incomplete = true;
            continue;
        };
        if fingerprint.is_some_and(|expected| &Sha256::digest(data.as_ref())[..] != expected) {
            continue;
        }
        let Ok(certificate) = Certificate::from_der(data.as_ref()) else {
            incomplete = true;
            continue;
        };
        let tbs = &certificate.tbs_certificate;
        // Machine names and IDs are metadata. The public key identifies our signing key.
        if tbs.subject_public_key_info.subject_public_key.as_bytes() != Some(public.as_bytes())
            || tbs.validity.not_after.to_system_time() <= now
        {
            continue;
        }
        if tbs.validity.not_before.to_system_time() > now {
            bail!(Message("开发证书尚未生效，请检查设备时间后重试。"))
        }
        return Ok(Some(CertificateIdentity {
            machine_id: entry.machine_id.unwrap_or_default(),
            machine_name: entry.machine_name.unwrap_or_default(),
            private_key: key.clone(),
            certificate,
        }));
    }
    if incomplete {
        bail!(Message("Apple 返回的开发证书信息不完整，请稍后重试。"))
    }
    Ok(None)
}

fn signing_request(key: &RsaPrivateKey) -> Result<String, Report> {
    let der = key.to_pkcs8_der()?;
    let pair = KeyPair::from_pkcs8_der_and_sign_algo(&der.as_bytes().into(), &PKCS_RSA_SHA256)?;
    // Preserve isideload's CSR subject for new accounts.
    let mut subject = DistinguishedName::new();
    subject.push(DnType::CountryName, "US");
    subject.push(DnType::StateOrProvinceName, "STATE");
    subject.push(DnType::LocalityName, "LOCAL");
    subject.push(DnType::OrganizationName, "ORGNIZATION");
    subject.push(DnType::CommonName, "CN");
    let mut params = CertificateParams::default();
    params.distinguished_name = subject;
    Ok(params.serialize_request(&pair)?.pem()?)
}

// Updates must never create a replacement key or submit a CSR.
pub(super) async fn existing(
    dev: &mut (impl CertificatesApi + Send),
    team: &DeveloperTeam,
    email: &str,
    vault: &Vault,
    fingerprint: &[u8],
) -> Result<CertificateIdentity, Report> {
    let bytes = vault
        .retrieve_data(&key_path(email, team))?
        .ok_or_else(|| report!(Message("本机缺少原开发证书的私钥，请在应用详情重新签名。")))?;
    let key = RsaPrivateKey::from_pkcs8_der(&bytes)
        .context(Message("无法读取本机签名私钥，请检查签名账号。"))?;
    Ok(lookup(dev, team, &key, Some(fingerprint))
        .await?
        .ok_or_else(|| report!(Message("原开发证书已失效或不可用，请在应用详情重新签名。")))?)
}

pub(super) async fn prepare(
    dev: &mut (impl CertificatesApi + Send),
    team: &DeveloperTeam,
    email: &str,
    vault: &Vault,
) -> Result<CertificateIdentity, Report> {
    let path = key_path(email, team);
    let key = match vault.retrieve_data(&path)? {
        Some(bytes) => {
            let key = RsaPrivateKey::from_pkcs8_der(&bytes)
                .context(Message("无法读取本机签名私钥，请检查签名账号。"))?;
            // Confirm a miss before issuing. An error is never evidence of a missing certificate.
            for _ in 0..2 {
                if let Some(identity) = lookup(dev, team, &key, None).await? {
                    return Ok(identity);
                }
            }
            key
        }
        None => {
            let key = RsaPrivateKey::new(&mut OsRng, 2048)?;
            vault.store_data(&path, key.to_pkcs8_der()?.as_bytes())?;
            key
        }
    };

    // A lost response may still mean Apple issued the certificate. Never resubmit here.
    let request = signing_request(&key)?;
    let submitted = dev
        .submit_development_csr(team, request, "SignOs".into(), None)
        .await;
    if let Err(error) = submitted {
        if DeveloperRequestFailure::developer_code(&error) == Some(7460)
            && let Some(identity) = lookup(dev, team, &key, None).await?
        {
            return Ok(identity);
        }
        return Err(DeveloperRequestFailure::certificate(error));
    }
    let Some(identity) = lookup(dev, team, &key, None).await? else {
        bail!(Message(
            "Apple 已受理申请，暂时查不到与本机匹配的开发证书。请稍后重试。"
        ))
    };
    Ok(identity)
}

#[cfg(test)]
mod tests {
    use super::*;
    use isideload::{
        SideloadError,
        dev::{
            certificates::{CertRequest, DevelopmentCertificate},
            developer_session::DeveloperSession,
            device_type::DeveloperDeviceType,
        },
    };
    use std::{
        collections::VecDeque,
        sync::{Arc, Mutex},
    };

    #[derive(Default)]
    struct Service {
        replies: VecDeque<Result<Vec<DevelopmentCertificate>, Report>>,
        submissions: usize,
        quota_full: bool,
    }

    #[async_trait::async_trait]
    impl CertificatesApi for Service {
        fn developer_session(&mut self) -> &mut DeveloperSession {
            unreachable!("offline certificate test")
        }

        async fn list_ios_certs(
            &mut self,
            _: &DeveloperTeam,
        ) -> Result<Vec<DevelopmentCertificate>, Report> {
            self.replies.pop_front().expect("unexpected lookup")
        }

        async fn submit_development_csr(
            &mut self,
            _: &DeveloperTeam,
            csr: String,
            machine: String,
            _: impl Into<Option<DeveloperDeviceType>> + Send,
        ) -> Result<CertRequest, Report> {
            self.submissions += 1;
            assert_eq!(machine, "SignOs");
            assert!(csr.starts_with("-----BEGIN CERTIFICATE REQUEST-----"));
            if self.quota_full {
                bail!(SideloadError::DeveloperError(7460, "quota".into()))
            }
            Ok(CertRequest {
                cert_request_id: "issued".into(),
            })
        }
    }

    #[test]
    fn quota_is_reported_when_the_existing_certificate_belongs_to_another_key() {
        let team = serde_json::from_value(serde_json::json!({"teamId":"TEAM"})).unwrap();
        let vault = Vault(Arc::new(Mutex::new(Default::default())));
        let other = CertificateParams::default()
            .self_signed(&KeyPair::generate().unwrap())
            .unwrap();
        let mut entry: DevelopmentCertificate =
            serde_json::from_value(serde_json::json!({"machineName":"SignOs"})).unwrap();
        entry.cert_content = Some(other.der().to_vec().into());
        let mut dev = Service {
            replies: VecDeque::from([Ok(vec![entry])]),
            quota_full: true,
            ..Default::default()
        };
        let result = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap()
            .block_on(prepare(&mut dev, &team, "new@example.invalid", &vault));
        assert!(crate::public_error(&result.err().unwrap()).contains("7460"));
        assert_eq!(dev.submissions, 1);
    }

    #[test]
    fn reuses_legacy_key_and_never_submits_on_uncertain_lookup() {
        let team: DeveloperTeam =
            serde_json::from_value(serde_json::json!({"teamId":"TEAM"})).unwrap();
        let email = "test@example.invalid";
        let vault = Vault(Arc::new(Mutex::new(Default::default())));
        let key = RsaPrivateKey::new(&mut OsRng, 2048)
            .unwrap()
            .to_pkcs8_der()
            .unwrap();
        let legacy = format!(
            "{}/key",
            hex::encode(Sha256::digest("test@example.invalid-TEAM"))
        );
        vault.store_data(&legacy, key.as_bytes()).unwrap();
        let pair = KeyPair::from_pkcs8_der_and_sign_algo(&key.as_bytes().into(), &PKCS_RSA_SHA256)
            .unwrap();
        let cert = CertificateParams::default().self_signed(&pair).unwrap();
        let mut entry: DevelopmentCertificate =
            serde_json::from_value(serde_json::json!({})).unwrap();
        let incomplete = entry.clone();
        entry.cert_content = Some(cert.der().to_vec().into());

        tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap()
            .block_on(async {
                let mut dev = Service::default();
                let fingerprint = Sha256::digest(cert.der().as_ref());
                let empty = Vault(Arc::new(Mutex::new(Default::default())));
                assert!(
                    existing(&mut dev, &team, email, &empty, &fingerprint)
                        .await
                        .is_err()
                );
                assert!(empty.retrieve_data(&legacy).unwrap().is_none());
                dev.replies.push_back(Ok(vec![entry.clone()]));
                assert!(
                    existing(&mut dev, &team, email, &vault, &[0; 32])
                        .await
                        .is_err()
                );
                dev.replies.push_back(Ok(vec![entry.clone()]));
                assert!(
                    existing(&mut dev, &team, email, &vault, &fingerprint)
                        .await
                        .is_ok()
                );
                assert_eq!(dev.submissions, 0);
                dev.replies.push_back(Err(report!("network").into()));
                assert!(prepare(&mut dev, &team, email, &vault).await.is_err());
                dev.replies.push_back(Ok(vec![incomplete.clone()]));
                assert!(prepare(&mut dev, &team, email, &vault).await.is_err());
                dev.replies.push_back(Ok(vec![]));
                dev.replies.push_back(Ok(vec![incomplete, entry.clone()]));
                let identity = prepare(&mut dev, &team, email, &vault).await.unwrap();
                assert!(!identity.as_p12("fixture").await.unwrap().is_empty());
                assert_eq!(dev.submissions, 0);

                dev.quota_full = true;
                dev.replies
                    .extend([Ok(vec![]), Ok(vec![]), Ok(vec![entry.clone()])]);
                assert!(prepare(&mut dev, &team, email, &vault).await.is_ok());
                assert_eq!(dev.submissions, 1);

                dev.quota_full = false;
                dev.replies
                    .extend([Ok(vec![]), Ok(vec![]), Ok(vec![entry])]);
                assert!(prepare(&mut dev, &team, email, &vault).await.is_ok());
                assert_eq!(dev.submissions, 2);
                assert_eq!(
                    vault.retrieve_data(&legacy).unwrap().unwrap(),
                    key.as_bytes()
                );
            });
    }
}
