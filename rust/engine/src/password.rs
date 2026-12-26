//! The optional password. Only a slow hash of it is stored, never the password.
use serde::{Deserialize, Serialize};
use unicode_normalization::UnicodeNormalization;

#[derive(Clone, Serialize, Deserialize)]
pub struct Lock {
    #[serde(with = "base64")] salt: Vec<u8>,
    #[serde(with = "base64")] hash: Vec<u8>,
    /// What a signed-in browser holds. New with every password, which signs all other devices out.
    ticket: String,
}

pub const SIGN_OUT: &str = "comics=; Path=/; Max-Age=0";

impl Lock {
    pub fn new(password: &str) -> Lock {
        let salt = random(16);
        Lock { hash: stretch(password, &salt), salt, ticket: random(32).iter().map(|b| format!("{b:02x}")).collect() }
    }
    pub fn opens(&self, password: &str) -> bool { same(&stretch(password, &self.salt), &self.hash) }
    pub fn admits(&self, cookies: &str) -> bool {
        cookies.split(';').any(|c| c.trim().strip_prefix("comics=").is_some_and(|t| same(t.as_bytes(), self.ticket.as_bytes())))
    }
    pub fn cookie(&self) -> String { format!("comics={}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax", self.ticket) }
}

fn random(n: usize) -> Vec<u8> {
    let mut v = vec![0; n];
    getrandom::fill(&mut v).expect("the system gives random numbers");
    v
}

fn stretch(password: &str, salt: &[u8]) -> Vec<u8> {
    // The same accented letter can be typed as one character or two.
    let p: String = password.nfc().collect();
    let mut out = vec![0; 32];
    pbkdf2::pbkdf2_hmac::<sha2::Sha256>(p.as_bytes(), salt, 200_000, &mut out);
    out
}

/// Takes the same time wherever the difference is.
fn same(a: &[u8], b: &[u8]) -> bool { a.len() == b.len() && a.iter().zip(b).fold(0, |d, (x, y)| d | (x ^ y)) == 0 }

/// As the Mac app writes it, so either can open the other's settings.
mod base64 {
    use serde::{Deserialize, Deserializer, Serializer, de::Error};
    const ABC: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    pub fn serialize<S: Serializer>(v: &[u8], s: S) -> Result<S::Ok, S::Error> {
        let mut out = String::new();
        for c in v.chunks(3) {
            let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
            for i in 0..4 { out.push(if i <= c.len() { ABC[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' }) }
        }
        s.serialize_str(&out)
    }
    pub fn deserialize<'d, D: Deserializer<'d>>(d: D) -> Result<Vec<u8>, D::Error> {
        let (mut out, mut n, mut bits) = (vec![], 0u32, 0);
        for b in String::deserialize(d)?.trim_end_matches('=').bytes() {
            n = n << 6 | ABC.iter().position(|a| *a == b).ok_or_else(|| D::Error::custom("not base64"))? as u32;
            bits += 6;
            if bits >= 8 { bits -= 8; out.push((n >> bits) as u8); n &= (1 << bits) - 1 }
        }
        Ok(out)
    }
}
