//! Optional NU8 preparation. The group sizes below are a planning heuristic
//! for NU9, never consensus rules, transaction limits or a future fee quote.
mod continuation;
mod estimate;

use super::*;
use crate::wallet::keys::HardwareSignerKind;
use continuation::{batch_id, History};
use estimate::{Estimates, PoolEstimate};
use sha2::{Digest, Sha256};
use std::cmp::Reverse;

const GROUP: u32 = 10;
const MAX_BATCHES: u32 = 32;
pub(super) const CHANGED: &str = "NU9 preparation plan changed";

/// The notes an account holds, as the planner counts them. A switch takes one
/// group of notes from one pool, and notes at a one-time address share a switch
/// only with others at that address.
struct Held {
    orchard: u32,
    /// Includes the notes at one-time addresses.
    ironwood: u32,
    /// The switches that the one-time notes still take once a plan has combined
    /// the first 0, 1, 2... of them. See [`Shape::plan`] for the order.
    one_time: Vec<u32>,
}

impl Held {
    fn new(orchard: u32, ironwood: &[ConsolidationCandidate]) -> Result<Self, String> {
        let mut one_time: Vec<_> = ironwood
            .iter()
            .filter(|n| n.one_time_key.is_some())
            .collect();
        one_time.sort_unstable_by_key(|n| (n.value_zatoshi, n.index));
        let mut left = HashMap::new();
        let mut switches = vec![0];
        for note in one_time.iter().rev() {
            let count: &mut u32 = left.entry(note.one_time_key).or_default();
            switches.push(switches[switches.len() - 1] + u32::from(*count % GROUP == 0));
            *count += 1;
        }
        switches.reverse();
        Ok(Self {
            orchard,
            ironwood: to_u32(ironwood.len(), "Ironwood count")?,
            one_time: switches,
        })
    }

    /// The switches for Ironwood once combining leaves `target` notes and
    /// `added` more arrive.
    fn ironwood_switches(&self, target: u32, added: u32) -> u32 {
        let reduction = self.ironwood - target;
        let spent = reduction + reduction.div_ceil(CONSOLIDATION_BATCH_INPUTS_MAX_SHARED - 1);
        let one_time = self.one_time.len() as u32 - 1;
        let left = one_time.saturating_sub(spent);
        self.one_time[(one_time - left) as usize] + (target - left + added).div_ceil(GROUP)
    }

    /// The switches for `target` and their proofs. An Orchard switch also pays
    /// for one Ironwood output JoinSplit.
    fn switch_cost(&self, target: Target) -> (u32, u32) {
        let o = target.orchard.div_ceil(GROUP);
        let i = self.ironwood_switches(target.ironwood, 0);
        (o + i, 2 * o + i)
    }
}

