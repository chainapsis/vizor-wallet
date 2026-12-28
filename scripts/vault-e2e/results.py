"""Print scenario names, results and failure locations only, never frames.

Reads `cargo test` output on stdin; exits non-zero unless every scenario ran
and passed.
"""
import re
import sys

simulator = sys.argv[1:] == ["--simulator"]
lane = "simulator" if simulator else "external_peer"
ok = False
ran = 0
passed = set()
for line in sys.stdin:
    line = line.rstrip("\n")
    test = re.match(rf"^test wallet::vault::signing::round_plan::({lane}::\S+) \.\.\. (ok|FAILED|ignored)$", line)
    if test:
        ran += 1
        if test[2] == "ok":
            passed.add(test[1])
        print(test[1], test[2], flush=True)
        continue
    if re.match(r"^thread '.*' \(\d+\) panicked at (src/\S+:\d+:\d+):$", line):
        print("  at", line.rsplit(" at ", 1)[1].rstrip(":"), flush=True)
        # Never echo a panic message, which could include a QR byte array.
        next(sys.stdin, None)
    if re.match(r"^(test result:|error(\[E\d+\])?:)", line):
        print(line, flush=True)
        ok = line.startswith("test result: ok.")
    if line.startswith("PNG counts="):
        print(line, flush=True)
ok = ok and len(passed) == ran
sys.exit(0 if ok and ran else 1)
