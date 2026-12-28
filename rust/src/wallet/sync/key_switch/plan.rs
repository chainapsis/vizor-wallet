//! How many notes each transaction spends. Every list of values runs largest first, so
//! an interrupted key switch has moved the most value.

use key_switch::build::{payment_fee, KeySwitchBatch, LARGEST};
use orchard::hardware_wallet::KEY_SWITCH_INPUTS;

/// The most notes one payment spends, in three JoinSplits. A fourth can pass the size that
/// nodes relay.
pub(super) const PAYMENT_NOTES: usize = 3 * LARGEST;

/// One key switch: how many of the first notes of each list it spends.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Batch {
    pub(super) ironwood: usize,
    pub(super) orchard: usize,
    pub(super) input: u64,
    /// The value of the Orchard notes, which the Orchard pool's value balance shows.
    pub(super) released: u64,
    pub(super) fee: u64,
}

/// The key switches that move notes with these values, in the order they are sent. Notes
/// that are worth less than the fee they add stay behind.
pub(super) fn key_switches(mut ironwood: &[u64], mut orchard: &[u64]) -> Vec<Batch> {
    let mut batches = Vec::new();
    while let Some(batch) = next_key_switch(ironwood, orchard) {
        ironwood = &ironwood[batch.ironwood..];
        orchard = &orchard[batch.orchard..];
        batches.push(batch);
    }
    batches
}

/// The key switch that moves the most value now, if any moves more than its fee.
fn next_key_switch(ironwood: &[u64], orchard: &[u64]) -> Option<Batch> {
    let largest = KeySwitchBatch::next(ironwood.len(), orchard.len());
    let sizes = (1..=largest.joinsplits).flat_map(|joinsplits| {
        let proofs = KeySwitchBatch::next(joinsplits * KEY_SWITCH_INPUTS, orchard.len()).orchard;
        (0..=proofs).map(move |orchard| KeySwitchBatch {
            joinsplits,
            orchard,
        })
    });
    let batches = sizes.filter_map(|size| {
        let iw = &ironwood[..ironwood.len().min(size.ironwood_notes())];
        let or = &orchard[..orchard.len().min(size.orchard_notes())];
        let released: u64 = or.iter().sum();
        let first: u64 = iw.iter().take(KEY_SWITCH_INPUTS).sum();
        let batch = Batch {
            ironwood: iw.len(),
            orchard: or.len(),
            input: iw.iter().sum::<u64>() + released,
            released,
            fee: size.fee(),
        };
        // The first JoinSplit pays the whole fee, see `Profile::key_switch_of`.
        (first + released > batch.fee).then_some(batch)
    });
    batches.max_by_key(|batch| batch.input - batch.fee)
}

/// How many of the first notes cover a payment of `amount` and its fee, or `None` if all of
/// them don't. One payment can't spend more than [`PAYMENT_NOTES`].
pub(super) fn payment(values: &[u64], amount: u64) -> Option<usize> {
    (1..=values.len()).find(|&notes| {
        let held: u64 = values[..notes].iter().sum();
        amount
            .checked_add(payment_fee(notes))
            .is_some_and(|needed| held >= needed)
    })
}

/// The largest amount that one payment can send, and how many of the first notes it spends.
pub(super) fn largest_payment(values: &[u64]) -> Option<(u64, usize)> {
    (1..=values.len().min(PAYMENT_NOTES))
        .filter_map(|notes| {
            let held: u64 = values[..notes].iter().sum();
            let amount = held.checked_sub(payment_fee(notes)).filter(|&v| v > 0)?;
            Some((amount, notes))
        })
        // Of equal amounts, the one with fewer notes.
        .max_by_key(|&(amount, notes)| (amount, std::cmp::Reverse(notes)))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ZEC: u64 = 100_000_000;

    /// The number of notes of each pool that every key switch spends.
    fn counts(ironwood: &[u64], orchard: &[u64]) -> Vec<(usize, usize)> {
        let batches = key_switches(ironwood, orchard);
        batches.iter().map(|b| (b.ironwood, b.orchard)).collect()
    }

    /// One transaction takes both pools, and what doesn't fit takes another.
    #[test]
    fn a_wallet_with_many_notes_takes_several_key_switches() {
        assert_eq!(counts(&[ZEC], &[ZEC]), [(1, 1)]);
        assert_eq!(counts(&[ZEC; 25], &[]), [(20, 0), (5, 0)]);
        assert_eq!(counts(&[], &[ZEC; 3]), [(0, 3)]);
        let batches = counts(&[ZEC; 25], &[ZEC; 12]);
        let spent = |pool: fn(&(usize, usize)) -> usize| batches.iter().map(pool).sum::<usize>();
        assert_eq!((batches.len(), spent(|b| b.0), spent(|b| b.1)), (2, 25, 12));
    }

    /// Dust that costs more to move than it is worth stays behind, alone or beside notes
    /// that are worth moving.
    #[test]
    fn notes_worth_less_than_their_fee_stay() {
        assert_eq!(counts(&[1_000; 10], &[1_000; 10]), []);
        let mut notes = vec![ZEC; 10];
        notes.push(1_000);
        assert_eq!(counts(&notes, &[1_000]), [(10, 0)]);
        // The notes of the first JoinSplit cover its own fee, and not that of a second one.
        let one = KeySwitchBatch::next(1, 0).fee();
        let two = KeySwitchBatch::next(11, 0).fee();
        let value = (one + (two - one) / 2) / 10;
        assert_eq!(counts(&[value; 20], &[])[0], (10, 0));
    }

    /// A payment spends as few notes as cover it, and the most it can send leaves nothing
    /// but notes that don't pay for themselves.
    #[test]
    fn a_payment_covers_its_amount_and_fee() {
        let notes = [3 * ZEC, 2 * ZEC, 1_000];
        assert_eq!(payment(&notes, ZEC), Some(1));
        assert_eq!(payment(&notes, 3 * ZEC), Some(2));
        assert_eq!(payment(&notes, 5 * ZEC), None);
        let (amount, count) = largest_payment(&notes).unwrap();
        assert_eq!((amount, count), (5 * ZEC - payment_fee(2), 2));
        assert_eq!(payment(&notes, amount), Some(2));
        assert_eq!(payment(&notes, amount + 1), None);
        assert_eq!(largest_payment(&[1_000]), None);
    }
}
