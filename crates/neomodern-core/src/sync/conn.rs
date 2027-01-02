//! One encrypted session between two paired devices, on either side: the
//! handshake (`Hello` / `Welcome`), the sync rounds in both directions,
//! remote control and keep-alive. Each side runs one event loop; a reader
//! task feeds it received messages (the link's `recv` must not be
//! cancelled mid-message).
//!
//! A sync round (docs/SYNC.md "Wire protocol"):
//!
//! ```text
//! phone                         computer
//! SyncOffer          ─────────▶
//! SyncBatch (page 1) ─────────▶ apply
//!                    ◀───────── SyncAck / Error
//! …more pages…
//! SyncDone           ─────────▶ capture, then its own pages
//!                    ◀───────── SyncBatch
//! apply, SyncAck     ─────────▶
//!                    ◀───────── SyncDone   (round over)
//! ```

use super::link::{RateLimiter, Session, SessionWriter};
use super::protocol::{
    ErrorCode, GuardSummary, Msg, SEND_LIMIT, SYNC_VERSION, TransferTrackInfo, b64_decode,
    b64_encode,
};
use super::remote::{self, QueuePage, RemoteCmd, RemoteErrorCode, RemoteFailure};
use super::service::{Shared, SyncResult, db, now_ms, run_blocking};
use super::store::{self, ApplyOptions, SyncError};
use crate::library::ProfileId;
use rusqlite::Connection;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;

/// Records per sync page before the size check shrinks it.
pub(super) const PAGE_RECORDS: usize = 2000;
/// The first message must arrive within this.
const HELLO_TIMEOUT: Duration = Duration::from_secs(10);
/// Keep-alive: a ping this often, and the link drops a silent peer after
/// `IDLE_TIMEOUT`.
const PING_EVERY: Duration = Duration::from_secs(20);
const IDLE_TIMEOUT: Duration = Duration::from_secs(60);
/// The phone syncs on connect and then this often.
pub(super) const SYNC_EVERY: Duration = Duration::from_secs(10 * 60);
/// At most 4 position updates per second (docs/SYNC.md).
pub(super) const POSITION_INTERVAL: Duration = Duration::from_millis(250);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Role {
    /// The computer: answers syncs, takes remote commands.
    Server,
    /// The phone: starts syncs, sends remote commands.
    Client,
}

/// What the service asks a live session to do.
pub(super) enum Ctl {
    /// Client: start a sync round now. Server: ask the phone to start one.
    Sync,
    /// Client: send a remote command and hand back the answer.
    Remote {
        cmd: RemoteCmd,
        reply: oneshot::Sender<Result<Option<QueuePage>, String>>,
    },
    /// Client: search the computer's library for tracks to copy over Wi-Fi.
    TransferSearch {
        query: String,
        limit: u32,
        reply: oneshot::Sender<Result<Vec<TransferTrackInfo>, String>>,
    },
    /// Client: download a track file from the computer into `dest_dir`.
    TransferPull {
        track_id: i64,
        dest_dir: PathBuf,
        reply: oneshot::Sender<Result<String, String>>,
    },
    /// Client: push a local track file from the phone to the computer.
    TransferPush {
        track_id: i64,
        reply: oneshot::Sender<Result<String, String>>,
    },
}

struct InFlightPull {
    dest_dir: PathBuf,
    part_path: Option<PathBuf>,
    final_path: Option<PathBuf>,
    file: Option<std::fs::File>,
    expected_seq: u32,
    reply: oneshot::Sender<Result<String, String>>,
}

struct InFlightPushRecv {
    dest_dir: PathBuf,
    part_path: PathBuf,
    final_path: PathBuf,
    file: std::fs::File,
    expected_seq: u32,
    bytes_written: u64,
    completed: bool,
}

impl Drop for InFlightPushRecv {
    fn drop(&mut self) {
        if !self.completed {
            let _ = std::fs::remove_file(&self.part_path);
        }
    }
}

const MAX_CONCURRENT_PUSH_TRANSFERS: usize = 4;
const MAX_PUSH_FILE_BYTES: u64 = 512 * 1024 * 1024;

fn is_allowed_transfer_audio_name(name: &str) -> bool {
    let Some(ext) = Path::new(name).extension().and_then(|e| e.to_str()) else {
        return false;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "mp3"
            | "flac"
            | "m4a"
            | "aac"
            | "ogg"
            | "opus"
            | "wav"
            | "wma"
            | "aiff"
            | "aif"
            | "alac"
            | "wv"
            | "ape"
            | "dsf"
            | "dff"
            | "webm"
            | "mka"
            | "mp4"
    )
}

/// How a session ended.
pub(super) struct Ended {
    /// The handshake had completed (the reconnect backoff starts over).
    pub welcomed: bool,
    pub result: Result<(), String>,
}

/// A spawned task that is aborted when this is dropped.
pub(super) struct AbortOnDrop<T>(pub tokio::task::JoinHandle<T>);

impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[derive(Default)]
struct Round {
    sent: usize,
    received: usize,
    changed: usize,
    error: Option<String>,
}

/// Our page in flight: waiting for the peer's `SyncAck`.
struct Outgoing {
    upto: i64,
    more: bool,
    len: usize,
}

struct Conn {
    sh: Arc<Shared>,
    role: Role,
    peer_id: String,
    peer_name: String,
    writer: SessionWriter,
    round: Option<Round>,
    /// A sync was asked for during a round: run another one after it.
    again: bool,
    out: Option<Outgoing>,
    page_size: usize,
    limiter: RateLimiter,
    next_request: u32,
    pending: HashMap<u32, oneshot::Sender<Result<Option<QueuePage>, String>>>,
    pending_transfer_search: HashMap<u32, oneshot::Sender<Result<Vec<TransferTrackInfo>, String>>>,
    pending_transfer_pull: HashMap<u32, InFlightPull>,
    pending_transfer_push: HashMap<u32, oneshot::Sender<Result<String, String>>>,
    incoming_transfer_push: HashMap<u32, InFlightPushRecv>,
    last_position_emit: Option<Instant>,
    /// The computer understands `upNextPage` (app 0.9.6+). For an older one
    /// the phone asks for a plain queue page instead (see `send_remote`).
    peer_up_next: bool,
    /// Requests sent as a plain queue page for an `upNextPage`: request id
    /// -> queue index the up-next list starts at.
    up_next_shift: HashMap<u32, usize>,
}

