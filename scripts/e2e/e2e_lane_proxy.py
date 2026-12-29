"""Fixed-port loopback TCP forwarder and HTTP runtime config server for E2E lanes.

Each lane binds three deterministic ports on 127.0.0.1:
  - lightwalletd TCP proxy (forwards raw TCP / HTTP/2 gRPC to dynamic container port)
  - node RPC TCP proxy (forwards raw TCP / HTTP/1.1 JSON-RPC to dynamic container port)
  - control HTTP server (serves per-run JSON config on GET /config)

Because the app always compiles against the lane's fixed loopback ports, a single
prebuilt binary can run across different scenarios and backends (Zakura, Zebra)
without recompiling or invalidating Flutter/Xcode build caches.
"""

from __future__ import annotations

from contextlib import contextmanager
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import socket
import threading
from typing import Any


@dataclass(frozen=True)
class LanePorts:
    lane: int
    lwd_port: int
    rpc_port: int
    control_port: int
    driver_port: int

    @classmethod
    def for_lane(cls, lane: int = 0) -> "LanePorts":
        if lane < 0 or lane > 99:
            raise ValueError(f"lane must be in 0..99, got {lane}")
        base = 19100 + lane * 10
        return cls(
            lane=lane,
            lwd_port=base + 1,
            rpc_port=base + 2,
            control_port=base + 3,
            driver_port=base + 4,
        )

    @property
    def lwd_url(self) -> str:
        return f"http://127.0.0.1:{self.lwd_port}"

    @property
    def rpc_url(self) -> str:
        return f"http://127.0.0.1:{self.rpc_port}"

    @property
    def control_url(self) -> str:
        return f"http://127.0.0.1:{self.control_port}"

    @property
    def driver_url(self) -> str:
        return f"http://127.0.0.1:{self.driver_port}"


def _relay_stream(src: socket.socket, dst: socket.socket) -> None:
    try:
        while True:
            chunk = src.recv(65536)
            if not chunk:
                break
            dst.sendall(chunk)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


class DynamicTcpForwarder:
    """Binds a fixed 127.0.0.1 port and relays connections to a swappable upstream."""

    def __init__(self, listen_port: int) -> None:
        self._lock = threading.Lock()
        self._target: tuple[str, int] | None = None
        self._stop_event = threading.Event()
        self._active_sockets: set[socket.socket] = set()
        self._server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._server.bind(("127.0.0.1", listen_port))
        self._server.listen(64)
        self._server.settimeout(0.2)
        self.listen_port: int = self._server.getsockname()[1]
        self._accept_thread = threading.Thread(
            target=self._accept_loop,
            name=f"tcp-proxy-{self.listen_port}",
            daemon=True,
        )

    def start(self) -> None:
        self._accept_thread.start()

    def set_target(self, host: str, port: int) -> None:
        with self._lock:
            self._target = (host, int(port))

    def clear_target(self) -> None:
        with self._lock:
            self._target = None

    def close_active_connections(self) -> None:
        with self._lock:
            sockets = list(self._active_sockets)
        for sock in sockets:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                sock.close()
            except OSError:
                pass

    def stop(self) -> None:
        self._stop_event.set()
        try:
            self._server.close()
        except OSError:
            pass
        self.close_active_connections()
        self._accept_thread.join(timeout=2.0)

    def _accept_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                client, _ = self._server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            worker = threading.Thread(
                target=self._handle_client,
                args=(client,),
                daemon=True,
            )
            worker.start()

    def _handle_client(self, client: socket.socket) -> None:
        with self._lock:
            target = self._target
        if target is None:
            client.close()
            return

        upstream: socket.socket | None = None
        try:
            upstream = socket.create_connection(target, timeout=10.0)
            upstream.settimeout(None)
            client.settimeout(None)
            with self._lock:
                self._active_sockets.add(client)
                self._active_sockets.add(upstream)

            t1 = threading.Thread(
                target=_relay_stream, args=(client, upstream), daemon=True
            )
            t2 = threading.Thread(
                target=_relay_stream, args=(upstream, client), daemon=True
            )
            t1.start()
            t2.start()
            t1.join()
            t2.join()
        except OSError:
            pass
        finally:
            with self._lock:
                self._active_sockets.discard(client)
                if upstream is not None:
                    self._active_sockets.discard(upstream)
            for sock in (client, upstream):
                if sock is not None:
                    try:
                        sock.close()
                    except OSError:
                        pass


