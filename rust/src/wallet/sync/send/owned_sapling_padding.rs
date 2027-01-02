//! Sapling padding that the account owns.
//!
//! The Sapling builder pads a bundle that has spends to at least two outputs.
//! Its padding outputs pay random addresses, so a signer that checks every
//! Sapling output against the account's viewing key cannot tell them from a
//! payment to an unknown recipient. Vizor Vault refuses such a bundle.
//!
//! [`OwnedSaplingPadding`] wraps the send change strategy. When the bundle
//! spends Sapling notes, it turns every padding output the fee model counted
//! into a zero-value Sapling change output. The builder sends Sapling change
//! to the account's internal change address under its internal OVK, so each
//! output of the bundle is then one the account owns. The output count, and
//! therefore the ZIP 317 fee, is unchanged: a padding output becomes a real
//! output one for one.
//!
//! One step costs one action more: a step whose single Ironwood payment the
//! inner strategy left unpadded, the crossing shape. Sapling change would end
//! the ZIP 318 crossing expiry but keep the unpadded Ironwood bundle, a shape
//! nothing else on the network emits. It also gets a zero-value Ironwood
//! change output, so it leaves the crossing shape with every output owned
//! instead (see [`own_sapling_padding`]). This holds at any fee: the SDK
//! unpads by shape alone, so a step with Sapling spends gets the unpadded
//! bundle whether or not it pays the canonical crossing fee.

use zcash_client_backend::{
    data_api::{anchor_retention::PoolMigrationParams, wallet::TargetHeight},
    fees::{
        orchard as orchard_fees, sapling as sapling_fees, ChangeError, ChangeStrategy, ChangeValue,
        DummyOutputCounts, EphemeralBalance, MetaSource, TransactionBalance,
    },
};
use zcash_primitives::transaction::fees::{transparent, FeeRule, IronwoodFeeInputs};
use zcash_protocol::{
    consensus::{self, BlockHeight},
    value::{BalanceError, Zatoshis},
    PoolType, ShieldedPool,
};

/// A change strategy whose Sapling bundle, when it spends Sapling notes, pays
/// only the recipient and the account itself. See the module documentation.
pub(in crate::wallet::sync) struct OwnedSaplingPadding<S>(pub(in crate::wallet::sync) S);

/// The facts about the proposed step that decide whether the inner strategy
/// built its Ironwood bundle in the crossing shape.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Shape {
    orchard_spends: usize,
    ironwood_spends: usize,
    ironwood_payments: usize,
}

/// Returns whether the inner strategy left the step's single Ironwood payment
/// unpadded: the ZIP 318 crossing shape that zakura's
/// `ironwood_is_canonical_crossing` unpads, before any Sapling change is added.
///
/// The SDK decides the padding from the shape alone, not from the fee, so a
/// step with Sapling spends is in this shape at any action count. Only the
/// expiry still needs the canonical crossing fee; the added Ironwood change
/// takes the step out of both.
fn built_as_crossing(balance: &TransactionBalance, shape: Shape) -> bool {
    let count = |pool| {
        balance
            .proposed_change()
            .iter()
            .filter(|change| change.output_pool() == pool)
            .count()
    };
    shape.orchard_spends == 1
        && shape.ironwood_spends == 0
        && shape.ironwood_payments == 1
        && count(PoolType::IRONWOOD) == 0
        && count(PoolType::ORCHARD) <= 1
        && count(PoolType::SAPLING) == 0
        && count(PoolType::TRANSPARENT) == 0
        && balance
            .dummy_outputs()
            .is_some_and(|dummies| dummies.ironwood() == 0)
}

/// The result of [`own_sapling_padding`].
#[derive(Debug, PartialEq, Eq)]
enum Padded {
    Balance(TransactionBalance),
    /// The step's change cannot pay for the extra Ironwood action that takes
    /// it out of the crossing shape; the inputs fall this much short.
    Short(Zatoshis),
}