/// First app version whose computer answers `upNextPage`.
const UP_NEXT_SINCE: &str = "0.9.6";

/// Whether a peer running `app_version` answers `upNextPage`. An unreadable
/// version (a development build) is taken as new.
fn supports_up_next(app_version: &str) -> bool {
    !crate::update::is_newer(UP_NEXT_SINCE, app_version)
}

/// Runs one session until it ends (network error, the peer closes, or the
/// service drops the session's control channel).
///
/// `pairing`: the phone's `sync_peers` row key for this computer. It
/// differs from the computer's own id when several phone profiles are
/// paired with one computer (`store::pairing_key`); the computer passes
/// `None` and keys the phone by the id the phone announced.
pub(super) async fn run(
    sh: Arc<Shared>,
    session: Session,
    role: Role,
    pairing: Option<String>,
) -> Ended {
    let peer_id = pairing.unwrap_or_else(|| session.peer_id().to_owned());
    let (mut reader, writer) = session.into_split();
    reader.set_idle_timeout(Some(IDLE_TIMEOUT));
    let (in_tx, mut inbox) = mpsc::channel::<Result<Msg, String>>(16);
    let _reader = AbortOnDrop(tokio::spawn(async move {
        loop {
            let item = match reader.recv().await {
                Ok(bytes) => Msg::parse(&bytes),
                Err(e) => Err(e.to_string()),
            };
            let stop = item.is_err();
            if in_tx.send(item).await.is_err() || stop {
                break;
            }
        }
    }));

    let id = peer_id.clone();
    let peer_name = match db(&sh, move |c| store::peer(c, &id)).await {
        Ok(Some(p)) => p.name,
        Ok(None) => {
            return Ended {
                welcomed: false,
                result: Err("unknown device".into()),
            };
        }
        Err(e) => {
            return Ended {
                welcomed: false,
                result: Err(e),
            };
        }
    };
    let mut conn = Conn {
        sh: Arc::clone(&sh),
        role,
        peer_id,
        peer_name,
        writer,
        round: None,
        again: false,
        out: None,
        page_size: PAGE_RECORDS,
        limiter: RateLimiter::remote_commands(),
        next_request: 1,
        pending: HashMap::new(),
        pending_transfer_search: HashMap::new(),
        pending_transfer_pull: HashMap::new(),
        pending_transfer_push: HashMap::new(),
        incoming_transfer_push: HashMap::new(),
        last_position_emit: None,
        peer_up_next: true,
        up_next_shift: HashMap::new(),
    };
    if let Err(e) = conn.handshake(&mut inbox).await {
        return Ended {
            welcomed: false,
            result: Err(e),
        };
    }
    let (ctl_tx, ctl_rx) = mpsc::channel(64);
    let _registered = sh.register_session(&conn.peer_id, ctl_tx);
    let result = conn.serve(inbox, ctl_rx).await;
    Ended {
        welcomed: true,
        result,
    }
}

impl Conn {
    async fn send(&mut self, msg: &Msg) -> Result<(), String> {
        self.send_bytes(&msg.to_bytes()).await
    }

    async fn send_bytes(&mut self, bytes: &[u8]) -> Result<(), String> {
        self.writer.send(bytes).await.map_err(|e| e.to_string())
    }

    async fn handshake(
        &mut self,
        inbox: &mut mpsc::Receiver<Result<Msg, String>>,
    ) -> Result<(), String> {
        let local = self.sh.local_device().await?;
        let app_version = env!("CARGO_PKG_VERSION").to_owned();
        if self.role == Role::Client {
            self.send(&Msg::Hello {
                sync_version: SYNC_VERSION,
                app_version: app_version.clone(),
                device_name: local.name.clone(),
            })
            .await?;
        }
        let first = tokio::time::timeout(HELLO_TIMEOUT, inbox.recv())
            .await
            .map_err(|_| "the other device did not answer".to_owned())?
            .ok_or("the connection closed")??;
        let version_error =
            "The other device runs a different sync version: update the app on both devices.";
        if let (Role::Client, Msg::Welcome { app_version, .. }) = (self.role, &first) {
            self.peer_up_next = supports_up_next(app_version);
        }
        match (self.role, first) {
            (Role::Server, Msg::Hello { sync_version, .. })
            | (Role::Client, Msg::Welcome { sync_version, .. }) => {
                if sync_version != SYNC_VERSION {
                    let _ = self
                        .send(&Msg::error(ErrorCode::Version, version_error))
                        .await;
                    return Err(version_error.into());
                }
            }
            (
                _,
                Msg::Error {
                    code: ErrorCode::Version,
                    ..
                },
            ) => return Err(version_error.into()),
            (_, Msg::Error { message, .. }) => return Err(message),
            _ => {
                let _ = self
                    .send(&Msg::error(ErrorCode::Invalid, "expected a greeting"))
                    .await;
                return Err("protocol error: expected a greeting".into());
            }
        }
        if self.role == Role::Server {
            self.send(&Msg::Welcome {
                sync_version: SYNC_VERSION,
                app_version,
                device_name: local.name,
            })
            .await?;
        }
        Ok(())
    }

