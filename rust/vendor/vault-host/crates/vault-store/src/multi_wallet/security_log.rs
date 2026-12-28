//! Bounded local activity metadata sealed without reopening custody or exporting a key.
//!
//! The row policy lives here so every platform keeps the same log: newest row first,
//! a repeat of the newest row's kind on the same day raises its count, a full log
//! evicts the oldest row whose kind still has a newer row, and rows older than the
//! retention window expire unless the device clock moved backwards.
use super::*;
use sha2_secret::{Digest, Sha256};

const DOMAIN: &[u8] = b"vizor-vault-activity-v1";
const VERSION: u8 = 1;
const PLAINTEXT_BYTES: usize = 182;
pub const SEALED_BYTES: usize = 1 + 12 + PLAINTEXT_BYTES + 16;
/// Rows kept in one log.
pub const ACTIVITY_ROWS: usize = 20;
/// What a row records. Native picks the kind; its number is part of the sealed format.
#[derive(Clone, Copy)]
#[repr(u8)]
pub enum ActivityKind {
    Created = 1,
    Restored,
    Signed,
    Network,
    Ignored,
    Settings,
    PhraseViewed,
    FailedUnlock,
}
/// Event kinds 1..=ACTIVITY_KINDS.
pub const ACTIVITY_KINDS: u8 = ActivityKind::FailedUnlock as u8;
/// Local calendar day 9999-12-31 counted from 1970-01-01.
pub const ACTIVITY_MAX_DAY: u32 = 2_932_896;
/// A row stays visible for this many days after the day it was written.
pub const ACTIVITY_RETENTION_DAYS: u32 = 90;
const ROW_BYTES: usize = 6;
const HEADER_BYTES: usize = 2;
const _: () = assert!(HEADER_BYTES + ACTIVITY_ROWS * ROW_BYTES <= PLAINTEXT_BYTES);

pub(super) fn root_context(
    root: &RootRecord,
) -> Result<Box<Zeroizing<[u8; 32]>>, MultiWalletError> {
    let mut hash = Sha256::new();
    hash.update(b"vizor-vault-activity-root-v1");
    hash.update(root.key()?);
    hash.update(root.store);
    let mut context = zero_box();
    hash.finalize_into((&mut **context).into());
    Ok(context)
}

pub(super) fn derive_key(
    plain: &WalletPlaintext,
    selection: WalletSelection,
    context: &[u8; 32],
) -> Box<Zeroizing<[u8; 32]>> {
    // Both factors are already open during the ordinary authenticated slot read.
    // Separate fixed-length domains retain a metadata-only key, not entropy or
    // a root capability. Neither a copied phrase nor the OS root alone opens it.
    let mut hash = Sha256::new();
    hash.update(b"vizor-vault-activity-key-v1");
    hash.update(context);
    hash.update(&plain.0[..32]);
    hash.update(selection.store);
    hash.update(selection.wallet);
    let mut key = zero_box();
    hash.finalize_into((&mut **key).into());
    key
}

