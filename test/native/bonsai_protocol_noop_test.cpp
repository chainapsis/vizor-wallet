// Build on any desktop with -DVIZOR_BONSAI_BUILD, linking
// windows/runner/payment_uri_protocol.cpp. The preview has no Win32 registry
// dependency: install, ordinary launch, and uninstall all leave zcash: alone.
#include "../../windows/runner/payment_uri_protocol.h"

int main() {
  RegisterZcashProtocolHandler();
  RegisterZcashProtocolHandlerIfUnclaimed();
  UnregisterZcashProtocolHandler();
}