    async fn serve(
        &mut self,
        mut inbox: mpsc::Receiver<Result<Msg, String>>,
        mut ctl: mpsc::Receiver<Ctl>,
    ) -> Result<(), String> {
        let server = self.role == Role::Server;
        let mut ping = tokio::time::interval_at(Instant::now() + PING_EVERY, PING_EVERY);
        let mut sync_timer = tokio::time::interval_at(Instant::now() + SYNC_EVERY, SYNC_EVERY);
        let mut state_rx = self.sh.feed.subscribe_state();
        let mut position_rx = self.sh.feed.subscribe_position();
        let mut feed_alive = server && self.sh.player.is_some();
        let mut position_pending = false;
        let mut next_position = Instant::now();

        if feed_alive {
            state_rx.mark_unchanged();
            position_rx.mark_unchanged();
            let player = self.sh.player.clone();
            let snap = run_blocking(move || player.map(|p| p.snapshot())).await?;
            if let Some(snap) = snap {
                self.push_state(Arc::new(snap)).await?;
            }
        }
        if self.role == Role::Client {
            self.start_round().await?;
        }

        loop {
            // A sync asked for during the last round runs now.
            if self.again && self.round.is_none() && self.role == Role::Client {
                self.again = false;
                self.start_round().await?;
            }
            tokio::select! {
                item = inbox.recv() => match item {
                    Some(Ok(msg)) => self.handle(msg).await?,
                    Some(Err(e)) => return Err(e),
                    None => return Err("the connection closed".into()),
                },
                c = ctl.recv() => match c {
                    Some(c) => self.handle_ctl(c).await?,
                    // The service dropped this session (peer removed,
                    // phone connections turned off, app closing).
                    None => return Ok(()),
                },
                _ = ping.tick() => self.send(&Msg::Ping {}).await?,
                _ = sync_timer.tick(), if !server => self.start_round().await?,
                r = state_rx.changed(), if feed_alive => match r {
                    Ok(()) => {
                        let snap = state_rx.borrow_and_update().clone();
                        if let Some(snap) = snap {
                            self.push_state(snap).await?;
                        }
                    }
                    Err(_) => feed_alive = false,
                },
                r = position_rx.changed(), if feed_alive && !position_pending => match r {
                    Ok(()) => position_pending = true,
                    Err(_) => feed_alive = false,
                },
                _ = tokio::time::sleep_until(next_position), if position_pending => {
                    let (seconds, duration) = *position_rx.borrow_and_update();
                    position_pending = false;
                    next_position = Instant::now() + POSITION_INTERVAL;
                    if seconds.is_finite() {
                        let duration = duration.filter(|d| d.is_finite());
                        self.send(&Msg::Position { seconds, duration }).await?;
                    }
                }
            }
        }
    }

    async fn handle_ctl(&mut self, c: Ctl) -> Result<(), String> {
        match (c, self.role) {
            (Ctl::Sync, Role::Client) => self.start_round().await,
            (Ctl::Sync, Role::Server) => self.send(&Msg::SyncOffer {}).await,
            (Ctl::Remote { cmd, reply }, Role::Client) => {
                let id = self.next_request;
                self.next_request = self.next_request.wrapping_add(1).max(1);
                self.pending.retain(|_, r| !r.is_closed());
                self.pending.insert(id, reply);
                self.up_next_shift
                    .retain(|k, _| self.pending.contains_key(k));
                let cmd = match cmd {
                    RemoteCmd::UpNextPage { offset, limit } if !self.peer_up_next => {
                        // Older computer: the songs after the current one in
                        // queue order (it cannot tell the shuffle order).
                        let start = self
                            .sh
                            .remote_state_now()
                            .and_then(|s| s.current_index)
                            .map_or(0, |c| c + 1);
                        self.up_next_shift.insert(id, start);
                        RemoteCmd::QueuePage {
                            offset: start.saturating_add(offset),
                            limit,
                        }
                    }
                    other => other,
                };
                self.send(&Msg::Remote { id, cmd }).await
            }
            (Ctl::Remote { reply, .. }, Role::Server) => {
                let _ = reply.send(Err("this device is not a remote".into()));
                Ok(())
            }
            (
                Ctl::TransferSearch {
                    query,
                    limit,
                    reply,
                },
                Role::Client,
            ) => {
                let id = self.next_request;
                self.next_request = self.next_request.wrapping_add(1).max(1);
                self.pending_transfer_search.retain(|_, r| !r.is_closed());
                self.pending_transfer_search.insert(id, reply);
                self.send(&Msg::TransferSearch {
                    id,
                    query,
                    limit: limit.clamp(1, 50),
                })
                .await
            }
            (Ctl::TransferSearch { reply, .. }, Role::Server) => {
                let _ = reply.send(Err(
                    "only a phone can search the computer for transfer".into()
                ));
                Ok(())
            }
            (
                Ctl::TransferPull {
                    track_id,
                    dest_dir,
                    reply,
                },
                Role::Client,
            ) => {
                let id = self.next_request;
                self.next_request = self.next_request.wrapping_add(1).max(1);
                self.pending_transfer_pull
                    .retain(|_, p| !p.reply.is_closed());
                self.pending_transfer_pull.insert(
                    id,
                    InFlightPull {
                        dest_dir,
                        part_path: None,
                        final_path: None,
                        file: None,
                        expected_seq: 0,
                        reply,
                    },
                );
                self.send(&Msg::TransferPull { id, track_id }).await
            }
            (Ctl::TransferPull { reply, .. }, Role::Server) => {
                let _ = reply.send(Err("only a phone can pull files from the computer".into()));
                Ok(())
            }
            (Ctl::TransferPush { track_id, reply }, Role::Client) => {
                let id = self.next_request;
                self.next_request = self.next_request.wrapping_add(1).max(1);
                self.pending_transfer_push.retain(|_, r| !r.is_closed());
                self.pending_transfer_push.insert(id, reply);
                self.send_transfer_push(id, track_id).await
            }
            (Ctl::TransferPush { reply, .. }, Role::Server) => {
                let _ = reply.send(Err("only a phone can push files to the computer".into()));
                Ok(())
            }
        }
    }

