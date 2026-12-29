//! Hashing and encryption of personal data.

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use hmac::{Hmac, Mac};
use rand::RngCore;
use sha2::Sha256;

type HmacSha256 = Hmac<Sha256>;

pub struct Crypto {
    pepper: Vec<u8>,
    cipher: Aes256Gcm,
}

impl Crypto {
    pub fn new(pepper: &str, key_hex: &str) -> Self {
        let key = hex::decode(key_hex).expect("DATA_KEY_HEX must be hex");
        assert_eq!(key.len(), 32, "DATA_KEY_HEX must be 32 bytes (64 hex chars)");
        Self {
            pepper: pepper.as_bytes().to_vec(),
            cipher: Aes256Gcm::new_from_slice(&key).expect("valid key"),
        }
    }

    /// Keyed hash used to look up accounts and bans by phone number.
    pub fn hash(&self, value: &str) -> Vec<u8> {
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.pepper).expect("hmac key");
        mac.update(value.as_bytes());
        mac.finalize().into_bytes().to_vec()
    }

    /// Hash of a one-time code, bound to the phone hash so codes can't be reused across numbers.
    pub fn hash_code(&self, phone_hash: &[u8], code: &str) -> Vec<u8> {
        let mut mac = <HmacSha256 as Mac>::new_from_slice(&self.pepper).expect("hmac key");
        mac.update(phone_hash);
        mac.update(b":");
        mac.update(code.as_bytes());
        mac.finalize().into_bytes().to_vec()
    }

    pub fn encrypt(&self, plain: &str) -> Vec<u8> {
        let mut nonce = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut nonce);
        let mut out = nonce.to_vec();
        out.extend(
            self.cipher
                .encrypt(Nonce::from_slice(&nonce), plain.as_bytes())
                .expect("encryption"),
        );
        out
    }

    /// Encrypts raw bytes (a verification selfie).
    pub fn encrypt_bytes(&self, plain: &[u8]) -> Vec<u8> {
        let mut nonce = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut nonce);
        let mut out = nonce.to_vec();
        out.extend(self.cipher.encrypt(Nonce::from_slice(&nonce), plain).expect("encryption"));
        out
    }

    pub fn decrypt_bytes(&self, data: &[u8]) -> Option<Vec<u8>> {
        if data.len() < 13 {
            return None;
        }
        let (nonce, body) = data.split_at(12);
        self.cipher.decrypt(Nonce::from_slice(nonce), body).ok()
    }

    pub fn decrypt(&self, data: &[u8]) -> Option<String> {
        if data.len() < 13 {
            return None;
        }
        let (nonce, body) = data.split_at(12);
        let plain = self.cipher.decrypt(Nonce::from_slice(nonce), body).ok()?;
        String::from_utf8(plain).ok()
    }
}

/// Constant-time string comparison for tokens.
pub fn ct_eq(a: &str, b: &str) -> bool {
    use subtle::ConstantTimeEq;
    a.len() == b.len() && a.as_bytes().ct_eq(b.as_bytes()).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c() -> Crypto {
        Crypto::new("pepper", "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    }

    #[test]
    fn encrypt_round_trip() {
        let c = c();
        let enc = c.encrypt("+919876543210");
        assert_ne!(enc, b"+919876543210".to_vec());
        assert_eq!(c.decrypt(&enc).unwrap(), "+919876543210");
    }

    #[test]
    fn hash_is_stable_and_keyed() {
        let a = c().hash("+919876543210");
        assert_eq!(a, c().hash("+919876543210"));
        let other = Crypto::new("other", "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
        assert_ne!(a, other.hash("+919876543210"));
    }

    #[test]
    fn ct_eq_works() {
        assert!(ct_eq("abc", "abc"));
        assert!(!ct_eq("abc", "abd"));
        assert!(!ct_eq("abc", "abcd"));
    }
}
