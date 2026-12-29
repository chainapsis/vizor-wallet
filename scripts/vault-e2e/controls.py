"""The peer's control protocol: refusals, exit codes and silence on stderr.

Usage: controls.py <vault_qr_peer>
"""
import json
import subprocess as sp
import sys

peer = sys.argv[1]


def line(seq, op, **kw):
    return json.dumps(dict(v=1, seq=seq, op=op, **kw)).encode() + b"\n"


start = line(1, "open", case="pay-one")
parity = line(1, "open", case="send-ua@test")
cases = [
    (start + line(2, "close"), 0, ["ready", "closed"]),
    (start + line(2, "cancel"), 0, ["ready", "cancelled"]),
    (parity + line(2, "close"), 0, ["ready", "closed"]),
    (start, 20, ["ready"]),
    (start[:-1], 20, []),
    (b"x" * 8192 + b"\n", 20, []),
    (start.replace(b"{", b'{"v":1,'), 20, []),
    (start.replace(b"{", b'{"extra":0,'), 20, []),
    (start + start, 20, ["ready", "error"]),
    (line(1, "open", case="unknown"), 20, ["error"]),
    # A parity case names its network; mainnet-only cases stay there.
    (line(1, "open", case="send-ua@regtest"), 20, ["error"]),
    (line(1, "open", case="donation@test"), 20, ["error"]),
    (start + line(2, "approve", review_seq=1), 20, ["ready", "error"]),
    (parity + line(2, "approve", review_seq=1), 20, ["ready", "error"]),
    (start + line(2, "feed", frame=[8, 1, 16, 1, 255]), 10, ["ready", "error"]),
]
for data, code, events in cases:
    r = sp.run([peer], input=data, capture_output=True, env={}, timeout=10)
    assert r.returncode == code and not r.stderr, (data[:40], r.returncode)
    assert [json.loads(x)["event"] for x in r.stdout.splitlines()] == events
with sp.Popen([peer], stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, env={}) as child:
    try:
        child.wait(timeout=0.15)
        raise RuntimeError("expected idle timeout")
    except sp.TimeoutExpired:
        child.kill()
        assert child.communicate(timeout=5) == (b"", b"") and child.returncode < 0
print("peer controls:", len(cases), "cases; idle peer reaped")
