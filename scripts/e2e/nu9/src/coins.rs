//! Shield the mined withdrawal into a fresh Ironwood account, then spend
//! both restored notes to a second PQ transparent receiver with shielded change.
use super::{
    operations::transparent_key,
    scan::{ACTIVATION, Fork, RECIPIENT, SHIELDED, Seed, Wallet, keys},
    withdrawal_value,
};
use anyhow::{Context, Result, ensure};

use tonic::transport::Channel;
use transparent::pq::{ParameterSet, output::SIGNING_CONTEXT, single_key};

use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    data_api::wallet::ConfirmationsPolicy,
    pq_shielded::{self, Funding, IronwoodPayment, IronwoodReceiver, Proposal},
};
use zcash_client_sqlite::AccountUuid;
use zcash_primitives::transaction::{
    Transaction,
    pq::{pczt as section, single_key_script_sig, single_key_script_sig_len},
};
use zcash_protocol::{
    TxId,
    consensus::{BlockHeight, NetworkType},
};

pub const PUBLIC_AMOUNT: u64 = 100_000;

#[derive(Clone, Copy, PartialEq)]
pub enum Step {
    Shield,
    Unshield,
}

impl Step {
    pub fn sender(self) -> u32 {
        match self {
            Self::Shield => RECIPIENT,
            Self::Unshield => SHIELDED,
        }
    }
    pub fn receiver(self) -> u32 {
        match self {
            Self::Shield => SHIELDED,
            Self::Unshield => RECIPIENT,
        }
    }

    pub fn propose(
        self,
        seed: &Seed,
        wallet: &Wallet,
        withdrawal: &Transaction,
    ) -> Result<Proposal<AccountUuid>> {
        let to = IronwoodReceiver::from_keys(&keys(seed, self.receiver())?, 0)
            .context("Missing Ironwood address")?;
        let (funding, pq, lengths, transactions) = match self {
            Self::Shield => {
                let value = withdrawal_value(seed, withdrawal)?;
                let key = transparent_key(seed, 0)?;
                let body = single_key::body(ParameterSet::Bonsai, &key.public_key)
                    .map_err(|_| anyhow::anyhow!("Invalid PQ public key"))?;
                let len = single_key_script_sig_len(ParameterSet::Bonsai, body.0.len());
                let input = section::Input::parse(
                    *withdrawal.txid().as_ref(),
                    0,
                    None,
                    None,
                    None,
                    None,
                    value,
                    0,
                    1,
                    *key.receiver.commitment(),
                    Some(body.0),
                    Default::default(),
                    Default::default(),
                    Default::default(),
                )
                .map_err(|_| anyhow::anyhow!("Invalid withdrawal coin"))?;
                (
                    Funding::CoinsOnly,
                    section::Bundle::parse(vec![input], vec![]),
                    vec![len],
                    std::slice::from_ref(withdrawal),
                )
            }
            Self::Unshield => {
                let output = section::Output::parse(
                    PUBLIC_AMOUNT,
                    0,
                    1,
                    *transparent_key(seed, 1)?.receiver.commitment(),
                    None,
                    Default::default(),
                    None,
                    Default::default(),
                )
                .map_err(|_| anyhow::anyhow!("Invalid PQ destination"))?;
                (
                    Funding::WithNotes,
                    section::Bundle::parse(vec![], vec![output]),
                    vec![],
                    &[][..],
                )
            }
        };
        let legacy = transparent::pczt::Bundle::parse(vec![], vec![])
            .map_err(|_| anyhow::anyhow!("Invalid legacy bundle"))?;
        let coins = IronwoodPayment::new(
            NetworkType::Test,
            to.address(),
            funding,
            legacy,
            pq.map_err(|_| anyhow::anyhow!("Invalid PQ bundle"))?,
            lengths,
        )
        .map_err(|e| anyhow::anyhow!("Invalid payment: {e:?}"))?;
        let quote = pq_shielded::propose_mixed(
            &wallet.db,
            &Fork,
            wallet.account,
            to,
            coins,
            transactions,
            ConfirmationsPolicy::MIN,
        )?;
        ensure!(
            quote.terms().inputs().len() == if self == Self::Shield { 0 } else { 2 },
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
        let record = signer
            .keygen_public(
                RECIPIENT.try_into()?,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::new(0).unwrap()..PqKeyIndex::new(1).unwrap(),
            )
            .map_err(|_| anyhow::anyhow!("Cannot derive withdrawal key"))?
            .pop()
            .context("Missing withdrawal key")?;
        let body = single_key::body(ParameterSet::Bonsai, &record.public_key)
            .map_err(|_| anyhow::anyhow!("Invalid PQ signing key"))?;
        Ok(pq_shielded::create_with_signer(
            &mut wallet.db,
            &params,
            &keys,
            quote,
            Some(&tree),
            None,
            |_, effects| {
                use pq_shielded::Error::Invalid;
                let digest = effects
                    .signature_hashes()
                    .map_err(|_| Invalid("Cannot hash payment"))?
                    .pq_signature_hash(0)
                    .map_err(|_| Invalid("Missing PQ input"))?;
                let request = PqSignRequest {
                    origin: record.origin,
                    message: digest.as_ref().to_vec(),
                    ctx: SIGNING_CONTEXT.to_vec(),
                };
                let signature = signer
                    .sign(&[request])
                    .map_err(|_| Invalid("Cannot sign withdrawal coin"))?
                    .pop()
                    .ok_or(Invalid("Missing signature"))?;
                Ok(vec![single_key_script_sig(&signature.0, &body.0)])
            },
        )?)
    }
}
