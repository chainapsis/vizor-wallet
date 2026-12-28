//! Shield the mined withdrawal into a fresh Ironwood account, then spend
//! both restored notes to a second PQ transparent receiver with shielded change.
use super::{
    operations::{keys, transparent_key},
    scan::{ACTIVATION, RECIPIENT, Wallet, network},
    withdrawal_value,
};
use anyhow::{Context, Result, ensure};
use secrecy::SecretVec;
use tonic::transport::Channel;
use transparent::pq::{ParameterSet, output::SIGNING_CONTEXT, single_key};
use zakura_pir_client::recovery_witness::ztreamer::{RootTrust, Ztreamer};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zakura_recovery_tree::Pool;
use zcash_client_backend::pq_shielded::{
    self, Funding, IronwoodPayment, IronwoodReceiver, Proposal,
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

pub const SHIELDED: u8 = 9;
pub const PUBLIC_AMOUNT: u64 = 100_000;

#[derive(Clone, Copy, PartialEq)]
pub enum Step {
    Shield,
    Unshield,
}

impl Step {
    pub fn name(self) -> &'static str {
        match self {
            Self::Shield => "Shield",
            Self::Unshield => "Unshield",
        }
    }
    pub fn sender(self) -> u8 {
        match self {
            Self::Shield => RECIPIENT,
            Self::Unshield => SHIELDED,
        }
    }
    pub fn receiver(self) -> u8 {
        match self {
            Self::Shield => SHIELDED,
            Self::Unshield => RECIPIENT,
        }
    }

    pub fn propose(
        self,
        wallet: &Wallet,
        withdrawal: &Transaction,
    ) -> Result<Proposal<AccountUuid>> {
        let to = IronwoodReceiver::from_keys(&keys(self.receiver())?, 0)
            .context("Missing Ironwood address")?;
        let (funding, pq, lengths, transactions) = match self {
            Self::Shield => {
                let value = withdrawal_value(withdrawal)?;
                let key = transparent_key(0)?;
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
                    *transparent_key(1)?.receiver.commitment(),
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
            NetworkType::Regtest,
            to.address(),
            funding,
            legacy,
            pq.map_err(|_| anyhow::anyhow!("Invalid PQ bundle"))?,
            lengths,
        )
        .map_err(|e| anyhow::anyhow!("Invalid payment: {e:?}"))?;
        let quote = pq_shielded::propose_mixed(
            &wallet.db,
            &network(),
            wallet.account,
            to,
            coins,
            transactions,
        )?;
        ensure!(
            quote.terms().inputs().len() == if self == Self::Shield { 0 } else { 2 },
            "Unexpected Ironwood inputs"
        );
        Ok(quote)
    }

    pub async fn create(
        self,
        channel: Channel,
        wallet: &mut Wallet,
        quote: &Proposal<AccountUuid>,
    ) -> Result<TxId> {
        let params = network();
        let tree = Ztreamer::new(channel, "Regtest", RootTrust::TrustedEndpoint)
            .update_compact(&params, &mut wallet.db, Pool::Ironwood)
            .await?
            .context("Missing Ironwood root")?;
        let keys = keys(self.sender())?;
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
        let seed = SecretVec::new(vec![RECIPIENT; 32]);
        let mut signer = SeedPqSigner::new(&seed, &params, BlockHeight::from_u32(ACTIVATION))
            .map_err(|_| anyhow::anyhow!("Missing demo signer"))?;
        let record = signer
            .keygen_public(
                zip32::AccountId::ZERO,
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