    async fn handle(&mut self, msg: Msg) -> Result<(), String> {
        match msg {
            Msg::Hello { .. } | Msg::Welcome { .. } => {
                Err("protocol error: unexpected greeting".into())
            }
            Msg::SyncOffer {} => match self.role {
                Role::Server => {
                    self.round = Some(Round::default());
                    self.out = None;
                    self.sh.set_syncing(&self.peer_id, true);
                    Ok(())
                }
                Role::Client => self.start_round().await,
            },
            Msg::SyncBatch { batch } => self.receive(batch).await,
            Msg::SyncAck { upto_seq } => self.on_ack(upto_seq).await,
            Msg::SyncDone {} => match self.role {
                Role::Server => self.begin_sending().await,
                Role::Client => {
                    self.finish_round().await?;
                    Ok(())
                }
            },
            Msg::Remote { id, cmd } => self.remote(id, cmd).await,
            Msg::RemoteDone { id, error } => {
                if let Some(reply) = self.pending.remove(&id) {
                    let _ = reply.send(match error {
                        None => Ok(None),
                        Some(f) => Err(f.message),
                    });
                }
                Ok(())
            }
            Msg::Queue { id, mut page } => {
                if self.role == Role::Client {
                    if let Some(start) = self.up_next_shift.remove(&id) {
                        page.offset = page.offset.saturating_sub(start);
                        page.total = page.total.saturating_sub(start);
                    }
                    self.sh.emit("remote://queue", &page);
                    if let Some(reply) = self.pending.remove(&id) {
                        let _ = reply.send(Ok(Some(page)));
                    }
                }
                Ok(())
            }
            Msg::TransferSearch { id, query, limit } => {
                self.on_transfer_search(id, query, limit).await
            }
            Msg::TransferSearchResults { id, tracks } => {
                if let Some(reply) = self.pending_transfer_search.remove(&id) {
                    let _ = reply.send(Ok(tracks));
                }
                Ok(())
            }
            Msg::TransferPull { id, track_id } => self.on_transfer_pull(id, track_id).await,
            Msg::TransferChunk {
                id,
                seq,
                file_name,
                artist,
                album,
                data_b64,
                done,
                error,
                ..
            } => {
                self.on_transfer_chunk(id, seq, file_name, artist, album, data_b64, done, error)
                    .await
            }
            Msg::TransferPushChunk {
                id,
                seq,
                file_name,
                artist,
                album,
                data_b64,
                done,
                ..
            } => {
                self.on_transfer_push_chunk(id, seq, file_name, artist, album, data_b64, done)
                    .await
            }
            Msg::TransferPushDone {
                id,
                saved_path,
                error,
            } => {
                if let Some(reply) = self.pending_transfer_push.remove(&id) {
                    let _ = reply.send(match (saved_path, error) {
                        (Some(p), None) => Ok(p),
                        (_, Some(e)) => Err(e),
                        (None, None) => Err("computer did not return saved path".into()),
                    });
                }
                Ok(())
            }
            Msg::State { state } => {
                if self.role == Role::Client {
                    self.sh.emit("remote://state", &state);
                    self.sh.set_remote_state(Some(state));
                }
                Ok(())
            }
            Msg::Position { seconds, duration } => {
                let now = Instant::now();
                let due = self
                    .last_position_emit
                    .is_none_or(|t| now.duration_since(t) >= POSITION_INTERVAL);
                if self.role == Role::Client && due {
                    self.last_position_emit = Some(now);
                    self.sh.emit(
                        "remote://position",
                        &serde_json::json!({ "seconds": seconds, "duration": duration }),
                    );
                }
                Ok(())
            }
            Msg::Ping {} => self.send(&Msg::Pong {}).await,
            Msg::Pong {} => Ok(()),
            Msg::Error {
                code,
                message,
                summary,
            } => self.on_peer_error(code, message, summary).await,
        }
    }

    // --- sync ---------------------------------------------------------

    /// Client: start a round (or queue one behind the running round).
    async fn start_round(&mut self) -> Result<(), String> {
        if self.round.is_some() {
            self.again = true;
            return Ok(());
        }
        self.round = Some(Round::default());
        self.sh.set_syncing(&self.peer_id, true);
        self.send(&Msg::SyncOffer {}).await?;
        self.begin_sending().await
    }

    /// Our direction of the round: capture, then the first page.
    async fn begin_sending(&mut self) -> Result<(), String> {
        if self.round.is_none() {
            // A `SyncDone` without `SyncOffer`: treat it as a round.
            self.round = Some(Round::default());
            self.sh.set_syncing(&self.peer_id, true);
        }
        if self.sh.integrity_failed(&self.peer_id) {
            return self.finish_sending().await;
        }
        self.send_page(true).await
    }

    async fn send_page(&mut self, capture: bool) -> Result<(), String> {
        let peer = self.peer_id.clone();
        let limit = self.page_size;
        let role = self.role;
        let lib = Arc::clone(&self.sh.lib);
        let page = db(&self.sh, move |conn| {
            let mut changed = false;
            if capture {
                let bound = store::bound_profiles(conn)?;
                changed = store::capture(conn, now_ms(), &bound)?.local_changed;
            }
            let page = build_page(conn, &peer, limit, SEND_LIMIT, role)?;
            Ok((page, changed))
        })
        .await;
        let (page, changed) = page?;
        if changed {
            lib.bump();
        }
        self.page_size = page.limit;
        self.out = Some(Outgoing {
            upto: page.upto,
            more: page.more,
            len: page.len,
        });
        self.send_bytes(&page.bytes).await
    }

    async fn on_ack(&mut self, upto: i64) -> Result<(), String> {
        let Some(out) = self.out.take() else {
            return Err("protocol error: unexpected acknowledgement".into());
        };
        if out.upto != upto {
            return Err("protocol error: acknowledgement does not match".into());
        }
        let peer = self.peer_id.clone();
        db(&self.sh, move |c| store::ack_sent(c, &peer, upto)).await?;
        if let Some(r) = self.round.as_mut() {
            r.sent += out.len;
        }
        if out.more {
            self.send_page(false).await
        } else {
            self.finish_sending().await
        }
    }

    async fn finish_sending(&mut self) -> Result<(), String> {
        self.out = None;
        self.send(&Msg::SyncDone {}).await?;
        if self.role == Role::Server {
            self.finish_round().await?;
        }
        Ok(())
    }

    async fn finish_round(&mut self) -> Result<(), String> {
        let round = self.round.take().unwrap_or_default();
        self.out = None;
        self.sh.round_finished(
            &self.peer_id,
            SyncResult {
                peer_id: self.peer_id.clone(),
                peer_name: self.peer_name.clone(),
                finished_at: now_ms(),
                sent: round.sent,
                received: round.received,
                changed: round.changed,
                error: round.error,
            },
        );
        Ok(())
    }

