use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};

pub(crate) const OWNER: &str = "shop-day-owner";
pub(crate) const MANAGER: &str = "shop-day-manager";
const MARKER: &str = "shop-day.ready";
const VERSION: &str = "sealed-shop-day-v1";

pub(crate) struct Run {
    pub(crate) root: PathBuf,
    token: String,
    fresh: bool,
    _lock: File,
}

impl Run {
    pub(crate) fn from_launch() -> Result<Option<Self>, String> {
        let args = std::env::args_os().skip(1);
        let Some(mode) = launch_mode(cfg!(all(desktop, feature = "dev-shop-day")), args)? else {
            return Ok(None);
        };
        if std::env::var_os("ALM_HOSTED_REST").is_some() {
            return Err(
                "Shop day requires a desktop build and no hosted authority override.".into(),
            );
        }
        let scratch = std::env::temp_dir().canonicalize().map_err(crate::text)?;
        Self::open(&scratch, &mode).map(Some).map_err(crate::text)
    }

    fn open(scratch: &Path, mode: &str) -> io::Result<Self> {
        let fresh = mode == "new";
        let token = if fresh {
            format!(
                "{:016x}{:016x}",
                crate::dev_authority::random_u64(),
                crate::dev_authority::random_u64()
            )
        } else {
            mode.strip_prefix("reopen:")
                .filter(|id| {
                    id.len() == 32
                        && id
                            .bytes()
                            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                })
                .ok_or_else(|| {
                    io::Error::new(
                        io::ErrorKind::InvalidInput,
                        "Use new or reopen:<rehearsal token>",
                    )
                })?
                .to_owned()
        };
        let root = scratch.join(format!("alm-gui-shop-day-{token}"));
        if fresh {
            let directory = fs::DirBuilder::new();
            #[cfg(unix)]
            let directory = {
                use std::os::unix::fs::DirBuilderExt;
                let mut directory = directory;
                directory.mode(0o700);
                directory
            };
            directory.create(&root)?;
        } else if !fs::symlink_metadata(&root)?.is_dir() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Not a rehearsal directory",
            ));
        }
        let lock = root.join("shop-day.lock");
        if !fresh && !fs::symlink_metadata(&lock)?.is_file() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Not a rehearsal lock",
            ));
        }
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(fresh)
            .open(lock)?;
        file.try_lock().map_err(io::Error::other)?;
        if !fresh {
            verify_tree(&root)?;
            if fs::read_to_string(root.join(MARKER))? != format!("{VERSION}:{token}\n") {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "Not this shop-day fixture",
                ));
            }
        }
        Ok(Self {
            root,
            token,
            fresh,
            _lock: file,
        })
    }

    pub(crate) fn ready(&self) -> io::Result<()> {
        if self.fresh {
            use std::io::Write as _;
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(self.root.join(MARKER))?;
            writeln!(file, "{VERSION}:{}", self.token)?;
            file.sync_all()?;
        }
        eprintln!(
            "ALM offline shop day: {} (reopen:{})",
            self.root.display(),
            self.token
        );
        Ok(())
    }
}

fn launch_mode(
    enabled: bool,
    args: impl IntoIterator<Item = std::ffi::OsString>,
) -> Result<Option<String>, String> {
    let mut args = args.into_iter();
    let Some(first) = args.next() else {
        return Ok(None);
    };
    let Some(mode) = first
        .to_str()
        .and_then(|arg| arg.strip_prefix("--dev-shop-day="))
    else {
        return Ok(None);
    };
    if !enabled || args.next().is_some() {
        return Err("Use an opt-in desktop dev-shop-day build with one rehearsal argument.".into());
    }
    Ok(Some(mode.to_owned()))
}

