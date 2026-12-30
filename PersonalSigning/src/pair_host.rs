//! Device-initiated Remote Pairing responder with per-pairing unique host identity.
//!
//! Upstream `idevice::remote_pairing::PairableHost` hardcodes
//! `remotepairing_serial_number = "AAAAAAAAAAAA"`, `btAddr = "11:22:33:44:55:66"`,
//! and `mac = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66]` in the M6 accessory info blob.
//! iOS deduplicates paired hosts by those identity fields (`PAIRED-HOST-<serial>`),
//! causing a second on-device pairing (such as SignOs's independent export pairing or
//! another `idevice`-based tool) to overwrite SignOs's existing system pairing record.
//!
//! This responder generates a fresh, unique serial number, locally-administered MAC/BT
//! address, and host UDID for every pairing session while remaining wire-compatible
//! with iOS 27+ device-initiated Remote Pairing.

use chacha20poly1305::{
    ChaCha20Poly1305, Key, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use ed25519_dalek::Signer as _;
use hkdf::Hkdf;
use idevice::{
    IdeviceError,
    remote_pairing::{
        PairableHostInfo, PeerDevice, RpPairingFile, RpPairingSocketProvider,
        errors::RemotePairingError,
    },
};
use idevice_srp::{client::SrpClient, groups::G_3072, server::SrpServer};
use plist::{Dictionary, Value};
use rand::{Rng as _, RngExt as _};
use sha2_10::Sha512;

const SRP_USERNAME: &[u8] = b"Pair-Setup";
const LEGACY_HARDCODED_SERIAL: &str = "AAAAAAAAAAAA";
const LEGACY_HARDCODED_MAC: [u8; 6] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66];
const SERIAL_ALPHABET: &[u8] = b"0123456789ABCDEFGHJKLMNPQRSTUVWXYZ";

const TLV_IDENTIFIER: u8 = 0x01;
const TLV_SALT: u8 = 0x02;
const TLV_PUBLIC_KEY: u8 = 0x03;
const TLV_PROOF: u8 = 0x04;
const TLV_ENCRYPTED_DATA: u8 = 0x05;
const TLV_STATE: u8 = 0x06;
const TLV_ERROR_RESPONSE: u8 = 0x07;
const TLV_SIGNATURE: u8 = 0x0a;
const TLV_INFO: u8 = 0x11;

#[derive(Clone, Debug)]
pub(crate) struct UniquePairHostInfo {
    pub host_info: PairableHostInfo,
    pub serial_number: String,
    pub mac: [u8; 6],
    pub bt_addr: String,
}

impl UniquePairHostInfo {
    pub fn generate(name: impl Into<String>, model: impl Into<String>, identifier: &str) -> Self {
        let mut host_info = PairableHostInfo::generate(name, model);
        host_info.udid = random_uuid_v4_upper();
        host_info.identifier = identifier.to_owned();

        let serial_number = random_serial_number();
        let mac = random_laa_unicast_mac();
        let bt_addr = format!(
            "{:02x}:{:02x}:{:02x}:{:02x}:{:02x}:{:02x}",
            mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]
        );

        Self {
            host_info,
            serial_number,
            mac,
            bt_addr,
        }
    }

    pub fn mdns_txt_records(&self, service_identifier: &str) -> Vec<(String, String)> {
        self.host_info.mdns_txt_records(service_identifier)
    }
}

fn random_serial_number() -> String {
    let mut rng = rand::rng();
    loop {
        let mut serial = String::with_capacity(12);
        serial.push_str("SO");
        for _ in 0..10 {
            let idx = rng.random_range(0..SERIAL_ALPHABET.len());
            serial.push(SERIAL_ALPHABET[idx] as char);
        }
        if serial != LEGACY_HARDCODED_SERIAL {
            return serial;
        }
    }
}

fn random_laa_unicast_mac() -> [u8; 6] {
    let mut rng = rand::rng();
    loop {
        let mut mac = [0u8; 6];
        rng.fill_bytes(&mut mac);
        // Set locally administered (bit 1) and clear multicast (bit 0).
        mac[0] = (mac[0] & 0xFE) | 0x02;
        if mac != LEGACY_HARDCODED_MAC {
            return mac;
        }
    }
}

fn random_uuid_v4_upper() -> String {
    let mut bytes = [0u8; 16];
    rand::rng().fill_bytes(&mut bytes);
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    format!(
        "{:02X}{:02X}{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}",
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
        bytes[4],
        bytes[5],
        bytes[6],
        bytes[7],
        bytes[8],
        bytes[9],
        bytes[10],
        bytes[11],
        bytes[12],
        bytes[13],
        bytes[14],
        bytes[15],
    )
}

pub(crate) struct UniquePairHost<R: RpPairingSocketProvider> {
    inner: R,
    identity: UniquePairHostInfo,
    sequence_number: usize,
}

impl<R: RpPairingSocketProvider> UniquePairHost<R> {
    pub fn new(inner: R, identity: UniquePairHostInfo) -> Self {
        Self {
            inner,
            identity,
            sequence_number: 0,
        }
    }

