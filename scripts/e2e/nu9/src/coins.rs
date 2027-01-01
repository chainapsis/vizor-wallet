//! Shield the mined withdrawal into a fresh Ironwood account, then spend
//! one restored note to a second PQ transparent receiver with shielded change.
use super::{
    operations::transparent_key,
    scan::{ACTIVATION, Fork, RECIPIENT, SHIELDED, Seed, Wallet, keys},
    withdrawal_value,
};
use anyhow::{Context, Result, ensure};

use secrecy::ExposeSecret;
use tonic::transport::Channel;
use transparent::{bundle::OutPoint, pq::ParameterSet};
use zakura_pq_keys::{PqKeyPolicy, SeedPqSigner};
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    data_api::wallet::ConfirmationsPolicy,
    pq_shielded::{self, CoinSigner, IronwoodReceiver, Payment, Proposal},
    pq_transparent::payment::{PaymentAmount, SelectedCoin},
};
use zcash_client_sqlite::AccountUuid;
use zcash_keys::address::UnifiedAddress;
use zcash_primitives::transaction::{Transaction, pq::pczt::KeyOrigin, v7::PqTxOut};
use zcash_protocol::{
    TxId,
    consensus::{BlockHeight, NetworkConstants, NetworkType},
    value::Zatoshis,
};

pub const PUBLIC_AMOUNT: u64 = 100_000;

#[derive(Clone, Copy, PartialEq)]
pub enum Step {
    Shield,
    Unshield,
}

impl Step {
    // Both shielded outputs and the later change belong to the fresh account.
    // The coin signer below belongs to the withdrawal account.
    pub fn sender(self) -> u32 {
        SHIELDED
    }

    pub fn propose(
        self,
        seed: &Seed,
        wallet: &Wallet,
        withdrawal: &Transaction,
    ) -> Result<Proposal<AccountUuid>> {
        let network = NetworkType::Test;
        let quote = match self {
            Self::Shield => {
                let value = Zatoshis::from_u64(withdrawal_value(seed, withdrawal)?)?;
                let key = transparent_key(seed, 0)?;
                let fingerprint =
                    zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
                        .context("Invalid fixture seed")?;
                let policy = PqKeyPolicy::first_slice();
                let coin = SelectedCoin::PqTransparent {
                    outpoint: OutPoint::new(*withdrawal.txid().as_ref(), 0),
                    coin: PqTxOut::new(value, ParameterSet::Bonsai, *key.receiver.commitment()),
                    public_key: key.public_key,
                    origin: KeyOrigin::new(
                        fingerprint.to_bytes(),
                        333,
                        vec![network.coin_type(), RECIPIENT, 0, 0],
                        policy.scheme.code(),
                        policy.profile.code(),
                    ),
                };
                let plan = pq_shielded::plan_shielding(
                    network,
                    &[(coin, withdrawal.clone())],
                    PaymentAmount::Max,
                    CoinSigner::Software,
                )
                .map_err(|e| anyhow::anyhow!("Invalid shielding plan: {e:?}"))?;
                let to = IronwoodReceiver::from_keys(&keys(seed, SHIELDED)?, 0)
                    .context("Missing Ironwood address")?;
                let address =
                    UnifiedAddress::from_receivers(Some(to.address()), None, None, None, None)
                        .context("Invalid payment address")?
                        .to_zcash_address(network);
                let half = Zatoshis::from_u64(u64::from(plan.amount()) / 2)?;
                plan.propose(
                    &wallet.db,
                    &Fork,
                    wallet.account,
                    Some(Payment::without_memo(address, half)),
                    ConfirmationsPolicy::MIN,
                )?
            }
            Self::Unshield => {
                let address = transparent_key(seed, 1)?.address.parse()?;
                let payment = Payment::without_memo(address, Zatoshis::from_u64(PUBLIC_AMOUNT)?);
                pq_shielded::propose(
                    &wallet.db,
                    &Fork,
                    wallet.account,
                    pq_shielded::Request::IronwoodPayment(vec![payment]),
                    ConfirmationsPolicy::MIN,
                )?
            }
        };
        ensure!(
            quote.terms().inputs().len() == if self == Self::Shield { 0 } else { 1 },
            "Unexpected Ironwood inputs"
        );
        Ok(quote)
    }

    pub async fn create(
        self,
        seed: &Seed,
        channel: Channel,
        wallet: &mut Wallet,
        quote: &Proposal<AccountUuid>,
    ) -> Result<TxId> {
        let params = Fork;
        let tree = crate::operations::tree(channel, wallet, Pool::Ironwood).await?;
        let keys = keys(seed, self.sender())?;
        if self == Self::Unshield {
            return Ok(pq_shielded::create(
                &mut wallet.db,
                &params,
                &keys,
                quote,
                Some(&tree),
                None,
            )?);
        }

        let mut signer = SeedPqSigner::new(seed, &params, BlockHeight::from_u32(ACTIVATION))
            .map_err(|_| anyhow::anyhow!("Missing demo signer"))?;
        Ok(pq_shielded::create_with_signer(
            &mut wallet.db,
            &params,
            &keys,
            quote,
            Some(&tree),
            None,
            |payment, effects| pq_shielded::sign_coins(payment, effects, |_| None, &mut signer),
        )?)
    }
}