fn verify_tree(root: &Path) -> io::Result<()> {
    for child in fs::read_dir(root)? {
        let child = child?;
        let kind = child.file_type()?;
        if kind.is_dir() {
            verify_tree(&child.path())?;
        } else if !kind.is_file() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Unexpected non-file in rehearsal data",
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use alm_core::Role;
    use alm_sync::SalesAuthority as _;

    #[test]
    fn launch_requires_both_the_development_build_and_the_explicit_argument() {
        let opt_in = || ["--dev-shop-day=new".into()];
        assert_eq!(launch_mode(true, []).unwrap(), None);
        assert!(launch_mode(false, opt_in()).is_err());
        assert_eq!(launch_mode(true, opt_in()).unwrap().as_deref(), Some("new"));
        assert!(launch_mode(true, ["--dev-shop-day=new".into(), "extra".into()]).is_err());
    }

    #[test]
    fn manager_saves_seeded_ordinary_and_loose_crate_draft_with_exact_totals() {
        use crate::bill_entry::{Header, HeaderIntent};
        use std::num::NonZeroU32;

        let scratch = crate::screen_tests::Root::new("shop-day-draft-totals");
        let run = Run::open(&scratch.0, "new").unwrap();
        let path = run.root.clone();
        let mut trial = crate::Trial::open_shop_day(&path, run).unwrap();
        assert_eq!(trial.role(), Role::Manager);
        trial.render("bill").unwrap();
        trial
            .bill_add(alm_sync::shop_day::PRODUCT, NonZeroU32::MIN)
            .unwrap();
        let crate_id = trial.bill_crates()[0].0;
        trial.bill_crate_add(crate_id, NonZeroU32::MIN).unwrap();
        let date = alm_sync::shop_day::day().unwrap().to_string();
        trial
            .bill_header(Header::new(
                alm_sync::shop_day::CUSTOMER,
                &date,
                None,
                HeaderIntent::Save,
            ))
            .unwrap();
        let html = trial.render("bill").unwrap();
        assert_eq!(
            crate::total_invariant_tests::new_bill_amounts(&html),
            (1700, 224, 1924)
        );
        let draft = &trial.current.as_ref().unwrap().0;
        assert_eq!(
            trial.drafts.reopen_draft(draft.id()).unwrap().as_ref(),
            Some(draft)
        );
    }

    #[test]
    fn reopening_requires_a_marked_unlocked_rehearsal_and_keeps_roles_separate() {
        let scratch = crate::screen_tests::Root::new("offline-shop-day");
        assert!(Run::open(&scratch.0, "reopen:../../ordinary").is_err());
        let run = Run::open(&scratch.0, "new").unwrap();
        let reopen = format!("reopen:{}", run.token);
        let path = run.root.clone();
        let trial = crate::Trial::open_shop_day(&path, run).unwrap();
        assert!(Run::open(&scratch.0, &reopen).is_err());
        assert_eq!(trial.today().ok(), alm_sync::shop_day::day());
        let batch = trial.authority.pull(Role::Manager, None).unwrap();
        assert_eq!(batch.as_of_ms, alm_sync::shop_day::clock());
        assert!(batch.snapshot.unwrap().owner.is_none());
        assert_eq!(
            (trial.role(), trial.account.as_str()),
            (Role::Manager, MANAGER)
        );
        drop(trial);

        let mut trial =
            crate::Trial::open_shop_day(&path, Run::open(&scratch.0, &reopen).unwrap()).unwrap();
        trial.set_owner(true).unwrap();
        assert_eq!((trial.role(), trial.account.as_str()), (Role::Owner, OWNER));
        let opening = trial
            .authority
            .pull(Role::Owner, None)
            .unwrap()
            .snapshot
            .unwrap();
        assert!(
            opening.gst_bills.is_empty()
                && opening.sales.is_empty()
                && opening.cash_days.is_empty()
        );
        let book = opening.owner.unwrap().book;
        assert_eq!(book.products[0].piece_qty, 2);
        assert_eq!(book.purchasing.orders[0].lines[0].ordered, 3);
        assert_eq!(book.purchasing.orders[0].lines[0].received, 0);
    }
}