    pub async fn accept<Fut>(
        &mut self,
        pairing_file: &mut RpPairingFile,
        pin_callback: impl FnOnce(String) -> Fut,
    ) -> Result<PeerDevice, IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
    {
        self.handshake().await?;
        self.pair_setup(pairing_file, pin_callback).await
    }

    async fn handshake(&mut self) -> Result<(), IdeviceError> {
        let request = self.inner.recv_plain().await?;
        let handshake = request
            .as_dictionary()
            .and_then(|d| d.get("request"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("_0"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("handshake"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("_0"))
            .and_then(Value::as_dictionary)
            .ok_or_else(|| {
                IdeviceError::UnexpectedResponse(
                    "missing request._0.handshake._0 in device handshake".into(),
                )
            })?;

        if handshake
            .get("hostOptions")
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("attemptPairVerify"))
            .and_then(Value::as_boolean)
            .unwrap_or(false)
        {
            return Err(IdeviceError::UnexpectedResponse(
                "device requested pair-verify; only device-initiated pair-setup is supported"
                    .into(),
            ));
        }

        let mut peer_info = Dictionary::new();
        peer_info.insert(
            "udid".into(),
            Value::String(self.identity.host_info.udid.clone()),
        );
        peer_info.insert(
            "deviceKVSIncludesSensitiveInfo".into(),
            Value::Boolean(false),
        );
        peer_info.insert(
            "identifier".into(),
            Value::String(self.identity.host_info.identifier.clone()),
        );
        peer_info.insert(
            "name".into(),
            Value::String(self.identity.host_info.name.clone()),
        );
        peer_info.insert(
            "model".into(),
            Value::String(self.identity.host_info.model.clone()),
        );

        let mut device_options = Dictionary::new();
        device_options.insert("allowsPairSetup".into(), Value::Boolean(true));
        device_options.insert(
            "allowsPinlessPairing".into(),
            Value::Boolean(self.identity.host_info.allows_pinless_pairing),
        );
        device_options.insert(
            "allowsIncomingTunnelConnections".into(),
            Value::Boolean(false),
        );
        device_options.insert(
            "allowsUpgradeOfLockdownPairings".into(),
            Value::Boolean(false),
        );
        device_options.insert("allowsSharingSensitiveInfo".into(), Value::Boolean(false));

        let mut handshake_body = Dictionary::new();
        handshake_body.insert(
            "wireProtocolVersion".into(),
            Value::Integer((self.identity.host_info.wire_protocol_version as i64).into()),
        );
        handshake_body.insert(
            "minimumSupportedWireProtocolVersion".into(),
            Value::Integer(8.into()),
        );
        handshake_body.insert("deviceOptions".into(), Value::Dictionary(device_options));
        handshake_body.insert("peerDeviceInfo".into(), Value::Dictionary(peer_info));

        let mut handshake_wrap = Dictionary::new();
        handshake_wrap.insert("_0".into(), Value::Dictionary(handshake_body));

        let mut response_1 = Dictionary::new();
        response_1.insert("handshake".into(), Value::Dictionary(handshake_wrap));

        let mut response = Dictionary::new();
        response.insert("forRequestIdentifier".into(), Value::Integer(0.into()));
        response.insert("_1".into(), Value::Dictionary(response_1));

        let mut root = Dictionary::new();
        root.insert("response".into(), Value::Dictionary(response));

        self.send_plain(Value::Dictionary(root)).await
    }

    async fn pair_setup<Fut>(
        &mut self,
        pairing_file: &mut RpPairingFile,
        pin_callback: impl FnOnce(String) -> Fut,
    ) -> Result<PeerDevice, IdeviceError>
    where
        Fut: std::future::Future<Output = ()>,
    {
        // M1
        let m1 = self.recv_pairing_tlv().await?;
        expect_state(&m1, 1)?;

        // M2
        let srp_client = SrpClient::<Sha512>::new(&G_3072);
        let srp_server = SrpServer::<Sha512>::new(&G_3072);

        let mut salt = [0u8; 16];
        rand::rng().fill_bytes(&mut salt);

        let pin = if self.identity.host_info.allows_pinless_pairing {
            "000000".to_string()
        } else {
            format!("{:06}", rand::rng().random_range(0..1_000_000))
        };
        let verifier = srp_client.compute_verifier(SRP_USERNAME, pin.as_bytes(), &salt);

        let (b_priv, b_pub) = loop {
            let mut b = [0u8; 32];
            rand::rng().fill_bytes(&mut b);
            let b_pub = srp_server.compute_public_ephemeral(&b, &verifier);
            if b_pub.len() == 384 {
                break (b, b_pub);
            }
        };

        pin_callback(pin).await;

        let mut m2 = vec![
            TlvEntry {
                tag: TLV_STATE,
                data: vec![0x02],
            },
            TlvEntry {
                tag: TLV_SALT,
                data: salt.to_vec(),
            },
        ];
        m2.extend(chunk_tlv(TLV_PUBLIC_KEY, &b_pub));
        self.send_pairing_tlv(&m2).await?;

        // M3
        let m3 = self.recv_pairing_tlv().await?;
        ensure_no_error(&m3)?;
        expect_state(&m3, 3)?;

        let a_pub = collect_tlv(&m3, TLV_PUBLIC_KEY);
        let client_proof = collect_tlv(&m3, TLV_PROOF);
        if a_pub.is_empty() || client_proof.is_empty() {
            return Err(IdeviceError::UnexpectedResponse(
                "pair-setup M3 missing public key or proof".into(),
            ));
        }

        let verifier = srp_server
            .process_reply(&b_priv, &verifier, &a_pub, SRP_USERNAME, &salt)
            .map_err(|_| RemotePairingError::SrpAuthFailed)?;

        if verifier.verify_client(&client_proof).is_err() {
            self.send_pairing_tlv(&[
                TlvEntry {
                    tag: TLV_STATE,
                    data: vec![0x04],
                },
                TlvEntry {
                    tag: TLV_ERROR_RESPONSE,
                    data: vec![0x02], // kTLVError_Authentication
                },
            ])
            .await?;
            return Err(RemotePairingError::SrpAuthFailed.into());
        }

        let session_key = verifier.key().to_vec();

        // M4
        self.send_pairing_tlv(&[
            TlvEntry {
                tag: TLV_STATE,
                data: vec![0x04],
            },
            TlvEntry {
                tag: TLV_PROOF,
                data: verifier.proof().to_vec(),
            },
        ])
        .await?;

        let setup_cipher = {
            let hk = Hkdf::<Sha512>::new(Some(b"Pair-Setup-Encrypt-Salt"), &session_key);
            let mut key = [0u8; 32];
            hk.expand(b"Pair-Setup-Encrypt-Info", &mut key)
                .expect("HKDF expand failed");
            ChaCha20Poly1305::new(Key::from_slice(&key))
        };

        // M5
        let m5 = self.recv_pairing_tlv().await?;
        ensure_no_error(&m5)?;
        expect_state(&m5, 5)?;

        let ciphertext = collect_tlv(&m5, TLV_ENCRYPTED_DATA);
        let plaintext = setup_cipher
            .decrypt(
                Nonce::from_slice(b"\x00\x00\x00\x00PS-Msg05"),
                Payload {
                    msg: &ciphertext,
                    aad: b"",
                },
            )
            .map_err(RemotePairingError::ChachaEncryption)?;

        let device_tlv = deserialize_tlv8(&plaintext)?;
        let peer_device = parse_peer_device_from_tlv(&device_tlv)?;

        // M6
        let m6_plain = build_accessory_identity_tlv(&self.identity, pairing_file, &session_key);
        let m6_cipher = setup_cipher
            .encrypt(
                Nonce::from_slice(b"\x00\x00\x00\x00PS-Msg06"),
                Payload {
                    msg: &m6_plain,
                    aad: b"",
                },
            )
            .map_err(RemotePairingError::ChachaEncryption)?;

        let mut m6 = chunk_tlv(TLV_ENCRYPTED_DATA, &m6_cipher);
        m6.push(TlvEntry {
            tag: TLV_STATE,
            data: vec![0x06],
        });
        self.send_pairing_tlv(&m6).await?;

        pairing_file.alt_irk = Some(peer_device.alt_irk.clone());
        Ok(peer_device)
    }

    async fn send_plain(&mut self, value: Value) -> Result<(), IdeviceError> {
        self.inner.send_plain(value, self.sequence_number).await?;
        self.sequence_number += 1;
        Ok(())
    }

    async fn send_pairing_tlv(&mut self, entries: &[TlvEntry]) -> Result<(), IdeviceError> {
        let data = R::serialize_bytes(&serialize_tlv8(entries));
        let mut pairing_data = Dictionary::new();
        pairing_data.insert("data".into(), data);
        pairing_data.insert("startNewSession".into(), Value::Boolean(false));
        pairing_data.insert("kind".into(), Value::String("setupManualPairing".into()));

        let mut pd_wrap = Dictionary::new();
        pd_wrap.insert("_0".into(), Value::Dictionary(pairing_data));

        let mut event_0 = Dictionary::new();
        event_0.insert("pairingData".into(), Value::Dictionary(pd_wrap));

        let mut event = Dictionary::new();
        event.insert("_0".into(), Value::Dictionary(event_0));

        let mut root = Dictionary::new();
        root.insert("event".into(), Value::Dictionary(event));

        self.send_plain(Value::Dictionary(root)).await
    }

    async fn recv_pairing_tlv(&mut self) -> Result<Vec<TlvEntry>, IdeviceError> {
        let response = self.inner.recv_plain().await?;
        let data = response
            .as_dictionary()
            .and_then(|d| d.get("event"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("_0"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("pairingData"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("_0"))
            .and_then(Value::as_dictionary)
            .and_then(|d| d.get("data"))
            .cloned()
            .ok_or_else(|| {
                IdeviceError::UnexpectedResponse(
                    "missing event._0.pairingData._0.data in device message".into(),
                )
            })?;

        let bytes = R::deserialize_bytes(data).ok_or_else(|| {
            IdeviceError::UnexpectedResponse("failed to deserialize pairing data bytes".into())
        })?;
        Ok(deserialize_tlv8(&bytes)?)
    }
}

pub(crate) fn build_accessory_identity_tlv(
    identity: &UniquePairHostInfo,
    pairing_file: &RpPairingFile,
    session_key: &[u8],
) -> Vec<u8> {
    let mut accessory_x = [0u8; 32];
    Hkdf::<Sha512>::new(Some(b"Pair-Setup-Accessory-Sign-Salt"), session_key)
        .expand(b"Pair-Setup-Accessory-Sign-Info", &mut accessory_x)
        .expect("HKDF expand failed");

    let ltpk = pairing_file.e_public_key.to_bytes();
    let mut signbuf = Vec::with_capacity(32 + pairing_file.identifier.len() + 32);
    signbuf.extend_from_slice(&accessory_x);
    signbuf.extend_from_slice(pairing_file.identifier.as_bytes());
    signbuf.extend_from_slice(&ltpk);
    let signature = pairing_file.e_private_key.sign(&signbuf);

    let mut info_dict = Dictionary::new();
    info_dict.insert(
        "altIRK".into(),
        Value::Data(identity.host_info.alt_irk.to_vec()),
    );
    info_dict.insert("btAddr".into(), Value::String(identity.bt_addr.clone()));
    info_dict.insert("mac".into(), Value::Data(identity.mac.to_vec()));
    info_dict.insert(
        "remotepairing_serial_number".into(),
        Value::String(identity.serial_number.clone()),
    );
    info_dict.insert(
        "accountID".into(),
        Value::String(pairing_file.identifier.clone()),
    );
    info_dict.insert(
        "remotepairing_udid".into(),
        Value::String(identity.host_info.udid.clone()),
    );
    info_dict.insert(
        "model".into(),
        Value::String(identity.host_info.model.clone()),
    );
    info_dict.insert(
        "name".into(),
        Value::String(identity.host_info.name.clone()),
    );

    let info = plist_to_opack(&Value::Dictionary(info_dict));

    let mut entries = vec![
        TlvEntry {
            tag: TLV_IDENTIFIER,
            data: pairing_file.identifier.as_bytes().to_vec(),
        },
        TlvEntry {
            tag: TLV_PUBLIC_KEY,
            data: ltpk.to_vec(),
        },
        TlvEntry {
            tag: TLV_SIGNATURE,
            data: signature.to_bytes().to_vec(),
        },
    ];
    entries.extend(chunk_tlv(TLV_INFO, &info));
    serialize_tlv8(&entries)
}

#[cfg(test)]
pub(crate) const TEST_TLV_IDENTIFIER: u8 = TLV_IDENTIFIER;
#[cfg(test)]
pub(crate) const TEST_TLV_SALT: u8 = TLV_SALT;
#[cfg(test)]
pub(crate) const TEST_TLV_PUBLIC_KEY: u8 = TLV_PUBLIC_KEY;
#[cfg(test)]
pub(crate) const TEST_TLV_PROOF: u8 = TLV_PROOF;
#[cfg(test)]
pub(crate) const TEST_TLV_ENCRYPTED_DATA: u8 = TLV_ENCRYPTED_DATA;
#[cfg(test)]
pub(crate) const TEST_TLV_STATE: u8 = TLV_STATE;
#[cfg(test)]
pub(crate) const TEST_TLV_SIGNATURE: u8 = TLV_SIGNATURE;
#[cfg(test)]
pub(crate) const TEST_TLV_INFO: u8 = TLV_INFO;

#[derive(Debug, Clone)]
pub(crate) struct TlvEntry {
    pub(crate) tag: u8,
    pub(crate) data: Vec<u8>,
}

pub(crate) fn chunk_tlv(tag: u8, data: &[u8]) -> Vec<TlvEntry> {
    data.chunks(255)
        .map(|chunk| TlvEntry {
            tag,
            data: chunk.to_vec(),
        })
        .collect()
}

pub(crate) fn collect_tlv(entries: &[TlvEntry], tag: u8) -> Vec<u8> {
    let mut out = Vec::new();
    for entry in entries {
        if entry.tag == tag {
            out.extend_from_slice(&entry.data);
        }
    }
    out
}

pub(crate) fn serialize_tlv8(entries: &[TlvEntry]) -> Vec<u8> {
    let mut out = Vec::new();
    for entry in entries {
        out.push(entry.tag);
        out.push(entry.data.len() as u8);
        out.extend_from_slice(&entry.data);
    }
    out
}

pub(crate) fn deserialize_tlv8(input: &[u8]) -> Result<Vec<TlvEntry>, RemotePairingError> {
    let mut index = 0;
    let mut result = Vec::new();
    while index + 2 <= input.len() {
        let tag = input[index];
        let length = input[index + 1] as usize;
        index += 2;
        if index + length > input.len() {
            return Err(RemotePairingError::MalformedTlv);
        }
        result.push(TlvEntry {
            tag,
            data: input[index..index + length].to_vec(),
        });
        index += length;
    }
    if index != input.len() {
        return Err(RemotePairingError::MalformedTlv);
    }
    Ok(result)
}

fn ensure_no_error(entries: &[TlvEntry]) -> Result<(), IdeviceError> {
    if let Some(err) = entries.iter().find(|e| e.tag == TLV_ERROR_RESPONSE) {
        return Err(IdeviceError::UnexpectedResponse(format!(
            "device returned pairing error: {:?}",
            err.data
        )));
    }
    Ok(())
}

fn expect_state(entries: &[TlvEntry], expected: u8) -> Result<(), IdeviceError> {
    let state = entries
        .iter()
        .find(|e| e.tag == TLV_STATE)
        .and_then(|e| e.data.first().copied());
    match state {
        Some(s) if s == expected => Ok(()),
        other => Err(IdeviceError::UnexpectedResponse(format!(
            "unexpected pair-setup state: expected {expected}, got {other:?}"
        ))),
    }
}

fn parse_peer_device_from_tlv(entries: &[TlvEntry]) -> Result<PeerDevice, IdeviceError> {
    if entries.iter().any(|e| e.tag == TLV_ERROR_RESPONSE) {
        return Err(IdeviceError::UnexpectedResponse(
            "TLV error response in pair record save".into(),
        ));
    }
    let info = collect_tlv(entries, TLV_INFO);
    if info.is_empty() {
        return Err(IdeviceError::UnexpectedResponse(
            "missing info payload in pair record response".into(),
        ));
    }
    let info_plist = opack_to_plist(&info).map_err(|e| {
        IdeviceError::UnexpectedResponse(format!(
            "failed to parse OPACK info payload from pair record response: {e}"
        ))
    })?;
    let info_dict = info_plist.as_dictionary().ok_or_else(|| {
        IdeviceError::UnexpectedResponse("info OPACK payload is not a dictionary".into())
    })?;
    PeerDevice::try_from_info_dictionary(info_dict)
}

pub(crate) fn plist_to_opack(value: &Value) -> Vec<u8> {
    let mut buf = Vec::new();
    plist_to_opack_inner(value, &mut buf);
    buf
}

fn plist_to_opack_inner(node: &Value, buf: &mut Vec<u8>) {
    match node {
        Value::Dictionary(dict) => {
            let count = dict.len() as u32;
            let blen = if count < 15 {
                (count as u8).wrapping_sub(32)
            } else {
                0xEF
            };
            buf.push(blen);
            for (key, val) in dict {
                plist_to_opack_inner(&Value::String(key.clone()), buf);
                plist_to_opack_inner(val, buf);
            }
            if count > 14 {
                buf.push(0x03);
            }
        }
        Value::Array(array) => {
            let count = array.len() as u32;
            let blen = if count < 15 {
                (count as u8).wrapping_sub(48)
            } else {
                0xDF
            };
            buf.push(blen);
            for val in array {
                plist_to_opack_inner(val, buf);
            }
            if count > 14 {
                buf.push(0x03);
            }
        }
        Value::Boolean(b) => buf.push(if *b { 1 } else { 2 }),
        Value::Integer(integer) => {
            let u64val = integer.as_unsigned().unwrap_or(0);
            if u64val <= u8::MAX as u64 {
                let u8val = u64val as u8;
                if u8val > 0x27 {
                    buf.push(0x30);
                    buf.push(u8val);
                } else {
                    buf.push(u8val + 8);
                }
            } else if u64val <= u32::MAX as u64 {
                buf.push(0x32);
                buf.extend_from_slice(&(u64val as u32).to_le_bytes());
            } else {
                buf.push(0x33);
                buf.extend_from_slice(&u64val.to_le_bytes());
            }
        }
        Value::Real(real) => {
            let dval = *real;
            let fval = dval as f32;
            if fval as f64 == dval {
                buf.push(0x35);
                buf.extend_from_slice(&fval.to_bits().swap_bytes().to_ne_bytes());
            } else {
                buf.push(0x36);
                buf.extend_from_slice(&dval.to_bits().swap_bytes().to_ne_bytes());
            }
        }
        Value::String(s) => {
            let bytes = s.as_bytes();
            let len = bytes.len();
            if len > 0x20 {
                if len <= 0xFF {
                    buf.push(0x61);
                    buf.push(len as u8);
                } else if len <= 0xFFFF {
                    buf.push(0x62);
                    buf.extend_from_slice(&(len as u16).to_le_bytes());
                } else if len <= 0xFFFF_FFFF {
                    buf.push(0x63);
                    buf.extend_from_slice(&(len as u32).to_le_bytes());
                } else {
                    buf.push(0x64);
                    buf.extend_from_slice(&(len as u64).to_le_bytes());
                }
            } else {
                buf.push(0x40 + len as u8);
            }
            buf.extend_from_slice(bytes);
        }
        Value::Data(data) => {
            let len = data.len();
            if len > 0x20 {
                if len <= 0xFF {
                    buf.push(0x91);
                    buf.push(len as u8);
                } else if len <= 0xFFFF {
                    buf.push(0x92);
                    buf.extend_from_slice(&(len as u16).to_le_bytes());
                } else if len <= 0xFFFF_FFFF {
                    buf.push(0x93);
                    buf.extend_from_slice(&(len as u32).to_le_bytes());
                } else {
                    buf.push(0x94);
                    buf.extend_from_slice(&(len as u64).to_le_bytes());
                }
            } else {
                buf.push(0x70 + len as u8);
            }
            buf.extend_from_slice(data);
        }
        _ => {}
    }
}

pub(crate) fn opack_to_plist(bytes: &[u8]) -> Result<Value, String> {
    let mut offset = 0;
    let mut objects = Vec::new();
    let value = opack_to_plist_inner(bytes, &mut offset, &mut objects)?;
    if offset != bytes.len() {
        return Err(format!(
            "unexpected trailing bytes after OPACK payload: {}",
            bytes.len() - offset
        ));
    }
    Ok(value)
}

fn opack_to_plist_inner(
    bytes: &[u8],
    offset: &mut usize,
    objects: &mut Vec<Value>,
) -> Result<Value, String> {
    let tag = read_u8(bytes, offset)?;
    match tag {
        0x01 => Ok(Value::Boolean(true)),
        0x02 => Ok(Value::Boolean(false)),
        0x08..=0x2F => Ok(Value::Integer((tag as u64 - 8).into())),
        0x30 => remember(
            objects,
            Value::Integer((read_u8(bytes, offset)? as u64).into()),
        ),
        0x31 => remember(
            objects,
            Value::Integer((u16::from_le_bytes(read_exact::<2>(bytes, offset)?) as u64).into()),
        ),
        0x32 => remember(
            objects,
            Value::Integer((u32::from_le_bytes(read_exact::<4>(bytes, offset)?) as u64).into()),
        ),
        0x33 => remember(
            objects,
            Value::Integer(u64::from_le_bytes(read_exact::<8>(bytes, offset)?).into()),
        ),
        0x35 => {
            let n = u32::from_ne_bytes(read_exact::<4>(bytes, offset)?).swap_bytes();
            remember(objects, Value::Real(f32::from_bits(n) as f64))
        }
        0x36 => {
            let n = u64::from_ne_bytes(read_exact::<8>(bytes, offset)?).swap_bytes();
            remember(objects, Value::Real(f64::from_bits(n)))
        }
        0x40..=0x64 => {
            let len = read_sized_len(tag, bytes, offset, 0x40, 0x61, 0x62, 0x63, 0x64, "string")?;
            let data = read_vec(bytes, offset, len)?;
            let s = String::from_utf8(data)
                .map_err(|e| format!("invalid UTF-8 string in OPACK payload: {e}"))?;
            remember(objects, Value::String(s))
        }
        0x70..=0x94 => {
            let len = read_sized_len(tag, bytes, offset, 0x70, 0x91, 0x92, 0x93, 0x94, "data")?;
            let data = read_vec(bytes, offset, len)?;
            remember(objects, Value::Data(data))
        }
        0xA0..=0xC0 => lookup(objects, (tag - 0xA0) as usize),
        0xC1..=0xC4 => {
            let index = match tag {
                0xC1 => read_u8(bytes, offset)? as u64,
                0xC2 => u16::from_le_bytes(read_exact::<2>(bytes, offset)?) as u64,
                0xC3 => u32::from_le_bytes(read_exact::<4>(bytes, offset)?) as u64,
                _ => u64::from_le_bytes(read_exact::<8>(bytes, offset)?),
            };
            let index = usize::try_from(index).map_err(|_| {
                format!("OPACK back-reference too large for this platform: {index}")
            })?;
            lookup(objects, index)
        }
        0xD0..=0xDE => parse_array(bytes, offset, objects, Some((tag - 0xD0) as usize)),
        0xDF => parse_array(bytes, offset, objects, None),
        0xE0..=0xEE => parse_dictionary(bytes, offset, objects, Some((tag - 0xE0) as usize)),
        0xEF => parse_dictionary(bytes, offset, objects, None),
        0x03 => Err("unexpected OPACK terminator".into()),
        _ => Err(format!("unsupported OPACK tag: 0x{tag:02x}")),
    }
}

fn remember(objects: &mut Vec<Value>, value: Value) -> Result<Value, String> {
    if !objects.contains(&value) {
        objects.push(value.clone());
    }
    Ok(value)
}

fn lookup(objects: &[Value], index: usize) -> Result<Value, String> {
    objects.get(index).cloned().ok_or_else(|| {
        format!(
            "OPACK back-reference {index} out of range, only {} objects seen",
            objects.len()
        )
    })
}

#[allow(clippy::too_many_arguments)]
fn read_sized_len(
    tag: u8,
    bytes: &[u8],
    offset: &mut usize,
    inline_base: u8,
    u8_tag: u8,
    u16_tag: u8,
    u32_tag: u8,
    u64_tag: u8,
    kind: &'static str,
) -> Result<usize, String> {
    if (inline_base..u8_tag).contains(&tag) {
        Ok((tag - inline_base) as usize)
    } else if tag == u8_tag {
        Ok(read_u8(bytes, offset)? as usize)
    } else if tag == u16_tag {
        Ok(u16::from_le_bytes(read_exact::<2>(bytes, offset)?) as usize)
    } else if tag == u32_tag {
        Ok(u32::from_le_bytes(read_exact::<4>(bytes, offset)?) as usize)
    } else if tag == u64_tag {
        let len = u64::from_le_bytes(read_exact::<8>(bytes, offset)?);
        usize::try_from(len).map_err(|_| format!("{kind} too large for this platform: {len}"))
    } else {
        Err(format!("unsupported OPACK {kind} tag: 0x{tag:02x}"))
    }
}

fn parse_array(
    bytes: &[u8],
    offset: &mut usize,
    objects: &mut Vec<Value>,
    count: Option<usize>,
) -> Result<Value, String> {
    let mut items = Vec::with_capacity(count.unwrap_or(0));
    match count {
        Some(count) => {
            for _ in 0..count {
                items.push(opack_to_plist_inner(bytes, offset, objects)?);
            }
        }
        None => {
            while bytes.get(*offset).copied() != Some(0x03) {
                items.push(opack_to_plist_inner(bytes, offset, objects)?);
            }
            *offset += 1;
        }
    }
    Ok(Value::Array(items))
}

fn parse_dictionary(
    bytes: &[u8],
    offset: &mut usize,
    objects: &mut Vec<Value>,
    count: Option<usize>,
) -> Result<Value, String> {
    let mut dict = Dictionary::new();
    match count {
        Some(count) => {
            for _ in 0..count {
                let key = opack_to_plist_inner(bytes, offset, objects)?
                    .into_string()
                    .ok_or_else(|| "dictionary key is not a string".to_string())?;
                let value = opack_to_plist_inner(bytes, offset, objects)?;
                dict.insert(key, value);
            }
        }
        None => {
            while bytes.get(*offset).copied() != Some(0x03) {
                let key = opack_to_plist_inner(bytes, offset, objects)?
                    .into_string()
                    .ok_or_else(|| "dictionary key is not a string".to_string())?;
                let value = opack_to_plist_inner(bytes, offset, objects)?;
                dict.insert(key, value);
            }
            *offset += 1;
        }
    }
    Ok(Value::Dictionary(dict))
}

fn read_u8(bytes: &[u8], offset: &mut usize) -> Result<u8, String> {
    let b = bytes
        .get(*offset)
        .copied()
        .ok_or_else(|| "unexpected EOF while reading OPACK tag".to_string())?;
    *offset += 1;
    Ok(b)
}

fn read_exact<const N: usize>(bytes: &[u8], offset: &mut usize) -> Result<[u8; N], String> {
    let end = offset.saturating_add(N);
    let slice = bytes
        .get(*offset..end)
        .ok_or_else(|| format!("unexpected EOF while reading {N} bytes"))?;
    let mut out = [0u8; N];
    out.copy_from_slice(slice);
    *offset = end;
    Ok(out)
}

fn read_vec(bytes: &[u8], offset: &mut usize, len: usize) -> Result<Vec<u8>, String> {
    let end = offset.saturating_add(len);
    let slice = bytes
        .get(*offset..end)
        .ok_or_else(|| format!("unexpected EOF while reading {len} bytes"))?;
    *offset = end;
    Ok(slice.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unique_host_identities_never_collide_or_use_legacy_hardcoded_values() {
        let p1 = RpPairingFile::generate("SignOs-1");
        let p2 = RpPairingFile::generate("SignOs-2");
        let id1 = UniquePairHostInfo::generate("SignOs", "Mac17,7", p1.identifier());
        let id2 = UniquePairHostInfo::generate("SignOs Export", "Mac17,7", p2.identifier());

        for identity in [&id1, &id2] {
            assert_eq!(identity.serial_number.len(), 12);
            assert!(identity.serial_number.starts_with("SO"));
            assert_ne!(identity.serial_number, LEGACY_HARDCODED_SERIAL);
            assert_ne!(identity.mac, LEGACY_HARDCODED_MAC);
            assert_eq!(identity.mac[0] & 0x03, 0x02); // locally-administered unicast
            assert_ne!(identity.bt_addr, "11:22:33:44:55:66");
            assert_eq!(identity.bt_addr.len(), 17);
            assert_eq!(identity.host_info.udid.len(), 36);
            assert!(!identity.host_info.identifier.is_empty());
        }

        assert_ne!(id1.serial_number, id2.serial_number);
        assert_ne!(id1.mac, id2.mac);
        assert_ne!(id1.bt_addr, id2.bt_addr);
        assert_ne!(id1.host_info.udid, id2.host_info.udid);
        assert_ne!(id1.host_info.alt_irk, id2.host_info.alt_irk);
        assert_ne!(id1.host_info.identifier, id2.host_info.identifier);
    }

    #[test]
    fn accessory_identity_tlv_carries_unique_serial_mac_bt_and_udid() {
        let pairing = RpPairingFile::generate("SignOs-M6");
        let identity = UniquePairHostInfo::generate("SignOs Export", "Mac17,7", pairing.identifier());
        let tlv_bytes = build_accessory_identity_tlv(&identity, &pairing, &[0x42u8; 32]);
        let entries = deserialize_tlv8(&tlv_bytes).unwrap();

        assert_eq!(
            collect_tlv(&entries, TLV_IDENTIFIER),
            pairing.identifier().as_bytes()
        );
        assert_eq!(
            collect_tlv(&entries, TLV_PUBLIC_KEY),
            pairing.public_key_bytes()
        );
        assert_eq!(collect_tlv(&entries, TLV_SIGNATURE).len(), 64);

        let info_opack = collect_tlv(&entries, TLV_INFO);
        let decoded = opack_to_plist(&info_opack).unwrap();
        let dict = decoded.as_dictionary().unwrap();

        assert_eq!(
            dict.get("remotepairing_serial_number").and_then(Value::as_string),
            Some(identity.serial_number.as_str())
        );
        assert_ne!(
            dict.get("remotepairing_serial_number").and_then(Value::as_string),
            Some(LEGACY_HARDCODED_SERIAL)
        );
        assert_eq!(
            dict.get("btAddr").and_then(Value::as_string),
            Some(identity.bt_addr.as_str())
        );
        assert_eq!(
            dict.get("mac").and_then(Value::as_data),
            Some(identity.mac.as_slice())
        );
        assert_eq!(
            dict.get("remotepairing_udid").and_then(Value::as_string),
            Some(identity.host_info.udid.as_str())
        );
        assert_eq!(
            dict.get("accountID").and_then(Value::as_string),
            Some(pairing.identifier())
        );
        assert_eq!(
            dict.get("name").and_then(Value::as_string),
            Some("SignOs Export")
        );
        assert_eq!(
            dict.get("model").and_then(Value::as_string),
            Some("Mac17,7")
        );
        assert_eq!(
            dict.get("altIRK").and_then(Value::as_data),
            Some(identity.host_info.alt_irk.as_slice())
        );
    }

    #[test]
    fn opack_decoder_handles_back_referenced_device_name() {
        let v = [
            0xe9, 0x46, 0x61, 0x6c, 0x74, 0x49, 0x52, 0x4b, 0x80, 0xeb, 0x52, 0x31, 0xc5, 0x45,
            0x75, 0xca, 0x46, 0x9f, 0xd2, 0x3c, 0xa5, 0x9e, 0x2f, 0x08, 0x0e, 0x52, 0x72, 0x65,
            0x6d, 0x6f, 0x74, 0x65, 0x70, 0x61, 0x69, 0x72, 0x69, 0x6e, 0x67, 0x5f, 0x65, 0x63,
            0x69, 0x64, 0x33, 0x1c, 0x00, 0x85, 0x3e, 0x36, 0x11, 0x12, 0x00, 0x46, 0x62, 0x74,
            0x41, 0x64, 0x64, 0x72, 0x51, 0x33, 0x34, 0x3a, 0x32, 0x62, 0x3a, 0x36, 0x65, 0x3a,
            0x32, 0x32, 0x3a, 0x36, 0x36, 0x3a, 0x38, 0x61, 0x5b, 0x72, 0x65, 0x6d, 0x6f, 0x74,
            0x65, 0x70, 0x61, 0x69, 0x72, 0x69, 0x6e, 0x67, 0x5f, 0x73, 0x65, 0x72, 0x69, 0x61,
            0x6c, 0x5f, 0x6e, 0x75, 0x6d, 0x62, 0x65, 0x72, 0x4a, 0x52, 0x32, 0x43, 0x51, 0x48,
            0x51, 0x33, 0x36, 0x59, 0x36, 0x49, 0x61, 0x63, 0x63, 0x6f, 0x75, 0x6e, 0x74, 0x49,
            0x44, 0x61, 0x24, 0x39, 0x39, 0x30, 0x31, 0x46, 0x35, 0x34, 0x42, 0x2d, 0x44, 0x33,
            0x36, 0x30, 0x2d, 0x34, 0x45, 0x44, 0x38, 0x2d, 0x42, 0x34, 0x44, 0x39, 0x2d, 0x38,
            0x30, 0x43, 0x35, 0x35, 0x35, 0x35, 0x31, 0x35, 0x35, 0x33, 0x37, 0x45, 0x6d, 0x6f,
            0x64, 0x65, 0x6c, 0x48, 0x69, 0x50, 0x61, 0x64, 0x31, 0x36, 0x2c, 0x33, 0x52, 0x72,
            0x65, 0x6d, 0x6f, 0x74, 0x65, 0x70, 0x61, 0x69, 0x72, 0x69, 0x6e, 0x67, 0x5f, 0x75,
            0x64, 0x69, 0x64, 0x59, 0x30, 0x30, 0x30, 0x30, 0x38, 0x31, 0x33, 0x32, 0x2d, 0x30,
            0x30, 0x31, 0x32, 0x31, 0x31, 0x33, 0x36, 0x33, 0x45, 0x38, 0x35, 0x30, 0x30, 0x31,
            0x43, 0x44, 0x6e, 0x61, 0x6d, 0x65, 0xab, 0x5b, 0x6c, 0x61, 0x73, 0x74, 0x53, 0x65,
            0x65, 0x6e, 0x57, 0x69, 0x72, 0x65, 0x50, 0x72, 0x6f, 0x74, 0x6f, 0x63, 0x6f, 0x6c,
            0x56, 0x65, 0x72, 0x73, 0x69, 0x6f, 0x6e, 0x22,
        ];
        let parsed = opack_to_plist(&v).unwrap();
        let dict = parsed.as_dictionary().unwrap();
        let peer = PeerDevice::try_from_info_dictionary(dict).unwrap();
        assert_eq!(peer.name, "iPad16,3");
        assert_eq!(peer.model, "iPad16,3");
        assert_eq!(peer.remotepairing_udid, "00008132-001211363E85001C");
    }
}