/// Replaces the Sapling padding outputs recorded in `balance` with zero-value
/// Sapling change. Except on a crossing step (below), the fee and the Orchard
/// and Ironwood padding stay as the inner strategy costed them.
///
/// The balance is returned untouched when the bundle spends no Sapling notes,
/// when it has no Sapling padding, and when the inner strategy did not record
/// its padding.
///
/// `crossing_action_fee` is given when the step would be built as a canonical
/// crossing (see [`built_as_crossing`]). Sapling change alone would then drop
/// the crossing expiry while the Ironwood bundle stays unpadded, a shape that
/// nothing else on the network emits. The step instead also gets a zero-value
/// Ironwood change output to the account, which makes its Ironwood bundle two
/// actions, as an ordinary step's padding would, and ends the crossing shape.
/// The extra action's fee comes out of the Orchard change; when that change
/// cannot pay it, the inputs are [`Padded::Short`].
fn own_sapling_padding(
    balance: TransactionBalance,
    sapling_spends: usize,
    crossing_action_fee: Option<Zatoshis>,
) -> Result<Padded, BalanceError> {
    if sapling_spends == 0 {
        return Ok(Padded::Balance(balance));
    }
    let Some(dummies) = balance.dummy_outputs() else {
        return Ok(Padded::Balance(balance));
    };
    if dummies.sapling() == 0 {
        return Ok(Padded::Balance(balance));
    }

    let mut change = balance.proposed_change().to_vec();
    let mut fee = balance.fee_required();
    if let Some(action_fee) = crossing_action_fee {
        let orchard = change
            .iter()
            .position(|change| change.output_pool() == PoolType::ORCHARD);
        let available = orchard.map_or(Zatoshis::ZERO, |index| change[index].value());
        let Some(index) = orchard.filter(|_| available >= action_fee) else {
            let short = (action_fee - available).ok_or(BalanceError::Underflow)?;
            return Ok(Padded::Short(short));
        };
        let paying = &change[index];
        change[index] = ChangeValue::shielded(
            ShieldedPool::Orchard,
            (paying.value() - action_fee).ok_or(BalanceError::Underflow)?,
            paying.memo().cloned(),
        );
        fee = (fee + action_fee).ok_or(BalanceError::Overflow)?;
        change.push(ChangeValue::ironwood(Zatoshis::ZERO, None));
    }

    // The ephemeral TEX output, when present, keeps its index: the new
    // outputs go after every existing change value.
    change.extend(std::iter::repeat_n(
        ChangeValue::sapling(Zatoshis::ZERO, None),
        dummies.sapling(),
    ));
    Ok(Padded::Balance(
        TransactionBalance::new(change, fee)?.with_dummy_outputs(DummyOutputCounts::new(
            0,
            dummies.orchard(),
            dummies.ironwood(),
        )),
    ))
}

/// The fee of one more Ironwood action than `balance` was costed for, given the
/// step's payments in each shielded pool. Transparent sizes are left out: every
/// step this is asked about has more logical actions than the ZIP 317 grace
/// allowance, where each action costs the marginal fee whatever else is in the
/// transaction.
fn extra_ironwood_action_fee<F: FeeRule, P: consensus::Parameters>(
    rule: &F,
    params: &P,
    target_height: BlockHeight,
    balance: &TransactionBalance,
    payments: [usize; 3],
    sapling_spends: usize,
) -> Result<Option<Zatoshis>, F::Error> {
    let Some(dummies) = balance.dummy_outputs() else {
        return Ok(None);
    };
    let actions = |pool, payments, dummies| {
        payments
            + dummies
            + balance
                .proposed_change()
                .iter()
                .filter(|change| change.output_pool() == pool)
                .count()
    };
    let [sapling, orchard, ironwood] = payments;
    let fee = |ironwood_actions| {
        rule.fee_required(
            params,
            target_height,
            std::iter::empty(),
            std::iter::empty(),
            sapling_spends,
            actions(PoolType::SAPLING, sapling, dummies.sapling()),
            actions(PoolType::ORCHARD, orchard, dummies.orchard()),
            IronwoodFeeInputs::without_payloads(ironwood_actions),
        )
    };
    let ironwood = actions(PoolType::IRONWOOD, ironwood, dummies.ironwood());
    Ok((fee(ironwood + 1)? - fee(ironwood)?).filter(|delta| *delta > Zatoshis::ZERO))
}

