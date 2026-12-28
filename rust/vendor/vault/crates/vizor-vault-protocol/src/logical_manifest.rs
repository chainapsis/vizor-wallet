//! Opaque identity for one independently reviewed request.

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct LogicalOperationId([u8; 32]);

// Correlatable digests stay out of diagnostic output.
impl std::fmt::Debug for LogicalOperationId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("LogicalOperationId").finish_non_exhaustive()
    }
}

impl LogicalOperationId {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}
