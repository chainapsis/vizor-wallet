//! Closed per-spend metadata for the selected account's Ironwood receiving keys.

use one_time_ivk::{KeyId, Purpose};
use orchard::keys::FullViewingKey;

use crate::spend::{AddressSource, SpendError};

pub(crate) fn key() -> &'static str {
    vault_protocol::one_time_ivk_key()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct InputHint {
    key: KeyId,
    source: AddressSource,
}

impl InputHint {
    pub(crate) fn decode(bytes: &[u8]) -> Result<Self, SpendError> {
        if bytes.len() != 9 {
            return Err(SpendError::UnsupportedShape("one-time input metadata"));
        }
        let (purpose, source) = match bytes[0] {
            0 => (Purpose::Refund, AddressSource::Refund),
            1 => (Purpose::Receive, AddressSource::OneTime),
            _ => return Err(SpendError::UnsupportedShape("one-time input purpose")),
        };
        let index = u64::from_le_bytes(bytes[1..].try_into().expect("exact descriptor length"));
        Ok(Self {
            key: KeyId::new(purpose, index),
            source,
        })
    }

    pub(crate) fn source(self) -> AddressSource {
        self.source
    }

    pub(crate) fn derive(self, base: &FullViewingKey) -> Result<FullViewingKey, SpendError> {
        self.key
            .derive(base)
            .map_err(|_| SpendError::UnsupportedShape("one-time input derivation"))
    }
}

fn reserved(map: &std::collections::BTreeMap<String, Vec<u8>>) -> bool {
    map.contains_key(key())
}

/// Capture only the exact permitted key/location before field resolution.
pub(crate) fn input_hints(pczt: &pczt::Pczt) -> Result<Vec<Option<InputHint>>, SpendError> {
    if pczt
        .sapling()
        .spends()
        .iter()
        .any(|v| reserved(v.proprietary()))
        || pczt
            .sapling()
            .outputs()
            .iter()
            .any(|v| reserved(v.proprietary()))
        || reserved(pczt.global().proprietary())
        || pczt
            .transparent()
            .inputs()
            .iter()
            .any(|v| reserved(v.proprietary()))
        || pczt
            .transparent()
            .outputs()
            .iter()
            .any(|v| reserved(v.proprietary()))
        || pczt
            .orchard()
            .actions()
            .iter()
            .any(|v| reserved(v.spend().proprietary()) || reserved(v.output().proprietary()))
        || pczt
            .ironwood()
            .actions()
            .iter()
            .any(|v| reserved(v.output().proprietary()))
    {
        return Err(SpendError::UnsupportedShape(
            "one-time input metadata location",
        ));
    }
    pczt.ironwood()
        .actions()
        .iter()
        .map(|action| {
            let fields = action.spend().proprietary();
            if !reserved(fields) {
                return Ok(None);
            }
            let bytes = fields
                .get(key())
                .ok_or(SpendError::UnsupportedShape("one-time input key"))?;
            InputHint::decode(bytes).map(Some)
        })
        .collect()
}

#[cfg(test)]
mod tests;
