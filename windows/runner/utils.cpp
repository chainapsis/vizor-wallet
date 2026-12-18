#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <cctype>
#include <iostream>

bool IsIncomingUri(const std::string& value) {
  if (value.size() > kMaxZcashUriBytes) {
    return false;
  }
  if (value.rfind("vizor://voting/open#", 0) == 0) {
    return true;
  }
  constexpr char prefix[] = "zcash:";
  constexpr size_t prefix_length = sizeof(prefix) - 1;
  if (value.size() < prefix_length) {
    return false;
  }

  for (size_t i = 0; i < prefix_length; ++i) {
    const auto actual =
        static_cast<unsigned char>(value[i]);
    const auto expected =
        static_cast<unsigned char>(prefix[i]);
    if (std::tolower(actual) != std::tolower(expected)) {
      return false;
    }
  }
  return true;
}

// Returns true when |value| is something the Dart side can actually decode.
// The channel carries the URI through StandardMessageCodec, which throws on
// malformed UTF-8; a bad payload that arrives before Dart is ready aborts
// takePendingUris and wedges the payment-URI channel for the rest of the
// session. Control characters are rejected too: no ZIP-321 URI contains one,
// and they have no business reaching the send screen.
bool IsDecodablePaymentUriPayload(const std::string& value) {
  if (value.empty()) {
    return false;
  }

  for (const char raw_byte : value) {
    const auto byte = static_cast<unsigned char>(raw_byte);
    if (byte < 0x20 || byte == 0x7F) {
      return false;
    }
  }

  return ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                               static_cast<int>(value.size()), nullptr,
                               0) != 0;
}

void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (freopen_s(&unused, "CONOUT$", "w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (freopen_s(&unused, "CONOUT$", "w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

std::vector<std::string> GetIncomingUriArguments(
    const std::vector<std::string>& arguments) {
  std::vector<std::string> uris;
  for (const auto& argument : arguments) {
    // Screen a cold-start URI with the same rule the forwarding path applies,
    // so the two entry points accept the same set. An argv URI reaches Dart
    // through the identical channel, and an undecodable one wedges it just as
    // thoroughly as a forwarded one would.
    if (IsIncomingUri(argument) && IsDecodablePaymentUriPayload(argument)) {
      uris.push_back(argument);
    }
  }
  return uris;
}

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  // WideCharToMultiByte answers 0 on failure, and WC_ERR_INVALID_CHARS makes
  // it fail on input the shell can genuinely hand us -- an argv element
  // holding an unpaired surrogate. Check the result before subtracting the
  // terminator: doing that subtraction first underflowed the unsigned length
  // to ~4 GB and turned a rejected argument into a bad_alloc or a crash.
  const int size_with_terminator =
      ::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string, -1,
                            nullptr, 0, nullptr, nullptr);
  std::string utf8_string;
  if (size_with_terminator <= 1) {
    // 0 is failure; 1 is an empty string, whose conversion is already done.
    return utf8_string;
  }
  const size_t target_length =
      static_cast<size_t>(size_with_terminator) - 1;  // drop the terminator
  if (target_length > utf8_string.max_size()) {
    return utf8_string;
  }
  const int input_length = static_cast<int>(wcslen(utf16_string));
  utf8_string.resize(target_length);
  const int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string, input_length,
      utf8_string.data(), static_cast<int>(target_length), nullptr, nullptr);
  if (converted_length == 0) {
    return std::string();
  }
  return utf8_string;
}

std::wstring Utf16FromUtf8(const std::string& utf8_string) {
  if (utf8_string.empty()) {
    return std::wstring();
  }
  int target_length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8_string.data(),
      static_cast<int>(utf8_string.size()), nullptr, 0);
  std::wstring utf16_string;
  if (target_length == 0 || target_length > utf16_string.max_size()) {
    return utf16_string;
  }
  utf16_string.resize(target_length);
  int converted_length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8_string.data(),
      static_cast<int>(utf8_string.size()), utf16_string.data(), target_length);
  if (converted_length == 0) {
    return std::wstring();
  }
  return utf16_string;
}