    /// The other side refused our page (or the session).
    async fn on_peer_error(
        &mut self,
        code: ErrorCode,
        message: String,
        _summary: Option<GuardSummary>,
    ) -> Result<(), String> {
        let text = match code {
            ErrorCode::Version => return Err(message),
            ErrorCode::MassDelete => {
                format!(
                    "{} would remove a lot of data; waiting for a decision on that device",
                    self.peer_name
                )
            }
            ErrorCode::Integrity => format!(
                "{}: database check failed; syncing stopped until the app restarts",
                self.peer_name
            ),
            ErrorCode::Invalid | ErrorCode::Failed => {
                format!("{} refused the sync: {message}", self.peer_name)
            }
        };
        log::warn!("sync: {text}");
        if let Some(r) = self.round.as_mut() {
            r.error = Some(text.clone());
        }
        self.sh.set_peer_error(&self.peer_id, Some(text));
        if self.out.is_some() {
            self.finish_sending().await?;
        }
        Ok(())
    }

    /// Applies one page from the peer and answers it.
    async fn receive(&mut self, batch: store::Batch) -> Result<(), String> {
        if self.round.is_none() {
            self.round = Some(Round::default());
            self.sh.set_syncing(&self.peer_id, true);
        }
        let upto = batch.upto_seq;
        let more = batch.more;
        let len = batch.len();
        if self.sh.integrity_failed(&self.peer_id) {
            return self
                .send(&Msg::error(
                    ErrorCode::Integrity,
                    "database check failed on this device",
                ))
                .await;
        }
        let allow = self.sh.allow_once(&self.peer_id);
        let peer_id = self.peer_id.clone();
        let mut opts = ApplyOptions {
            // Read below, from the pairing as it is stored now.
            profile: ProfileId::FIRST,
            peer_id: Some(self.peer_id.clone()),
            peer_name: self.peer_name.clone(),
            allow_mass_delete: allow,
            backup_dir: Some(self.sh.backup_dir.clone()),
            now_ms: now_ms(),
        };
        let result = db(&self.sh, move |c| {
            // The profile the pairing is bound to, read fresh: a re-pairing
            // may have re-bound it since the session started.
            let Some(peer) = store::peer(c, &peer_id)? else {
                return Err(SyncError::Other("unknown peer".into()));
            };
            opts.profile = peer.profile;
            Ok(store::apply(c, &batch, &opts))
        })
        .await?;
        match result {
            Ok(report) => {
                if report.local_changed {
                    self.sh.lib.bump();
                }
                for cover in report.orphan_covers {
                    self.sh.lib.remove_playlist_cover_if_cached(Some(cover));
                }
                if let Some(r) = self.round.as_mut() {
                    r.received += len;
                    let m = &report.merged;
                    r.changed += m.favorites + m.playlists + m.entries + m.listens;
                }
                if !more {
                    self.sh.direction_applied(&self.peer_id);
                }
                self.send(&Msg::SyncAck { upto_seq: upto }).await
            }
            Err(SyncError::MassDelete(plan)) => {
                let summary = GuardSummary::from_plan(&plan);
                self.sh.set_pending_guard(&self.peer_id, summary.clone());
                if let Some(r) = self.round.as_mut() {
                    r.error = Some("stopped: the other device would remove a lot of data".into());
                }
                self.send(&Msg::Error {
                    code: ErrorCode::MassDelete,
                    message: "the changes would remove a lot of data; waiting for the user".into(),
                    summary: Some(summary),
                })
                .await
            }
            Err(SyncError::Integrity(detail)) => {
                // The data was committed; the UI may need to refresh.
                self.sh.lib.bump();
                log::error!("sync: database integrity check failed: {detail}");
                let text = "The database check failed after a sync. Syncing is stopped until the app restarts; a backup is in the sync-backups folder.".to_owned();
                self.sh.set_integrity_failed(&self.peer_id, text.clone());
                if let Some(r) = self.round.as_mut() {
                    r.error = Some(text);
                }
                self.send(&Msg::error(
                    ErrorCode::Integrity,
                    "database check failed on this device",
                ))
                .await
            }
            Err(e @ (SyncError::Invalid(_) | SyncError::Json(_))) => {
                let text = e.to_string();
                if let Some(r) = self.round.as_mut() {
                    r.error = Some(text.clone());
                }
                self.send(&Msg::error(ErrorCode::Invalid, text)).await
            }
            Err(e) => {
                log::warn!("sync: applying a page failed: {e}");
                let text = e.to_string();
                if let Some(r) = self.round.as_mut() {
                    r.error = Some(text.clone());
                }
                self.send(&Msg::error(ErrorCode::Failed, text)).await
            }
        }
    }

    // --- remote control ---------------------------------------------------

    async fn push_state(&mut self, snap: Arc<crate::player::PlayerSnapshot>) -> Result<(), String> {
        let lib = Arc::clone(&self.sh.lib);
        let state = run_blocking(move || remote::derive_state(&lib, &snap)).await?;
        self.send(&Msg::State { state }).await
    }

    async fn remote(&mut self, id: u32, cmd: RemoteCmd) -> Result<(), String> {
        let refuse = |code, message: &str| Msg::RemoteDone {
            id,
            error: Some(RemoteFailure::new(code, message)),
        };
        if self.role != Role::Server {
            return self
                .send(&refuse(RemoteErrorCode::Unsupported, "not a remote target"))
                .await;
        }
        if !self.limiter.try_acquire() {
            return self
                .send(&refuse(RemoteErrorCode::RateLimited, "too many commands"))
                .await;
        }
        let Some(player) = self.sh.player.clone() else {
            return self
                .send(&refuse(RemoteErrorCode::Unsupported, "no player"))
                .await;
        };
        let lib = Arc::clone(&self.sh.lib);
        let result = run_blocking(move || remote::execute(&player, &lib, &cmd)).await?;
        let reply = match result {
            Ok(Some(page)) => Msg::Queue { id, page },
            Ok(None) => Msg::RemoteDone { id, error: None },
            Err(f) => Msg::RemoteDone { id, error: Some(f) },
        };
        self.send(&reply).await
    }