fn aad(selection: WalletSelection) -> Vec<u8> {
    [
        DOMAIN,
        selection.store.as_slice(),
        selection.wallet.as_slice(),
    ]
    .concat()
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Row {
    kind: u8,
    day: u32,
    count: u8,
}
impl zeroize::DefaultIsZeroes for Row {}

/// Rows live in an erased buffer sized for a full log plus one new row, so
/// inserting never reallocates and leaves an unerased copy behind.
fn row_buffer() -> Zeroizing<Vec<Row>> {
    Zeroizing::new(Vec::with_capacity(ACTIVITY_ROWS + 1))
}

/// Plaintext layout: `[format][rows]` then `[kind][day u32 BE][count]` per row, newest first.
fn plain_length(bytes: &[u8]) -> Result<usize, MultiWalletError> {
    if bytes.len() < HEADER_BYTES || bytes[0] != VERSION || usize::from(bytes[1]) > ACTIVITY_ROWS {
        return Err(MultiWalletError::InvalidInput);
    }
    let length = HEADER_BYTES + usize::from(bytes[1]) * ROW_BYTES;
    if bytes.len() < length {
        return Err(MultiWalletError::InvalidInput);
    }
    for row in bytes[HEADER_BYTES..length].chunks_exact(ROW_BYTES) {
        let day = u32::from_be_bytes(row[1..5].try_into().expect("fixed activity day"));
        if !(1..=ACTIVITY_KINDS).contains(&row[0]) || day > ACTIVITY_MAX_DAY || row[5] == 0 {
            return Err(MultiWalletError::InvalidInput);
        }
    }
    Ok(length)
}

fn decode(bytes: &[u8]) -> Result<Zeroizing<Vec<Row>>, MultiWalletError> {
    if plain_length(bytes)? != bytes.len() {
        return Err(MultiWalletError::InvalidInput);
    }
    let mut rows = row_buffer();
    rows.extend(
        bytes[HEADER_BYTES..]
            .chunks_exact(ROW_BYTES)
            .map(|row| Row {
                kind: row[0],
                day: u32::from_be_bytes(row[1..5].try_into().expect("fixed activity day")),
                count: row[5],
            }),
    );
    Ok(rows)
}

fn encode(rows: &[Row]) -> Zeroizing<Vec<u8>> {
    let mut out = Zeroizing::new(Vec::with_capacity(HEADER_BYTES + rows.len() * ROW_BYTES));
    out.push(VERSION);
    out.push(u8::try_from(rows.len()).expect("bounded activity rows"));
    for row in rows {
        out.push(row.kind);
        out.extend_from_slice(&row.day.to_be_bytes());
        out.push(row.count);
    }
    out
}

/// Drops rows past retention unless today is earlier than the newest stored day,
/// which means the clock moved backwards; expiry then waits for the clock to catch up.
fn expire(rows: &mut Vec<Row>, today: u32) {
    let latest = rows.iter().map(|row| row.day).max().unwrap_or(0);
    if today < latest {
        return;
    }
    let oldest_kept = today.saturating_sub(ACTIVITY_RETENTION_DAYS);
    rows.retain(|row| row.day >= oldest_kept);
}

/// Applies one event to a plaintext log and returns the new plaintext.
/// `existing` is `None` for a vault with no log yet. `count` is the number of
/// occurrences this event stands for, 1 for ordinary events.
pub fn activity_append(
    existing: Option<&[u8]>,
    kind: u8,
    today: u32,
    count: u8,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    if !(1..=ACTIVITY_KINDS).contains(&kind) || today > ACTIVITY_MAX_DAY || count == 0 {
        return Err(MultiWalletError::InvalidInput);
    }
    let mut rows = match existing {
        Some(bytes) => decode(bytes)?,
        None => row_buffer(),
    };
    expire(&mut rows, today);
    if let Some(newest) = rows.first_mut()
        && newest.kind == kind
        && newest.day == today
    {
        newest.count = newest.count.saturating_add(count);
        return Ok(encode(&rows));
    }
    rows.insert(
        0,
        Row {
            kind,
            day: today,
            count,
        },
    );
    if rows.len() > ACTIVITY_ROWS {
        // The newest row of each kind stays; with eight kinds and twenty-one rows at
        // least thirteen rows are unprotected, so an evictable row always exists.
        let mut seen = [false; ACTIVITY_KINDS as usize + 1];
        let mut evictable = None;
        for (index, row) in rows.iter().enumerate() {
            let kind = usize::from(row.kind);
            if seen[kind] {
                evictable = Some(index);
            }
            seen[kind] = true;
        }
        rows.remove(evictable.expect("an unprotected activity row exists"));
    }
    Ok(encode(&rows))
}

/// The rows to display today, with the same expiry rule as [`activity_append`].
pub fn activity_visible(
    plain: Option<&[u8]>,
    today: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    if today > ACTIVITY_MAX_DAY {
        return Err(MultiWalletError::InvalidInput);
    }
    let mut rows = match plain {
        Some(bytes) => decode(bytes)?,
        None => row_buffer(),
    };
    expire(&mut rows, today);
    Ok(encode(&rows))
}

impl SelectedWallet {
    /// Fixed-size ciphertext hides event count as well as kinds and days.
    pub(super) fn seal_activity(
        &self,
        bytes: &[u8],
    ) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        if plain_length(bytes)? != bytes.len() {
            return Err(MultiWalletError::InvalidInput);
        }
        let mut padded = Zeroizing::new([0; PLAINTEXT_BYTES]);
        padded[..bytes.len()].copy_from_slice(bytes);
        let nonce = random()?;
        let encrypted = crypt(
            &self.activity_key,
            &nonce,
            &aad(self.selection),
            padded.as_slice(),
            true,
        )?;
        let mut output = Zeroizing::new(Vec::with_capacity(SEALED_BYTES));
        output.push(VERSION);
        output.extend_from_slice(&nonce);
        output.extend_from_slice(&encrypted);
        Ok(output)
    }

    pub(super) fn open_activity(
        &self,
        bytes: &[u8],
    ) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        if bytes.len() != SEALED_BYTES || bytes[0] != VERSION {
            return Err(MultiWalletError::InvalidInput);
        }
        let mut plain = crypt(
            &self.activity_key,
            bytes[1..13].try_into().expect("fixed activity nonce"),
            &aad(self.selection),
            &bytes[13..],
            false,
        )?;
        let length = plain_length(&plain)?;
        if plain[length..].iter().any(|b| *b != 0) {
            return Err(MultiWalletError::InvalidInput);
        }
        plain.truncate(length);
        Ok(plain)
    }

    /// Opens the stored log (or starts one), applies one event and reseals it.
    pub fn append_activity(
        &self,
        sealed: Option<&[u8]>,
        kind: u8,
        today: u32,
        count: u8,
    ) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        let existing = sealed.map(|bytes| self.open_activity(bytes)).transpose()?;
        let plain = activity_append(existing.as_ref().map(|v| v.as_slice()), kind, today, count)?;
        self.seal_activity(&plain)
    }

    /// Opens the stored log and returns the plaintext rows visible today.
    pub fn read_activity(
        &self,
        sealed: Option<&[u8]>,
        today: u32,
    ) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        let plain = sealed.map(|bytes| self.open_activity(bytes)).transpose()?;
        activity_visible(plain.as_ref().map(|v| v.as_slice()), today)
    }
}

