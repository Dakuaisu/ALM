//! Local presentation preferences stored as one file per key under a directory.
use std::fs;
use std::path::{Path, PathBuf};

use alm_core::Money;
use alm_core::confirmation::BalanceMode;
use alm_core::preferences::{Preference, PreferenceState, Theme};

/// A session's local preferences; storage failure never changes authorization.
pub struct Preferences {
    directory: PathBuf,
    state: PreferenceState,
}

impl Preferences {
    /// Missing, unreadable, or unrecognized keys retain their defaults.
    pub fn load(directory: &Path) -> Self {
        Self {
            directory: directory.into(),
            state: PreferenceState::load(|key| fs::read(directory.join(key)).ok()),
        }
    }

    pub const fn theme(&self) -> Theme {
        self.state.theme()
    }
    pub const fn balance_mode(&self) -> BalanceMode {
        self.state.balance_mode()
    }

    /// Returns only a presentation projection, not an access-control decision.
    pub const fn present_money(&self, amount: Money) -> Option<Money> {
        self.state.present_money(amount)
    }

    /// Applies immediately in this session even if saving the key fails.
    pub fn set(&mut self, preference: Preference) {
        let directory = &self.directory;
        self.state.set(preference, |key, value| {
            let _ = crate::atomic_file::save(&directory.join(key), value, false);
        });
    }
}