class _ControlHttpServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def __init__(self, port: int) -> None:
        self._config_lock = threading.Lock()
        self._config: dict[str, Any] = {}
        super().__init__(("127.0.0.1", port), self._make_handler())

    def set_config(self, config: dict[str, Any]) -> None:
        with self._config_lock:
            self._config = dict(config)

    def get_config(self) -> dict[str, Any]:
        with self._config_lock:
            return dict(self._config)

    def _make_handler(self) -> type[BaseHTTPRequestHandler]:
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                if self.path == "/health":
                    payload = json.dumps({"ok": True}).encode("utf-8")
                    self.send_response(200)
                elif self.path == "/config":
                    payload = json.dumps(outer.get_config()).encode("utf-8")
                    self.send_response(200)
                else:
                    payload = json.dumps({"error": "not found"}).encode("utf-8")
                    self.send_response(404)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                # Silence per-request stderr noise during E2E runs.
                return

        return Handler


class _DriverHttpServer(ThreadingHTTPServer):
    """Dual-backend (Zakura + Zebra) E2E HTTP driver."""

    # Join in-flight handlers on shutdown so a fork miner always exits its
    # Compose context, even when flutter drive is interrupted.
    daemon_threads = False
    allow_reuse_address = True

    def get_request(self):
        sock, address = super().get_request()
        sock.settimeout(30)
        return sock, address

    def __init__(self, port: int) -> None:
        self._lock = threading.Lock()
        self._driver: Any = None
        super().__init__(("127.0.0.1", port), self._make_handler())

    def set_driver(self, driver: Any) -> None:
        with self._lock:
            self._driver = driver

    def get_driver(self) -> Any:
        with self._lock:
            return self._driver

    def _make_handler(self) -> type[BaseHTTPRequestHandler]:
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def _send(self, status: int, data: dict[str, Any]) -> None:
                payload = json.dumps(data).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def do_GET(self) -> None:  # noqa: N802
                if self.path == "/health":
                    self._send(200, {"ok": True})
                    return
                self._send(404, {"error": "not found"})

            def do_POST(self) -> None:  # noqa: N802
                driver = outer.get_driver()
                if driver is None:
                    self._send(503, {"error": "no active regtest backend"})
                    return
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    raw = self.rfile.read(length) if length else b"{}"
                    body = json.loads(raw.decode("utf-8"))
                    if self.path == "/fund-confirmed":
                        txid = driver.fund_confirmed(
                            str(body["address"]),
                            str(body.get("amount", "0.25")),
                            int(body.get("confirmations", 10)),
                        )
                        self._send(200, {"txid": txid})
                        return
                    if self.path in ("/fund-unmined", "/fund-unmined-prepared"):
                        txid = driver.fund_unmined(
                            str(body["address"]),
                            str(body.get("amount", "0.25")),
                        )
                        self._send(200, {"txid": txid})
                        return
                    if self.path == "/fund-unmined-expiring":
                        txid, expiry = driver.fund_expiring(str(body["address"]), str(body["amount"]))
                        self._send(200, {"txid": txid, "expiryHeight": expiry})
                        return
                    if self.path == "/mine-to-expiry":
                        driver.mine_to_expiry(str(body["txid"]), int(body["expiryHeight"]))
                        self._send(200, {"ok": True})
                        return
                    if self.path == "/replace-claim-branch":
                        driver.replace_claim_branch(int(body["forkHeight"]), body["txids"])
                        self._send(200, {"ok": True})
                        return
                    if self.path == "/mine":
                        driver.mine(int(body.get("blocks", 1)))
                        self._send(200, {"ok": True})
                        return
                    self._send(404, {"error": f"unsupported path: {self.path}"})
                except Exception as exc:  # noqa: BLE001
                    self._send(500, {"error": str(exc)})

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

        return Handler