/// Leave as many inputs untouched as the lowest reachable number of
/// `switches` allows. Reserve at least one liquid note in each affected pool.
fn pool_target(count: u32, batches: u32, cap: u32, switches: impl Fn(u32) -> u32) -> Option<u32> {
    if batches == 0 {
        return Some(count);
    }
    let lowest = count.saturating_sub(batches * (cap - 1)).max(batches + 1);
    let highest = count.checked_sub((batches - 1) * (cap - 1) + 1)?;
    (lowest..=highest).min_by_key(|&target| (switches(target), Reverse(target)))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Target {
    orchard: u32,
    ironwood: u32,
}

const HEADROOM: u32 = 3;

impl Target {
    /// Sum the switch counts for every split of one to three new notes.
    /// Future values are unknown, so only use counts to rank candidates.
    fn growth_cost(self, held: &Held) -> u64 {
        let mut cost = 0;
        for added in 1..=HEADROOM {
            for o in 0..=added {
                let orchard = self.orchard.saturating_add(o).div_ceil(GROUP);
                let ironwood = held.ironwood_switches(self.ironwood, added - o);
                cost += u64::from(orchard + ironwood);
            }
        }
        cost
    }

    /// Extend only the final batch in each already selected pool. Keep
    /// one original note liquid in addition to each new batch output.
    fn buffered_targets(self, held: &Held) -> Vec<Target> {
        let spare = |count: u32, target: u32, cap: u32| {
            let reduction = count - target;
            let batches = reduction.div_ceil(cap - 1);
            let unused = batches * (cap - 1) - reduction;
            unused.min(target.saturating_sub(batches + 1))
        };
        let o = spare(
            held.orchard,
            self.orchard,
            CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3,
        );
        let i = spare(
            held.ironwood,
            self.ironwood,
            CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
        );
        let baseline = self.growth_cost(held);
        let mut ranked = Vec::new();
        for extra in 1..=HEADROOM {
            for from_orchard in extra.saturating_sub(i)..=extra.min(o) {
                let target = Target {
                    orchard: self.orchard - from_orchard,
                    ironwood: self.ironwood - (extra - from_orchard),
                };
                let cost = target.growth_cost(held);
                if cost < baseline {
                    ranked.push(((cost, extra), target));
                }
            }
        }
        ranked.sort_by_key(|&(score, _)| score);
        ranked.into_iter().map(|(_, target)| target).collect()
    }
}

/// Search only bounded transaction counts, independently of wallet size.
/// First avoid switches, then avoid current transactions. Within that budget
/// reduce future groups, then minimize today's actions and linked inputs.
fn recommended_target(held: &Held) -> Option<Target> {
    let &Held {
        orchard, ironwood, ..
    } = held;
    let (before, _) = held.switch_cost(Target { orchard, ironwood });
    if orchard <= GROUP && held.ironwood_switches(ironwood, 0) <= 1 {
        return None;
    }
    let mut best = None;
    for o in 0..=MAX_BATCHES.min(orchard / 2) {
        let cap = CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3;
        let Some(ot) = pool_target(orchard, o, cap, |n| n.div_ceil(GROUP)) else {
            continue;
        };
        for i in 0..=(MAX_BATCHES - o).min(ironwood / 2) {
            let cap = CONSOLIDATION_BATCH_INPUTS_MAX_SHARED;
            let Some(it) = pool_target(ironwood, i, cap, |n| held.ironwood_switches(n, 0)) else {
                continue;
            };
            let target = Target {
                orchard: ot,
                ironwood: it,
            };
            let (after, groups) = held.switch_cost(target);
            let inputs = (orchard - ot) + (ironwood - it) + o + i;
            let score = (after, o + i, groups, inputs + o, inputs);
            if after < before && best.as_ref().is_none_or(|(prev, _)| score < *prev) {
                best = Some((score, target));
            }
        }
    }
    best.map(|(_, target)| target)
}

/// Try increasing reductions in a single pool. Each full batch is
/// applied once, with its output kept out of subsequent batches.
fn fallback_target(
    pool: ShieldedPool,
    notes: &[ConsolidationCandidate],
    before: &PoolEstimate,
    marginal: u64,
    budget: u32,
) -> Option<u32> {
    if !before.can_reduce_switches() {
        return None;
    }
    let cap = max_inputs_per_batch_for_pool(pool, true);
    let mut remaining = notes.to_vec();
    // Reuse the planner's sort order across all candidate batch sizes.
    // The original indices still identify the notes when replaying the plan.
    remaining.sort_unstable_by_key(|n| (n.value_zatoshi, n.index));
    let mut outputs = Vec::new();
    for _ in 0..budget {
        for inputs in 2..=cap {
            // Reserve an original note, even when the remaining balance is small.
            if inputs as usize >= remaining.len() {
                return None;
            }
            let Some(plan) = (Shape { pool, inputs }).plan(&remaining, marginal) else {
                if inputs == cap {
                    return None;
                }
                continue;
            };
            let mut rest = remaining.clone();
            remove_spent_inputs(&mut rest, &plan);
            let output = plan.output_value_zatoshi;
            let combined = outputs.iter().copied().chain(std::iter::once(output));
            if PoolEstimate::new(pool, &rest, combined).improves_on(before) {
                return Some((rest.len() + outputs.len() + 1) as u32);
            }
            if inputs == cap {
                remaining = rest;
                outputs.push(output);
            }
        }
    }
    None
}

/// The live branch is checked separately by Home before showing this quote,
/// and resolved again before execution. A cold boot can already be on NU8
/// even if its activation is not pinned in the compiled schedule.
fn local_window(network: WalletNetwork, target: BlockHeight) -> bool {
    use crate::wallet::network::{highest_known_activation_before, RuntimeNetwork};
    let runtime = match network.activation_height(NetworkUpgrade::Nu8) {
        None if crate::wallet::network::RPC_UPGRADE_ALLOWLIST.contains(&NetworkUpgrade::Nu8)
            && network.is_nu_active(NetworkUpgrade::Nu7, target) =>
        {
            let Some(activation) = highest_known_activation_before(network, NetworkUpgrade::Nu8)
                .and_then(|floor| floor.checked_add(1))
            else {
                return false;
            };
            RuntimeNetwork::with_upgrade_activation(network, NetworkUpgrade::Nu8, activation.into())
        }
        _ => RuntimeNetwork::from_base(network),
    };
    in_window(&runtime, target)
}

fn in_window(network: &impl Parameters, target: BlockHeight) -> bool {
    let height = u32::from(target);
    height > 0
        && BranchId::for_height(network, target - 1) == BranchId::Nu8
        && BranchId::for_height(network, target) == BranchId::Nu8
        && !crate::wallet::network_upgrade::holds_transaction(network, height, height - 1)
}

pub(super) fn check_live_branch(resolved: &sync_engine::ResolvedSendNetwork) -> Result<(), String> {
    let required_end: BlockHeight = resolved
        .tip_height
        .checked_add(1 + crate::wallet::network_upgrade::BROADCAST_HOLD_BLOCKS)
        .ok_or(CHANGED)?
        .into();
    if resolved.payment.branch().raw() != u32::from(BranchId::Nu8)
        || resolved.payment.cap_expiry(required_end) < required_end
        || !in_window(
            &resolved.network,
            resolved.tip_height.saturating_add(1).into(),
        )
    {
        return Err(CHANGED.into());
    }
    Ok(())
}

pub(super) fn pending_change(
    db_path: &str,
    account: AccountUuid,
    target: BlockHeight,
    anchor: BlockHeight,
) -> Result<bool, String> {
    let conn = super::super::open_readonly_conn(db_path)?;
    for pool in ["orchard", "ironwood"] {
        // Internal outputs include those from already submitted consolidations.
        // Treat other pending change conservatively, too.
        let sql = format!(
            "SELECT EXISTS(
                SELECT 1 FROM {pool}_received_notes rn
                JOIN accounts a ON a.id = rn.account_id
                JOIN transactions t ON t.id_tx = rn.transaction_id
                WHERE a.uuid = ?1 AND rn.is_change = 1
                  AND (t.mined_height > ?2 OR (t.mined_height IS NULL
                       AND (t.expiry_height = 0 OR t.expiry_height >= ?3))))"
        );
        let found: bool = conn
            .query_row(
                &sql,
                rusqlite::params![
                    account.expose_uuid().as_bytes(),
                    u32::from(anchor),
                    u32::from(target)
                ],
                |row| row.get(0),
            )
            .map_err(|e| format!("Check pending consolidation outputs: {e}"))?;
        if found {
            return Ok(true);
        }
    }
    Ok(false)
}