#[cfg(test)]
mod policy_tests {
    use super::*;

    const DAY: u32 = 20_000;

    fn rows(plain: &[u8]) -> Vec<(u8, u32, u8)> {
        decode(plain)
            .unwrap()
            .iter()
            .map(|row| (row.kind, row.day, row.count))
            .collect()
    }

    fn apply(events: &[(u8, u32, u8)]) -> Zeroizing<Vec<u8>> {
        let mut plain: Option<Zeroizing<Vec<u8>>> = None;
        for &(kind, day, count) in events {
            plain = Some(
                activity_append(plain.as_deref().map(|v| v.as_slice()), kind, day, count).unwrap(),
            );
        }
        plain.unwrap()
    }

    #[test]
    fn format_rejects_other_format_bytes_kinds_days_and_zero_counts() {
        let valid = encode(&[Row {
            kind: 8,
            day: ACTIVITY_MAX_DAY,
            count: 255,
        }]);
        assert_eq!(decode(&valid).unwrap().len(), 1);
        assert_eq!(valid.len(), HEADER_BYTES + ROW_BYTES);
        let mut other = valid.clone();
        other[0] = 2;
        assert_eq!(decode(&other), Err(MultiWalletError::InvalidInput));
        for (offset, value) in [(2, 0), (2, 9), (7, 0)] {
            let mut changed = valid.clone();
            changed[offset] = value;
            assert_eq!(decode(&changed), Err(MultiWalletError::InvalidInput));
        }
        let mut late = valid.clone();
        late[3..7].copy_from_slice(&(ACTIVITY_MAX_DAY + 1).to_be_bytes());
        assert_eq!(decode(&late), Err(MultiWalletError::InvalidInput));
        assert_eq!(decode(&[VERSION, 21]), Err(MultiWalletError::InvalidInput));
        assert_eq!(
            decode(&[VERSION, 1, 1]),
            Err(MultiWalletError::InvalidInput)
        );
        for (kind, day, count) in [
            (0, DAY, 1),
            (9, DAY, 1),
            (1, ACTIVITY_MAX_DAY + 1, 1),
            (1, DAY, 0),
        ] {
            assert_eq!(
                activity_append(None, kind, day, count),
                Err(MultiWalletError::InvalidInput)
            );
        }
    }

    #[test]
    fn only_the_newest_row_merges_with_the_same_kind_on_the_same_day() {
        for kind in 1..=ACTIVITY_KINDS {
            assert_eq!(
                rows(&apply(&[(kind, DAY, 1), (kind, DAY, 1), (kind, DAY, 1)])),
                [(kind, DAY, 3)]
            );
        }
        assert_eq!(
            rows(&apply(&[(3, DAY, 1), (4, DAY, 1), (3, DAY, 1)])),
            [(3, DAY, 1), (4, DAY, 1), (3, DAY, 1)]
        );
        assert_eq!(
            rows(&apply(&[(3, DAY, 1), (3, DAY + 1, 1)])),
            [(3, DAY + 1, 1), (3, DAY, 1)]
        );
    }

    #[test]
    fn counts_saturate_at_255() {
        let mut events = vec![(3, DAY, 1); 254];
        assert_eq!(rows(&apply(&events)), [(3, DAY, 254)]);
        events.push((3, DAY, 1));
        assert_eq!(rows(&apply(&events)), [(3, DAY, 255)]);
        events.push((3, DAY, 1));
        assert_eq!(rows(&apply(&events)), [(3, DAY, 255)]);
        assert_eq!(
            rows(&apply(&[(8, DAY, 200), (8, DAY, 100)])),
            [(8, DAY, 255)]
        );
        assert_eq!(rows(&apply(&[(8, DAY, 3), (8, DAY, 4)])), [(8, DAY, 7)]);
        assert_eq!(
            rows(&apply(&[(8, DAY, 3), (4, DAY, 1), (8, DAY, 4)])),
            [(8, DAY, 4), (4, DAY, 1), (8, DAY, 3)]
        );
    }

