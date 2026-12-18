#ifndef RUNNER_PAYMENT_URI_PROTOCOL_H_
#define RUNNER_PAYMENT_URI_PROTOCOL_H_

void RegisterUriProtocolHandlers();
// Normal startup claims only missing or stale handlers, independently for
// each scheme. Install/update hooks use the unconditional variant above.
void RegisterUriProtocolHandlersIfUnclaimed();
void UnregisterUriProtocolHandlers();

#endif  // RUNNER_PAYMENT_URI_PROTOCOL_H_