fn eligible(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    spendable: &AuthoritativeSpendableNotes,
    prior: u32,
) -> Result<bool, String> {
    let target = BlockHeight::from(spendable.target_height);
    Ok(local_window(network, target)
        && !spendable.orchard_reserved
        && db
            .block_fully_scanned()
            .map_err(|e| e.to_string())?
            .is_some_and(|h| h.block_height() == target - 1)
        && (prior > 0 || !pending_change(db_path, account, target, spendable.anchor_height)?))
}

/// Order ties by outpoint, independently of SQL row order. Indices remain
/// local to this read and never cross the bridge.
fn prepare_notes(spendable: &mut AuthoritativeSpendableNotes, software: bool) {
    for notes in [&mut spendable.orchard, &mut spendable.ironwood] {
        // No device signs for one-time addresses, which a Vizor Vault can hold from
        // earlier versions. Filter before indexing so review and execution use the
        // same note set.
        notes.retain(|note| software || note.one_time_key_id().is_none());
        notes.sort_unstable_by(|a, b| {
            a.txid()
                .as_ref()
                .cmp(b.txid().as_ref())
                .then_with(|| a.output_index().cmp(&b.output_index()))
        });
    }
}

#[derive(Clone, Copy)]
struct Shape {
    pool: ShieldedPool,
    inputs: u32,
}

fn shapes(orchard: u32, ironwood: u32, target: Target) -> Vec<Shape> {
    let mut plan = Vec::new();
    for (pool, mut reduction) in [
        (ShieldedPool::Ironwood, ironwood - target.ironwood),
        (ShieldedPool::Orchard, orchard - target.orchard),
    ] {
        let max_inputs = max_inputs_per_batch_for_pool(pool, true);
        while reduction > 0 {
            let inputs = max_inputs.min(reduction + 1);
            plan.push(Shape { pool, inputs });
            reduction -= inputs - 1;
        }
    }
    plan
}

