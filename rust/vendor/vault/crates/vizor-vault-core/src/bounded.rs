//! Allocation-bounded structural pass before the upstream PCZT parser.
//!
//! `postcard` encodes collection lengths before elements. A short malicious
//! input can therefore claim a very large `Vec` length. This wrapper checks
//! every sequence/map hint before the derived PCZT deserializer allocates.

use std::{cell::Cell, collections::HashSet};
use zeroize::{Zeroize, Zeroizing};

use serde::de::{
    self, Deserialize, DeserializeSeed, Deserializer, EnumAccess, MapAccess, SeqAccess,
    VariantAccess, Visitor,
};

use crate::Error;

const HEADER_LEN: usize = 8;
const MAX_COLLECTION_ITEMS: usize = 1024;
// Allocation ceiling only. Each validator applies its own lower semantic action policy.
const MAX_PREFLIGHT_ACTIONS: usize = 64;

#[derive(Default)]
struct PreflightState {
    exceeded: Cell<bool>,
    governance: Cell<bool>,
    one_time: Cell<bool>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PcztPurpose {
    Payment,
    Governance,
}

/// One bounded traversal, consumed in the same validation that requested it.
/// Only v1 exposes a public conversion from its wire type. v2's into_logical
/// is private and performs extra checks, so it still needs the pinned parser.
pub(crate) struct Inspected<'a> {
    bytes: &'a [u8],
    pub(crate) purpose: PcztPurpose,
    v1: Option<pczt::Pczt>,
}