@contextmanager
def funding_server(driver):
    """Retain mature coinbase allocation across Rust test helper invocations."""
    with _DriverHttpServer(0) as server:
        server.set_driver(driver)
        thread = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
        thread.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            thread.join()


class LaneProxy:
    """Context manager providing stable loopback proxy + config + driver ports for a lane."""

    def __init__(self, ports: LanePorts | None = None) -> None:
        self.ports = ports or LanePorts.for_lane(0)
        self._lwd = DynamicTcpForwarder(self.ports.lwd_port)
        self._rpc = DynamicTcpForwarder(self.ports.rpc_port)
        self._control = _ControlHttpServer(self.ports.control_port)
        self._driver = _DriverHttpServer(self.ports.driver_port)
        self.ports = LanePorts(
            lane=self.ports.lane,
            lwd_port=self._lwd.listen_port,
            rpc_port=self._rpc.listen_port,
            control_port=self._control.server_address[1],
            driver_port=self._driver.server_address[1],
        )
        self._control_thread = threading.Thread(
            target=self._control.serve_forever,
            kwargs={"poll_interval": 0.2},
            name=f"e2e-control-{self.ports.control_port}",
            daemon=True,
        )
        self._driver_thread = threading.Thread(
            target=self._driver.serve_forever,
            kwargs={"poll_interval": 0.2},
            name=f"e2e-driver-{self.ports.driver_port}",
            daemon=True,
        )

    def start(self) -> "LaneProxy":
        self._lwd.start()
        self._rpc.start()
        self._control_thread.start()
        self._driver_thread.start()
        return self

    def configure_run(
        self,
        *,
        scenario: str,
        backend: str,
        lwd_upstream_port: int,
        rpc_upstream_port: int,
        nu63_height: int,
        birthday_height: int,
        nu7_height: int = 0xFFFFFFFF,
        nu8_height: int = 0xFFFFFFFF,
        pq_height: int = 0xFFFFFFFF,
        driver: Any = None,
        extra: dict[str, Any] | None = None,
    ) -> None:
        self._lwd.close_active_connections()
        self._rpc.close_active_connections()
        if lwd_upstream_port > 0:
            self._lwd.set_target("127.0.0.1", lwd_upstream_port)
        else:
            self._lwd.clear_target()
        if rpc_upstream_port > 0:
            self._rpc.set_target("127.0.0.1", rpc_upstream_port)
        else:
            self._rpc.clear_target()
        self._driver.set_driver(driver)
        config: dict[str, Any] = {
            "scenario": scenario,
            "backend": backend,
            "nu63_height": int(nu63_height),
            "nu7_height": int(nu7_height),
            "nu8_height": int(nu8_height),
            "pq_height": int(pq_height),
            "birthday_height": int(birthday_height),
            "lightwalletd_url": self.ports.lwd_url,
            "zcashd_rpc_url": self.ports.rpc_url,
            "driver_url": self.ports.driver_url,
        }
        if extra:
            config.update(extra)
        self._control.set_config(config)

    def clear_run(self) -> None:
        self._lwd.clear_target()
        self._rpc.clear_target()
        self._driver.set_driver(None)
        self._lwd.close_active_connections()
        self._rpc.close_active_connections()

    def stop(self) -> None:
        self._lwd.stop()
        self._rpc.stop()
        self._control.shutdown()
        self._control.server_close()
        self._control_thread.join(timeout=2.0)
        self._driver.shutdown()
        self._driver.server_close()
        self._driver_thread.join(timeout=2.0)

    def __enter__(self) -> "LaneProxy":
        return self.start()

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.stop()