    async fn on_transfer_search(
        &mut self,
        id: u32,
        query: String,
        limit: u32,
    ) -> Result<(), String> {
        if self.role != Role::Server {
            return Ok(());
        }
        let lim = u64::from(limit.clamp(1, 50));
        let q = query.trim().to_owned();
        let lib = Arc::clone(&self.sh.lib);
        let tracks = run_blocking(move || {
            let rows = if q.is_empty() {
                lib.tracks_page(0, lim, crate::library::SortOrder::Title)
            } else {
                lib.search_tracks_page(0, lim, crate::library::SortOrder::Title, &q)
                    .map(|p| p.items)
            }
            .unwrap_or_default();
            let mut out = Vec::with_capacity(rows.len());
            for row in rows {
                let p = Path::new(&row.path);
                let size = std::fs::metadata(p).map(|m| m.len()).unwrap_or(0);
                let file_name = p
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("track.audio")
                    .to_owned();
                out.push(TransferTrackInfo {
                    track_id: row.id,
                    title: row.title,
                    artist: row.artist,
                    album: row.album,
                    file_name,
                    size,
                    duration_ms: row.duration_ms,
                });
            }
            out
        })
        .await
        .unwrap_or_default();
        self.send(&Msg::TransferSearchResults { id, tracks }).await
    }