impl Inspected<'_> {
    pub(crate) fn into_legacy(self) -> Result<pczt::Pczt, Error> {
        match self.v1 {
            Some(pczt) => Ok(pczt),
            None => pczt::Pczt::parse(self.bytes).map_err(|e| Error::Parse(format!("{e:?}"))),
        }
    }

    pub(crate) fn payment(self, bytes: &[u8], max_bytes: usize) -> Result<pczt::Pczt, Error> {
        self.check_payment(bytes, max_bytes)?;
        self.into_legacy()
    }

    fn check_payment(&self, bytes: &[u8], max_bytes: usize) -> Result<(), Error> {
        if bytes.len() > max_bytes {
            return Err(Error::PcztTooLarge);
        }
        if !std::ptr::eq(self.bytes, bytes) {
            return Err(Error::Preflight("different payment request".to_owned()));
        }
        if self.purpose != PcztPurpose::Payment {
            return Err(Error::Preflight(
                "governance requires a purpose-aware review".to_owned(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) fn preflight_spend(bytes: &[u8], max_bytes: usize) -> Result<pczt::Pczt, Error> {
    inspect(bytes, max_bytes)?.payment(bytes, max_bytes)
}

pub(crate) fn inspect_purpose(bytes: &[u8], max_bytes: usize) -> Result<PcztPurpose, Error> {
    Ok(inspect(bytes, max_bytes)?.purpose)
}

pub(crate) fn inspect(bytes: &[u8], max_bytes: usize) -> Result<Inspected<'_>, Error> {
    if bytes.len() > max_bytes {
        return Err(Error::PcztTooLarge);
    }
    if bytes.len() < HEADER_LEN || &bytes[..4] != b"PCZT" {
        return Err(Error::InvalidHeader);
    }
    let version = u32::from_le_bytes(bytes[4..8].try_into().expect("header length checked"));
    if version == 3 {
        // ZIP 374 version 3 carries only an ordinary Quantum-Safe payment here.
        crate::spend::v7::preflight_any_network(bytes, max_bytes)?;
        return Ok(Inspected {
            bytes,
            purpose: PcztPurpose::Payment,
            v1: None,
        });
    }
    let mut deserializer = postcard::Deserializer::from_bytes(&bytes[HEADER_LEN..]);
    // Postcard collapses every custom deserialization failure into one variant.
    // Track only limits raised by this wrapper so upstream validation failures
    // cannot be mistaken for allocation bounds.
    let state = PreflightState::default();
    let limited = Limited::new(&mut deserializer, &state);
    let v1 = match version {
        1 => Some(
            pczt::v1::Pczt::deserialize(limited)
                .map_err(|error| map_preflight_error(error, state.exceeded.get()))?,
        ),
        2 => {
            pczt::v2::Pczt::deserialize(limited)
                .map(|_| ())
                .map_err(|error| map_preflight_error(error, state.exceeded.get()))?;
            None
        }
        _ => return Err(Error::UnsupportedPcztEncoding),
    };
    let remaining = deserializer
        .finalize()
        .map_err(|e| Error::Preflight(e.to_string()))?;
    if !remaining.is_empty() {
        return Err(Error::Preflight("trailing PCZT bytes".to_owned()));
    }
    if state.governance.get() && state.one_time.get() {
        return Err(Error::Preflight(
            "one-time governance inputs are not supported".to_owned(),
        ));
    }
    let purpose = if state.governance.get() {
        PcztPurpose::Governance
    } else {
        PcztPurpose::Payment
    };
    Ok(Inspected {
        bytes,
        purpose,
        v1: v1.map(Into::into),
    })
}

fn map_preflight_error(error: postcard::Error, limit_exceeded: bool) -> Error {
    if limit_exceeded && error == postcard::Error::SerdeDeCustom {
        Error::CollectionTooLarge
    } else {
        Error::Preflight(error.to_string())
    }
}

struct Limited<'limit, D> {
    inner: D,
    sequence_limit: usize,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'limit, D> Limited<'limit, D> {
    fn new(inner: D, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state,
        }
    }

    fn with_sequence_limit(
        inner: D,
        sequence_limit: usize,
        proprietary_global: Option<bool>,
        state: &'limit PreflightState,
    ) -> Self {
        Self {
            inner,
            sequence_limit,
            proprietary_global,
            state,
        }
    }
}

macro_rules! deserialize_scalar {
    ($($name:ident),* $(,)?) => {
        $(
            fn $name<V>(self, visitor: V) -> Result<V::Value, Self::Error>
            where
                V: Visitor<'de>,
            {
                self.inner.$name(LimitedVisitor::new(visitor, self.state))
            }
        )*
    };
}

impl<'de, 'limit, D> Deserializer<'de> for Limited<'limit, D>
where
    D: Deserializer<'de>,
{
    type Error = D::Error;

    deserialize_scalar!(
        deserialize_any,
        deserialize_bool,
        deserialize_i8,
        deserialize_i16,
        deserialize_i32,
        deserialize_i64,
        deserialize_i128,
        deserialize_u8,
        deserialize_u16,
        deserialize_u32,
        deserialize_u64,
        deserialize_u128,
        deserialize_f32,
        deserialize_f64,
        deserialize_char,
        deserialize_str,
        deserialize_string,
        deserialize_bytes,
        deserialize_byte_buf,
        deserialize_option,
        deserialize_unit,
        deserialize_identifier,
        deserialize_ignored_any,
    );

    fn deserialize_seq<V>(self, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_seq(LimitedVisitor::with_sequence_limit(
                visitor,
                self.sequence_limit,
                self.state,
            ))
    }

    fn deserialize_map<V>(self, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner.deserialize_map(LimitedVisitor::for_map(
            visitor,
            self.proprietary_global,
            self.state,
        ))
    }

    fn deserialize_unit_struct<V>(
        self,
        name: &'static str,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_unit_struct(name, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_newtype_struct<V>(
        self,
        name: &'static str,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        self.inner
            .deserialize_newtype_struct(name, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_tuple<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(len, self.state)?;
        self.inner
            .deserialize_tuple(len, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_tuple_struct<V>(
        self,
        name: &'static str,
        len: usize,
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(len, self.state)?;
        self.inner
            .deserialize_tuple_struct(name, len, LimitedVisitor::new(visitor, self.state))
    }

    fn deserialize_struct<V>(
        self,
        name: &'static str,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(fields.len(), self.state)?;
        let action_field = is_orchard_bundle(name, fields).then_some(0);
        self.inner.deserialize_struct(
            name,
            fields,
            LimitedVisitor::with_struct_fields(
                visitor,
                fields,
                action_field,
                name == "Global",
                self.state,
            ),
        )
    }

    fn deserialize_enum<V>(
        self,
        name: &'static str,
        variants: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<D::Error>(variants.len(), self.state)?;
        self.inner
            .deserialize_enum(name, variants, LimitedVisitor::new(visitor, self.state))
    }

    fn is_human_readable(&self) -> bool {
        self.inner.is_human_readable()
    }
}

struct LimitedVisitor<'limit, V> {
    inner: V,
    sequence_limit: usize,
    struct_fields: Option<&'static [&'static str]>,
    action_field: Option<usize>,
    global_struct: bool,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'limit, V> LimitedVisitor<'limit, V> {
    fn new(inner: V, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: None,
            action_field: None,
            global_struct: false,
            proprietary_global: None,
            state,
        }
    }

    fn with_sequence_limit(inner: V, sequence_limit: usize, state: &'limit PreflightState) -> Self {
        Self {
            inner,
            sequence_limit,
            struct_fields: None,
            action_field: None,
            global_struct: false,
            proprietary_global: None,
            state,
        }
    }

    fn with_struct_fields(
        inner: V,
        fields: &'static [&'static str],
        action_field: Option<usize>,
        global_struct: bool,
        state: &'limit PreflightState,
    ) -> Self {
        Self {
            inner,
            sequence_limit: MAX_COLLECTION_ITEMS,
            struct_fields: Some(fields),
            action_field,
            global_struct,
            proprietary_global: None,
            state,
        }
    }

    fn for_map(inner: V, proprietary_global: Option<bool>, state: &'limit PreflightState) -> Self {
        Self {
            proprietary_global,
            ..Self::new(inner, state)
        }
    }
}

macro_rules! visit_scalar {
    ($($name:ident($ty:ty)),* $(,)?) => {
        $(
            fn $name<E>(self, value: $ty) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                self.inner.$name(value)
            }
        )*
    };
}

impl<'de, 'limit, V> Visitor<'de> for LimitedVisitor<'limit, V>
where
    V: Visitor<'de>,
{
    type Value = V::Value;

    fn expecting(&self, formatter: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        self.inner.expecting(formatter)
    }

    visit_scalar!(
        visit_bool(bool),
        visit_i8(i8),
        visit_i16(i16),
        visit_i32(i32),
        visit_i64(i64),
        visit_i128(i128),
        visit_u8(u8),
        visit_u16(u16),
        visit_u32(u32),
        visit_u64(u64),
        visit_u128(u128),
        visit_f32(f32),
        visit_f64(f64),
        visit_char(char),
    );

    fn visit_str<E>(self, value: &str) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_str(value)
    }

    fn visit_borrowed_str<E>(self, value: &'de str) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_borrowed_str(value)
    }

    fn visit_string<E>(self, value: String) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_string(value)
    }

    fn visit_bytes<E>(self, value: &[u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_bytes(value)
    }

    fn visit_borrowed_bytes<E>(self, value: &'de [u8]) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_borrowed_bytes(value)
    }

    fn visit_byte_buf<E>(self, value: Vec<u8>) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        check_len::<E>(value.len(), self.state)?;
        self.inner.visit_byte_buf(value)
    }

    fn visit_none<E>(self) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        self.inner.visit_none()
    }

    fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner
            .visit_some(Limited::new(deserializer, self.state))
    }

    fn visit_unit<E>(self) -> Result<Self::Value, E>
    where
        E: de::Error,
    {
        self.inner.visit_unit()
    }

    fn visit_newtype_struct<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner
            .visit_newtype_struct(Limited::new(deserializer, self.state))
    }

    fn visit_seq<A>(self, seq: A) -> Result<Self::Value, A::Error>
    where
        A: SeqAccess<'de>,
    {
        let has_size_hint = if let Some(len) = seq.size_hint() {
            check_limit::<A::Error>(len, self.sequence_limit, self.state)?;
            true
        } else {
            false
        };
        self.inner.visit_seq(LimitedSeq {
            inner: seq,
            seen: 0,
            limit: self.sequence_limit,
            enforce_incrementally: !has_size_hint,
            struct_fields: self.struct_fields,
            action_field: self.action_field,
            global_struct: self.global_struct,
            state: self.state,
        })
    }

    fn visit_map<A>(self, map: A) -> Result<Self::Value, A::Error>
    where
        A: MapAccess<'de>,
    {
        if let Some(len) = map.size_hint() {
            check_len::<A::Error>(len, self.state)?;
        }
        if let Some(global) = self.proprietary_global {
            return self.inner.visit_map(ProprietaryMap {
                inner: map,
                state: self.state,
                global,
                keys: HashSet::new(),
                governance_value: false,
                one_time_value: false,
            });
        }
        self.inner.visit_map(LimitedMap {
            inner: map,
            seen: 0,
            state: self.state,
        })
    }

    fn visit_enum<A>(self, data: A) -> Result<Self::Value, A::Error>
    where
        A: EnumAccess<'de>,
    {
        self.inner.visit_enum(LimitedEnum {
            inner: data,
            state: self.state,
        })
    }
}