// The shape reproduces a partial final batch even after earlier inputs have
// been spent. Neither note IDs nor values need to leave the wallet.
impl Shape {
    /// Takes notes at one-time addresses first, then smallest first. After NU9 each
    /// of those addresses needs a switch of its own.
    fn plan(&self, remaining: &[ConsolidationCandidate], marginal: u64) -> Option<SingleBatchPlan> {
        let mut one_time_first = Vec::new();
        let remaining = if remaining.iter().any(|n| n.one_time_key.is_some()) {
            one_time_first.extend_from_slice(remaining);
            one_time_first
                .sort_unstable_by_key(|n| (n.one_time_key.is_none(), n.value_zatoshi, n.index));
            one_time_first.truncate(self.inputs as usize);
            &one_time_first
        } else {
            remaining
        };
        // Optional preparation must leave more value than it costs,
        // even when the individual notes clear the marginal dust rule.
        plan_single_consolidation_batch(
            remaining,
            self.inputs,
            marginal,
            self.pool == ShieldedPool::Orchard,
        )
        .filter(|p| p.input_indices.len() == self.inputs as usize && worthwhile_output(p))
    }

    fn header(&self) -> [u8; 2] {
        [
            u8::from(self.pool == ShieldedPool::Ironwood),
            self.inputs as u8,
        ]
    }

    fn read(token: &str, prior: usize) -> Result<Self, String> {
        if token.len() != History::token_len(prior) {
            return Err(CHANGED.into());
        }
        let mut header = [0u8; 2];
        hex::decode_to_slice(&token.as_bytes()[..4], &mut header).map_err(|_| CHANGED)?;
        let pool = match header[0] {
            0 => ShieldedPool::Orchard,
            1 => ShieldedPool::Ironwood,
            _ => return Err(CHANGED.into()),
        };
        let inputs = u32::from(header[1]);
        if !(2..=max_inputs_per_batch_for_pool(pool, true)).contains(&inputs) {
            return Err(CHANGED.into());
        }
        Ok(Self { pool, inputs })
    }
}

fn worthwhile_output(plan: &SingleBatchPlan) -> bool {
    plan.output_value_zatoshi > plan.fee_zatoshi
}

struct PreparedPlan {
    batches: Vec<PlannedBatch>,
    tokens: Vec<String>,
    // A continuation cannot re-estimate the already spent original notes.
    after: Option<Estimates>,
}

impl PreparedPlan {
    fn total_fee(&self) -> u64 {
        self.batches.iter().map(|b| b.plan.fee_zatoshi).sum()
    }

    fn fits_keystone_round(&self) -> bool {
        let actions = |pool| {
            self.batches
                .iter()
                .filter(|b| b.pool == pool)
                .map(|b| b.plan.actions_count)
                .sum()
        };
        super::super::tx_limits::keystone_consolidation_fits_one_round(
            self.batches.len() as u32,
            actions(ShieldedPool::Orchard),
            actions(ShieldedPool::Ironwood),
        )
    }
}

struct Quote<'a> {
    network: WalletNetwork,
    account: AccountUuid,
    spendable: &'a AuthoritativeSpendableNotes,
    orchard: Vec<ConsolidationCandidate>,
    ironwood: Vec<ConsolidationCandidate>,
    marginal: u64,
    before: std::cell::OnceCell<Estimates>,
}

impl<'a> Quote<'a> {
    fn new(
        network: WalletNetwork,
        account: AccountUuid,
        spendable: &'a mut AuthoritativeSpendableNotes,
        software: bool,
    ) -> Result<Self, String> {
        prepare_notes(spendable, software);
        let marginal = crate::wallet::fees::marginal_fee(&network, spendable.target_height.into());
        let mut orchard = to_candidates(&spendable.orchard)?;
        let mut ironwood = to_candidates(&spendable.ironwood)?;
        orchard.retain(|n| n.value_zatoshi > marginal);
        ironwood.retain(|n| n.value_zatoshi > marginal);
        Ok(Self {
            network,
            account,
            spendable,
            orchard,
            ironwood,
            marginal,
            before: std::cell::OnceCell::new(),
        })
    }

    fn before(&self) -> &Estimates {
        self.before
            .get_or_init(|| Estimates::new(&self.ironwood, &self.orchard, &[]))
    }

