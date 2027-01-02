//! The phone's side of a Jam: join with the code, keep the guest session,
//! search the host's library and add songs. Separate from the sync client:
//! it has its own connection and never touches the phone's pairing or the
//! database (the guest key lives in memory until the guest leaves).

use super::{
    JamCmd, JamErrorCode, JamMsg, JamOnlineTrack, JamSearchPage, JamState, MAX_GUEST_NAME_CHARS,
    MAX_UPLOAD_BYTES, guest_name, is_allowed_upload_ext,
};
use crate::sync::conn::AbortOnDrop;
use crate::sync::link::{self, LinkError, LocalDevice, Session};
use crate::sync::service::{Shared, SyncService, pairing_display_name, parse_address};
use serde::Serialize;
use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;
use tokio::sync::{mpsc, oneshot, watch};

/// The guest's keep-alive (a `jamState` request).
const PING_EVERY: Duration = Duration::from_secs(20);
/// The host drops a silent guest after 60 s; so does the guest.
const IDLE_TIMEOUT: Duration = Duration::from_secs(60);
/// How long a search or add waits for the host's answer.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(5);
/// Reconnect tries after the connection dropped (Wi-Fi blip), 1 s doubling.
const RECONNECT_TRIES: u32 = 5;

/// What the phone's Jam screen shows (`jam_guest_status`, `jam://guest`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct JamGuestStatus {
    pub enabled: bool,
    pub joined: bool,
    pub host_name: Option<String>,
    pub connecting: bool,
    pub error: Option<String>,
}

enum GuestCtl {
    Request {
        cmd: JamCmd,
        reply: oneshot::Sender<JamMsg>,
    },
}

struct Joined {
    host_name: String,
    ctl: mpsc::Sender<GuestCtl>,
    stop: watch::Sender<bool>,
}

#[derive(Default)]
struct GuestState {
    /// The Settings switch.
    enabled: bool,
    connecting: bool,
    joined: Option<Joined>,
    error: Option<String>,
    /// Bumped on every join and leave: an older join's task does not touch
    /// a newer one's state.
    generation: u64,
}

/// The phone's Jam state (memory only).
#[derive(Default)]
pub(in crate::sync) struct GuestRt {
    st: Mutex<GuestState>,
}

impl GuestRt {
    fn state(&self) -> MutexGuard<'_, GuestState> {
        self.st.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn status(&self) -> JamGuestStatus {
        let st = self.state();
        JamGuestStatus {
            enabled: st.enabled,
            joined: st.joined.is_some(),
            host_name: st.joined.as_ref().map(|j| j.host_name.clone()),
            connecting: st.connecting,
            error: st.error.clone(),
        }
    }
}

fn emit_status(sh: &Shared) {
    sh.emit("jam://guest", &sh.guest.status());
}

/// A fresh random guest id: `jam-` and 32 hex digits.
fn random_guest_id() -> Result<String, String> {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).map_err(|_| "no random numbers".to_owned())?;
    Ok(format!(
        "jam-{}",
        b.iter().map(|x| format!("{x:02x}")).collect::<String>()
    ))
}

/// What the user sees when a join fails.
fn join_error(e: &LinkError) -> String {
    match e {
        LinkError::PairingNotOpen => "No Jam is running on that computer".into(),
        LinkError::WrongCode => "Wrong Jam code".into(),
        LinkError::TooManyAttempts => "Wrong Jam code; the Jam has a new code now".into(),
        LinkError::JamFull => "The Jam is full".into(),
        LinkError::InvalidCode => "The Jam code has 6 digits".into(),
        other => other.to_string(),
    }
}

/// Worth trying the next address (another network adapter of the host).
fn unreachable(e: &LinkError) -> bool {
    matches!(
        e,
        LinkError::Io(_) | LinkError::Timeout | LinkError::Closed | LinkError::NotLocalAddress
    )
}

impl SyncService {
    pub fn jam_guest_status(&self) -> JamGuestStatus {
        self.sh.guest.status()
    }

    /// Settings › Experimental › Jam (guest). Off leaves a joined Jam.
    pub fn jam_guest_set_enabled(&self, on: bool) -> JamGuestStatus {
        if !on {
            self.jam_leave();
        }
        self.sh.guest.state().enabled = on;
        emit_status(&self.sh);
        self.jam_guest_status()
    }

