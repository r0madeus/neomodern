//! Pure-Rust PCM audio quality verification using Symphonia + 4096-pt FFT.
//!
//! Decodes short energetic slices of an audio file (no external binaries or
//! extra crates) to measure:
//! - Spectral cutoff frequency & brickwall shelf detection (catches MP3→FLAC
//!   transcodes / fake lossless files)
//! - Effective bit depth via LSB mask inspection (catches zero-padded
//!   16-bit-in-24-bit fake Hi-Res files)
//! - Dynamic range (DR / crest factor in dB) & digital clipping percentage
//! - A 64-bin normalized power spectrum (`0..=255`) for mini-Spek UI rendering

use serde::{Deserialize, Serialize};
use std::f32::consts::PI;
use std::fs::File;
use std::path::Path;
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, SeekMode, SeekTo};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

const FFT_SIZE: usize = 4096;
const SPECTRUM_BINS: usize = 64;
const MAX_FFT_FRAMES: usize = 128;

/// Verification verdict string constants persisted in SQLite and returned over FFI.
pub const VERDICT_VERIFIED_LOSSLESS: &str = "verified_lossless";
pub const VERDICT_SUSPECT_TRANSCODE: &str = "suspect_transcode";
pub const VERDICT_PADDED_BIT_DEPTH: &str = "padded_bit_depth";
pub const VERDICT_LOSSY: &str = "lossy";
pub const VERDICT_INCONCLUSIVE: &str = "inconclusive";

/// Result of decoding and analyzing a track's PCM audio.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PcmVerification {
    pub verdict: String,
    pub cutoff_hz: u32,
    pub sample_rate_hz: u32,
    pub declared_bit_depth: Option<u8>,
    pub effective_bit_depth: Option<u8>,
    pub padded_bit_depth: bool,
    pub dynamic_range_db: f32,
    pub clipping_pct: f32,
    /// 64 compact bins (`0..=255`, mapping `-96 dB ..= 0 dB`) from 0 Hz to Nyquist.
    pub spectrum_bins: Vec<u8>,
}

