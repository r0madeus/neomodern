//! OpenSubsonic / Subsonic / Navidrome external source provider (K29).
//!
//! Connects to user-configured Subsonic-compatible servers (Navidrome, Gonic,
//! Airsonic, Jellyfin Subsonic plugin, etc.) using the standard REST API
//! (`search3.view`, `getSong.view`, `stream.view`, `getCoverArt.view`) gated
//! by [`NetPolicy`].

use super::{
    BoxFuture, ExternalTrack, ProviderConfig, ProviderKind, ResolvedStream, SourceProvider,
    SourceProviderError,
};
use crate::net::{BodyError, Feature, NetPolicy, client_builder, read_json_limited};
use reqwest::{Client, Url};
use serde::Deserialize;
use std::sync::Arc;
use std::time::Duration;

const DEFAULT_TIMEOUT: Duration = Duration::from_secs(10);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const MAX_JSON_BYTES: usize = 4 * 1024 * 1024;
const SUBSONIC_API_VERSION: &str = "1.16.1";
const SUBSONIC_CLIENT_NAME: &str = "NeoModern";
const USER_AGENT: &str = concat!(
    "NeoModern/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/r0madeus/neomodern)"
);

/// Parses a `subsonic://user:pass@host[:port][/path]` or `subsonics://...` URL
/// into `(http_base_url, username, password)`.
pub fn parse_subsonic_endpoint(raw: &str) -> Result<(String, String, String), SourceProviderError> {
    let trimmed = raw.trim();
    let (http_scheme, rest) = if let Some(r) = trimmed.strip_prefix("subsonics://") {
        ("https://", r)
    } else if let Some(r) = trimmed.strip_prefix("subsonic://") {
        ("http://", r)
    } else {
        return Err(SourceProviderError::InvalidConfig(
            "Subsonic endpoint must start with 'subsonic://' or 'subsonics://'".to_owned(),
        ));
    };

    let parsed = Url::parse(&format!("{http_scheme}{rest}")).map_err(|e| {
        SourceProviderError::InvalidConfig(format!("invalid Subsonic endpoint URL: {e}"))
    })?;
    if parsed.host_str().is_none_or(str::is_empty) || parsed.cannot_be_a_base() {
        return Err(SourceProviderError::InvalidConfig(
            "Subsonic endpoint must include a valid host".to_owned(),
        ));
    }
    let username = percent_decode(parsed.username());
    if username.trim().is_empty() {
        return Err(SourceProviderError::InvalidConfig(
            "Subsonic endpoint must include a username (subsonic://user:pass@host)".to_owned(),
        ));
    }
    let password = percent_decode(parsed.password().unwrap_or(""));
    if password.is_empty() {
        return Err(SourceProviderError::InvalidConfig(
            "Subsonic endpoint must include a password (subsonic://user:pass@host)".to_owned(),
        ));
    }

    let mut clean = parsed.clone();
    let _ = clean.set_username("");
    let _ = clean.set_password(None);
    clean.set_query(None);
    clean.set_fragment(None);
    let base_url = clean.as_str().trim_end_matches('/').to_owned();
    Ok((base_url, username, password))
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let (Some(hi), Some(lo)) = (hex_val(bytes[i + 1]), hex_val(bytes[i + 2]))
        {
            out.push((hi << 4) | lo);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

fn map_body_error(err: BodyError) -> SourceProviderError {
    match err {
        BodyError::Http(e) => SourceProviderError::Request(e.to_string()),
        BodyError::TooLarge { limit } => {
            SourceProviderError::Request(format!("Subsonic response exceeded {limit} bytes"))
        }
        BodyError::Json(e) => {
            SourceProviderError::Request(format!("invalid Subsonic JSON response: {e}"))
        }
    }
}

#[derive(Debug, Deserialize)]
struct SubsonicEnvelope {
    #[serde(rename = "subsonic-response")]
    response: SubsonicResponse,
}

#[derive(Debug, Deserialize)]
struct SubsonicResponse {
    status: String,
    #[serde(default)]
    error: Option<SubsonicApiError>,
    #[serde(rename = "searchResult3", default)]
    search_result3: Option<SearchResult3>,
    #[serde(default)]
    song: Option<SubsonicSong>,
}

#[derive(Debug, Deserialize)]
struct SubsonicApiError {
    #[serde(default)]
    code: i32,
    #[serde(default)]
    message: String,
}

#[derive(Debug, Deserialize)]
struct SearchResult3 {
    #[serde(default)]
    song: Vec<SubsonicSong>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SubsonicSong {
    id: String,
    title: String,
    #[serde(default)]
    artist: Option<String>,
    #[serde(default)]
    album: Option<String>,
    #[serde(default)]
    duration: Option<u64>,
    #[serde(default)]
    cover_art: Option<String>,
    #[serde(default)]
    content_type: Option<String>,
}

/// OpenSubsonic / Navidrome [`SourceProvider`] backed by `reqwest` and [`NetPolicy`].
#[derive(Debug, Clone)]
pub struct SubsonicProvider {
    id: String,
    base_url: String,
    username: String,
    password: String,
    http: Client,
    net_policy: Arc<NetPolicy>,
}

impl SubsonicProvider {
    /// Creates a new OpenSubsonic / Navidrome provider.
    pub fn new(
        id: impl Into<String>,
        base_url: impl Into<String>,
        username: impl Into<String>,
        password: impl Into<String>,
        net_policy: Arc<NetPolicy>,
    ) -> Result<Self, SourceProviderError> {
        let id = id.into();
        if id.trim().is_empty() {
            return Err(SourceProviderError::InvalidConfig(
                "provider id must not be empty".to_owned(),
            ));
        }
        let base_url = super::validate_base_url(&base_url.into())?;
        let username = username.into();
        let password = password.into();
        if username.trim().is_empty() || password.is_empty() {
            return Err(SourceProviderError::InvalidConfig(
                "Subsonic username and password must not be empty".to_owned(),
            ));
        }
        let http = client_builder()
            .user_agent(USER_AGENT)
            .connect_timeout(CONNECT_TIMEOUT)
            .timeout(DEFAULT_TIMEOUT)
            .build()
            .map_err(|e| {
                SourceProviderError::Request(format!("failed to build HTTP client: {e}"))
            })?;

        Ok(Self {
            id,
            base_url,
            username,
            password,
            http,
            net_policy,
        })
    }

    /// Constructs a [`SubsonicProvider`] from a [`ProviderConfig`].
    pub fn from_config(
        config: &ProviderConfig,
        net_policy: Arc<NetPolicy>,
    ) -> Result<Self, SourceProviderError> {
        match &config.kind {
            ProviderKind::Subsonic {
                base_url,
                username,
                password,
            } => Self::new(
                config.id.clone(),
                base_url.clone(),
                username.clone(),
                password.clone(),
                net_policy,
            ),
            _ => Err(SourceProviderError::InvalidConfig(
                "expected Subsonic provider config".to_owned(),
            )),
        }
    }

    fn build_rest_url(
        &self,
        endpoint: &str,
        extra_params: &[(&str, &str)],
    ) -> Result<Url, SourceProviderError> {
        let mut url = Url::parse(&format!("{}/rest/{endpoint}", self.base_url)).map_err(|e| {
            SourceProviderError::InvalidConfig(format!("invalid Subsonic URL: {e}"))
        })?;
        let (salt, token) = subsonic_auth_token(&self.password);
        {
            let mut pairs = url.query_pairs_mut();
            pairs.append_pair("u", &self.username);
            pairs.append_pair("t", &token);
            pairs.append_pair("s", &salt);
            pairs.append_pair("v", SUBSONIC_API_VERSION);
            pairs.append_pair("c", SUBSONIC_CLIENT_NAME);
            pairs.append_pair("f", "json");
            for (k, v) in extra_params {
                pairs.append_pair(k, v);
            }
        }
        Ok(url)
    }

    fn cover_art_url(&self, cover_id: &str) -> Option<String> {
        self.build_rest_url("getCoverArt.view", &[("id", cover_id), ("size", "500")])
            .ok()
            .map(String::from)
    }

    fn map_song(&self, song: SubsonicSong) -> ExternalTrack {
        let cover_url = song
            .cover_art
            .as_deref()
            .filter(|c| !c.trim().is_empty())
            .and_then(|c| self.cover_art_url(c));
        ExternalTrack {
            provider_id: self.id.clone(),
            external_id: song.id,
            title: song.title,
            artist: song.artist.unwrap_or_default(),
            album: song.album,
            duration_ms: song.duration.map(|s| s.saturating_mul(1000)),
            cover_url,
        }
    }

    fn ensure_network_allowed(&self) -> Result<(), SourceProviderError> {
        self.net_policy
            .require(Feature::Online)
            .map_err(|_| SourceProviderError::Disabled)
    }

    async fn get_subsonic(
        &self,
        endpoint: &str,
        extra_params: &[(&str, &str)],
    ) -> Result<SubsonicResponse, SourceProviderError> {
        self.ensure_network_allowed()?;
        let url = self.build_rest_url(endpoint, extra_params)?;
        let resp = self
            .http
            .get(url)
            .send()
            .await
            .map_err(|e| SourceProviderError::Request(e.without_url().to_string()))?;
        if !resp.status().is_success() {
            return Err(SourceProviderError::Request(format!(
                "Subsonic server returned HTTP {}",
                resp.status().as_u16()
            )));
        }
        let env: SubsonicEnvelope = read_json_limited(resp, MAX_JSON_BYTES)
            .await
            .map_err(map_body_error)?;
        if env.response.status != "ok" {
            let err = env.response.error;
            let code = err.as_ref().map(|e| e.code).unwrap_or(0);
            let msg = err
                .map(|e| e.message)
                .filter(|m| !m.is_empty())
                .unwrap_or_else(|| "Subsonic API error".to_owned());
            if code == 70 {
                return Err(SourceProviderError::NotFound(msg));
            }
            return Err(SourceProviderError::Request(format!(
                "Subsonic error {code}: {msg}"
            )));
        }
        Ok(env.response)
    }
}

impl SourceProvider for SubsonicProvider {
    fn id(&self) -> &str {
        &self.id
    }

    fn search(
        &self,
        query: &str,
        limit: usize,
    ) -> BoxFuture<'_, Result<Vec<ExternalTrack>, SourceProviderError>> {
        let query = query.trim().to_owned();
        Box::pin(async move {
            if query.is_empty() || limit == 0 {
                return Ok(Vec::new());
            }
            let count = limit.min(100).to_string();
            let resp = self
                .get_subsonic(
                    "search3.view",
                    &[
                        ("query", &query),
                        ("songCount", &count),
                        ("albumCount", "0"),
                        ("artistCount", "0"),
                    ],
                )
                .await?;
            let songs = resp.search_result3.map(|r| r.song).unwrap_or_default();
            Ok(songs
                .into_iter()
                .take(limit)
                .map(|s| self.map_song(s))
                .collect())
        })
    }

    fn resolve_stream(
        &self,
        external_id: &str,
    ) -> BoxFuture<'_, Result<ResolvedStream, SourceProviderError>> {
        let external_id = external_id.trim().to_owned();
        Box::pin(async move {
            self.ensure_network_allowed()?;
            if external_id.is_empty() {
                return Err(SourceProviderError::InvalidConfig(
                    "external track id must not be empty".to_owned(),
                ));
            }
            let stream_url = self.build_rest_url("stream.view", &[("id", &external_id)])?;
            let mime_type = self
                .get_subsonic("getSong.view", &[("id", &external_id)])
                .await
                .ok()
                .and_then(|r| r.song)
                .and_then(|s| s.content_type);
            Ok(ResolvedStream {
                url: stream_url.into(),
                mime_type,
                expires_at_ms: None,
            })
        })
    }

    fn fetch_metadata(
        &self,
        external_id: &str,
    ) -> BoxFuture<'_, Result<ExternalTrack, SourceProviderError>> {
        let external_id = external_id.trim().to_owned();
        Box::pin(async move {
            if external_id.is_empty() {
                return Err(SourceProviderError::InvalidConfig(
                    "external track id must not be empty".to_owned(),
                ));
            }
            let resp = self
                .get_subsonic("getSong.view", &[("id", &external_id)])
                .await?;
            let song = resp
                .song
                .ok_or(SourceProviderError::NotFound(external_id))?;
            Ok(self.map_song(song))
        })
    }
}

