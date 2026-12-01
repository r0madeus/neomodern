//! Synchronized LAN Listen Together (Jam v2) timing, PLL drift correction,
//! and local track matching helpers.
//!
//! Designed to be transport-agnostic so the exact same clock-offset + PLL
//! drift controller works over LAN Noise sessions today and over a future
//! internet relay tomorrow.

use crate::library::quality::{normalize_primary_artist, normalize_title};
use std::collections::VecDeque;

/// Maximum drift (in ms) left untouched (inaudible on headphones/separate rooms).
pub const DRIFT_DEADBAND_MS: i64 = 45;
/// Above this drift (in ms), snap immediately with a seek instead of ramping speed.
pub const DRIFT_SEEK_THRESHOLD_MS: i64 = 350;
/// Gentle speed correction factor (±3%) with pitch preservation.
pub const PLL_SPEED_FACTOR: f64 = 0.03;
/// Maximum audio chunk size (bytes) sent per `JamAudioChunk` over Noise.
pub const MAX_AUDIO_CHUNK_BYTES: usize = 32 * 1024;

/// Action the guest player should apply to stay locked to the host's timeline.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SyncAction {
    /// Within deadband; ensure playback speed matches the host's speed.
    Hold { speed: f64 },
    /// Gently nudge speed (`±3%`) to converge without an audible seek cut.
    AdjustSpeed { speed: f64 },
    /// Drift too large (or track jump / host seek); snap to `target_ms`.
    Seek { target_ms: u64, speed: f64 },
}

/// Rolling minimum-RTT clock offset estimator (`host_time_ms - guest_time_ms`).
#[derive(Debug, Clone, Default)]
pub struct ClockSync {
    samples: VecDeque<(i64, i64)>, // (rtt_ms, offset_ms)
}

impl ClockSync {
    const WINDOW: usize = 6;

    pub fn record(&mut self, client_sent_ms: i64, host_time_ms: i64, client_recv_ms: i64) {
        let rtt = (client_recv_ms - client_sent_ms).max(0);
        let midpoint = client_sent_ms + rtt / 2;
        let offset = host_time_ms - midpoint;
        if self.samples.len() >= Self::WINDOW {
            self.samples.pop_front();
        }
        self.samples.push_back((rtt, offset));
    }

    /// Best offset estimate (the sample with the lowest RTT in the window).
    pub fn offset_ms(&self) -> i64 {
        self.samples
            .iter()
            .min_by_key(|(rtt, _)| *rtt)
            .map(|(_, off)| *off)
            .unwrap_or(0)
    }

    pub fn best_rtt_ms(&self) -> Option<i64> {
        self.samples.iter().map(|(rtt, _)| *rtt).min()
    }

    pub fn clear(&mut self) {
        self.samples.clear();
    }
}

/// Computes the expected host playback position right now (in ms).
pub fn expected_host_position_ms(
    host_position_ms: u64,
    state_at_host_ms: i64,
    host_playing: bool,
    host_speed: f64,
    clock_offset_ms: i64,
    guest_now_ms: i64,
) -> u64 {
    if !host_playing {
        return host_position_ms;
    }
    let speed = if host_speed.is_finite() {
        host_speed.clamp(0.5, 2.0)
    } else {
        1.0
    };
    let estimated_host_now = guest_now_ms.saturating_add(clock_offset_ms);
    let elapsed_ms = (estimated_host_now - state_at_host_ms).clamp(0, 60_000) as f64;
    let projected = (host_position_ms as f64) + elapsed_ms * speed;
    projected.max(0.0).round() as u64
}