struct LimitedSeed<'limit, S> {
    inner: S,
    sequence_limit: usize,
    proprietary_global: Option<bool>,
    state: &'limit PreflightState,
}

impl<'de, 'limit, S> DeserializeSeed<'de> for LimitedSeed<'limit, S>
where
    S: DeserializeSeed<'de>,
{
    type Value = S::Value;

    fn deserialize<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
    where
        D: Deserializer<'de>,
    {
        self.inner.deserialize(Limited::with_sequence_limit(
            deserializer,
            self.sequence_limit,
            self.proprietary_global,
            self.state,
        ))
    }
}

struct LimitedSeq<'limit, A> {
    inner: A,
    seen: usize,
    limit: usize,
    enforce_incrementally: bool,
    struct_fields: Option<&'static [&'static str]>,
    action_field: Option<usize>,
    global_struct: bool,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> SeqAccess<'de> for LimitedSeq<'limit, A>
where
    A: SeqAccess<'de>,
{
    type Error = A::Error;

    fn next_element_seed<T>(&mut self, seed: T) -> Result<Option<T::Value>, Self::Error>
    where
        T: DeserializeSeed<'de>,
    {
        if self.enforce_incrementally {
            check_limit::<A::Error>(self.seen.saturating_add(1), self.limit, self.state)?;
        }
        let sapling_collection = self.struct_fields.is_some_and(|fields| {
            fields == ["spends", "outputs", "value_sum", "anchor", "bsk"] && self.seen < 2
        });
        let sequence_limit = if self.action_field == Some(self.seen) || sapling_collection {
            MAX_PREFLIGHT_ACTIONS
        } else {
            MAX_COLLECTION_ITEMS
        };
        let proprietary_global = self
            .struct_fields
            .and_then(|fields| fields.get(self.seen))
            .filter(|name| **name == "proprietary")
            .map(|_| self.global_struct);
        let value = self.inner.next_element_seed(LimitedSeed {
            inner: seed,
            sequence_limit,
            proprietary_global,
            state: self.state,
        })?;
        if value.is_some() {
            self.seen += 1;
        } else if let Some(fields) = self.struct_fields {
            // A postcard struct is a positional sequence with one element per
            // declared field. Retain the metadata only while traversing it.
            debug_assert!(self.seen <= fields.len());
        }
        Ok(value)
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

struct LimitedMap<'limit, A> {
    inner: A,
    seen: usize,
    state: &'limit PreflightState,
}

/// Inspect reserved keys while the original map still contains every entry.
/// Replaying each bounded scalar value to the upstream seed preserves its
/// ordinary map semantics without letting duplicate keys disappear first.
/// A scoped byte value inside the existing limited metadata visitor. Its
/// partial deserialization and replay scratch are cleared on every exit.
struct MetadataBytes(Zeroizing<Vec<u8>>);
impl Drop for MetadataBytes {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        METADATA_SCRATCH_DROPS
            .with(|count| count.set(count.get() + usize::from(self.0.is_empty())));
    }
}
#[cfg(test)]
thread_local! { static METADATA_SCRATCH_DROPS: Cell<usize> = const { Cell::new(0) }; }
impl<'de> Deserialize<'de> for MetadataBytes {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct BytesVisitor;
        impl<'de> Visitor<'de> for BytesVisitor {
            type Value = MetadataBytes;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("bounded metadata bytes")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                // Limited already checks the declared size. A fixed reserve
                // also prevents reallocations for an unknown-size sequence.
                let mut bytes =
                    MetadataBytes(Zeroizing::new(Vec::with_capacity(MAX_COLLECTION_ITEMS)));
                while let Some(byte) = seq.next_element::<u8>()? {
                    if bytes.0.len() >= MAX_COLLECTION_ITEMS {
                        return Err(de::Error::custom("metadata byte limit"));
                    }
                    bytes.0.push(byte);
                }
                Ok(bytes)
            }
        }
        deserializer.deserialize_seq(BytesVisitor)
    }
}

