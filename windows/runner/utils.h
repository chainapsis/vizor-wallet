#ifndef RUNNER_UTILS_H_
#define RUNNER_UTILS_H_

#include <cstddef>
#include <string>
#include <vector>

// Sanity ceiling, set far above every link this app actually accepts.
//
// Dart owns the product-facing 16 KB payment-URI limit and rejects an oversize
// link with a message the payer can read. Capping here at that same 16 KB
// dropped exactly the links Dart had copy for, before they ever reached it, so
// the rejection never rendered and the user was told nothing. Forward anything
// up to this bound and let Dart explain; the bound exists only so a
// pathological multi-megabyte payload still cannot travel. Matches
// MAX_INCOMING_URI_BYTES on Android and maxIncomingUriBytes on iOS.
constexpr size_t kMaxZcashUriBytes = 64 * 1024;

// Creates a console for the process, and redirects stdout and stderr to
// it for both the runner and the Flutter library.
void CreateAndAttachConsole();

// Takes a null-terminated wchar_t* encoded in UTF-16 and returns a std::string
// encoded in UTF-8. Returns an empty std::string on failure.
std::string Utf8FromUtf16(const wchar_t* utf16_string);

// Takes a UTF-8 encoded string and returns a std::wstring encoded in UTF-16.
// Returns an empty std::wstring on failure.
std::wstring Utf16FromUtf8(const std::string& utf8_string);

// Gets the command line arguments passed in as a std::vector<std::string>,
// encoded in UTF-8. Returns an empty std::vector<std::string> on failure.
std::vector<std::string> GetCommandLineArguments();

// Extracts payment and voting URIs from command-line arguments.
std::vector<std::string> GetIncomingUriArguments(
    const std::vector<std::string>& arguments);

// Returns whether |value| is a payment or voting URI small enough to forward through the
// native launch-URI bridge.
bool IsIncomingUri(const std::string& value);

// Returns whether |value| is a payment-URI payload the Dart side can actually
// decode. Both entry points -- a cold-start argv URI and one forwarded from a
// secondary process -- screen with this, so the two accept the same set.
bool IsDecodablePaymentUriPayload(const std::string& value);

#endif  // RUNNER_UTILS_H_
