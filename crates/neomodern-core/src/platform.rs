//! Runtime platform detection.
//!
//! Flatpak sets `FLATPAK_ID` and mounts `/.flatpak-info` inside the sandbox.
//! Inside a Flatpak build the app must not download and execute its own
//! helper binaries or install updates; those come from Flathub and the
//! freedesktop runtime instead.

use std::path::Path;

/// Whether this process is running inside a Flatpak sandbox.
pub fn is_flatpak() -> bool {
    is_flatpak_markers(
        std::env::var_os("FLATPAK_ID").is_some_and(|v| !v.is_empty()),
        Path::new("/.flatpak-info").exists(),
    )
}

fn is_flatpak_markers(env_set: bool, info_file: bool) -> bool {
    env_set || info_file
}

#[cfg(test)]
mod tests {
    use super::is_flatpak_markers;

    #[test]
    fn detects_flatpak_from_env_or_info_file() {
        assert!(is_flatpak_markers(true, false));
        assert!(is_flatpak_markers(false, true));
        assert!(is_flatpak_markers(true, true));
        assert!(!is_flatpak_markers(false, false));
    }
}
