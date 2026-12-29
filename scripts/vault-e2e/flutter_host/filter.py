"""Do not forward framework diagnostics that may contain widget input."""
import sys,re
ok=counts=False
for line in sys.stdin:
    if re.fullmatch(r"HOST_COUNTS [\d, \[\]]+ VERIFIED [\d, \[\]]+ MODULES [\d, \[\]]+ PEERS \d+ EXIT 0 ERR 0\s*",line):
        print(line.strip(),flush=True)
        counts=True
    if "All tests passed!" in line:
        ok=True
    for m in re.finditer(r"HOST_FAILURE (?:optical decode failed family=\d+ modules=\d+|optical byte mismatch|optical helper ended|peer timeout or EOF|[a-z_]+\.rs:\d+:\d+|widget PNG header|widget PNG body|TimedOut|WouldBlock)|HOST_DECODER_REJECT|host_test\.dart:\d+(?::\d+)?|vault_painter\.dart:\d+|TimeoutException|SocketException|StateError|RangeError|FileSystemException|ProcessException|MissingPluginException|Bad state: [A-Za-z ]{1,22}|Exception: [A-Za-z ]{1,22}|Assertion failed|^HOST_COUNTS [0-9, \[\]]+ VERIFIED [0-9, \[\]]+ MODULES [0-9, \[\]]+ PEERS \d+ EXIT \d+ ERR \d+",line):
        if not counts: print(m.group(),flush=True)
if not ok or not counts:
    sys.exit(1)
print("Flutter host pixel smoke passed")