    fn alternative(
        &self,
        preferred: Target,
        preview: impl Fn(Target) -> Option<PreparedPlan>,
    ) -> Option<Target> {
        let o = self.orchard.len() as u32;
        let i = self.ironwood.len() as u32;
        let budget = shapes(o, i, preferred).len() as u32;
        // Preserve a valid preferred side. A fallback may use unneeded
        // batches from the other side, up to the shared review budget.
        let valid = |single: Target| single != preferred && preview(single).is_some();
        let orchard = if preferred.orchard < o
            && valid(Target {
                ironwood: i,
                ..preferred
            }) {
            preferred.orchard
        } else {
            fallback_target(
                ShieldedPool::Orchard,
                &self.orchard,
                &self.before().orchard,
                self.marginal,
                budget,
            )
            .unwrap_or(o)
        };
        let ironwood = if preferred.ironwood < i
            && valid(Target {
                orchard: o,
                ..preferred
            }) {
            preferred.ironwood
        } else {
            fallback_target(
                ShieldedPool::Ironwood,
                &self.ironwood,
                &self.before().ironwood,
                self.marginal,
                budget,
            )
            .unwrap_or(i)
        };
        if orchard == o && ironwood == i {
            return None;
        }
        let both = Target { orchard, ironwood };
        if shapes(o, i, both).len() <= budget as usize {
            return Some(both);
        }
        // Both fallback plans fit independently but not together.
        // Prefer fewer transactions, then fewer linked inputs and actions.
        [
            Target {
                orchard,
                ironwood: i,
            },
            Target {
                orchard: o,
                ironwood,
            },
        ]
        .into_iter()
        .min_by_key(|target| {
            let batches = shapes(o, i, *target).len();
            (
                batches,
                (o - target.orchard) + (i - target.ironwood),
                target.orchard < o,
            )
        })
    }

    fn select_plan(&self, held: &Held, keystone: bool) -> Option<(Target, PreparedPlan)> {
        let (o, i) = (held.orchard, held.ironwood);
        let preferred = recommended_target(held)?;
        if !self.before().can_reduce_switches() {
            return None;
        }
        let preview = |target: Target| {
            self.materialize(
                &shapes(o, i, target),
                target.orchard + target.ironwood,
                History::new(self.spendable.anchor_height),
            )
        };
        // Start with the fully validated recommendation or its fee-aware fallback.
        let (base, original) = preview(preferred).map(|p| (preferred, p)).or_else(|| {
            let target = self.alternative(preferred, preview)?;
            preview(target).map(|p| (target, p))
        })?;
        let after = original.after.as_ref()?;
        // More inputs could split a packed Keystone QR round. Only extend
        // plans that still fit a single request under conservative byte limits.
        if keystone && !original.fits_keystone_round() {
            return Some((base, original));
        }
        for target in base.buffered_targets(held) {
            let Some(plan) = preview(target) else {
                continue;
            };
            if keystone && !plan.fits_keystone_round() {
                continue;
            }
            if plan
                .after
                .as_ref()
                .is_some_and(|est| est.preserves_savings(after, self.marginal))
            {
                return Some((target, plan));
            }
        }
        Some((base, original))
    }

    fn materialize(
        &self,
        shapes: &[Shape],
        target: u32,
        mut history: History,
    ) -> Option<PreparedPlan> {
        let prior = history.batches.len() as u32;
        // A continuation has already spent part of the original set. Its
        // remaining input/fee commitments must still match the reviewed plan.
        let mut orchard = self.orchard.clone();
        let mut ironwood = self.ironwood.clone();
        let mut batches = Vec::new();
        let mut tokens = Vec::new();
        for (index, shape) in shapes.iter().enumerate() {
            let mut hash = Sha256::new();
            hash.update(b"Vizor NU9 preparation v2");
            let prefix = history.encode();
            hash.update(&prefix);
            hash.update([self.network as u8]);
            hash.update(self.account.expose_uuid().as_bytes());
            for n in [
                target,
                prior + index as u32,
                prior + shapes.len() as u32,
                orchard.len() as u32,
                ironwood.len() as u32,
            ] {
                hash.update(n.to_le_bytes());
            }
            hash.update(shape.header());
            let (remaining, source) = match shape.pool {
                ShieldedPool::Orchard => (&mut orchard, &self.spendable.orchard),
                ShieldedPool::Ironwood => (&mut ironwood, &self.spendable.ironwood),
                ShieldedPool::Sapling => return None,
            };
            let plan = shape.plan(remaining, self.marginal)?;
            hash.update(plan.fee_zatoshi.to_le_bytes());
            let inputs = plan
                .input_indices
                .iter()
                .map(|&id| {
                    let note = source.get(id as usize)?;
                    Some((
                        *note.txid().as_ref(),
                        note.output_index(),
                        note.note().value().inner(),
                    ))
                })
                .collect::<Option<Vec<_>>>()?;
            let id = batch_id(shape.pool, inputs, plan.output_value_zatoshi);
            hash.update(id);
            tokens.push(format!(
                "{}{}{}",
                hex::encode(shape.header()),
                hex::encode(hash.finalize()),
                hex::encode(prefix)
            ));
            history.batches.push(id);
            remove_spent_inputs(remaining, &plan);
            batches.push(PlannedBatch {
                pool: shape.pool,
                plan,
            });
        }
        let after = (prior == 0).then(|| Estimates::new(&ironwood, &orchard, &batches));
        if after
            .as_ref()
            .is_some_and(|estimate| !estimate.improves_on(self.before()))
        {
            return None;
        }
        let remaining = orchard.len() + ironwood.len();
        (remaining > 0 && remaining + prior as usize + batches.len() == target as usize).then_some(
            PreparedPlan {
                batches,
                tokens,
                after,
            },
        )
    }
}