/// Encodes `spectrum_bins` into a compact 128-char hex string for SQLite storage.
pub fn encode_spectrum_hex(bins: &[u8]) -> String {
    let mut out = String::with_capacity(bins.len() * 2);
    for &b in bins {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

/// Decodes a hex-encoded spectrum string back into `Vec<u8>`.
pub fn decode_spectrum_hex(hex: &str) -> Vec<u8> {
    let bytes = hex.as_bytes();
    if !bytes.len().is_multiple_of(2) {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.as_chunks::<2>().0 {
        let Ok(s) = std::str::from_utf8(pair) else {
            return Vec::new();
        };
        let Ok(val) = u8::from_str_radix(s, 16) else {
            return Vec::new();
        };
        out.push(val);
    }
    out
}

/// Computes an effective quality score for duplicate ranking after PCM
/// verification. A suspected transcode is demoted below real lossless and
/// high-bitrate lossy copies; a zero-padded 24-bit file is capped at standard
/// 16-bit lossless (90).
pub fn effective_duplicate_score(base_score: u8, verdict: Option<&str>) -> u8 {
    match verdict {
        Some(VERDICT_SUSPECT_TRANSCODE) => base_score.min(55),
        Some(VERDICT_PADDED_BIT_DEPTH) => base_score.min(90),
        _ => base_score,
    }
}

/// Decodes representative slices of `path` with Symphonia and runs spectral,
/// effective bit-depth, dynamic-range, and clipping verification.
pub fn verify_audio_file(
    path: &Path,
    is_lossless_container: bool,
    declared_bit_depth_hint: Option<u8>,
) -> Result<PcmVerification, String> {
    let file = File::open(path).map_err(|e| format!("cannot open audio file: {e}"))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }

    let mut format = symphonia::default::get_probe()
        .probe(
            &hint,
            mss,
            FormatOptions::default(),
            MetadataOptions::default(),
        )
        .map_err(|e| format!("unable to open audio container: {e}"))?;

    let track = format
        .default_track(symphonia::core::formats::TrackType::Audio)
        .ok_or_else(|| "no audio track found in file".to_owned())?;

    let track_id = track.id;
    let total_frames = track.num_frames;
    let audio_params = track
        .codec_params
        .as_ref()
        .and_then(|cp| cp.audio())
        .ok_or_else(|| "missing audio codec parameters".to_owned())?
        .clone();

    let declared_bit_depth = declared_bit_depth_hint.or_else(|| {
        audio_params
            .bits_per_sample
            .or(audio_params.bits_per_coded_sample)
            .and_then(|b| u8::try_from(b).ok())
            .filter(|&b| b > 0)
    });

    let mut decoder = symphonia::default::get_codecs()
        .make_audio_decoder(&audio_params, &AudioDecoderOptions::default())
        .map_err(|e| format!("unsupported audio codec: {e}"))?;

    let mut sample_rate = audio_params.sample_rate.unwrap_or(0);
    let mut mono_samples: Vec<f32> = Vec::new();
    let mut clipped_samples: u64 = 0;
    let mut total_channel_samples: u64 = 0;
    let mut i32_or_mask: u32 = 0;
    let mut block_rms_peaks: Vec<(f32, f32)> = Vec::new();
    let mut block_sq_sum: f64 = 0.0;
    let mut block_peak: f32 = 0.0;
    let mut block_count: u64 = 0;

    let check_lsb = is_lossless_container;
    let mut f32_buf: Vec<f32> = Vec::new();
    let mut i32_buf: Vec<i32> = Vec::new();

    // Sample up to 4 windows at 20%, 40%, 60%, 80% when seeking is possible on
    // tracks >= 12 s; otherwise decode sequentially up to 10 s.
    let seek_secs: Vec<f64> = match (total_frames, sample_rate) {
        (Some(frames), sr) if sr > 0 && frames >= u64::from(sr) * 12 => {
            let dur = frames as f64 / f64::from(sr);
            vec![dur * 0.20, dur * 0.40, dur * 0.60, dur * 0.80]
        }
        _ => vec![0.0],
    };
    let multi_window = seek_secs.len() > 1;

    for &target_sec in &seek_secs {
        if multi_window {
            let seek_res = format.seek(
                SeekMode::Coarse,
                SeekTo::Time {
                    time: symphonia::core::units::Time::from(target_sec as u32),
                    track_id: Some(track_id),
                },
            );
            if seek_res.is_ok() {
                decoder.reset();
            }
        }

        let mut window_frames: u64 = 0;
        let max_window_secs: u64 = if multi_window { 2 } else { 10 };

        loop {
            if sample_rate > 0 && window_frames >= u64::from(sample_rate) * max_window_secs {
                break;
            }
            let packet = match format.next_packet() {
                Ok(Some(pkt)) => pkt,
                Ok(None) => break,
                Err(SymphoniaError::IoError(ref e))
                    if e.kind() == std::io::ErrorKind::UnexpectedEof =>
                {
                    break;
                }
                Err(SymphoniaError::ResetRequired) => {
                    decoder.reset();
                    continue;
                }
                Err(_) => break,
            };

            if packet.track_id != track_id {
                continue;
            }

            let decoded = match decoder.decode(&packet) {
                Ok(buf) => buf,
                Err(SymphoniaError::DecodeError(_)) => continue,
                Err(_) => break,
            };

            let spec = decoded.spec();
            let channels = spec.channels().count();
            let rate = spec.rate();
            if channels == 0 || rate == 0 {
                continue;
            }
            if sample_rate == 0 {
                sample_rate = rate;
            }

            f32_buf.clear();
            decoded.copy_to_vec_interleaved::<f32>(&mut f32_buf);

            if check_lsb {
                i32_buf.clear();
                decoded.copy_to_vec_interleaved::<i32>(&mut i32_buf);
                for &s in &i32_buf {
                    i32_or_mask |= s as u32;
                }
            }

            let block_target_samples = u64::from(sample_rate) * channels as u64;
            for &s in &f32_buf {
                let a = s.abs();
                if a >= 0.999 {
                    clipped_samples += 1;
                }
                if a > block_peak {
                    block_peak = a;
                }
                block_sq_sum += f64::from(s) * f64::from(s);
                block_count += 1;
                total_channel_samples += 1;
                if block_count >= block_target_samples && block_target_samples > 0 {
                    let rms = (block_sq_sum / block_count as f64).sqrt() as f32;
                    if rms > 1e-5 {
                        block_rms_peaks.push((rms, block_peak));
                    }
                    block_sq_sum = 0.0;
                    block_peak = 0.0;
                    block_count = 0;
                }
            }

            // Downmix to mono for FFT analysis (cap memory at ~10 s of mono).
            let max_mono = (sample_rate as usize).saturating_mul(10);
            if mono_samples.len() < max_mono {
                let inv_ch = 1.0 / channels as f32;
                for frame in f32_buf.chunks_exact(channels) {
                    let sum: f32 = frame.iter().copied().sum();
                    mono_samples.push(sum * inv_ch);
                    if mono_samples.len() >= max_mono {
                        break;
                    }
                }
            }

            window_frames += (f32_buf.len() / channels) as u64;
        }
    }

    // Flush any remaining partial DR block (>= 0.25 s).
    if block_count > 0 && sample_rate > 0 {
        let rms = (block_sq_sum / block_count as f64).sqrt() as f32;
        if rms > 1e-5 {
            block_rms_peaks.push((rms, block_peak));
        }
    }

    if sample_rate == 0 || mono_samples.len() < FFT_SIZE {
        return Err("audio stream is too short to analyze".to_owned());
    }

    let clipping_pct = if total_channel_samples > 0 {
        ((clipped_samples as f64 / total_channel_samples as f64) * 100.0) as f32
    } else {
        0.0
    };

    let dynamic_range_db = compute_dynamic_range_db(&block_rms_peaks);

    // Effective bit depth from left-justified i32 mask (Symphonia scales i16/i24
    // into MSB-aligned i32).
    let effective_bit_depth = if check_lsb && i32_or_mask != 0 {
        let tz = i32_or_mask.trailing_zeros();
        let eff = 32u32.saturating_sub(tz).clamp(8, 32) as u8;
        Some(eff)
    } else {
        None
    };

    let padded_bit_depth = match (declared_bit_depth, effective_bit_depth) {
        (Some(decl), Some(eff)) => decl >= 24 && eff <= 16,
        _ => false,
    };

    let (cutoff_hz, sharp_shelf, ref_db, spectrum_bins) =
        analyze_spectrum(&mono_samples, sample_rate);

    let verdict = classify_verdict(
        is_lossless_container,
        sample_rate,
        cutoff_hz,
        sharp_shelf,
        ref_db,
        padded_bit_depth,
    );

    Ok(PcmVerification {
        verdict: verdict.to_owned(),
        cutoff_hz,
        sample_rate_hz: sample_rate,
        declared_bit_depth,
        effective_bit_depth,
        padded_bit_depth,
        dynamic_range_db: (dynamic_range_db * 10.0).round() / 10.0,
        clipping_pct: (clipping_pct * 100.0).round() / 100.0,
        spectrum_bins,
    })
}

fn compute_dynamic_range_db(blocks: &[(f32, f32)]) -> f32 {
    if blocks.is_empty() {
        return 0.0;
    }
    let mut rms_vals: Vec<f32> = blocks.iter().map(|&(r, _)| r).collect();
    rms_vals.sort_by(|a, b| b.total_cmp(a));
    let top_n = (rms_vals.len() / 5).max(1);
    let top_rms_sq: f64 = rms_vals[..top_n]
        .iter()
        .map(|&r| f64::from(r) * f64::from(r))
        .sum::<f64>()
        / top_n as f64;
    let top_rms = top_rms_sq.sqrt() as f32;

    let mut peaks: Vec<f32> = blocks.iter().map(|&(_, p)| p).collect();
    peaks.sort_by(|a, b| b.total_cmp(a));
    let ref_peak = if peaks.len() >= 2 { peaks[1] } else { peaks[0] };

    if top_rms <= 1e-6 || ref_peak <= 1e-6 {
        return 0.0;
    }
    (20.0 * (ref_peak / top_rms).log10()).clamp(0.0, 30.0)
}

fn classify_verdict(
    is_lossless_container: bool,
    sample_rate: u32,
    cutoff_hz: u32,
    sharp_shelf: bool,
    ref_db: f32,
    padded_bit_depth: bool,
) -> &'static str {
    if !is_lossless_container {
        return VERDICT_LOSSY;
    }
    // Nearly silent or pure low-frequency content cannot prove or disprove lossless.
    if ref_db < -68.0 {
        return VERDICT_INCONCLUSIVE;
    }
    if sample_rate >= 44_100 {
        // Brickwall shelf below 19.8 kHz (typical 128/192/256/320k MP3/AAC transcode)
        // or hard ceiling below 17.5 kHz on energetic music.
        if (sharp_shelf && cutoff_hz < 19_800) || (cutoff_hz < 17_500 && ref_db > -48.0) {
            return VERDICT_SUSPECT_TRANSCODE;
        }
        if padded_bit_depth {
            return VERDICT_PADDED_BIT_DEPTH;
        }
        if cutoff_hz >= 19_500 {
            return VERDICT_VERIFIED_LOSSLESS;
        }
        return VERDICT_INCONCLUSIVE;
    }
    if padded_bit_depth {
        VERDICT_PADDED_BIT_DEPTH
    } else {
        VERDICT_VERIFIED_LOSSLESS
    }
}

/// Runs Hann-windowed 4096-pt FFT across energetic frames and returns
/// `(cutoff_hz, sharp_shelf, ref_mid_db, spectrum_64_bins)`.
fn analyze_spectrum(mono: &[f32], sample_rate: u32) -> (u32, bool, f32, Vec<u8>) {
    let half = FFT_SIZE / 2;
    let hop = FFT_SIZE / 2;

    // Precompute Hann window.
    let window: Vec<f32> = (0..FFT_SIZE)
        .map(|i| 0.5 * (1.0 - (2.0 * PI * i as f32 / (FFT_SIZE - 1) as f32).cos()))
        .collect();
    let win_norm = (FFT_SIZE as f32) * 0.5;

    let mut power_acc = vec![0.0_f64; half + 1];
    let mut used_frames: usize = 0;
    let mut re = vec![0.0_f32; FFT_SIZE];
    let mut im = vec![0.0_f32; FFT_SIZE];

    let total_possible = mono.len().saturating_sub(FFT_SIZE) / hop + 1;
    let stride = (total_possible / MAX_FFT_FRAMES).max(1);

    for frame_idx in (0..total_possible).step_by(stride) {
        let start = frame_idx * hop;
        let slice = &mono[start..start + FFT_SIZE];

        // Skip near-silent frames (< -50 dBFS) so pauses don't flatten the average.
        let rms_sq: f32 = slice.iter().map(|&x| x * x).sum::<f32>() / FFT_SIZE as f32;
        if rms_sq < 1e-5 {
            continue;
        }

        for i in 0..FFT_SIZE {
            re[i] = slice[i] * window[i];
            im[i] = 0.0;
        }
        fft_in_place(&mut re, &mut im);

        let inv_scale = 1.0_f64 / f64::from(win_norm * win_norm);
        for k in 0..=half {
            let p = (f64::from(re[k]) * f64::from(re[k]) + f64::from(im[k]) * f64::from(im[k]))
                * inv_scale;
            power_acc[k] += p;
        }
        used_frames += 1;
        if used_frames >= MAX_FFT_FRAMES {
            break;
        }
    }

    // Fallback if entire clip was very quiet: analyze the first frame.
    if used_frames == 0 && mono.len() >= FFT_SIZE {
        for i in 0..FFT_SIZE {
            re[i] = mono[i] * window[i];
            im[i] = 0.0;
        }
        fft_in_place(&mut re, &mut im);
        let inv_scale = 1.0_f64 / f64::from(win_norm * win_norm);
        for k in 0..=half {
            power_acc[k] = (f64::from(re[k]) * f64::from(re[k])
                + f64::from(im[k]) * f64::from(im[k]))
                * inv_scale;
        }
        used_frames = 1;
    }

    let avg_power: Vec<f64> = power_acc
        .iter()
        .map(|&p| (p / used_frames.max(1) as f64).max(1e-12))
        .collect();
    let db: Vec<f32> = avg_power
        .iter()
        .map(|&p| (10.0 * p.log10()) as f32)
        .collect();

    let hz_per_bin = sample_rate as f32 / FFT_SIZE as f32;
    let nyquist = sample_rate / 2;

    // Integrate true linear power across `[lo_hz, hi_hz]` before converting to dB.
    let band_avg_db = |lo_hz: f32, hi_hz: f32| -> f32 {
        let lo = ((lo_hz / hz_per_bin).floor() as usize).clamp(1, half);
        let hi = ((hi_hz / hz_per_bin).ceil() as usize).clamp(lo, half);
        let sum: f64 = avg_power[lo..=hi].iter().copied().sum();
        let mean = (sum / (hi - lo + 1) as f64).max(1e-12);
        (10.0 * mean.log10()) as f32
    };

    // Reference mid-high energy (4 kHz .. 10 kHz).
    let ref_hi = 10_000.0_f32.min(nyquist as f32 * 0.75);
    let ref_lo = 4_000.0_f32.min(ref_hi * 0.5);
    let ref_db = band_avg_db(ref_lo, ref_hi);

    // Find spectral ceiling by scanning downward in 250 Hz bands from Nyquist.
    let floor_db = (ref_db - 44.0).max(-86.0);
    let mut cutoff_hz = nyquist;
    let mut found_energy = false;
    let mut f = nyquist as f32;
    while f >= 2_000.0 {
        let avg = band_avg_db((f - 250.0).max(0.0), f);
        if avg > floor_db {
            cutoff_hz = f.round() as u32;
            found_energy = true;
            break;
        }
        f -= 250.0;
    }
    if !found_energy {
        cutoff_hz = 0;
    }

    // Brickwall shelf check: compare 1.2 kHz below cutoff vs 1.5 kHz above cutoff.
    let sharp_shelf = if cutoff_hz >= 12_000 && cutoff_hz + 1_500 <= nyquist {
        let below = band_avg_db((cutoff_hz - 1_200) as f32, cutoff_hz as f32);
        let above = band_avg_db(
            (cutoff_hz + 400) as f32,
            (cutoff_hz + 1_800).min(nyquist) as f32,
        );
        (below - above) >= 18.0
    } else {
        false
    };

    // Build 64-bin compact spectrum (0..=255 mapping -96 dB ..= 0 dB).
    let mut bins = Vec::with_capacity(SPECTRUM_BINS);
    for b in 0..SPECTRUM_BINS {
        let lo = (b * half) / SPECTRUM_BINS;
        let hi = (((b + 1) * half) / SPECTRUM_BINS).max(lo + 1).min(half + 1);
        let peak_db = db[lo..hi].iter().copied().fold(-96.0_f32, f32::max);
        let norm = ((peak_db + 96.0) / 96.0).clamp(0.0, 1.0);
        bins.push((norm * 255.0).round() as u8);
    }

    (cutoff_hz, sharp_shelf, ref_db, bins)
}

/// In-place iterative radix-2 Cooley-Tukey FFT (`re.len() == im.len()`, power of 2).
fn fft_in_place(re: &mut [f32], im: &mut [f32]) {
    let n = re.len();
    debug_assert!(n.is_power_of_two() && im.len() == n);

    // Bit-reversal permutation.
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }

    let mut len = 2usize;
    while len <= n {
        let ang = -2.0 * PI / (len as f32);
        let wlen_re = ang.cos();
        let wlen_im = ang.sin();
        let half = len / 2;
        let mut i = 0;
        while i < n {
            let mut w_re = 1.0_f32;
            let mut w_im = 0.0_f32;
            for k in 0..half {
                let u_re = re[i + k];
                let u_im = im[i + k];
                let v_re = re[i + k + half] * w_re - im[i + k + half] * w_im;
                let v_im = re[i + k + half] * w_im + im[i + k + half] * w_re;
                re[i + k] = u_re + v_re;
                im[i + k] = u_im + v_im;
                re[i + k + half] = u_re - v_re;
                im[i + k + half] = u_im - v_im;
                let next_re = w_re * wlen_re - w_im * wlen_im;
                let next_im = w_re * wlen_im + w_im * wlen_re;
                w_re = next_re;
                w_im = next_im;
            }
            i += len;
        }
        len <<= 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    fn write_wav_16(path: &Path, sr: u32, samples: &[i16]) {
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: sr,
            bits_per_sample: 16,
            sample_format: hound::SampleFormat::Int,
        };
        let mut w = hound::WavWriter::create(path, spec).unwrap();
        for &s in samples {
            w.write_sample(s).unwrap();
        }
        w.finalize().unwrap();
    }

    fn write_wav_24(path: &Path, sr: u32, samples: &[i32]) {
        let spec = hound::WavSpec {
            channels: 1,
            sample_rate: sr,
            bits_per_sample: 24,
            sample_format: hound::SampleFormat::Int,
        };
        let mut w = hound::WavWriter::create(path, spec).unwrap();
        for &s in samples {
            w.write_sample(s).unwrap();
        }
        w.finalize().unwrap();
    }

    fn sum_tones(sr: u32, secs: f32, freqs: &[f32], amp: f32) -> Vec<f32> {
        let n = (sr as f32 * secs) as usize;
        let inv = amp / freqs.len().max(1) as f32;
        (0..n)
            .map(|i| {
                let t = i as f32 / sr as f32;
                freqs.iter().map(|&f| (2.0 * PI * f * t).sin()).sum::<f32>() * inv
            })
            .collect()
    }

    #[test]
    fn verifies_full_bandwidth_lossless_wav() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("true_cd.wav");
        // Rich harmonic content from 4 kHz all the way up to 21 kHz.
        let freqs = [
            4_500.0, 6_000.0, 8_000.0, 11_000.0, 14_000.0, 17_000.0, 19_500.0, 21_000.0,
        ];
        let pcm: Vec<i16> = sum_tones(44_100, 1.0, &freqs, 0.7)
            .into_iter()
            .map(|x| (x * 32_767.0) as i16)
            .collect();
        write_wav_16(&path, 44_100, &pcm);

        let res = verify_audio_file(&path, true, Some(16)).unwrap();
        assert_eq!(res.verdict, VERDICT_VERIFIED_LOSSLESS);
        assert!(res.cutoff_hz >= 20_500, "cutoff was {}", res.cutoff_hz);
        assert_eq!(res.spectrum_bins.len(), SPECTRUM_BINS);
        assert!(!res.padded_bit_depth);
    }

    #[test]
    fn catches_brickwall_transcode_cutoff_at_16khz() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("fake_mp3_transcode.wav");
        // Strong energy up to 15.5 kHz, completely dead above 16 kHz (128k MP3 signature).
        let freqs = [
            4_500.0, 6_500.0, 8_500.0, 10_500.0, 12_500.0, 14_500.0, 15_500.0,
        ];
        let pcm: Vec<i16> = sum_tones(44_100, 1.0, &freqs, 0.7)
            .into_iter()
            .map(|x| (x * 32_767.0) as i16)
            .collect();
        write_wav_16(&path, 44_100, &pcm);

        let res = verify_audio_file(&path, true, Some(16)).unwrap();
        assert_eq!(res.verdict, VERDICT_SUSPECT_TRANSCODE);
        assert!(
            res.cutoff_hz <= 16_500,
            "expected ~16 kHz cutoff, got {}",
            res.cutoff_hz
        );
        assert_eq!(effective_duplicate_score(90, Some(&res.verdict)), 55);
    }

    #[test]
    fn detects_zero_padded_24bit_as_padded_16bit() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("padded_24bit.wav");
        let freqs = [4_500.0, 8_000.0, 12_000.0, 16_000.0, 19_000.0, 21_000.0];
        // 16-bit samples shifted left by 8 bits into 24-bit container (bottom 8 bits = 0).
        let pcm: Vec<i32> = sum_tones(44_100, 1.0, &freqs, 0.7)
            .into_iter()
            .map(|x| ((x * 32_767.0) as i16 as i32) << 8)
            .collect();
        write_wav_24(&path, 44_100, &pcm);

        let res = verify_audio_file(&path, true, Some(24)).unwrap();
        assert!(
            res.padded_bit_depth,
            "expected padded_bit_depth=true, got eff={:?}",
            res.effective_bit_depth
        );
        assert_eq!(res.verdict, VERDICT_PADDED_BIT_DEPTH);
        assert_eq!(effective_duplicate_score(98, Some(&res.verdict)), 90);
    }

    #[test]
    fn accepts_true_24bit_with_lsb_activity() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("true_24bit.wav");
        let freqs = [4_500.0, 8_000.0, 12_000.0, 16_000.0, 19_000.0, 21_000.0];
        // Full 24-bit precision (non-zero lower 8 bits).
        let pcm: Vec<i32> = sum_tones(44_100, 1.0, &freqs, 0.7)
            .into_iter()
            .enumerate()
            .map(|(i, x)| ((x * 8_388_607.0) as i32) | ((i as i32) & 0xFF))
            .collect();
        write_wav_24(&path, 44_100, &pcm);

        let res = verify_audio_file(&path, true, Some(24)).unwrap();
        assert!(!res.padded_bit_depth);
        assert_eq!(res.verdict, VERDICT_VERIFIED_LOSSLESS);
        assert!(res.effective_bit_depth.unwrap_or(0) >= 20);
    }

    #[test]
    fn spectrum_hex_roundtrips() {
        let bins: Vec<u8> = (0..64).map(|i| (i * 4) as u8).collect();
        let hex = encode_spectrum_hex(&bins);
        assert_eq!(hex.len(), 128);
        assert_eq!(decode_spectrum_hex(&hex), bins);
    }
}