struct ProprietaryMap<'limit, 'de, A> {
    inner: A,
    state: &'limit PreflightState,
    global: bool,
    keys: HashSet<&'de str>,
    governance_value: bool,
    one_time_value: bool,
}

impl<'de, A: MapAccess<'de>> MapAccess<'de> for ProprietaryMap<'_, 'de, A> {
    type Error = A::Error;

    fn next_key_seed<K: DeserializeSeed<'de>>(
        &mut self,
        seed: K,
    ) -> Result<Option<K::Value>, Self::Error> {
        let key = self.inner.next_key_seed(LimitedSeed {
            inner: std::marker::PhantomData::<&'de str>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        let Some(key) = key else {
            return Ok(None);
        };
        check_len::<A::Error>(self.keys.len() + 1, self.state)?;
        // Borrow from the bounded postcard input until this map is complete.
        if !self.keys.insert(key) {
            return Err(de::Error::custom("duplicate PCZT metadata key"));
        }
        self.governance_value = false;
        self.one_time_value = false;
        let reserved_prefix = vizor_vault_protocol::reserved_pczt_prefix();
        if key == vizor_vault_protocol::one_time_ivk_key() {
            if self.global {
                return Err(de::Error::custom("invalid one-time input metadata"));
            }
            self.one_time_value = true;
        }
        if key == vizor_vault_protocol::governance_key() {
            if !self.global {
                return Err(de::Error::custom("invalid reserved PCZT metadata"));
            }
            self.governance_value = true;
        }
        if key.starts_with(reserved_prefix)
            && key != vizor_vault_protocol::one_time_ivk_key()
            && key != vizor_vault_protocol::governance_key()
        {
            return Err(de::Error::custom("unknown reserved PCZT metadata"));
        }
        seed.deserialize(serde::de::value::BorrowedStrDeserializer::<A::Error>::new(
            key,
        ))
        .map(Some)
    }

    fn next_value_seed<V: DeserializeSeed<'de>>(
        &mut self,
        seed: V,
    ) -> Result<V::Value, Self::Error> {
        let value = self.inner.next_value_seed(LimitedSeed {
            inner: std::marker::PhantomData::<MetadataBytes>,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        if self.one_time_value {
            crate::one_time_spend::InputHint::decode(&value.0)
                .map_err(|_| de::Error::custom("invalid one-time input metadata"))?;
            self.state.one_time.set(true);
        }
        if self.governance_value {
            crate::governance::GovernanceContext::decode(&value.0)
                .map_err(|_| de::Error::custom("invalid governance context"))?;
            self.state.governance.set(true);
        }
        seed.deserialize(serde::de::value::SeqDeserializer::<_, A::Error>::new(
            value.0.iter().copied(),
        ))
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

impl<'de, 'limit, A> MapAccess<'de> for LimitedMap<'limit, A>
where
    A: MapAccess<'de>,
{
    type Error = A::Error;

    fn next_key_seed<K>(&mut self, seed: K) -> Result<Option<K::Value>, Self::Error>
    where
        K: DeserializeSeed<'de>,
    {
        let key = self.inner.next_key_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        if key.is_some() {
            self.seen += 1;
            check_len::<A::Error>(self.seen, self.state)?;
        }
        Ok(key)
    }

    fn next_value_seed<V>(&mut self, seed: V) -> Result<V::Value, Self::Error>
    where
        V: DeserializeSeed<'de>,
    {
        self.inner.next_value_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })
    }

    fn size_hint(&self) -> Option<usize> {
        self.inner.size_hint()
    }
}

struct LimitedEnum<'limit, A> {
    inner: A,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> EnumAccess<'de> for LimitedEnum<'limit, A>
where
    A: EnumAccess<'de>,
{
    type Error = A::Error;
    type Variant = LimitedVariant<'limit, A::Variant>;

    fn variant_seed<V>(self, seed: V) -> Result<(V::Value, Self::Variant), Self::Error>
    where
        V: DeserializeSeed<'de>,
    {
        let (value, variant) = self.inner.variant_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })?;
        Ok((
            value,
            LimitedVariant {
                inner: variant,
                state: self.state,
            },
        ))
    }
}

