import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/quantum_safe/post_quantum_native.dart'
    show postQuantumBackendAvailable;

/// Internal SDK capability only. UI exposure uses postQuantumActiveProvider.
/// The SDK/Rust implementation is deliberately outside this change's scope.
bool get bonsaiConfigured => postQuantumBackendAvailable;
final bonsaiConfiguredProvider = Provider<bool>((_) => bonsaiConfigured);