pub(crate) fn get_nu9_preparation_status(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<(NoteConsolidationStatus, Vec<String>)>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let Some(target_height) = super::super::wallet_target_height(&db)?.map(BlockHeight::from)
    else {
        return Ok(None);
    };
    if !local_window(network, target_height) {
        return Ok(None);
    }
    let account = parse_account_uuid(account_uuid)?;
    let limits = tx_limits_for_account(&db, account)?;
    if limits.hardware_signer == Some(HardwareSignerKind::Unavailable) {
        return Ok(None);
    }
    let mut spendable = query_authoritative_consolidation_notes(&db, db_path, network, account)?;
    if BlockHeight::from(spendable.target_height) != target_height
        || !eligible(&db, db_path, network, account, &spendable, 0)?
    {
        return Ok(None);
    }
    let software = limits.hardware_signer.is_none();
    let quote = Quote::new(network, account, &mut spendable, software)?;
    // Without a device to approve on, switches are only worth saving for notes that
    // can't share one.
    if software && quote.ironwood.iter().all(|n| n.one_time_key.is_none()) {
        return Ok(None);
    }
    let held = Held::new(
        to_u32(quote.orchard.len(), "Orchard count")?,
        &quote.ironwood,
    )?;
    let (o, i) = (held.orchard, held.ironwood);
    let total = o.checked_add(i).ok_or("Total note count overflow")?;
    let Some((target, plan)) = quote.select_plan(&held, limits.is_keystone()) else {
        return Ok(None);
    };
    // Every Ironwood transaction takes one-time notes first, so without one of those the
    // plan leaves them all out.
    if software && plan.batches.iter().all(|b| b.pool != ShieldedPool::Ironwood) {
        return Ok(None);
    }
    let target_notes_max = target.orchard + target.ironwood;
    let pool = plan.batches[0].pool;
    Ok(Some((
        NoteConsolidationStatus {
            spendable_note_count: total,
            orchard_spendable_note_count: o,
            ironwood_spendable_note_count: i,
            tx_actions_count_max: effective_status_actions_max(
                limits,
                o as usize,
                i as usize,
                network,
                target_height,
            ),
            target_notes_max,
            max_inputs_per_batch: max_inputs_per_batch_for_pool(pool, true),
            batches_needed_count: plan.batches.len() as u32,
            notes_to_consolidate_count: total - target_notes_max + plan.batches.len() as u32,
            estimated_total_fee_zatoshi: plan.total_fee(),
            can_consolidate: true,
            pool_name: pool_name_str(Some(pool)).to_string(),
        },
        plan.tokens,
    )))
}

pub(super) fn approved_batches(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    spendable: &mut AuthoritativeSpendableNotes,
    prior: u32,
    target: Option<u32>,
    approval: &[String],
) -> Result<Vec<PlannedBatch>, String> {
    let target = target.ok_or(CHANGED)?;
    if approval.is_empty()
        || approval.len() > MAX_BATCHES.saturating_sub(prior) as usize
        || !eligible(db, db_path, network, account, spendable, prior)?
    {
        return Err(CHANGED.into());
    }
    let shapes = approval
        .iter()
        .enumerate()
        .map(|(i, token)| Shape::read(token, prior as usize + i))
        .collect::<Result<Vec<_>, _>>()?;
    let history = History::read(&approval[0])?;
    history.exclude_confirmed(db_path, account, spendable)?;
    let software = tx_limits_for_account(db, account)?
        .hardware_signer
        .is_none();
    let plan = Quote::new(network, account, spendable, software)?
        .materialize(&shapes, target, history)
        .ok_or(CHANGED)?;
    if plan.tokens != approval {
        return Err(CHANGED.into());
    }
    Ok(plan.batches)
}
#[cfg(test)]
mod tests {
    use super::*;
    use zakura_one_time_ivk::{KeyId, Purpose};

    /// An account without notes at one-time addresses.
    fn held(orchard: u32, ironwood: u32) -> Held {
        Held {
            orchard,
            ironwood,
            one_time: vec![0],
        }
    }