    /// Joins the Jam at `address` (or, without one, at the computers the
    /// discovery finds) with its code.
    pub async fn jam_join(
        &self,
        address: Option<&str>,
        code: &str,
    ) -> Result<JamGuestStatus, String> {
        self.check_guest()?;
        let code = code.trim();
        let addrs = match address.map(str::trim).filter(|a| !a.is_empty()) {
            Some(a) => vec![parse_address(a)?],
            None => {
                let found = self.discover().await?;
                if found.is_empty() {
                    return Err("no computer found: type its address".into());
                }
                found
                    .iter()
                    .filter_map(|f| f.address.parse().ok())
                    .collect()
            }
        };
        self.join_any(addrs, code).await
    }

    /// Joins from a scanned Jam QR code.
    pub async fn jam_join_link(&self, link_text: &str) -> Result<JamGuestStatus, String> {
        self.check_guest()?;
        let parsed = crate::sync::pair_link::parse_jam_link(link_text)?;
        self.join_any(parsed.addresses, &parsed.code).await
    }

    /// Leaves the Jam (the host keeps the guest listed until it ends the
    /// Jam or removes it; the key stays only in the host's memory).
    pub fn jam_leave(&self) {
        let joined = {
            let mut st = self.sh.guest.state();
            st.generation += 1;
            st.connecting = false;
            st.error = None;
            st.joined.take()
        };
        if let Some(j) = joined {
            j.stop.send_replace(true);
            self.sh.emit("jam://state", &Option::<JamState>::None);
        }
        emit_status(&self.sh);
    }

    pub async fn jam_search(
        &self,
        query: &str,
        offset: usize,
        limit: usize,
    ) -> Result<JamSearchPage, String> {
        let cmd = JamCmd::JamSearch {
            id: 0,
            query: query.trim().to_owned(),
            offset,
            limit,
        };
        cmd.validate()?;
        match self.jam_request(cmd).await? {
            JamMsg::JamResults { total, items, .. } => Ok(JamSearchPage { total, items }),
            JamMsg::JamDone { error: Some(f), .. } => Err(f.code.message().into()),
            _ => Err("unexpected answer from the host".into()),
        }
    }

    /// Adds a song to the end of the host's queue.
    pub async fn jam_add(&self, track_id: i64) -> Result<(), String> {
        let cmd = JamCmd::JamAdd { id: 0, track_id };
        cmd.validate()?;
        match self.jam_request(cmd).await? {
            JamMsg::JamDone { error: None, .. } => Ok(()),
            JamMsg::JamDone { error: Some(f), .. } => Err(f.code.message().into()),
            _ => Err("unexpected answer from the host".into()),
        }
    }