/// Generates a Subsonic v1.13+ `(salt, token)` pair where `token = md5(password + salt)`.
fn subsonic_auth_token(password: &str) -> (String, String) {
    let mut salt_bytes = [0u8; 6];
    if getrandom::fill(&mut salt_bytes).is_err() {
        // Fallback to timestamp entropy only if OS RNG is unavailable.
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        salt_bytes.copy_from_slice(&nanos.to_le_bytes()[..6]);
    }
    let salt: String = salt_bytes.iter().map(|b| format!("{b:02x}")).collect();
    let mut input = String::with_capacity(password.len() + salt.len());
    input.push_str(password);
    input.push_str(&salt);
    let token = md5_hex(input.as_bytes());
    (salt, token)
}

/// Minimal RFC 1321 MD5 implementation used solely for the Subsonic v1.13+
/// salted auth token (`t = md5(password + salt)`).
fn md5_hex(input: &[u8]) -> String {
    const K: [u32; 64] = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613,
        0xfd469501, 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193,
        0xa679438e, 0x49b40821, 0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d,
        0x02441453, 0xd8a1e681, 0xe7d3fbc8, 0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
        0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a, 0xfffa3942, 0x8771f681, 0x6d9d6122,
        0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70, 0x289b7ec6, 0xeaa127fa,
        0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665, 0xf4292244,
        0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb,
        0xeb86d391,
    ];
    const S: [u32; 64] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5,
        9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10,
        15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ];

    let bit_len = (input.len() as u64).wrapping_mul(8);
    let mut msg = input.to_vec();
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_le_bytes());

    let mut a0: u32 = 0x67452301;
    let mut b0: u32 = 0xefcdab89;
    let mut c0: u32 = 0x98badcfe;
    let mut d0: u32 = 0x10325476;

    for chunk in msg.as_chunks::<64>().0 {
        let mut m = [0u32; 16];
        for (i, word) in chunk.as_chunks::<4>().0.iter().enumerate() {
            m[i] = u32::from_le_bytes(*word);
        }
        let (mut a, mut b, mut c, mut d) = (a0, b0, c0, d0);
        for i in 0..64 {
            let (f, g) = match i {
                0..=15 => ((b & c) | ((!b) & d), i),
                16..=31 => ((d & b) | ((!d) & c), (5 * i + 1) % 16),
                32..=47 => (b ^ c ^ d, (3 * i + 5) % 16),
                _ => (c ^ (b | (!d)), (7 * i) % 16),
            };
            let f = f.wrapping_add(a).wrapping_add(K[i]).wrapping_add(m[g]);
            a = d;
            d = c;
            c = b;
            b = b.wrapping_add(f.rotate_left(S[i]));
        }
        a0 = a0.wrapping_add(a);
        b0 = b0.wrapping_add(b);
        c0 = c0.wrapping_add(c);
        d0 = d0.wrapping_add(d);
    }

    let mut out = String::with_capacity(32);
    for word in [a0, b0, c0, d0] {
        for byte in word.to_le_bytes() {
            out.push_str(&format!("{byte:02x}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_subsonic_endpoint_handles_http_https_and_errors() {
        let (base, user, pass) =
            parse_subsonic_endpoint("subsonics://melih:s3cret@music.example.com:4533/navidrome/")
                .expect("valid subsonics");
        assert_eq!(base, "https://music.example.com:4533/navidrome");
        assert_eq!(user, "melih");
        assert_eq!(pass, "s3cret");

        let (base2, user2, pass2) =
            parse_subsonic_endpoint("subsonic://alice:p%40ss@192.168.1.10:4533")
                .expect("valid subsonic");
        assert_eq!(base2, "http://192.168.1.10:4533");
        assert_eq!(user2, "alice");
        assert_eq!(pass2, "p@ss");

        assert!(parse_subsonic_endpoint("https://music.example.com").is_err());
        assert!(parse_subsonic_endpoint("subsonic://music.example.com").is_err());
        assert!(parse_subsonic_endpoint("subsonic://user@music.example.com").is_err());
    }

    #[test]
    fn md5_matches_rfc1321_vectors() {
        assert_eq!(md5_hex(b""), "d41d8cd98f00b204e9800998ecf8427e");
        assert_eq!(md5_hex(b"abc"), "900150983cd24fb0d6963f7d28e17f72");
        assert_eq!(
            md5_hex(b"message digest"),
            "f96b697d7cb7938d525a2f31aaf161d0"
        );
        assert_eq!(md5_hex(b"sesamec19b2d"), "26719a1196d2a940705a59634eb18eab");
    }

    #[test]
    fn subsonic_provider_builds_rest_and_stream_urls() {
        let policy = Arc::new(NetPolicy::default());
        let mut bytes = [0u8; 12];
        getrandom::fill(&mut bytes).expect("random test credential");
        let password: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
        let provider = SubsonicProvider::new(
            "navidrome",
            "https://music.example.com",
            "alice",
            password.clone(),
            policy,
        )
        .expect("provider");
        let url = provider
            .build_rest_url("stream.view", &[("id", "song-42")])
            .expect("stream url");
        let s = url.as_str();
        assert!(s.starts_with("https://music.example.com/rest/stream.view?"));
        assert!(s.contains("u=alice"));
        assert!(!s.contains(&password), "plaintext password leaked in URL");
        let params: std::collections::HashMap<_, _> = url.query_pairs().into_owned().collect();
        assert!(!params.contains_key("p"), "plaintext p= must not be sent");
        let salt = params.get("s").expect("salt param");
        let token = params.get("t").expect("token param");
        assert_eq!(salt.len(), 12);
        assert_eq!(token, &md5_hex(format!("{password}{salt}").as_bytes()));
        assert_eq!(params.get("id").map(String::as_str), Some("song-42"));
        assert_eq!(params.get("f").map(String::as_str), Some("json"));
    }
}
