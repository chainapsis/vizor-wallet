/// Shared native Post-quantum APIs, available in ordinary testnet builds.
library;

export '../../rust/api/sync.dart';
export '../../rust/api/wallet.dart'
    show getCachedBonsaiReceiveAddress, getBonsaiReceiveAddress;

const postQuantumBackendAvailable = true;
void ensurePostQuantumBackendAvailable() {}