struct LimitedVariant<'limit, A> {
    inner: A,
    state: &'limit PreflightState,
}

impl<'de, 'limit, A> VariantAccess<'de> for LimitedVariant<'limit, A>
where
    A: VariantAccess<'de>,
{
    type Error = A::Error;

    fn unit_variant(self) -> Result<(), Self::Error> {
        self.inner.unit_variant()
    }

    fn newtype_variant_seed<T>(self, seed: T) -> Result<T::Value, Self::Error>
    where
        T: DeserializeSeed<'de>,
    {
        self.inner.newtype_variant_seed(LimitedSeed {
            inner: seed,
            sequence_limit: MAX_COLLECTION_ITEMS,
            proprietary_global: None,
            state: self.state,
        })
    }

    fn tuple_variant<V>(self, len: usize, visitor: V) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(len, self.state)?;
        self.inner
            .tuple_variant(len, LimitedVisitor::new(visitor, self.state))
    }

    fn struct_variant<V>(
        self,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Self::Error>
    where
        V: Visitor<'de>,
    {
        check_len::<A::Error>(fields.len(), self.state)?;
        self.inner
            .struct_variant(fields, LimitedVisitor::new(visitor, self.state))
    }
}

fn check_len<E: de::Error>(len: usize, state: &PreflightState) -> Result<(), E> {
    check_limit::<E>(len, MAX_COLLECTION_ITEMS, state)
}

fn check_limit<E: de::Error>(len: usize, limit: usize, state: &PreflightState) -> Result<(), E> {
    if len > limit {
        state.exceeded.set(true);
        Err(E::custom("Vault collection limit exceeded"))
    } else {
        Ok(())
    }
}

fn is_orchard_bundle(name: &str, fields: &[&str]) -> bool {
    const V1_FIELDS: &[&str] = &["actions", "flags", "value_sum", "anchor", "zkproof", "bsk"];
    const V2_FIELDS: &[&str] = &[
        "actions",
        "flags",
        "value_sum",
        "anchor",
        "note_version",
        "zkproof",
        "bsk",
    ];

    name == "Bundle" && (fields == V1_FIELDS || fields == V2_FIELDS)
}

#[cfg(test)]
mod tests;
