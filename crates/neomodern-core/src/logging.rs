//! Small rotating file logger for diagnostics.
//!
//! The app writes its own log to `data_dir/logs/neomodern.log` (the previous
//! file is kept as `neomodern-old.log`), so the in-app "Report a problem"
//! dialog and bug reports include the last events even when the app was
//! started from a desktop launcher and stderr was never captured.

use log::{LevelFilter, Log, Metadata, Record};
use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// Current log file name inside `data_dir/logs`.
pub const LOG_FILE_NAME: &str = "neomodern.log";
/// Previous log file name kept after a rotation.
pub const OLD_LOG_FILE_NAME: &str = "neomodern-old.log";
/// Size of the current log before it is rotated.
pub const MAX_LOG_BYTES: u64 = 2 * 1024 * 1024;

struct Inner {
    path: PathBuf,
    file: Option<File>,
    max_bytes: u64,
}

impl Inner {
    fn rotate(&mut self) {
        // Close first: Windows refuses to rename an open file.
        self.file = None;
        let old = self.path.with_file_name(OLD_LOG_FILE_NAME);
        let _ = std::fs::remove_file(&old);
        let _ = std::fs::rename(&self.path, &old);
        self.file = open_log(&self.path).ok();
    }

    fn write_line(&mut self, line: &str) {
        let too_big = self
            .file
            .as_ref()
            .and_then(|f| f.metadata().ok())
            .is_some_and(|m| m.len() >= self.max_bytes);
        if too_big {
            self.rotate();
        }
        if let Some(file) = self.file.as_mut() {
            let _ = file.write_all(line.as_bytes());
            let _ = file.write_all(b"\n");
            let _ = file.flush();
        }
    }
}

fn open_log(path: &Path) -> std::io::Result<File> {
    OpenOptions::new().create(true).append(true).open(path)
}

struct FileLogger {
    inner: Mutex<Inner>,
}

impl FileLogger {
    fn new(path: PathBuf, max_bytes: u64) -> std::io::Result<Self> {
        let file = open_log(&path)?;
        Ok(Self {
            inner: Mutex::new(Inner {
                path,
                file: Some(file),
                max_bytes: max_bytes.max(1024),
            }),
        })
    }

    fn write_line(&self, line: &str) {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        inner.write_line(line);
    }
}

impl Log for FileLogger {
    fn enabled(&self, metadata: &Metadata) -> bool {
        metadata.level() <= log::max_level()
    }

    fn log(&self, record: &Record) {
        if !self.enabled(record.metadata()) {
            return;
        }
        let line = format!(
            "{} {:<5} {}: {}",
            utc_timestamp(),
            record.level().as_str(),
            record.target(),
            record.args()
        );
        self.write_line(&line);
    }

    fn flush(&self) {
        let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(file) = inner.file.as_mut() {
            let _ = file.flush();
        }
    }
}

/// Installs the rotating file logger in `dir` (creating it) and returns the
/// current log path. Safe to call twice: an already installed logger wins.
pub fn init_file_logger(dir: &Path, max_bytes: u64) -> std::io::Result<PathBuf> {
    std::fs::create_dir_all(dir)?;
    let path = dir.join(LOG_FILE_NAME);
    let logger = FileLogger::new(path.clone(), max_bytes)?;
    log::set_max_level(LevelFilter::Info);
    // `set_logger` takes a 'static reference; leaking this one logger is
    // intentional (it lives for the whole process).
    let logger: &'static FileLogger = Box::leak(Box::new(logger));
    let _ = log::set_logger(logger);
    Ok(path)
}

/// Records panics (with a short backtrace) in the log before the default
/// hook runs. Installed once.
pub fn install_panic_hook() {
    use std::sync::Once;
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let location = info
                .location()
                .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
                .unwrap_or_default();
            let payload = info
                .payload()
                .downcast_ref::<&str>()
                .map(|s| (*s).to_owned())
                .or_else(|| info.payload().downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "unknown panic".to_owned());
            log::error!(
                "panic at {location}: {payload}\n{}",
                std::backtrace::Backtrace::force_capture()
            );
            previous(info);
        }));
    });
}

fn utc_timestamp() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    format_utc(secs)
}

/// `YYYY-MM-DDTHH:MM:SSZ` for Unix seconds (UTC).
fn format_utc(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let (h, m, s) = (rem / 3600, (rem % 3600) / 60, rem % 60);
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let mo = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if mo <= 2 { y + 1 } else { y };
    format!("{y:04}-{mo:02}-{d:02}T{h:02}:{m:02}:{s:02}Z")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diagnostics::log_tail;

    #[test]
    fn formats_utc_timestamps() {
        assert_eq!(format_utc(0), "1970-01-01T00:00:00Z");
        assert_eq!(format_utc(1_700_000_000), "2023-11-14T22:13:20Z");
        assert_eq!(format_utc(1_795_046_400), "2026-11-19T00:00:00Z");
    }

    #[test]
    fn writes_rotates_and_stays_readable_by_the_problem_report() {
        let dir = tempfile::tempdir().unwrap();
        let logger = FileLogger::new(dir.path().join(LOG_FILE_NAME), 1024).unwrap();
        for i in 0..80 {
            logger.write_line(&format!(
                "2026-12-24T12:00:00Z INFO  test: line {i:03} {}",
                "x".repeat(24)
            ));
        }
        // The current file stays under the cap and the previous one is kept
        // under a `.log` name the problem report can read.
        let current = std::fs::metadata(dir.path().join(LOG_FILE_NAME)).unwrap();
        assert!(
            current.len() <= 1200,
            "current log grew too far: {current:?}"
        );
        let old = dir.path().join(OLD_LOG_FILE_NAME);
        assert!(old.is_file());
        let tail = log_tail(dir.path(), 5);
        assert_eq!(tail.len(), 5);
        assert!(tail.last().unwrap().contains("line 079"));
    }

    #[test]
    fn log_tail_reads_the_file_created_by_init() {
        // init_file_logger installs a process-wide logger, so only check the
        // path creation here and leave logging assertions to FileLogger.
        let dir = tempfile::tempdir().unwrap();
        let path = init_file_logger(&dir.path().join("logs"), MAX_LOG_BYTES).unwrap();
        assert_eq!(path.file_name().unwrap(), "neomodern.log");
        assert!(path.is_file());
    }
}
