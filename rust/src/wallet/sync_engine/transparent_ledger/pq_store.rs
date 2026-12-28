//! Where private post-quantum discovery keeps its retrieval stores.
//!
//! Each account has its own store in the `pq` directory inside the wallet's
//! companion directory, `{db}.tpir/pq/{account}-{tag}.sqlite`, where the tag
//! names the origin and the service's schema, so another server, or a build
//! that reads another schema, names another store. A store caches
//! what the service already answered; it never holds balances, so deleting
//! one costs only another retrieval. It does record which shards matched the
//! account's keys, so none outlives its account or the private policy.
//!
//! The directory is inside the companion directory so that a wallet reset and
//! the backup exclusion, which act on that directory, cover it. The library
//! ignores names there that are not companions.

use std::io;
use std::path::{Path, PathBuf};

#[cfg(feature = "bonsai-regtest")]
use sha2::{Digest, Sha256};
#[cfg(feature = "bonsai-regtest")]
use zakura_pir_client::transparent::SCHEMA;

use super::pir::COMPANION_DIR_SUFFIX;

#[cfg(feature = "bonsai-regtest")]
const EXTENSION: &str = ".sqlite";
/// The length of a hyphenated account UUID, which starts every store's name.
const ACCOUNT: usize = 36;

fn dir(db_path: &str) -> PathBuf {
    Path::new(&format!("{db_path}{COMPANION_DIR_SUFFIX}")).join("pq")
}

/// The library refuses a store another schema filled, so the schema is part of
/// the name, as it is of a companion's.
#[cfg(feature = "bonsai-regtest")]
fn tag(origin: &str, schema: &str) -> String {
    let digest = Sha256::digest([origin.as_bytes(), schema.as_bytes()].join(&0));
    hex::encode(&digest[..8])
}

/// The store of `account` for `origin`, in a directory that now exists. The
/// account's other stores are deleted.
#[cfg(feature = "bonsai-regtest")]
pub(super) fn prepare(db_path: &str, account: &str, origin: &str) -> io::Result<PathBuf> {
    let dir = dir(db_path);
    std::fs::create_dir_all(&dir)?;
    let name = format!("{account}-{}{EXTENSION}", tag(origin, SCHEMA));
    remove_where(db_path, |found| {
        found.starts_with(account) && !found.starts_with(&name)
    })?;
    Ok(dir.join(name))
}

/// Deletes every store of `account`.
pub(super) fn remove_account(db_path: &str, account: &str) -> io::Result<()> {
    remove_where(db_path, |found| found.starts_with(account))
}

/// Deletes the stores of accounts `accounts` does not list. The list is read
/// only when there is a store.
pub(super) fn retain(
    db_path: &str,
    accounts: impl FnOnce() -> io::Result<std::collections::BTreeSet<String>>,
) -> io::Result<()> {
    if names(db_path)?.is_empty() {
        return Ok(());
    }
    let accounts = accounts()?;
    remove_where(db_path, |found| {
        found.get(..ACCOUNT).is_none_or(|a| !accounts.contains(a))
    })
}

/// Deletes every store of the wallet.
pub(super) fn clear(db_path: &str) -> io::Result<()> {
    remove_where(db_path, |_| true)
}

fn names(db_path: &str) -> io::Result<Vec<String>> {
    let entries = match std::fs::read_dir(dir(db_path)) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(vec![]),
        Err(error) => return Err(error),
    };
    entries
        .map(|entry| Ok(entry?.file_name().to_string_lossy().into_owned()))
        .collect()
}

/// Tries every matching file, sidecars included, then reports the first
/// failure.
fn remove_where(db_path: &str, matches: impl Fn(&str) -> bool) -> io::Result<()> {
    let mut first = Ok(());
    for name in names(db_path)?.iter().filter(|name| matches(name)) {
        match std::fs::remove_file(dir(db_path).join(name)) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => {
                first = first.and(Err(error));
            }
            _ => {}
        }
    }
    first
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    const A: &str = "5d1f6e4e-3f0b-4f43-9b0e-6cf1d7c2a001";
    const B: &str = "5d1f6e4e-3f0b-4f43-9b0e-6cf1d7c2a002";

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn stores_follow_their_account_and_origin() {
        let temp = tempfile::tempdir().unwrap();
        let db = temp.path().join("wallet.db");
        let db = db.to_str().unwrap();
        let make = |account, origin| {
            let path = prepare(db, account, origin).unwrap();
            std::fs::write(&path, b"x").unwrap();
            std::fs::write(format!("{}-wal", path.display()), b"x").unwrap();
            path
        };
        // Nothing to clean up before a wallet ever ran discovery.
        clear(db).unwrap();
        retain(db, || panic!("no store, so no account is read")).unwrap();

        let first = make(A, "https://one.example");
        let other = make(B, "https://one.example");
        assert_eq!(prepare(db, A, "https://one.example").unwrap(), first);
        assert!(first.exists());
        assert_ne!(
            tag("https://one.example", SCHEMA),
            tag("https://one.example", "next")
        );
        // Another server replaces only this account's store.
        let second = make(A, "https://two.example");
        assert!(!first.exists() && second.exists() && other.exists());

        // The library's own sweep of the companion directory leaves them.
        super::super::pir::companion_dir(db)
            .retain(|| Ok(BTreeSet::new()))
            .unwrap();
        assert!(second.exists() && other.exists());

        retain(db, || Ok(BTreeSet::from([B.to_owned()]))).unwrap();
        assert!(!second.exists() && other.exists());
        remove_account(db, B).unwrap();
        assert_eq!(names(db).unwrap(), Vec::<String>::new());
        make(A, "https://one.example");
        clear(db).unwrap();
        assert_eq!(names(db).unwrap(), Vec::<String>::new());
    }
}