    #[test]
    fn a_full_log_evicts_the_oldest_row_whose_kind_has_a_newer_row() {
        // Created, restored and phrase viewed once, then alternating settings and network.
        let mut events = vec![(1, DAY, 1), (2, DAY, 1), (7, DAY, 1)];
        for index in 0..17 {
            events.push((if index % 2 == 0 { 6 } else { 4 }, DAY, 1));
        }
        let full = rows(&apply(&events));
        assert_eq!(full.len(), ACTIVITY_ROWS);
        events.push((3, DAY, 1));
        let next = rows(&apply(&events));
        assert_eq!(next.len(), ACTIVITY_ROWS);
        assert_eq!(next[0], (3, DAY, 1));
        // The oldest settings row went; created, restored and phrase viewed stay.
        assert_eq!(&next[1..17], &full[..16]);
        assert_eq!(&next[17..], &full[17..]);
        assert_eq!(full[16], (6, DAY, 1));
    }

    #[test]
    fn alternating_floods_keep_the_newest_row_of_every_kind() {
        let mut events: Vec<(u8, u32, u8)> =
            (1..=ACTIVITY_KINDS).map(|kind| (kind, DAY, 1)).collect();
        for index in 0..100 {
            events.push((if index % 2 == 0 { 6 } else { 4 }, DAY, 1));
        }
        let kept = rows(&apply(&events));
        assert_eq!(kept.len(), ACTIVITY_ROWS);
        for kind in 1..=ACTIVITY_KINDS {
            assert!(
                kept.iter().any(|row| row.0 == kind),
                "kind {kind} was evicted"
            );
        }
        // Only the alternating kinds fill the rest of the log.
        assert_eq!(
            kept.iter().filter(|row| row.0 == 4 || row.0 == 6).count(),
            ACTIVITY_ROWS - 6
        );
    }

    #[test]
    fn rows_expire_after_ninety_days_even_when_protected() {
        for (age, kept) in [(89, true), (90, true), (91, false)] {
            let plain = apply(&[(1, DAY, 1)]);
            let next = activity_append(Some(&plain), 3, DAY + age, 1).unwrap();
            assert_eq!(rows(&next).len(), if kept { 2 } else { 1 }, "age {age}");
            let visible = activity_visible(Some(&plain), DAY + age).unwrap();
            assert_eq!(rows(&visible).len(), usize::from(kept), "visible age {age}");
        }
    }

    #[test]
    fn a_clock_moved_backwards_skips_expiry_and_keeps_insertion_order() {
        // Written at DAY + 200, then the clock went back to DAY.
        let plain = apply(&[(3, DAY + 200, 1), (1, DAY, 1)]);
        assert_eq!(rows(&plain), [(1, DAY, 1), (3, DAY + 200, 1)]);
        // DAY is more than 90 days before DAY + 150, but DAY + 150 is still earlier
        // than the newest stored day, so nothing expires and the new row goes first.
        let next = activity_append(Some(&plain), 4, DAY + 150, 1).unwrap();
        assert_eq!(
            rows(&next),
            [(4, DAY + 150, 1), (1, DAY, 1), (3, DAY + 200, 1)]
        );
        assert_eq!(
            rows(&activity_visible(Some(&next), DAY + 150).unwrap()).len(),
            3
        );
        // Once the clock reaches the newest stored day, expiry applies again.
        assert_eq!(
            rows(&activity_visible(Some(&next), DAY + 200).unwrap()),
            [(4, DAY + 150, 1), (3, DAY + 200, 1)]
        );
    }

    #[test]
    fn decoded_rows_are_erased_and_never_reallocated() {
        fn erased<T: zeroize::ZeroizeOnDrop>(_: &T) {}
        let plain = encode(&[Row {
            kind: 3,
            day: DAY,
            count: 1,
        }]);
        let rows = decode(&plain).unwrap();
        erased(&rows);
        // Room for a full log plus the new row, so inserting never moves the rows.
        assert!(rows.capacity() > ACTIVITY_ROWS);
    }

    #[test]
    fn an_empty_log_reads_as_no_rows() {
        assert_eq!(
            activity_visible(None, DAY).unwrap().as_slice(),
            [VERSION, 0]
        );
        assert_eq!(
            activity_visible(None, ACTIVITY_MAX_DAY + 1),
            Err(MultiWalletError::InvalidInput)
        );
    }
}