impl<S> ChangeStrategy for OwnedSaplingPadding<S>
where
    S: ChangeStrategy,
    S::Error: From<BalanceError>,
{
    type FeeRule = S::FeeRule;
    type Error = S::Error;
    type MetaSource = S::MetaSource;
    type AccountMetaT = S::AccountMetaT;

    fn fee_rule(&self) -> &Self::FeeRule {
        self.0.fee_rule()
    }

    fn fetch_wallet_meta(
        &self,
        meta_source: &Self::MetaSource,
        account: <Self::MetaSource as MetaSource>::AccountId,
        target_height: TargetHeight,
        exclude: &[<Self::MetaSource as MetaSource>::NoteRef],
    ) -> Result<Self::AccountMetaT, <Self::MetaSource as MetaSource>::Error> {
        self.0
            .fetch_wallet_meta(meta_source, account, target_height, exclude)
    }

    fn compute_balance<P: consensus::Parameters, NoteRefT: Clone>(
        &self,
        params: &P,
        target_height: TargetHeight,
        anchor_height: BlockHeight,
        zip318: &PoolMigrationParams,
        transparent_inputs: &[impl transparent::InputView],
        transparent_outputs: &[impl transparent::OutputView],
        sapling: &impl sapling_fees::BundleView<NoteRefT>,
        orchard: &impl orchard_fees::BundleView<NoteRefT>,
        ironwood: &impl orchard_fees::BundleView<NoteRefT>,
        ephemeral_balance: Option<EphemeralBalance>,
        wallet_meta: &Self::AccountMetaT,
    ) -> Result<TransactionBalance, ChangeError<Self::Error, NoteRefT>> {
        let balance = self.0.compute_balance(
            params,
            target_height,
            anchor_height,
            zip318,
            transparent_inputs,
            transparent_outputs,
            sapling,
            orchard,
            ironwood,
            ephemeral_balance,
            wallet_meta,
        )?;
        let strategy = |error| ChangeError::StrategyError(S::Error::from(error));
        let shape = Shape {
            orchard_spends: orchard.inputs().len(),
            ironwood_spends: ironwood.inputs().len(),
            ironwood_payments: ironwood.outputs().len(),
        };
        let crossing_action_fee =
            if !sapling.inputs().is_empty() && built_as_crossing(&balance, shape) {
                let fee = extra_ironwood_action_fee(
                    self.fee_rule(),
                    params,
                    target_height.into(),
                    &balance,
                    [
                        sapling.outputs().len(),
                        orchard.outputs().len(),
                        ironwood.outputs().len(),
                    ],
                    sapling.inputs().len(),
                )
                .map_err(|error| {
                    ChangeError::StrategyError(
                        <S::Error as From<<S::FeeRule as FeeRule>::Error>>::from(error),
                    )
                })?;
                // The rule always charges for another action above the grace
                // allowance; without a price, the shape cannot be left.
                Some(fee.ok_or_else(|| strategy(BalanceError::Underflow))?)
            } else {
                None
            };
        match own_sapling_padding(balance, sapling.inputs().len(), crossing_action_fee)
            .map_err(strategy)?
        {
            Padded::Balance(balance) => Ok(balance),
            Padded::Short(short) => {
                let available = transparent_inputs
                    .iter()
                    .map(|input| input.coin().value())
                    .chain(sapling.inputs().iter().map(sapling_fees::InputView::value))
                    .chain(orchard.inputs().iter().map(orchard_fees::InputView::value))
                    .chain(ironwood.inputs().iter().map(orchard_fees::InputView::value))
                    .sum::<Option<Zatoshis>>()
                    .ok_or_else(|| strategy(BalanceError::Overflow))?;
                Err(ChangeError::InsufficientFunds {
                    available,
                    required: (available + short)
                        .ok_or_else(|| strategy(BalanceError::Overflow))?,
                })
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_client_backend::fees::canonical_crossing_fee;

    fn balance(change: Vec<ChangeValue>, dummies: (usize, usize, usize)) -> TransactionBalance {
        TransactionBalance::new(change, Zatoshis::const_from_u64(15_000))
            .unwrap()
            .with_dummy_outputs(DummyOutputCounts::new(dummies.0, dummies.1, dummies.2))
    }

    fn padded(
        balance: TransactionBalance,
        crossing_action_fee: Option<Zatoshis>,
    ) -> TransactionBalance {
        match own_sapling_padding(balance, 1, crossing_action_fee).unwrap() {
            Padded::Balance(balance) => balance,
            Padded::Short(short) => panic!("short by {short:?}"),
        }
    }

    fn change_in(balance: &TransactionBalance, pool: PoolType) -> Vec<Zatoshis> {
        balance
            .proposed_change()
            .iter()
            .filter(|change| change.output_pool() == pool)
            .map(ChangeValue::value)
            .collect()
    }

    fn orchard(value: u64) -> ChangeValue {
        ChangeValue::shielded(ShieldedPool::Orchard, Zatoshis::const_from_u64(value), None)
    }

    #[test]
    fn padding_becomes_owned_zero_value_change_with_the_same_fee() {
        let ironwood = ChangeValue::ironwood(Zatoshis::const_from_u64(885_000), None);
        let before = balance(vec![ironwood.clone()], (2, 0, 1));
        let after = padded(before.clone(), None);
        assert_eq!(after.fee_required(), before.fee_required());
        assert_eq!(after.total(), before.total());
        assert_eq!(after.proposed_change()[0], ironwood);
        assert_eq!(
            change_in(&after, PoolType::SAPLING),
            vec![Zatoshis::ZERO; 2]
        );
        assert!(after
            .proposed_change()
            .iter()
            .all(|change| change.memo().is_none()));
        assert_eq!(after.dummy_outputs(), Some(DummyOutputCounts::new(0, 0, 1)));
    }

    #[test]
    fn only_the_counted_padding_is_replaced() {
        // A Sapling payment leaves one padding output.
        let after = padded(balance(vec![], (1, 0, 0)), None);
        assert_eq!(change_in(&after, PoolType::SAPLING), vec![Zatoshis::ZERO]);
        // Sapling change already fills the bundle.
        let change = vec![
            ChangeValue::sapling(Zatoshis::const_from_u64(1), None),
            ChangeValue::sapling(Zatoshis::const_from_u64(2), None),
        ];
        let full = balance(change, (0, 0, 0));
        assert_eq!(padded(full.clone(), None), full);
    }

    #[test]
    fn the_ephemeral_tex_output_keeps_its_index() {
        let ephemeral = ChangeValue::ephemeral_transparent(Zatoshis::const_from_u64(110_000));
        let change = vec![
            ChangeValue::ironwood(Zatoshis::const_from_u64(875_000), None),
            ephemeral.clone(),
        ];
        let after = padded(balance(change, (2, 0, 1)), None);
        assert_eq!(after.proposed_change()[1], ephemeral);
        assert_eq!(change_in(&after, PoolType::SAPLING).len(), 2);
    }

    #[test]
    fn bundles_without_sapling_spends_or_recorded_padding_are_untouched() {
        let padded_bundle = balance(vec![], (2, 0, 1));
        assert_eq!(
            own_sapling_padding(padded_bundle.clone(), 0, None).unwrap(),
            Padded::Balance(padded_bundle)
        );
        let unrecorded = TransactionBalance::new(vec![], Zatoshis::const_from_u64(15_000)).unwrap();
        assert_eq!(padded(unrecorded.clone(), None), unrecorded);
    }

    #[test]
    fn orchard_and_ironwood_padding_are_kept() {
        let after = padded(balance(vec![orchard(5_000)], (2, 1, 0)), None);
        assert_eq!(after.dummy_outputs(), Some(DummyOutputCounts::new(0, 1, 0)));
        assert_eq!(change_in(&after, PoolType::SAPLING).len(), 2);
    }

    const CROSSING: Shape = Shape {
        orchard_spends: 1,
        ironwood_spends: 0,
        ironwood_payments: 1,
    };

    #[test]
    fn an_unpadded_step_is_built_as_a_crossing_at_any_fee() {
        let unpadded = balance(vec![orchard(5_000)], (2, 0, 0));
        assert!(built_as_crossing(&unpadded, CROSSING));
        let other_fee =
            TransactionBalance::new(vec![orchard(5_000)], Zatoshis::const_from_u64(5_000))
                .unwrap()
                .with_dummy_outputs(DummyOutputCounts::new(2, 0, 0));
        assert!(built_as_crossing(&other_fee, CROSSING));
        assert!(!built_as_crossing(
            &balance(vec![orchard(5_000)], (2, 0, 1)),
            CROSSING
        ));
        let two_orchard = Shape {
            orchard_spends: 2,
            ..CROSSING
        };
        assert!(!built_as_crossing(&unpadded, two_orchard));
    }

    #[test]
    fn a_crossing_step_leaves_the_shape_with_owned_outputs() {
        let memo = zcash_protocol::memo::MemoBytes::empty();
        let change = ChangeValue::shielded(
            ShieldedPool::Orchard,
            Zatoshis::const_from_u64(5_000),
            Some(memo.clone()),
        );
        let before = balance(vec![change], (2, 0, 0));
        let action_fee = Zatoshis::const_from_u64(1_000);
        let after = padded(before.clone(), Some(action_fee));
        assert_eq!(after.fee_required(), Zatoshis::const_from_u64(16_000));
        assert_eq!(after.total(), before.total());
        assert_eq!(
            change_in(&after, PoolType::ORCHARD),
            vec![Zatoshis::const_from_u64(4_000)]
        );
        assert_eq!(after.proposed_change()[0].memo(), Some(&memo));
        assert_eq!(change_in(&after, PoolType::IRONWOOD), vec![Zatoshis::ZERO]);
        assert_eq!(
            change_in(&after, PoolType::SAPLING),
            vec![Zatoshis::ZERO; 2]
        );
        assert_eq!(after.dummy_outputs(), Some(DummyOutputCounts::new(0, 0, 0)));
        assert!(!built_as_crossing(&after, CROSSING));
    }

    #[test]
    fn a_crossing_step_whose_change_cannot_pay_is_short() {
        let action_fee = Zatoshis::const_from_u64(1_000);
        assert_eq!(
            own_sapling_padding(balance(vec![orchard(400)], (2, 0, 0)), 1, Some(action_fee))
                .unwrap(),
            Padded::Short(Zatoshis::const_from_u64(600))
        );
        assert_eq!(
            own_sapling_padding(balance(vec![], (2, 0, 0)), 1, Some(action_fee)).unwrap(),
            Padded::Short(action_fee)
        );
    }

    /// Wallet's own strategy and fee rule from NU7: one Orchard note and twelve
    /// Sapling notes paying a canonical denomination to Ironwood at a grid
    /// anchor cost exactly the canonical crossing fee, so the inner strategy
    /// leaves the Ironwood payment unpadded.
    mod wallet_strategy {
        use super::*;
        use crate::wallet::network::WalletNetwork;
        use zcash_client_backend::data_api::{
            anchor_retention::AnchorRetentionInterval, AccountMeta,
        };
        use zcash_protocol::{consensus::Parameters as _, zip318::BlockSpacing};

        struct Note(u32, Zatoshis);

        impl sapling_fees::InputView<u32> for Note {
            fn note_id(&self) -> &u32 {
                &self.0
            }
            fn value(&self) -> Zatoshis {
                self.1
            }
        }

        impl orchard_fees::InputView<u32> for Note {
            fn note_id(&self) -> &u32 {
                &self.0
            }
            fn value(&self) -> Zatoshis {
                self.1
            }
        }

        const TARGET: u32 = 4_590_150;
        const ANCHOR: u32 = 4_590_144;
        const PAYMENT: Zatoshis = Zatoshis::const_from_u64(2_000_000);

        /// The balance of the wrapped strategy, or with `inner` of the
        /// strategy it wraps.
        fn compute(
            sapling_notes: &[Note],
            orchard_notes: &[Note],
            inner: bool,
        ) -> Result<
            TransactionBalance,
            ChangeError<<super::super::super::WalletFeeRule as FeeRule>::Error, u32>,
        > {
            let n = WalletNetwork::Test;
            assert!(n.is_nu_active(consensus::NetworkUpgrade::Nu7, TARGET.into()));
            let rule =
                super::super::super::ConservativeZip317FeeRule::for_target(&n, TARGET.into());
            let (strategy, _) = super::super::super::zip317_helper::<
                super::super::super::WalletDatabase,
            >(rule, None, false);
            let no_transparent_in: &[std::convert::Infallible] = &[];
            let no_transparent_out: &[::transparent::bundle::TxOut] = &[];
            let no_outputs: &[Zatoshis] = &[];
            let no_inputs: &[Note] = &[];
            let zip318 =
                PoolMigrationParams::new(BlockSpacing::UNIFORM, AnchorRetentionInterval::ZIP_318);
            let sapling = (
                sapling_crypto::builder::BundleType::DEFAULT,
                sapling_notes,
                no_outputs,
            );
            let orchard = (
                ::orchard::bundle::BundleVersion::orchard_v3(),
                orchard_notes,
                no_outputs,
            );
            let ironwood = (
                ::orchard::bundle::BundleVersion::ironwood_v3(),
                no_inputs,
                &[PAYMENT][..],
            );
            let meta = AccountMeta::new(None, None, None);
            macro_rules! with {
                ($strategy:expr) => {
                    $strategy.compute_balance(
                        &n,
                        TARGET.into(),
                        ANCHOR.into(),
                        &zip318,
                        no_transparent_in,
                        no_transparent_out,
                        &sapling,
                        &orchard,
                        &ironwood,
                        None,
                        &meta,
                    )
                };
            }
            if inner {
                with!(strategy.0)
            } else {
                with!(strategy)
            }
        }

        fn sapling_notes(count: u32) -> Vec<Note> {
            (0..count)
                .map(|id| Note(id, Zatoshis::const_from_u64(10_000)))
                .collect()
        }

        #[test]
        fn the_inner_strategy_builds_this_step_as_a_crossing() {
            let orchard_note = Note(100, Zatoshis::const_from_u64(2_100_000));
            let inner = compute(&sapling_notes(12), &[orchard_note], true).unwrap();
            assert!(built_as_crossing(&inner, CROSSING), "{inner:?}");
            assert_eq!(inner.dummy_outputs().unwrap().sapling(), 2);
        }

        /// One Sapling note costs less than the 15,000 crossing fee at NU7,
        /// yet the SDK still leaves the Ironwood payment unpadded. The wrapped
        /// strategy must leave that shape too, not keep it beside owned
        /// Sapling change.
        #[test]
        fn a_crossing_shape_below_the_crossing_fee_also_leaves_the_shape() {
            let n = WalletNetwork::Test;
            let crossing_fee = canonical_crossing_fee(&n, TARGET.into()).unwrap();
            let orchard_note = Note(100, Zatoshis::const_from_u64(2_100_000));
            let inner = compute(&sapling_notes(1), &[orchard_note], true).unwrap();
            assert!(built_as_crossing(&inner, CROSSING), "{inner:?}");
            assert_ne!(inner.fee_required(), crossing_fee);
            let after = compute(
                &sapling_notes(1),
                &[Note(100, Zatoshis::const_from_u64(2_100_000))],
                false,
            )
            .unwrap();
            assert_eq!(change_in(&after, PoolType::IRONWOOD), vec![Zatoshis::ZERO]);
            assert!(change_in(&after, PoolType::SAPLING)
                .iter()
                .all(|value| *value == Zatoshis::ZERO));
            assert_eq!(
                after.fee_required(),
                (inner.fee_required() + Zatoshis::const_from_u64(1_000)).unwrap()
            );
            assert!(!built_as_crossing(&after, CROSSING));
        }

        #[test]
        fn the_wallet_strategy_leaves_the_crossing_shape_with_owned_outputs() {
            let n = WalletNetwork::Test;
            let crossing_fee = canonical_crossing_fee(&n, TARGET.into()).unwrap();
            let orchard_note = Zatoshis::const_from_u64(2_100_000);
            let after = compute(&sapling_notes(12), &[Note(100, orchard_note)], false).unwrap();
            let rule =
                super::super::super::ConservativeZip317FeeRule::for_target(&n, TARGET.into());
            let marginal = Zatoshis::const_from_u64(1_000);
            assert_eq!(after.fee_required(), (crossing_fee + marginal).unwrap());
            // The builder charges exactly this for the bundles it will build:
            // twelve Sapling spends with two owned outputs, the Orchard spend
            // and its change, and the payment beside the zero-value change.
            assert_eq!(
                rule.fee_required(
                    &n,
                    TARGET.into(),
                    std::iter::empty(),
                    std::iter::empty(),
                    12,
                    2,
                    2,
                    IronwoodFeeInputs::without_payloads(2)
                )
                .unwrap(),
                after.fee_required()
            );
            assert_eq!(
                change_in(&after, PoolType::SAPLING),
                vec![Zatoshis::ZERO; 2]
            );
            assert_eq!(change_in(&after, PoolType::IRONWOOD), vec![Zatoshis::ZERO]);
            // The Orchard spend's own action keeps the inner strategy's count.
            assert_eq!(after.dummy_outputs(), Some(DummyOutputCounts::new(0, 1, 0)));
            let inputs = (orchard_note + Zatoshis::const_from_u64(120_000)).unwrap();
            assert_eq!((PAYMENT + after.total()).unwrap(), inputs);
            assert!(!built_as_crossing(&after, CROSSING));
        }

        #[test]
        fn a_crossing_step_without_change_for_the_action_asks_for_more_inputs() {
            // The Orchard note leaves 500 zatoshis of change, less than the
            // 1,000 the extra Ironwood action costs.
            let orchard_note = Zatoshis::const_from_u64(2_000_000 + 15_000 + 500 - 120_000);
            match compute(&sapling_notes(12), &[Note(100, orchard_note)], false) {
                Err(ChangeError::InsufficientFunds {
                    available,
                    required,
                }) => {
                    assert_eq!(
                        available,
                        (orchard_note + Zatoshis::const_from_u64(120_000)).unwrap()
                    );
                    assert_eq!(
                        required,
                        (available + Zatoshis::const_from_u64(500)).unwrap()
                    );
                }
                other => panic!("{other:?}"),
            }
        }
    }
}