    #[test]
    fn check_half_fee_guard_after_input_selection() {
        // Real wallet selection may exclude small notes before this guard.
        for (value, expected) in [(1_999, false), (2_000, false), (2_001, true)] {
            let notes: Vec<_> = (0..12)
                .map(|index| ConsolidationCandidate {
                    index,
                    value_zatoshi: value,
                    one_time_key: None,
                })
                .collect();
            let plan = plan_single_consolidation_batch(&notes, 12, 1_000, false).unwrap();
            assert_eq!(worthwhile_output(&plan), expected);
        }
    }

    #[test]
    fn only_reduce_pools_that_need_multiple_switches() {
        for (o, i) in [(0, 0), (0, 10), (10, 0), (10, 10)] {
            assert_eq!(recommended_target(&held(o, i)), None);
        }
        for (o, i, ot, it, batches) in [
            (0, 11, 0, 10, 1),
            (0, 25, 0, 10, 1),
            (0, 26, 0, 10, 2),
            (0, 40, 0, 10, 2),
            (0, 41, 0, 10, 3),
            (0, 100, 0, 10, 6),
            (11, 0, 10, 0, 1),
            (24, 0, 10, 0, 1),
            (25, 0, 10, 0, 2),
            (9, 31, 9, 10, 2),
            (31, 9, 10, 9, 2),
            (11, 11, 10, 10, 2),
            (35, 21, 10, 10, 3),
        ] {
            let target = recommended_target(&held(o, i)).unwrap();
            assert_eq!((target.orchard, target.ironwood), (ot, it));
            assert_eq!(shapes(o, i, target).len(), batches);
        }
    }

    #[test]
    fn every_one_time_address_takes_a_switch_of_its_own() {
        // The ordinary notes, the address of each one-time note, and the plan.
        for (own, one_time, expected) in [
            (5, &[0, 1, 2, 3, 4][..], Some((6, 1))),
            (3, &[0, 1, 2, 3, 4, 5, 6], Some((4, 1))),
            (10, &[0], Some((10, 1))),
            // Combining only one of the two would save nothing.
            (10, &[0, 0], Some((10, 1))),
            (2, &[0], Some((2, 1))),
            (1, &[0], None),
            (0, &[0, 1], None),
            (0, &[0, 1, 2], Some((2, 1))),
            (10, &[], None),
            // One address takes a switch for every ten notes.
            (0, &[0; 21], Some((11, 1))),
        ] {
            let keys = one_time
                .iter()
                .map(|&i| Some(KeyId::new(Purpose::Receive, i)));
            let notes: Vec<_> = (0..)
                .zip(std::iter::repeat_n(None, own).chain(keys))
                .map(|(index, one_time_key)| ConsolidationCandidate {
                    index,
                    value_zatoshi: 1_000_000,
                    one_time_key,
                })
                .collect();
            let held = Held::new(0, &notes).unwrap();
            let plan = recommended_target(&held).map(|target| {
                let batches = shapes(0, held.ironwood, target).len();
                (target.ironwood, batches)
            });
            assert_eq!(
                plan, expected,
                "{own} ordinary notes, one-time notes at {one_time:?}"
            );
        }
    }

    #[test]
    fn headroom_shares_three_inputs_across_pools_without_extra_batches() {
        let base = recommended_target(&held(21, 26)).unwrap();
        assert_eq!((base.orchard, base.ironwood), (10, 10));
        // Both pools get room for a new note.
        let best = base.buffered_targets(&held(21, 26))[0];
        assert_eq!(best.orchard + best.ironwood, 17);
        assert!(best.orchard < 10 && best.ironwood < 10);
        // Only a pool that is consolidated anyway gets room.
        let one = recommended_target(&held(10, 21))
            .unwrap()
            .buffered_targets(&held(10, 21))[0];
        assert_eq!((one.orchard, one.ironwood), (10, 7));
        // A full batch has none to give.
        assert!(recommended_target(&held(0, 25))
            .unwrap()
            .buffered_targets(&held(0, 25))
            .is_empty());
        for (o, i) in [(21, 26), (26, 21), (35, 21), (0, 51), (500, 500)] {
            let base = recommended_target(&held(o, i)).unwrap();
            let original = shapes(o, i, base);
            for target in base.buffered_targets(&held(o, i)) {
                let extra = base.orchard - target.orchard + base.ironwood - target.ironwood;
                assert!((1..=3).contains(&extra));
                assert!(target.growth_cost(&held(o, i)) < base.growth_cost(&held(o, i)));
                let plan = shapes(o, i, target);
                assert_eq!(plan.len(), original.len());
                let mut left = [o, i];
                for (new, old) in plan.iter().zip(&original) {
                    assert_eq!(new.pool, old.pool);
                    assert!(new.inputs >= old.inputs);
                    left[usize::from(new.pool == ShieldedPool::Ironwood)] -= new.inputs;
                }
                assert!(o == 0 || left[0] > 0);
                assert!(i == 0 || left[1] > 0);
            }
        }
    }

