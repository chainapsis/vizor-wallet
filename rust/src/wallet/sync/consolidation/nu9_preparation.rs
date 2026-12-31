//! Optional NU8 preparation. The group sizes below are a planning heuristic
//! for NU9, never consensus rules, transaction limits or a future fee quote.
mod continuation;
mod estimate;

use super::*;
use crate::wallet::keys::HardwareSignerKind;
use continuation::{batch_id, History};
use estimate::{Estimates, PoolEstimate};
use sha2::{Digest, Sha256};

const GROUP: u32 = 10;
const MAX_BATCHES: u32 = 32;
pub(super) const CHANGED: &str = "NU9 preparation plan changed";

/// Up to two groups from either pool and three together per switch. An
/// Orchard-only switch also needs a group for the Ironwood output.
fn switch_cost(orchard: u32, ironwood: u32) -> (u32, u32) {
    let o = orchard.div_ceil(GROUP);
    let i = ironwood.div_ceil(GROUP).max(1);
    let switches = o.div_ceil(2).max(i.div_ceil(2)).max((o + i).div_ceil(3));
    (switches, o + i.max(switches))
}

/// Leave as many inputs untouched as fit in the lowest reachable number
/// of groups. Reserve at least one liquid note in each affected pool.
fn pool_target(count: u32, batches: u32, cap: u32) -> Option<u32> {
    if batches == 0 {
        return Some(count);
    }
    let lowest = count.saturating_sub(batches * (cap - 1)).max(batches + 1);
    let target = lowest.div_ceil(GROUP).saturating_mul(GROUP).min(count);
    ((count - target).div_ceil(cap - 1) == batches).then_some(target)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Target {
    orchard: u32,
    ironwood: u32,
}

const HEADROOM: u32 = 3;

impl Target {
    /// Sum the switch counts for every split of one to three new notes.
    /// Each split gets one vote under both mixed and separate switches.
    /// Future values are unknown, so only use counts to rank candidates.
    fn growth_cost(self) -> u64 {
        let mut cost = 0;
        for added in 1..=HEADROOM {
            for o in 0..=added {
                let orchard = self.orchard.saturating_add(o);
                let ironwood = self.ironwood.saturating_add(added - o);
                let mixed = switch_cost(orchard, ironwood).0;
                let separate = orchard.div_ceil(2 * GROUP) + ironwood.div_ceil(2 * GROUP);
                cost += u64::from(mixed) + u64::from(separate);
            }
        }
        cost
    }

    /// Extend only the final batch in each already selected pool. Keep
    /// one original note liquid in addition to each new batch output.
    fn buffered_targets(self, orchard: u32, ironwood: u32) -> Vec<Target> {
        let spare = |count: u32, target: u32, cap: u32| {
            let reduction = count - target;
            let batches = reduction.div_ceil(cap - 1);
            let unused = batches * (cap - 1) - reduction;
            unused.min(target.saturating_sub(batches + 1))
        };
        let o = spare(
            orchard,
            self.orchard,
            CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3,
        );
        let i = spare(
            ironwood,
            self.ironwood,
            CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
        );
        let baseline = self.growth_cost();
        let mut ranked = Vec::new();
        for extra in 1..=HEADROOM {
            for from_orchard in extra.saturating_sub(i)..=extra.min(o) {
                let target = Target {
                    orchard: self.orchard - from_orchard,
                    ironwood: self.ironwood - (extra - from_orchard),
                };
                let cost = target.growth_cost();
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
fn recommended_target(orchard: u32, ironwood: u32) -> Option<Target> {
    let (before, _) = switch_cost(orchard, ironwood);
    if before <= 1 {
        return None;
    }
    let mut best = None;
    for o in 0..=MAX_BATCHES.min(orchard / 2) {
        let Some(ot) = pool_target(orchard, o, CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3) else {
            continue;
        };
        for i in 0..=(MAX_BATCHES - o).min(ironwood / 2) {
            let Some(it) = pool_target(ironwood, i, CONSOLIDATION_BATCH_INPUTS_MAX_SHARED) else {
                continue;
            };
            let (after, groups) = switch_cost(ot, it);
            let inputs = (orchard - ot) + (ironwood - it) + o + i;
            let score = (after, o + i, groups, inputs + o, inputs);
            if after < before && best.as_ref().is_none_or(|(prev, _)| score < *prev) {
                best = Some((
                    score,
                    Target {
                        orchard: ot,
                        ironwood: it,
                    },
                ));
            }
        }
    }
    best.map(|(_, target)| target)
}

/// All reductions reachable with full batches followed by one partial or
/// full batch. Leave one original note untouched in each affected pool.
fn reductions(count: u32, batches: u32, cap: u32) -> std::ops::RangeInclusive<u32> {
    if batches == 0 {
        return 0..=0;
    }
    let min = (batches - 1) * (cap - 1) + 1;
    let max = (batches * (cap - 1)).min(count.saturating_sub(batches + 1));
    min..=max
}

/// Enumerate one transaction count at a time, cheapest input sets first.
/// Group counts alone cannot rule out an improvement after fees.
fn alternatives(orchard: u32, ironwood: u32, preferred: Target, batches: u32) -> Vec<Target> {
    let mut candidates = Vec::new();
    for orchard_batches in 0..=batches {
        let ironwood_batches = batches - orchard_batches;
        for orchard_drop in reductions(
            orchard,
            orchard_batches,
            CONSOLIDATION_BATCH_INPUTS_MAX_ORCHARD_V3,
        ) {
            for ironwood_drop in reductions(
                ironwood,
                ironwood_batches,
                CONSOLIDATION_BATCH_INPUTS_MAX_SHARED,
            ) {
                let target = Target {
                    orchard: orchard - orchard_drop,
                    ironwood: ironwood - ironwood_drop,
                };
                if target == preferred {
                    continue;
                }
                // Each Orchard batch pays for one additional change action.
                let inputs = orchard_drop + ironwood_drop + batches;
                candidates.push(((inputs, inputs + orchard_batches), target));
            }
        }
    }
    candidates.sort_by_key(|&(score, _)| score);
    candidates.into_iter().map(|(_, t)| t).collect()
}

/// For a given pool, every plan consists of a shared prefix of full
/// batches and at most one smaller last batch. Compute each possible
/// reduction once, without signing tokens or a cross-product of note sets.
struct PoolOptions {
    pool: ShieldedPool,
    remaining: Vec<ConsolidationCandidate>,
    outputs: Vec<u64>,
    estimates: Vec<Option<PoolEstimate>>,
}

impl PoolOptions {
    fn new(pool: ShieldedPool, notes: &[ConsolidationCandidate]) -> Self {
        let original = PoolEstimate::new(pool, notes.iter().map(|n| n.value_zatoshi));
        // Each batch planner sorts by this same key. Keep the shared
        // prefix ordered so subsequent sorts are linear.
        let mut remaining = notes.to_vec();
        remaining.sort_unstable_by_key(|n| (n.value_zatoshi, n.index));
        Self {
            pool,
            remaining,
            outputs: Vec::new(),
            estimates: vec![Some(original)],
        }
    }

    fn extend(&mut self, marginal: u64) {
        let cap = max_inputs_per_batch_for_pool(self.pool, true);
        // Leave one original note untouched. If the full batch is invalid,
        // later transaction counts cannot use this prefix.
        for inputs in 2..=cap {
            if inputs as usize >= self.remaining.len() {
                self.remaining.clear();
                break;
            }
            let shape = Shape {
                pool: self.pool,
                inputs,
            };
            let Some(plan) = shape.plan(&self.remaining, marginal) else {
                self.estimates.push(None);
                if inputs == cap {
                    self.remaining.clear();
                }
                continue;
            };
            let mut remaining = self.remaining.clone();
            remove_spent_inputs(&mut remaining, &plan);
            let output = plan.output_value_zatoshi;
            let amounts = remaining
                .iter()
                .map(|n| n.value_zatoshi)
                .chain(self.outputs.iter().copied())
                .chain(std::iter::once(output));
            self.estimates
                .push(Some(PoolEstimate::new(self.pool, amounts)));
            if inputs == cap {
                self.remaining = remaining;
                self.outputs.push(output);
            }
        }
    }

    fn get(&self, reduction: u32) -> Option<&PoolEstimate> {
        self.estimates.get(reduction as usize)?.as_ref()
    }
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
fn prepare_notes(spendable: &mut AuthoritativeSpendableNotes) {
    for notes in [&mut spendable.orchard, &mut spendable.ironwood] {
        // A key switch moves each swap receive/refund key's notes in a proof
        // of its own, which the group counts here don't model. Filter before
        // indexing for both review and execution, only in this flow.
        notes.retain(|note| note.one_time_key_id().is_none());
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
    fn plan(&self, remaining: &[ConsolidationCandidate], marginal: u64) -> Option<SingleBatchPlan> {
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
    ) -> Result<Self, String> {
        prepare_notes(spendable);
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

    fn alternative(&self, preferred: Target, budget: u32) -> Option<Target> {
        let mut orchard = PoolOptions::new(ShieldedPool::Orchard, &self.orchard);
        let mut ironwood = PoolOptions::new(ShieldedPool::Ironwood, &self.ironwood);
        let o = self.orchard.len() as u32;
        let i = self.ironwood.len() as u32;
        for batches in 1..=budget {
            orchard.extend(self.marginal);
            ironwood.extend(self.marginal);
            for target in alternatives(o, i, preferred, batches) {
                let Some(oe) = orchard.get(o - target.orchard) else {
                    continue;
                };
                let Some(ie) = ironwood.get(i - target.ironwood) else {
                    continue;
                };
                if self.before().improved_by(ie, oe) {
                    return Some(target);
                }
            }
        }
        None
    }

    fn select_plan(&self, o: u32, i: u32, keystone: bool) -> Option<(Target, PreparedPlan)> {
        let preferred = recommended_target(o, i)?;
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
            let budget = shapes(o, i, preferred).len() as u32;
            let target = self.alternative(preferred, budget)?;
            preview(target).map(|p| (target, p))
        })?;
        let after = original.after.as_ref()?;
        // More inputs could split a packed Keystone QR round. Only extend
        // plans that still fit a single request under conservative byte limits.
        if keystone && !original.fits_keystone_round() {
            return Some((base, original));
        }
        for target in base.buffered_targets(o, i) {
            let Some(plan) = preview(target) else {
                continue;
            };
            if keystone && !plan.fits_keystone_round() {
                continue;
            }
            let extra_fee = plan.total_fee().saturating_sub(original.total_fee());
            if plan
                .after
                .as_ref()
                .is_some_and(|est| est.preserves_savings(after, extra_fee))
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
    let quote = Quote::new(network, account, &mut spendable)?;
    let o = to_u32(quote.orchard.len(), "Orchard count")?;
    let i = to_u32(quote.ironwood.len(), "Ironwood count")?;
    let total = o.checked_add(i).ok_or("Total note count overflow")?;
    let Some((target, plan)) = quote.select_plan(o, i, limits.is_keystone()) else {
        return Ok(None);
    };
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
    let plan = Quote::new(network, account, spendable)?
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

    #[test]
    fn check_half_fee_guard_after_input_selection() {
        // Real wallet selection may exclude small notes before this guard.
        for (value, expected) in [(1_999, false), (2_000, false), (2_001, true)] {
            let notes: Vec<_> = (0..12)
                .map(|index| ConsolidationCandidate {
                    index,
                    value_zatoshi: value,
                })
                .collect();
            let plan = plan_single_consolidation_batch(&notes, 12, 1_000, false).unwrap();
            assert_eq!(worthwhile_output(&plan), expected);
        }
    }

    #[test]
    fn skip_if_one_switch_already_fits_including_mixed_pools() {
        for (o, i) in [(0, 0), (0, 20), (20, 0), (20, 10), (10, 20), (11, 10)] {
            assert_eq!(recommended_target(o, i), None);
        }
        for (o, i, ot, it, batches) in [
            (0, 21, 0, 10, 1),
            (0, 25, 0, 10, 1),
            (0, 26, 0, 20, 1),
            (0, 35, 0, 20, 1),
            (0, 36, 0, 10, 2),
            (0, 40, 0, 10, 2),
            (0, 50, 0, 20, 2),
            (0, 80, 0, 20, 4),
            (0, 100, 0, 10, 6),
            (21, 0, 10, 0, 1),
            (24, 0, 10, 0, 1),
            (25, 0, 20, 0, 1),
            (11, 11, 11, 10, 1),
            (11, 20, 10, 20, 1),
            (20, 20, 20, 10, 1),
            (19, 31, 10, 20, 2),
            (35, 21, 10, 10, 3),
        ] {
            let target = recommended_target(o, i).unwrap();
            assert_eq!((target.orchard, target.ironwood), (ot, it));
            assert_eq!(shapes(o, i, target).len(), batches);
        }
    }

    #[test]
    fn headroom_shares_three_inputs_across_pools_without_extra_batches() {
        let mixed = recommended_target(21, 26).unwrap();
        assert_eq!((mixed.orchard, mixed.ironwood), (10, 20));
        let best = mixed.buffered_targets(21, 26)[0];
        assert_eq!((best.orchard, best.ironwood), (9, 18));
        // Neither split of a single new note increases the switch count.
        assert_eq!(switch_cost(10, 18).0, 1);
        assert_eq!(switch_cost(9, 19).0, 1);
        for (o, i) in [(21, 26), (26, 21), (35, 21), (0, 51), (500, 500)] {
            let base = recommended_target(o, i).unwrap();
            let original = shapes(o, i, base);
            for target in base.buffered_targets(o, i) {
                let extra = base.orchard - target.orchard + base.ironwood - target.ironwood;
                assert!((1..=3).contains(&extra));
                assert!(target.growth_cost() < base.growth_cost());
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
    fn alternatives_keep_the_batch_budget_and_reserve_and_try_fewer_inputs_first() {
        for (o, i) in [(0, 26), (26, 0), (11, 11), (19, 31), (35, 21), (500, 500)] {
            let preferred = recommended_target(o, i).unwrap();
            let budget = shapes(o, i, preferred).len();
            let targets = alternatives(o, i, preferred, budget as u32);
            assert!(!targets.is_empty());
            if (o, i) == (500, 500) {
                assert!(targets.len() > 32);
            }
            let mut previous = (0, 0);
            for target in targets {
                assert_ne!(target, preferred);
                let plan = shapes(o, i, target);
                assert_eq!(plan.len(), budget);
                let mut remaining = [o, i];
                let mut actions = 0;
                for batch in plan {
                    remaining[usize::from(batch.pool == ShieldedPool::Ironwood)] -= batch.inputs;
                    actions += consolidation_batch_actions_count(
                        batch.inputs,
                        batch.pool == ShieldedPool::Orchard,
                    )
                    .unwrap();
                }
                assert!(o == 0 || remaining[0] > 0);
                assert!(i == 0 || remaining[1] > 0);
                let inputs = o + i - remaining.iter().sum::<u32>();
                assert!(previous <= (inputs, actions));
                previous = (inputs, actions);
            }
        }
    }

    #[test]
    fn cached_reductions_match_replaying_each_plan() {
        let notes: Vec<_> = (0..55)
            .map(|index| ConsolidationCandidate {
                index,
                value_zatoshi: [1_001, 100_000, 13_100, 15_500, 45_000][index as usize % 5],
            })
            .collect();
        for pool in [ShieldedPool::Orchard, ShieldedPool::Ironwood] {
            let counts = |n| {
                if pool == ShieldedPool::Orchard {
                    (n, 0)
                } else {
                    (0, n)
                }
            };
            let (o, i) = counts(notes.len() as u32);
            let mut cached = PoolOptions::new(pool, &notes);
            for _ in 0..4 {
                cached.extend(1_000);
            }
            for drop in 0..=o + i {
                let (orchard, ironwood) = counts(o + i - drop);
                let mut remaining = notes.clone();
                let mut outputs = Vec::new();
                let valid = shapes(o, i, Target { orchard, ironwood })
                    .iter()
                    .all(|shape| {
                        let Some(plan) = shape.plan(&remaining, 1_000) else {
                            return false;
                        };
                        remove_spent_inputs(&mut remaining, &plan);
                        outputs.push(plan.output_value_zatoshi);
                        !remaining.is_empty()
                    });
                let expected = valid.then(|| {
                    PoolEstimate::new(
                        pool,
                        remaining.iter().map(|n| n.value_zatoshi).chain(outputs),
                    )
                });
                assert_eq!(
                    cached.get(drop),
                    expected.as_ref(),
                    "{pool:?} reduction {drop}"
                );
            }
        }
    }

    #[test]
    fn bounded_to_a_disjoint_wave_with_liquidity() {
        for o in [0, 1, 21, 150, 301, 303, 500, 1024, 50_000] {
            for i in [0, 1, 20, 36, 159, 301, 499, 500, 512, 750, 50_000] {
                let Some(target) = recommended_target(o, i) else {
                    assert!(switch_cost(o, i).0 <= 1);
                    continue;
                };
                assert!(switch_cost(target.orchard, target.ironwood).0 < switch_cost(o, i).0);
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
