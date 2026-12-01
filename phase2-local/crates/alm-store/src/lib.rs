//! SQLite draft storage and file-backed archives for the local synthetic slice.
#![forbid(unsafe_code)]

mod atomic_file;
mod error;
#[cfg(test)]
mod manager_account_tests;
mod manager_drafts;
pub mod preferences;
mod sqlite;
pub mod synthetic_read_model;

pub use error::DraftStorageError;
pub use manager_drafts::{ManagerDraftStore, SqliteSales};
#[doc(hidden)]
pub use sqlite::SqliteDraftStore;
pub use sqlite::{
    GstBillDatabase, Outbox, OutboxEntry, OutboxError, OutboxStatus, ProjectionError,
    ProjectionStore, StoredProjection,
};
