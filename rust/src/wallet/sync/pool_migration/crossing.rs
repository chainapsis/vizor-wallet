//! The pools an account's funds can move between.
//!
//! One-step moves (`pool_migration`) and scheduled runs (`migration`) both
//! describe their work with a [`PoolCrossing`]. A new pool starts here: add a
//! value, and every `match` that has to know about it stops compiling.

use zcash_protocol::ShieldedPool;

/// A source pool and the pool its funds move to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum PoolCrossing {
    OrchardToIronwood,
    SaplingToIronwood,
}

impl PoolCrossing {
    pub(crate) const ALL: [Self; 2] = [Self::OrchardToIronwood, Self::SaplingToIronwood];

    /// The name saved with a scheduled run and used across FRB. Changing one
    /// loses the runs saved under it.
    pub(crate) const fn as_str(self) -> &'static str {
        match self {
            Self::OrchardToIronwood => "orchard_to_ironwood",
            Self::SaplingToIronwood => "sapling_to_ironwood",
        }
    }

    pub(crate) fn from_stored(name: &str) -> Result<Self, String> {
        Self::ALL
            .into_iter()
            .find(|crossing| crossing.as_str() == name)
            .ok_or_else(|| format!("Unsupported pool crossing: {name}"))
    }

    pub(crate) const fn source(self) -> ShieldedPool {
        match self {
            Self::OrchardToIronwood => ShieldedPool::Orchard,
            Self::SaplingToIronwood => ShieldedPool::Sapling,
        }
    }

    pub(crate) const fn destination(self) -> ShieldedPool {
        match self {
            Self::OrchardToIronwood | Self::SaplingToIronwood => ShieldedPool::Ironwood,
        }
    }

    /// The source pool as messages name it.
    pub(crate) const fn source_name(self) -> &'static str {
        match self {
            Self::OrchardToIronwood => "Orchard",
            Self::SaplingToIronwood => "Sapling",
        }
    }

    /// Whether a scheduled run first splits its notes into the amounts it
    /// moves. Without that stage it moves the notes as they are.
    pub(crate) const fn has_preparation_stage(self) -> bool {
        match self {
            Self::OrchardToIronwood => true,
            Self::SaplingToIronwood => false,
        }
    }

    /// The error of every scheduled-run step that is not written for this
    /// crossing's source pool yet.
    pub(crate) fn no_scheduled_run(self) -> String {
        format!("Scheduled migration is not available for {}", self.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stored_names_round_trip_and_unknown_ones_are_refused() {
        for crossing in PoolCrossing::ALL {
            assert_eq!(PoolCrossing::from_stored(crossing.as_str()), Ok(crossing));
        }
        assert_eq!(
            PoolCrossing::OrchardToIronwood.as_str(),
            "orchard_to_ironwood"
        );
        assert_eq!(
            PoolCrossing::SaplingToIronwood.as_str(),
            "sapling_to_ironwood"
        );
        assert!(PoolCrossing::from_stored("ironwood_to_orchard").is_err());
        assert!(PoolCrossing::from_stored("").is_err());
    }
}
