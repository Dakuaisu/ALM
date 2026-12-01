//! Synthetic, Owner-scoped read model persisted as one archive file; it cannot post sales.
use std::fs;
use std::io;
use std::ops::Deref;
use std::path::{Path, PathBuf};

use alm_core::Role;
use alm_core::confirmation::{GstBill, GstBillLedger};
use alm_core::synthetic_read_model::{
    AccountScope, BusinessProfile, Error, HistoricalGst, ReadModel, Records, ScopedArchiveInput,
};

#[cfg(test)]
mod purchase_order_tests;

/// A [`ReadModel`] backed by one JSON archive file; every save replaces the file atomically.
pub struct Store {
    path: PathBuf,
    model: ReadModel,
}

impl Deref for Store {
    type Target = ReadModel;

    fn deref(&self) -> &ReadModel {
        &self.model
    }
}

impl Store {
    fn at(path: &Path, model: Result<ReadModel, Error>) -> Result<Self, Error> {
        model.map(|model| Self {
            path: path.into(),
            model,
        })
    }

    pub fn create(path: &Path, role: Role, records: Records) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create(role, records, |bytes| create_new(path, bytes)),
        )
    }

    pub fn create_scoped(
        path: &Path,
        role: Role,
        records: Records,
        scope: AccountScope,
    ) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create_scoped(role, records, scope, |bytes| create_new(path, bytes)),
        )
    }

    pub fn create_scoped_with_gst(
        path: &Path,
        role: Role,
        records: Records,
        scope: AccountScope,
        gst: Vec<HistoricalGst>,
    ) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create_scoped_with_gst(role, records, scope, gst, |bytes| {
                create_new(path, bytes)
            }),
        )
    }

    pub fn create_scoped_with_gst_and_purchase_orders(
        path: &Path,
        role: Role,
        input: ScopedArchiveInput,
    ) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create_scoped_with_gst_and_purchase_orders(role, input, |bytes| {
                create_new(path, bytes)
            }),
        )
    }

    pub fn create_with_standalone_gst(
        path: &Path,
        role: Role,
        records: Records,
        bills: Vec<GstBill>,
    ) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create_with_standalone_gst(role, records, bills, |bytes| {
                create_new(path, bytes)
            }),
        )
    }

    pub fn create_with_standalone_gst_ledger(
        path: &Path,
        role: Role,
        records: Records,
        ledger: GstBillLedger,
    ) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::create_with_standalone_gst_ledger(role, records, ledger, |bytes| {
                create_new(path, bytes)
            }),
        )
    }

    pub fn open(path: &Path, role: Role) -> Result<Self, Error> {
        Self::at(path, ReadModel::open(role, || fs::read(path)))
    }

    pub fn restore(path: &Path, role: Role, bytes: &[u8]) -> Result<Self, Error> {
        Self::at(
            path,
            ReadModel::restore(role, bytes, |bytes| create_new(path, bytes)),
        )
    }

    /// Removes archive records from the current file, retaining its settings.
    ///
    /// # Errors
    /// Returns an error if access is denied, the archive is invalid, or storage fails.
    pub fn scrub_to_settings(&mut self, role: Role) -> Result<(), Error> {
        let current = ReadModel::open(role, || fs::read(&self.path))?;
        let bytes = current.settings_archive(role)?;
        let settings = ReadModel::open(role, || Ok(bytes.clone()))?;
        if current.backup(role)? != bytes {
            replace(&self.path, &bytes)?;
        }
        self.model = settings;
        Ok(())
    }

    pub fn apply_restored_settings(&mut self, role: Role, restored: &Self) -> Result<(), Error> {
        let bytes = restored.settings_archive(role)?;
        replace(&self.path, &bytes)?;
        self.model = ReadModel::open(role, || Ok(bytes))?;
        Ok(())
    }

    pub fn set_reorder_default(&mut self, role: Role, value: u32) -> Result<(), Error> {
        let path = &self.path;
        self.model
            .set_reorder_default(role, value, |bytes| replace(path, bytes))
    }

    pub fn save_business_profile(
        &mut self,
        role: Role,
        profile: &BusinessProfile,
        modified_at: u64,
        device: &str,
    ) -> Result<(), Error> {
        let path = &self.path;
        self.model
            .save_business_profile(role, profile, modified_at, device, |bytes| {
                replace(path, bytes)
            })
    }
}

fn create_new(path: &Path, bytes: &[u8]) -> io::Result<()> {
    crate::atomic_file::save(path, bytes, true)
}

fn replace(path: &Path, bytes: &[u8]) -> io::Result<()> {
    crate::atomic_file::save(path, bytes, false)
}