/// Decides whether the guest should hold, gently adjust speed (PLL), or seek.
pub fn compute_sync_action(expected_ms: u64, guest_pos_ms: u64, host_speed: f64) -> SyncAction {
    let base_speed = if host_speed.is_finite() {
        host_speed.clamp(0.5, 2.0)
    } else {
        1.0
    };
    let drift_ms = guest_pos_ms as i64 - expected_ms as i64;
    let abs_drift = drift_ms.abs();
    if abs_drift < DRIFT_DEADBAND_MS {
        SyncAction::Hold { speed: base_speed }
    } else if abs_drift <= DRIFT_SEEK_THRESHOLD_MS {
        // Guest ahead -> slow down slightly; guest behind -> speed up slightly.
        let factor = if drift_ms > 0 {
            1.0 - PLL_SPEED_FACTOR
        } else {
            1.0 + PLL_SPEED_FACTOR
        };
        SyncAction::AdjustSpeed {
            speed: (base_speed * factor).clamp(0.5, 2.0),
        }
    } else {
        SyncAction::Seek {
            target_ms: expected_ms,
            speed: base_speed,
        }
    }
}

/// Normalized track key (`primary_artist|title`) for local library matching.
pub fn track_sync_key(artist: &str, title: &str) -> String {
    format!(
        "{}|{}",
        normalize_primary_artist(artist),
        normalize_title(title)
    )
}

/// Minimal standard base64 encoder (avoids adding an extra crate dependency).
pub fn encode_b64(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
        let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((n >> 12) & 0x3f) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

/// Minimal standard base64 decoder.
pub fn decode_b64(input: &str) -> Result<Vec<u8>, String> {
    let bytes = input.as_bytes();
    if !bytes.len().is_multiple_of(4) {
        return Err("invalid base64 length".to_owned());
    }
    let val = |c: u8| -> Result<u32, String> {
        match c {
            b'A'..=b'Z' => Ok((c - b'A') as u32),
            b'a'..=b'z' => Ok((c - b'a' + 26) as u32),
            b'0'..=b'9' => Ok((c - b'0' + 52) as u32),
            b'+' => Ok(62),
            b'/' => Ok(63),
            _ => Err("invalid base64 character".to_owned()),
        }
    };
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    for chunk in bytes.as_chunks::<4>().0 {
        let a = val(chunk[0])?;
        let b = val(chunk[1])?;
        let pad1 = chunk[2] == b'=';
        let pad2 = chunk[3] == b'=';
        let c = if pad1 { 0 } else { val(chunk[2])? };
        let d = if pad2 { 0 } else { val(chunk[3])? };
        let n = (a << 18) | (b << 12) | (c << 6) | d;
        out.push(((n >> 16) & 0xff) as u8);
        if !pad1 {
            out.push(((n >> 8) & 0xff) as u8);
        }
        if !pad2 {
            out.push((n & 0xff) as u8);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clock_sync_picks_lowest_rtt_sample() {
        let mut cs = ClockSync::default();
        // Noisy high-RTT sample (RTT = 120ms, offset = +500ms)
        cs.record(1000, 1560, 1120);
        // Clean low-RTT sample (RTT = 10ms, true offset = +200ms)
        cs.record(2000, 2205, 2010);
        assert_eq!(cs.best_rtt_ms(), Some(10));
        assert_eq!(cs.offset_ms(), 200);
    }

    #[test]
    fn pll_controller_holds_nudges_and_seeks() {
        assert_eq!(
            compute_sync_action(10_000, 10_020, 1.0),
            SyncAction::Hold { speed: 1.0 }
        );
        // Guest 120ms behind -> speed up slightly (+3%).
        assert_eq!(
            compute_sync_action(10_000, 9_880, 1.0),
            SyncAction::AdjustSpeed { speed: 1.03 }
        );
        // Guest 120ms ahead -> slow down slightly (-3%).
        assert_eq!(
            compute_sync_action(10_000, 10_120, 1.0),
            SyncAction::AdjustSpeed { speed: 0.97 }
        );
        // Drift > 350ms -> seek snap.
        assert_eq!(
            compute_sync_action(10_000, 10_500, 1.0),
            SyncAction::Seek {
                target_ms: 10_000,
                speed: 1.0
            }
        );
    }

    #[test]
    fn base64_round_trips_arbitrary_lengths() {
        for len in [0usize, 1, 2, 3, 4, 15, 32, 1025] {
            let data: Vec<u8> = (0..len).map(|i| (i * 37 % 251) as u8).collect();
            let enc = encode_b64(&data);
            let dec = decode_b64(&enc).unwrap();
            assert_eq!(dec, data);
        }
    }
}