    /// Searches online catalogs through the Jam host.
    pub async fn jam_online_search(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<JamOnlineTrack>, String> {
        let cmd = JamCmd::JamOnlineSearch {
            id: 0,
            query: query.trim().to_owned(),
            limit: limit.clamp(1, super::MAX_SEARCH_PAGE),
        };
        cmd.validate()?;
        match self
            .jam_request_with_timeout(cmd, Duration::from_secs(20))
            .await?
        {
            JamMsg::JamOnlineResults { items, .. } => Ok(items),
            JamMsg::JamDone { error: Some(f), .. } => Err(f.code.message().into()),
            _ => Err("unexpected answer from the host".into()),
        }
    }

    /// Requests the Jam host to resolve, cache, and enqueue an online track.
    pub async fn jam_add_online(&self, track: JamOnlineTrack) -> Result<(), String> {
        let cmd = JamCmd::JamAddOnline {
            id: 0,
            source_id: track.source_id,
            external_id: track.external_id,
            title: track.title,
            artist: track.artist,
            duration_ms: track.duration_ms,
        };
        cmd.validate()?;
        match self
            .jam_request_with_timeout(cmd, Duration::from_secs(35))
            .await?
        {
            JamMsg::JamDone { error: None, .. } => Ok(()),
            JamMsg::JamDone { error: Some(f), .. } => Err(f.code.message().into()),
            _ => Err("unexpected answer from the host".into()),
        }
    }

    /// Streams a local audio file from this device over the Noise-encrypted
    /// Jam session into the host's temporary Jam queue.
    pub async fn jam_upload_local_track(
        &self,
        path: &std::path::Path,
        title: &str,
        artist: &str,
    ) -> Result<(), String> {
        let meta = std::fs::metadata(path).map_err(|_| "local audio file not found".to_owned())?;
        let total_bytes = meta.len();
        if total_bytes == 0 {
            return Err("audio file is empty".into());
        }
        if total_bytes > MAX_UPLOAD_BYTES {
            return Err(JamErrorCode::UploadTooLarge.message().into());
        }
        let ext = path
            .extension()
            .and_then(|s| s.to_str())
            .map(|s| s.to_ascii_lowercase())
            .filter(|s| is_allowed_upload_ext(s))
            .ok_or_else(|| "unsupported audio format for Jam upload".to_owned())?;
        let upload_id = {
            let mut b = [0u8; 8];
            getrandom::fill(&mut b).map_err(|_| "no random numbers".to_owned())?;
            format!(
                "u{}",
                b.iter().map(|x| format!("{x:02x}")).collect::<String>()
            )
        };
        let path_owned = path.to_path_buf();
        let bytes = crate::sync::service::run_blocking(move || std::fs::read(&path_owned))
            .await?
            .map_err(|e| format!("could not read local audio file: {e}"))?;
        let chunk_size = super::listen_together::MAX_AUDIO_CHUNK_BYTES;
        let mut offset = 0usize;
        while offset < bytes.len() {
            let end = (offset + chunk_size).min(bytes.len());
            let data_b64 = super::listen_together::encode_b64(&bytes[offset..end]);
            let cmd = JamCmd::JamUploadChunk {
                id: 0,
                upload_id: upload_id.clone(),
                title: title.to_owned(),
                artist: artist.to_owned(),
                ext: ext.clone(),
                total_bytes,
                offset: offset as u64,
                data_b64,
            };
            cmd.validate()?;
            match self
                .jam_request_with_timeout(cmd, Duration::from_secs(15))
                .await?
            {
                JamMsg::JamDone { error: None, .. } => {}
                JamMsg::JamDone { error: Some(f), .. } => return Err(f.code.message().into()),
                _ => return Err("unexpected answer from the host".into()),
            }
            offset = end;
        }
        Ok(())
    }

    fn check_guest(&self) -> Result<(), String> {
        if self.sh.jam.running() {
            return Err("end your hosted Jam before joining another".into());
        }
        if !self.sh.guest.state().enabled {
            return Err("turn on Jam in Settings first".into());
        }
        Ok(())
    }

    async fn jam_request(&self, cmd: JamCmd) -> Result<JamMsg, String> {
        self.jam_request_with_timeout(cmd, REQUEST_TIMEOUT).await
    }

    async fn jam_request_with_timeout(
        &self,
        cmd: JamCmd,
        timeout: Duration,
    ) -> Result<JamMsg, String> {
        let ctl = self
            .sh
            .guest
            .state()
            .joined
            .as_ref()
            .map(|j| j.ctl.clone())
            .ok_or("not in a Jam")?;
        let (reply, answer) = oneshot::channel();
        ctl.send(GuestCtl::Request { cmd, reply })
            .await
            .map_err(|_| "not connected to the Jam")?;
        tokio::time::timeout(timeout, answer)
            .await
            .map_err(|_| "the host did not answer".to_owned())?
            .map_err(|_| "the connection to the Jam closed".to_owned())
    }

    /// This phone as the host lists it: "Device · Profile" when the phone
    /// has several profiles.
    async fn guest_display_name(&self) -> Result<String, String> {
        let device = self.sh.local_device().await?.name;
        let profiles = self.sh.lib.profiles().map_err(|e| e.to_string())?;
        let active = self.sh.lib.active_profile();
        let name = match profiles.iter().find(|p| p.id == active) {
            Some(p) => pairing_display_name(&device, &p.name, profiles.len()),
            None => device,
        };
        // The host cuts it to 40 characters; keep the profile in view.
        if name.chars().count() > MAX_GUEST_NAME_CHARS {
            let profile = profiles
                .iter()
                .find(|p| p.id == active)
                .map(|p| p.name.clone())
                .unwrap_or_default();
            let room = MAX_GUEST_NAME_CHARS.saturating_sub(profile.chars().count() + 3);
            if profiles.len() > 1 && room >= 8 {
                let device: String = name.chars().take(room).collect();
                return Ok(guest_name(&format!(
                    "{} \u{b7} {profile}",
                    device.trim_end()
                )));
            }
        }
        Ok(guest_name(&name))
    }

    async fn join_any(&self, addrs: Vec<SocketAddr>, code: &str) -> Result<JamGuestStatus, String> {
        self.jam_leave();
        let generation = {
            let mut st = self.sh.guest.state();
            st.connecting = true;
            st.generation
        };
        emit_status(&self.sh);
        let result = self.try_join(&addrs, code, generation).await;
        if let Err(e) = &result {
            let mut st = self.sh.guest.state();
            if st.generation == generation {
                st.connecting = false;
                st.error = Some(e.clone());
            }
        }
        emit_status(&self.sh);
        result.map(|()| self.jam_guest_status())
    }

    async fn try_join(
        &self,
        addrs: &[SocketAddr],
        code: &str,
        generation: u64,
    ) -> Result<(), String> {
        let local = LocalDevice {
            id: random_guest_id()?,
            name: self.guest_display_name().await?,
        };
        let mut last = "the computer did not answer".to_owned();
        for &addr in addrs {
            let paired = match link::jam_join(addr, &local, code).await {
                Ok(p) => p,
                Err(e) if unreachable(&e) => {
                    last = e.to_string();
                    continue;
                }
                // Discovery may list a computer without a Jam: try the next.
                Err(e @ LinkError::PairingNotOpen) if addrs.len() > 1 => {
                    last = join_error(&e);
                    continue;
                }
                Err(e) => return Err(join_error(&e)),
            };
            let session = link::connect(addr, &local.id, &paired.secret)
                .await
                .map_err(|e| join_error(&e))?;
            let (ctl, ctl_rx) = mpsc::channel(16);
            let (stop, stop_rx) = watch::channel(false);
            {
                let mut st = self.sh.guest.state();
                if st.generation != generation {
                    // Left (or joined again) meanwhile.
                    return Err("cancelled".into());
                }
                st.connecting = false;
                st.error = None;
                st.joined = Some(Joined {
                    host_name: paired.peer_name.clone(),
                    ctl,
                    stop,
                });
            }
            log::info!("jam: joined");
            let link = Reconnect {
                addr,
                id: local.id.clone(),
                key: paired.secret,
            };
            tokio::spawn(guest_loop(
                Arc::clone(&self.sh),
                generation,
                session,
                link,
                ctl_rx,
                stop_rx,
            ));
            return Ok(());
        }
        Err(last)
    }
}

/// How to open the guest session again after a drop.
struct Reconnect {
    addr: SocketAddr,
    id: String,
    key: [u8; 32],
}

/// How one guest session ended.
enum End {
    /// The user left (or joined another Jam).
    Left,
    /// The host ended the Jam or removed this guest.
    ByHost { removed: bool },
    /// The connection failed.
    Failed(String),
}

/// Keeps the guest session: runs it, reconnects a few times after a drop,
/// and reports the end.
async fn guest_loop(
    sh: Arc<Shared>,
    generation: u64,
    mut session: Session,
    link: Reconnect,
    mut ctl: mpsc::Receiver<GuestCtl>,
    mut stop: watch::Receiver<bool>,
) {
    let end = loop {
        let end = run_session(&sh, session, &mut ctl, &mut stop).await;
        let End::Failed(e) = end else { break end };
        log::info!("jam: connection to the host dropped: {e}");
        set_connecting(&sh, generation, true);
        let mut wait = Duration::from_secs(1);
        let mut again = None;
        let mut last = e;
        for _ in 0..RECONNECT_TRIES {
            tokio::select! {
                _ = tokio::time::sleep(wait) => {}
                _ = stop.changed() => break,
            }
            if *stop.borrow() {
                break;
            }
            match link::connect(link.addr, &link.id, &link.key).await {
                Ok(s) => {
                    again = Some(s);
                    break;
                }
                // The host no longer knows the key: the Jam ended.
                Err(LinkError::HandshakeFailed) => {
                    last = JamErrorCode::JamEnded.message().into();
                    break;
                }
                Err(e) => last = e.to_string(),
            }
            wait *= 2;
        }
        if *stop.borrow() {
            break End::Left;
        }
        match again {
            Some(s) => {
                set_connecting(&sh, generation, false);
                session = s;
            }
            None => break End::Failed(last),
        }
    };
    let error = match end {
        End::Left => return,
        End::ByHost { removed: true } => "The host removed you from the Jam".to_owned(),
        End::ByHost { removed: false } => JamErrorCode::JamEnded.message().to_owned(),
        End::Failed(e) => e,
    };
    {
        let mut st = sh.guest.state();
        if st.generation != generation {
            return;
        }
        st.generation += 1;
        st.joined = None;
        st.connecting = false;
        st.error = Some(error);
    }
    sh.emit("jam://state", &Option::<JamState>::None);
    emit_status(&sh);
}

fn set_connecting(sh: &Shared, generation: u64, on: bool) {
    {
        let mut st = sh.guest.state();
        if st.generation != generation {
            return;
        }
        st.connecting = on;
    }
    emit_status(sh);
}

fn unix_now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

struct ListenTogetherRt {
    clock: super::listen_together::ClockSync,
    active: bool,
    loaded_track_key: Option<String>,
    /// Track key currently being streamed in chunks from the host.
    downloading_key: Option<String>,
    download_buf: Vec<u8>,
    download_ext: String,
    download_total: u64,
    temp_files: Vec<std::path::PathBuf>,
    last_state: Option<JamState>,
    initial_pings_sent: u8,
}

impl Default for ListenTogetherRt {
    fn default() -> Self {
        Self {
            clock: super::listen_together::ClockSync::default(),
            active: false,
            loaded_track_key: None,
            downloading_key: None,
            download_buf: Vec::new(),
            download_ext: "mp3".to_owned(),
            download_total: 0,
            temp_files: Vec::new(),
            last_state: None,
            initial_pings_sent: 0,
        }
    }
}

impl ListenTogetherRt {
    fn cleanup(&mut self, sh: &Shared) {
        if self.active
            && let Some(player) = sh.player.as_ref()
        {
            let _ = player.set_playback_speed(1.0);
        }
        self.active = false;
        self.loaded_track_key = None;
        self.downloading_key = None;
        self.download_buf.clear();
        for p in self.temp_files.drain(..) {
            let _ = std::fs::remove_file(p);
        }
    }
}

fn find_local_track_for_key(
    lib: &crate::library::Library,
    want_key: &str,
) -> Option<std::path::PathBuf> {
    let candidates = lib.import_candidates_for_sync().ok()?;
    candidates
        .into_iter()
        .filter(|c| {
            !c.hidden && super::listen_together::track_sync_key(&c.artist, &c.title) == want_key
        })
        .max_by_key(|c| c.quality_score)
        .map(|c| std::path::PathBuf::from(c.path))
}

fn apply_listen_together_sync(sh: &Shared, state: &JamState, rt: &mut ListenTogetherRt) {
    let Some(player) = sh.player.as_ref() else {
        return;
    };
    let snap = player.snapshot();
    let expected_ms = super::listen_together::expected_host_position_ms(
        state.position_ms,
        state.state_at_host_ms,
        state.playing,
        state.playback_speed,
        rt.clock.offset_ms(),
        unix_now_ms(),
    );

    // Sync play/pause state first.
    if state.playing {
        if snap.status != crate::player::Status::Playing {
            let _ = player.play();
        }
    } else if snap.status == crate::player::Status::Playing {
        let _ = player.pause();
    }

    if !state.playing {
        let _ = player.set_playback_speed(state.playback_speed);
        let guest_ms = (snap.position_seconds.max(0.0) * 1000.0).round() as u64;
        if guest_ms.abs_diff(expected_ms) > super::listen_together::DRIFT_SEEK_THRESHOLD_MS as u64 {
            let _ = player.seek(expected_ms as f64 / 1000.0);
        }
        return;
    }

    let guest_ms = (snap.position_seconds.max(0.0) * 1000.0).round() as u64;
    match super::listen_together::compute_sync_action(expected_ms, guest_ms, state.playback_speed) {
        super::listen_together::SyncAction::Hold { speed } => {
            if (snap.playback_speed - speed).abs() > 0.005 {
                let _ = player.set_playback_speed(speed);
            }
        }
        super::listen_together::SyncAction::AdjustSpeed { speed } => {
            if (snap.playback_speed - speed).abs() > 0.005 {
                let _ = player.set_playback_speed(speed);
            }
        }
        super::listen_together::SyncAction::Seek { target_ms, speed } => {
            let _ = player.set_playback_speed(speed);
            let _ = player.seek(target_ms as f64 / 1000.0);
        }
    }
}

fn load_guest_track(
    sh: &Shared,
    path: std::path::PathBuf,
    state: &JamState,
    rt: &mut ListenTogetherRt,
) {
    let Some(player) = sh.player.as_ref() else {
        return;
    };
    let track = crate::queue::Track {
        path,
        title: state.now_playing.as_ref().map(|n| n.title.clone()),
        artist: state.now_playing.as_ref().map(|n| n.artist.clone()),
        keep_on_restore: false,
    };
    if player
        .replace_queue_from(vec![track], 0, Some("jam-listen".to_owned()))
        .is_ok()
    {
        let expected_ms = super::listen_together::expected_host_position_ms(
            state.position_ms,
            state.state_at_host_ms,
            state.playing,
            state.playback_speed,
            rt.clock.offset_ms(),
            unix_now_ms(),
        );
        let _ = player.set_playback_speed(state.playback_speed);
        if expected_ms > 200 {
            let _ = player.seek(expected_ms as f64 / 1000.0);
        }
        if !state.playing {
            let _ = player.pause();
        }
    }
}

async fn run_session(
    sh: &Shared,
    session: Session,
    ctl: &mut mpsc::Receiver<GuestCtl>,
    stop: &mut watch::Receiver<bool>,
) -> End {
    let (mut reader, mut writer) = session.into_split();
    reader.set_idle_timeout(Some(IDLE_TIMEOUT));
    let (in_tx, mut inbox) = mpsc::channel::<Result<JamMsg, String>>(16);
    let _reader = AbortOnDrop(tokio::spawn(async move {
        loop {
            let item = match reader.recv().await {
                Ok(bytes) => JamMsg::parse(&bytes),
                Err(e) => Err(e.to_string()),
            };
            let end = item.is_err();
            if in_tx.send(item).await.is_err() || end {
                break;
            }
        }
    }));
    let mut pending: HashMap<u32, oneshot::Sender<JamMsg>> = HashMap::new();
    let mut next_id: u32 = 1;
    let mut take_id = || {
        let id = next_id;
        next_id = next_id.wrapping_add(1).max(1);
        id
    };
    let mut lt = ListenTogetherRt::default();
    let mut ping = tokio::time::interval_at(tokio::time::Instant::now() + PING_EVERY, PING_EVERY);
    let mut clock_ping = tokio::time::interval(Duration::from_secs(10));
    clock_ping.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    let end = loop {
        let out = tokio::select! {
            item = inbox.recv() => match item {
                Some(Ok(JamMsg::JamEnded { removed })) => break End::ByHost { removed },
                Some(Ok(msg)) => {
                    let id = match &msg {
                        JamMsg::JamPong { id, client_time_ms, host_time_ms } => {
                            lt.clock.record(*client_time_ms, *host_time_ms, unix_now_ms());
                            Some(*id)
                        }
                        JamMsg::JamAudioChunk { id, track_key, ext, total_bytes, offset, data_b64 } => {
                            const MAX_GUEST_AUDIO_BYTES: u64 = 128 * 1024 * 1024;
                            if lt.downloading_key.as_deref() == Some(track_key.as_str())
                                && *total_bytes <= MAX_GUEST_AUDIO_BYTES
                                && super::is_allowed_upload_ext(ext)
                                && let Ok(chunk) = super::listen_together::decode_b64(data_b64)
                            {
                                let next_len = (lt.download_buf.len() as u64)
                                    .saturating_add(chunk.len() as u64);
                                if *offset == lt.download_buf.len() as u64
                                    && next_len <= *total_bytes
                                    && next_len <= MAX_GUEST_AUDIO_BYTES
                                {
                                    lt.download_buf.extend_from_slice(&chunk);
                                    lt.download_ext = ext.to_ascii_lowercase();
                                    lt.download_total = *total_bytes;
                                } else {
                                    lt.download_buf.clear();
                                    lt.downloading_key = None;
                                    break End::Failed(
                                        "Invalid or oversized audio chunk from host".into(),
                                    );
                                }
                                let received = lt.download_buf.len() as u64;
                                if received >= *total_bytes || chunk.is_empty() {
                                    // Finished downloading track into ephemeral per-user temp file.
                                    #[cfg(unix)]
                                    let dir_name = format!(
                                        "neomodern_jam_{}",
                                        std::process::id()
                                    );
                                    #[cfg(not(unix))]
                                    let dir_name = format!("neomodern_jam_{}", std::process::id());
                                    let dir = std::env::temp_dir().join(dir_name);
                                    let _ = std::fs::create_dir_all(&dir);
                                    #[cfg(unix)]
                                    {
                                        use std::os::unix::fs::PermissionsExt;
                                        let _ = std::fs::set_permissions(
                                            &dir,
                                            std::fs::Permissions::from_mode(0o700),
                                        );
                                    }
                                    let file_path = dir.join(format!(
                                        "jam_{}_{}.{}",
                                        unix_now_ms(),
                                        id,
                                        lt.download_ext
                                    ));
                                    let write_ok = std::fs::OpenOptions::new()
                                        .write(true)
                                        .create_new(true)
                                        .open(&file_path)
                                        .and_then(|mut f| {
                                            use std::io::Write;
                                            f.write_all(&lt.download_buf)
                                        })
                                        .is_ok();
                                    if write_ok {
                                        lt.temp_files.push(file_path.clone());
                                        lt.loaded_track_key = lt.downloading_key.take();
                                        lt.download_buf.clear();
                                        if let Some(st) = lt.last_state.clone() {
                                            load_guest_track(sh, file_path, &st, &mut lt);
                                        }
                                    }
                                } else {
                                    // Request next 32 KB chunk immediately.
                                    let next_cmd = JamCmd::JamAudioChunk {
                                        id: take_id(),
                                        offset: received,
                                        len: super::listen_together::MAX_AUDIO_CHUNK_BYTES as u32,
                                    };
                                    if let Err(e) = writer.send(&next_cmd.to_bytes()).await {
                                        break End::Failed(e.to_string());
                                    }
                                }
                            }
                            Some(*id)
                        }
                        JamMsg::JamState { id, state } => {
                            sh.emit("jam://state", state);
                            if state.listen_together {
                                lt.active = true;
                                lt.last_state = Some(state.clone());
                                // Burst 3 quick clock pings on initial Listen Together entry.
                                if lt.initial_pings_sent < 3 {
                                    lt.initial_pings_sent += 1;
                                    let p = JamCmd::JamPing {
                                        id: take_id(),
                                        client_time_ms: unix_now_ms(),
                                    };
                                    let _ = writer.send(&p.to_bytes()).await;
                                }
                                if let Some(ref key) = state.track_key {
                                    if lt.loaded_track_key.as_deref() == Some(key.as_str()) {
                                        apply_listen_together_sync(sh, state, &mut lt);
                                    } else if lt.downloading_key.as_deref() != Some(key.as_str()) {
                                        // Local-first: check guest library before streaming chunks.
                                        if let Some(local_path) = find_local_track_for_key(&sh.lib, key) {
                                            lt.loaded_track_key = Some(key.clone());
                                            lt.downloading_key = None;
                                            lt.download_buf.clear();
                                            load_guest_track(sh, local_path, state, &mut lt);
                                        } else {
                                            lt.downloading_key = Some(key.clone());
                                            lt.download_buf.clear();
                                            let req = JamCmd::JamAudioChunk {
                                                id: take_id(),
                                                offset: 0,
                                                len: super::listen_together::MAX_AUDIO_CHUNK_BYTES as u32,
                                            };
                                            let _ = writer.send(&req.to_bytes()).await;
                                        }
                                    }
                                }
                            } else if lt.active {
                                lt.cleanup(sh);
                            }
                            *id
                        }
                        JamMsg::JamResults { id, .. }
                        | JamMsg::JamOnlineResults { id, .. }
                        | JamMsg::JamDone { id, .. } => Some(*id),
                        JamMsg::JamEnded { .. } => None,
                    };
                    if let Some(reply) = id.and_then(|id| pending.remove(&id)) {
                        let _ = reply.send(msg);
                    }
                    continue;
                }
                Some(Err(e)) => break End::Failed(e),
                None => break End::Failed("the connection closed".into()),
            },
            c = ctl.recv() => match c {
                Some(GuestCtl::Request { cmd, reply }) => {
                    let id = take_id();
                    pending.retain(|_, r| !r.is_closed());
                    pending.insert(id, reply);
                    cmd.with_id(id)
                }
                None => break End::Left,
            },
            _ = clock_ping.tick(), if lt.active => JamCmd::JamPing {
                id: take_id(),
                client_time_ms: unix_now_ms(),
            },
            _ = ping.tick() => JamCmd::JamState { id: take_id() },
            _ = stop.changed() => break End::Left,
        };
        if let Err(e) = writer.send(&out.to_bytes()).await {
            break End::Failed(e.to_string());
        }
    };
    lt.cleanup(sh);
    end
}