    async fn on_transfer_pull(&mut self, id: u32, track_id: i64) -> Result<(), String> {
        if self.role != Role::Server {
            return Ok(());
        }
        let lib = Arc::clone(&self.sh.lib);
        let row = run_blocking(move || lib.track_by_id(track_id).ok().flatten())
            .await
            .ok()
            .flatten();
        let Some(row) = row else {
            return self
                .send(&Msg::TransferChunk {
                    id,
                    seq: 0,
                    total_size: 0,
                    file_name: String::new(),
                    artist: String::new(),
                    album: String::new(),
                    data_b64: String::new(),
                    done: true,
                    error: Some("track not found on computer".into()),
                })
                .await;
        };

        let path = PathBuf::from(&row.path);
        let file_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("track.audio")
            .to_owned();
        let total_size = match std::fs::metadata(&path) {
            Ok(m) => m.len(),
            Err(e) => {
                return self
                    .send(&Msg::TransferChunk {
                        id,
                        seq: 0,
                        total_size: 0,
                        file_name,
                        artist: row.artist,
                        album: row.album,
                        data_b64: String::new(),
                        done: true,
                        error: Some(format!("could not read track: {e}")),
                    })
                    .await;
            }
        };

        let mut file = match std::fs::File::open(&path) {
            Ok(f) => f,
            Err(e) => {
                return self
                    .send(&Msg::TransferChunk {
                        id,
                        seq: 0,
                        total_size: 0,
                        file_name,
                        artist: row.artist,
                        album: row.album,
                        data_b64: String::new(),
                        done: true,
                        error: Some(format!("could not open track: {e}")),
                    })
                    .await;
            }
        };

        const CHUNK_BYTES: usize = 256 * 1024;
        let mut buf = vec![0u8; CHUNK_BYTES];
        let mut seq = 0u32;
        let mut sent_bytes = 0u64;
        loop {
            let n = match file.read(&mut buf) {
                Ok(n) => n,
                Err(e) => {
                    return self
                        .send(&Msg::TransferChunk {
                            id,
                            seq,
                            total_size,
                            file_name,
                            artist: row.artist,
                            album: row.album,
                            data_b64: String::new(),
                            done: true,
                            error: Some(format!("read error: {e}")),
                        })
                        .await;
                }
            };
            sent_bytes = sent_bytes.saturating_add(n as u64);
            let done = n == 0 || sent_bytes >= total_size;
            self.send(&Msg::TransferChunk {
                id,
                seq,
                total_size,
                file_name: if seq == 0 {
                    file_name.clone()
                } else {
                    String::new()
                },
                artist: if seq == 0 {
                    row.artist.clone()
                } else {
                    String::new()
                },
                album: if seq == 0 {
                    row.album.clone()
                } else {
                    String::new()
                },
                data_b64: b64_encode(&buf[..n]),
                done,
                error: None,
            })
            .await?;
            if done {
                break;
            }
            seq = seq.saturating_add(1);
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    async fn on_transfer_chunk(
        &mut self,
        id: u32,
        seq: u32,
        file_name: String,
        artist: String,
        album: String,
        data_b64: String,
        done: bool,
        error: Option<String>,
    ) -> Result<(), String> {
        if self.role != Role::Client {
            return Ok(());
        }
        let Some(mut pull) = self.pending_transfer_pull.remove(&id) else {
            return Ok(());
        };
        if let Some(err) = error {
            if let Some(part) = pull.part_path.take() {
                let _ = std::fs::remove_file(part);
            }
            let _ = pull.reply.send(Err(err));
            return Ok(());
        }
        if seq != pull.expected_seq {
            if let Some(part) = pull.part_path.take() {
                let _ = std::fs::remove_file(part);
            }
            let _ = pull.reply.send(Err("out-of-order transfer chunk".into()));
            return Ok(());
        }

        if pull.file.is_none() {
            let safe_artist = sanitize_segment(&artist, "Unknown Artist");
            let safe_album = sanitize_segment(&album, "Transfers");
            let safe_name = sanitize_segment(&file_name, "track.audio");
            let target_dir = pull.dest_dir.join(safe_artist).join(safe_album);
            if let Err(e) = std::fs::create_dir_all(&target_dir) {
                let _ = pull
                    .reply
                    .send(Err(format!("could not create transfer folder: {e}")));
                return Ok(());
            }
            let final_path = target_dir.join(&safe_name);
            let part_path = target_dir.join(format!(".{safe_name}.{id}.part"));
            match std::fs::File::create(&part_path) {
                Ok(f) => {
                    pull.file = Some(f);
                    pull.part_path = Some(part_path);
                    pull.final_path = Some(final_path);
                }
                Err(e) => {
                    let _ = pull
                        .reply
                        .send(Err(format!("could not create transfer file: {e}")));
                    return Ok(());
                }
            }
        }

        let bytes = match b64_decode(&data_b64) {
            Ok(b) => b,
            Err(e) => {
                if let Some(part) = pull.part_path.take() {
                    let _ = std::fs::remove_file(part);
                }
                let _ = pull.reply.send(Err(e));
                return Ok(());
            }
        };
        if let Some(f) = pull.file.as_mut()
            && let Err(e) = f.write_all(&bytes)
        {
            if let Some(part) = pull.part_path.take() {
                let _ = std::fs::remove_file(part);
            }
            let _ = pull.reply.send(Err(format!("write error: {e}")));
            return Ok(());
        }
        pull.expected_seq = pull.expected_seq.saturating_add(1);

        if done {
            if let Some(mut f) = pull.file.take() {
                let _ = f.flush();
            }
            let Some(part) = pull.part_path.take() else {
                let _ = pull.reply.send(Err("missing partial file".into()));
                return Ok(());
            };
            let Some(final_path) = pull.final_path.take() else {
                let _ = std::fs::remove_file(&part);
                let _ = pull.reply.send(Err("missing destination path".into()));
                return Ok(());
            };
            if let Err(e) = std::fs::rename(&part, &final_path) {
                let _ = std::fs::remove_file(&part);
                let _ = pull
                    .reply
                    .send(Err(format!("could not finalize transfer: {e}")));
                return Ok(());
            }
            // Register destination root folder (if needed) and index the new track immediately.
            let lib = Arc::clone(&self.sh.lib);
            let dest_root = pull.dest_dir.clone();
            let final_str = crate::library::scan::display_path(&final_path);
            let final_str_for_scan = final_str.clone();
            let _ = run_blocking(move || {
                let root_str = crate::library::scan::display_path(&dest_root);
                let folder_id = lib
                    .folders()
                    .ok()
                    .and_then(|fs| fs.into_iter().find(|f| f.path == root_str).map(|f| f.id))
                    .or_else(|| lib.add_folder(&root_str).ok());
                if let Some(fid) = folder_id {
                    let _ = lib.rescan_files(&[(final_str_for_scan, fid)]);
                }
                Ok::<_, String>(())
            })
            .await;
            let _ = pull.reply.send(Ok(final_str));
        } else {
            self.pending_transfer_pull.insert(id, pull);
        }
        Ok(())
    }

    async fn send_transfer_push(&mut self, id: u32, track_id: i64) -> Result<(), String> {
        let lib = Arc::clone(&self.sh.lib);
        let row = run_blocking(move || lib.track_by_id(track_id).ok().flatten())
            .await
            .ok()
            .flatten();
        let Some(row) = row else {
            if let Some(reply) = self.pending_transfer_push.remove(&id) {
                let _ = reply.send(Err("track not found on this device".into()));
            }
            return Ok(());
        };
        let path = PathBuf::from(&row.path);
        let file_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("track.audio")
            .to_owned();
        let total_size = match std::fs::metadata(&path) {
            Ok(m) => m.len(),
            Err(e) => {
                if let Some(reply) = self.pending_transfer_push.remove(&id) {
                    let _ = reply.send(Err(format!("could not read track: {e}")));
                }
                return Ok(());
            }
        };
        let mut file = match std::fs::File::open(&path) {
            Ok(f) => f,
            Err(e) => {
                if let Some(reply) = self.pending_transfer_push.remove(&id) {
                    let _ = reply.send(Err(format!("could not open track: {e}")));
                }
                return Ok(());
            }
        };

        const CHUNK_BYTES: usize = 256 * 1024;
        let mut buf = vec![0u8; CHUNK_BYTES];
        let mut seq = 0u32;
        let mut sent_bytes = 0u64;
        loop {
            let n = match file.read(&mut buf) {
                Ok(n) => n,
                Err(e) => {
                    if let Some(reply) = self.pending_transfer_push.remove(&id) {
                        let _ = reply.send(Err(format!("read error: {e}")));
                    }
                    return Ok(());
                }
            };
            sent_bytes = sent_bytes.saturating_add(n as u64);
            let done = n == 0 || sent_bytes >= total_size;
            self.send(&Msg::TransferPushChunk {
                id,
                seq,
                total_size,
                file_name: if seq == 0 {
                    file_name.clone()
                } else {
                    String::new()
                },
                artist: if seq == 0 {
                    row.artist.clone()
                } else {
                    String::new()
                },
                album: if seq == 0 {
                    row.album.clone()
                } else {
                    String::new()
                },
                data_b64: b64_encode(&buf[..n]),
                done,
            })
            .await?;
            if done {
                break;
            }
            seq = seq.saturating_add(1);
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    async fn on_transfer_push_chunk(
        &mut self,
        id: u32,
        seq: u32,
        file_name: String,
        artist: String,
        album: String,
        data_b64: String,
        done: bool,
    ) -> Result<(), String> {
        if self.role != Role::Server {
            return Ok(());
        }
        let mut recv = match self.incoming_transfer_push.remove(&id) {
            Some(r) => r,
            None => {
                if seq != 0 {
                    return self
                        .send(&Msg::TransferPushDone {
                            id,
                            saved_path: None,
                            error: Some("out-of-order push chunk".into()),
                        })
                        .await;
                }
                if self.incoming_transfer_push.len() >= MAX_CONCURRENT_PUSH_TRANSFERS {
                    return self
                        .send(&Msg::TransferPushDone {
                            id,
                            saved_path: None,
                            error: Some("too many concurrent file transfers".into()),
                        })
                        .await;
                }
                let lib = Arc::clone(&self.sh.lib);
                let fallback_root = self
                    .sh
                    .backup_dir
                    .parent()
                    .map(|p| p.join("transfers"))
                    .unwrap_or_else(|| self.sh.backup_dir.join("transfers"));
                let dest_dir = run_blocking(move || {
                    lib.folders()
                        .ok()
                        .and_then(|fs| {
                            fs.into_iter()
                                .map(|f| PathBuf::from(f.path))
                                .find(|p| p.is_dir())
                        })
                        .unwrap_or(fallback_root)
                })
                .await
                .unwrap_or_else(|_| self.sh.backup_dir.join("transfers"));

                let safe_artist = sanitize_segment(&artist, "Unknown Artist");
                let safe_album = sanitize_segment(&album, "Transfers");
                let safe_name = sanitize_segment(&file_name, "track.mp3");
                if !is_allowed_transfer_audio_name(&safe_name) {
                    return self
                        .send(&Msg::TransferPushDone {
                            id,
                            saved_path: None,
                            error: Some("unsupported audio file extension".into()),
                        })
                        .await;
                }
                let target_dir = dest_dir.join(safe_artist).join(safe_album);
                if let Err(e) = std::fs::create_dir_all(&target_dir) {
                    return self
                        .send(&Msg::TransferPushDone {
                            id,
                            saved_path: None,
                            error: Some(format!("could not create folder on computer: {e}")),
                        })
                        .await;
                }
                let mut final_path = target_dir.join(&safe_name);
                if final_path.exists() {
                    let stem = Path::new(&safe_name)
                        .file_stem()
                        .and_then(|s| s.to_str())
                        .unwrap_or("track");
                    let ext = Path::new(&safe_name)
                        .extension()
                        .and_then(|e| e.to_str())
                        .unwrap_or("mp3");
                    let mut counter = 2u32;
                    while final_path.exists() && counter < 10_000 {
                        final_path = target_dir.join(format!("{stem} ({counter}).{ext}"));
                        counter += 1;
                    }
                    if final_path.exists() {
                        return self
                            .send(&Msg::TransferPushDone {
                                id,
                                saved_path: None,
                                error: Some("destination file already exists".into()),
                            })
                            .await;
                    }
                }
                let part_path = target_dir.join(format!(".{safe_name}.{id}.part"));
                let file = match std::fs::File::create(&part_path) {
                    Ok(f) => f,
                    Err(e) => {
                        return self
                            .send(&Msg::TransferPushDone {
                                id,
                                saved_path: None,
                                error: Some(format!("could not create file on computer: {e}")),
                            })
                            .await;
                    }
                };
                InFlightPushRecv {
                    dest_dir,
                    part_path,
                    final_path,
                    file,
                    expected_seq: 0,
                    bytes_written: 0,
                    completed: false,
                }
            }
        };

        if seq != recv.expected_seq {
            let _ = std::fs::remove_file(&recv.part_path);
            return self
                .send(&Msg::TransferPushDone {
                    id,
                    saved_path: None,
                    error: Some("out-of-order push chunk".into()),
                })
                .await;
        }
        let bytes = match b64_decode(&data_b64) {
            Ok(b) => b,
            Err(e) => {
                let _ = std::fs::remove_file(&recv.part_path);
                return self
                    .send(&Msg::TransferPushDone {
                        id,
                        saved_path: None,
                        error: Some(e),
                    })
                    .await;
            }
        };
        let next_bytes = recv.bytes_written.saturating_add(bytes.len() as u64);
        if next_bytes > MAX_PUSH_FILE_BYTES {
            let _ = std::fs::remove_file(&recv.part_path);
            return self
                .send(&Msg::TransferPushDone {
                    id,
                    saved_path: None,
                    error: Some("transferred file exceeds maximum size limit".into()),
                })
                .await;
        }
        if let Err(e) = recv.file.write_all(&bytes) {
            let _ = std::fs::remove_file(&recv.part_path);
            return self
                .send(&Msg::TransferPushDone {
                    id,
                    saved_path: None,
                    error: Some(format!("write error on computer: {e}")),
                })
                .await;
        }
        recv.bytes_written = next_bytes;
        recv.expected_seq = recv.expected_seq.saturating_add(1);

        if done {
            let _ = recv.file.flush();
            if let Err(e) = std::fs::rename(&recv.part_path, &recv.final_path) {
                let _ = std::fs::remove_file(&recv.part_path);
                return self
                    .send(&Msg::TransferPushDone {
                        id,
                        saved_path: None,
                        error: Some(format!("could not finalize file on computer: {e}")),
                    })
                    .await;
            }
            recv.completed = true;
            let lib = Arc::clone(&self.sh.lib);
            let dest_root = recv.dest_dir.clone();
            let final_str = crate::library::scan::display_path(&recv.final_path);
            let final_str_for_scan = final_str.clone();
            let _ = run_blocking(move || {
                let root_str = crate::library::scan::display_path(&dest_root);
                let folder_id = lib
                    .folders()
                    .ok()
                    .and_then(|fs| fs.into_iter().find(|f| f.path == root_str).map(|f| f.id))
                    .or_else(|| lib.add_folder(&root_str).ok());
                if let Some(fid) = folder_id {
                    let _ = lib.rescan_files(&[(final_str_for_scan, fid)]);
                }
                Ok::<_, String>(())
            })
            .await;
            self.send(&Msg::TransferPushDone {
                id,
                saved_path: Some(final_str),
                error: None,
            })
            .await
        } else {
            self.incoming_transfer_push.insert(id, recv);
            Ok(())
        }
    }
}

fn sanitize_segment(raw: &str, fallback: &str) -> String {
    let cleaned: String = raw
        .trim()
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let trimmed = cleaned.trim_matches(['.', ' ']);
    if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        fallback.to_owned()
    } else {
        trimmed.chars().take(120).collect()
    }
}

/// One serialised `SyncBatch` page that fits the size limit.
pub(super) struct Page {
    pub bytes: Vec<u8>,
    pub upto: i64,
    pub more: bool,
    pub len: usize,
    /// The record limit that fitted (the next page starts from it).
    pub limit: usize,
}

/// Our changes after the peer's watermark, as one message of at most
/// `max_bytes`: the record limit halves until it fits.
pub(super) fn build_page(
    conn: &Connection,
    peer_id: &str,
    limit: usize,
    max_bytes: usize,
    role: Role,
) -> store::Result<Page> {
    let peer =
        store::peer(conn, peer_id)?.ok_or_else(|| SyncError::Other("unknown peer".into()))?;
    let after = peer.last_seq_sent;
    let mut limit = limit.max(1);
    loop {
        let mut batch = store::changes_since(conn, peer.profile, after, limit)?;
        if role == Role::Client {
            // The phone is a different device to the computer for each of
            // its profiles (K25).
            batch.from_device = store::link_device_id(conn, peer.profile)?;
        }
        let (upto, more, len) = (batch.upto_seq, batch.more, batch.len());
        let bytes = Msg::SyncBatch { batch }.to_bytes();
        if bytes.len() <= max_bytes || limit == 1 {
            return Ok(Page {
                bytes,
                upto,
                more,
                len,
                limit,
            });
        }
        limit = (limit / 2).max(1);
    }
}

#[cfg(test)]
mod up_next_tests {
    use super::supports_up_next;

    #[test]
    fn older_computers_get_a_plain_queue_page() {
        assert!(!supports_up_next("0.9.5"));
        assert!(!supports_up_next("0.8.0"));
        assert!(supports_up_next("0.9.6"));
        assert!(supports_up_next("1.0.0"));
        // Development builds without a readable version are taken as new.
        assert!(supports_up_next("dev"));
    }
}