    #[test]
    fn fallback_matches_the_first_valid_replayed_plan_within_budget() {
        for pool in [ShieldedPool::Orchard, ShieldedPool::Ironwood] {
            for count in [21, 26, 35, 55, 85] {
                let notes: Vec<_> = (0..count)
                    .map(|index| ConsolidationCandidate {
                        index,
                        value_zatoshi: [6_000, 100_000, 13_100, 15_500, 45_000][index as usize % 5],
                        one_time_key: None,
                    })
                    .collect();
                let before = PoolEstimate::new(pool, &notes, std::iter::empty());
                let counts = |n| match pool {
                    ShieldedPool::Ironwood => (0, n),
                    _ => (n, 0),
                };
                let (o, i) = counts(count);
                for budget in 0..=4 {
                    let expected = (1..count).rev().find(|&target| {
                        let (orchard, ironwood) = counts(target);
                        let plan = shapes(o, i, Target { orchard, ironwood });
                        if plan.len() > budget as usize {
                            return false;
                        }
                        let mut remaining = notes.clone();
                        let mut outputs = Vec::new();
                        for shape in plan {
                            let Some(batch) = shape.plan(&remaining, 1_000) else {
                                return false;
                            };
                            remove_spent_inputs(&mut remaining, &batch);
                            outputs.push(batch.output_value_zatoshi);
                        }
                        !remaining.is_empty()
                            && PoolEstimate::new(pool, &remaining, outputs.into_iter())
                                .improves_on(&before)
                    });
                    assert_eq!(
                        fallback_target(pool, &notes, &before, 1_000, budget),
                        expected,
                        "{pool:?}, count={count}, budget={budget}"
                    );
                }
            }
        }
    }

    #[test]
    fn bounded_to_a_disjoint_wave_with_liquidity() {
        for o in [0, 1, 21, 150, 301, 303, 500, 1024, 50_000] {
            for i in [0, 1, 20, 36, 159, 301, 499, 500, 512, 750, 50_000] {
                let Some(target) = recommended_target(&held(o, i)) else {
                    assert!(o.max(i) <= GROUP);
                    continue;
                };
                let all = Target {
                    orchard: o,
                    ironwood: i,
                };
                assert!(held(o, i).switch_cost(target).0 < held(o, i).switch_cost(all).0);
                let plan = shapes(o, i, target);
                assert!(plan.len() <= MAX_BATCHES as usize);
                let mut remaining = [o, i];
                for batch in plan {
                    assert!((2..=max_inputs_per_batch_for_pool(batch.pool, true))
                        .contains(&batch.inputs));
                    remaining[usize::from(batch.pool == ShieldedPool::Ironwood)] -= batch.inputs;
                }
                assert!(remaining[0] + remaining[1] > 0);
            }
        }
    }

    #[test]
    fn current_and_target_must_both_be_nu8() {
        let network = WalletNetwork::Test;
        let activation = network.activation_height(NetworkUpgrade::Nu8).unwrap();
        assert!(!local_window(network, activation - 1));
        assert!(!local_window(network, activation));
        assert!(local_window(network, activation + 1));
        let mut live = sync_engine::ResolvedSendNetwork {
            network: crate::wallet::network::RuntimeNetwork::from_base(network),
            payment: BranchId::Nu8.into(),
            tip_height: activation.into(),
            skipped_pending: None,
        };
        assert!(check_live_branch(&live).is_ok());
        for (branch, next, accepted) in [
            (0x12345678, 30, false),
            (u32::from(BranchId::Nu8), 11, false),
            (u32::from(BranchId::Nu8), 12, true),
        ] {
            let tip = u64::from(live.tip_height);
            let info = zcash_client_backend::proto::service::LightdInfo {
                chain_name: "test".into(),
                block_height: tip,
                consensus_branch_id: format!("{branch:08x}"),
                upgrade_height: tip + next,
                ..Default::default()
            };
            live.payment = info.payment_branch(&network, activation).unwrap();
            assert_eq!(check_live_branch(&live).is_ok(), accepted);
        }
        live.payment = BranchId::Nu7.into();
        assert!(check_live_branch(&live).is_err());
        live.payment = BranchId::Nu8.into();
        live.tip_height -= 1;
        assert!(check_live_branch(&live).is_err());
    }
}
