"""Own the two modern Ziggura nodes, independent PIR services and private topology socket."""

import json
import socketserver
import subprocess
import sys
import tempfile
import threading
from contextlib import ExitStack, contextmanager
from functools import partial
from pathlib import Path


def endpoint(node):
    return {"port": node.port, "cookie": str(node.path)}


class Control(socketserver.StreamRequestHandler):
    def handle(self):
        action = self.rfile.readline(64).decode("ascii").strip()
        reply = self.server.stack.call(action)
        self.wfile.write(json.dumps(reply).encode() + b"\n")


def stop(process):
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


class Stack:
    def __init__(self, resources, folder, ziggura, worker):
        sys.path.insert(0, str(ziggura))
        from tools.support.node import run, serve

        self.resources = resources
        binary = ziggura / "zig-out/bin/ziggura"
        self.daemon = partial(serve, binary, network="modern", startup_limit=120)
        self.left, self.right = folder / "first", folder / "second"
        for db in (self.left, self.right):
            run(binary, "init", db, network="modern")
        self.first = self.slot()
        self.primary = self.first.enter_context(self.daemon(self.left))
        self.primary.call("generate", 255)
        self.second = self.slot()
        self.peer = self.second.enter_context(self.daemon(self.right, upstream=self.primary.peer))
        self.wait()
        self.state = "connected"
        self.process = subprocess.Popen(
            [worker, "host"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1
        )
        resources.callback(stop, self.process)
        response = self.host("start")
        if response["activation"] != 256:
            raise RuntimeError("wrong activation height")
        self.url = response["url"]
        self.wait()
        self.socket = folder / "topology.sock"
        server = socketserver.UnixStreamServer(str(self.socket), Control)
        server.stack = self
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        resources.callback(server.server_close)
        resources.callback(thread.join)
        resources.callback(server.shutdown)

    def slot(self):
        return self.resources.enter_context(ExitStack())

    def wait(self):
        target = self.primary.call("getbestblockhash")
        self.peer.wait_tip(target)
        if self.peer.call("getblockcount") != self.primary.call("getblockcount"):
            raise RuntimeError("nodes disagree on height")

    def host(self, action):
        args = {"action": action, "primary": endpoint(self.primary), "peer": endpoint(self.peer)}
        self.process.stdin.write(json.dumps(args) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError(f"PIR host exited during {action}")
        return json.loads(line)

    def call(self, action):
        result = {}
        if action == "partition" and self.state == "connected":
            self.wait()
            self.second.close()
            self.second = self.slot()
            self.peer = self.second.enter_context(self.daemon(self.right))
            self.wait()
            self.state = "partitioned"
        elif action == "winner" and self.state == "partitioned":
            self.primary, self.peer = self.peer, self.primary
            self.state = "forked"
        elif action == "rejoin" and self.state == "forked":
            self.first.close()
            self.first = self.slot()
            self.peer = self.primary
            self.primary = self.first.enter_context(self.daemon(self.left, upstream=self.peer.peer))
            self.primary.wait_tip(self.peer.call("getbestblockhash"))
            self.wait()
            self.state = "rejoined"
        elif action in ("stats", "batch", "publish", "rewind", "parity"):
            result = self.host(action)
            if action == "parity":
                self.peer, self.primary = self.primary, self.peer
        elif action == "agree" and self.state in ("connected", "rejoined"):
            self.wait()
            result = {
                "hash": self.peer.call("getbestblockhash"),
                "height": self.peer.call("getblockcount"),
            }
        elif action != "attach":
            raise ValueError(f"unsupported topology change in {self.state}")
        return {"primary": endpoint(self.primary), "url": self.url, "result": result}


@contextmanager
def live(ziggura, worker):
    with tempfile.TemporaryDirectory(prefix="vizor-nu9-") as work, ExitStack() as resources:
        yield Stack(resources, Path(work), ziggura, worker)
