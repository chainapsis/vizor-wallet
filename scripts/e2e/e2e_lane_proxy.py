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


class LaneProxy:
    """Context manager providing stable loopback proxy + config ports for a lane."""

    def __init__(self, ports: LanePorts | None = None) -> None:
        self.ports = ports or LanePorts.for_lane(0)
        self._lwd = DynamicTcpForwarder(self.ports.lwd_port)
        self._rpc = DynamicTcpForwarder(self.ports.rpc_port)
        self._control = _ControlHttpServer(self.ports.control_port)
        self.ports = LanePorts(
            lane=self.ports.lane,
            lwd_port=self._lwd.listen_port,
            rpc_port=self._rpc.listen_port,
            control_port=self._control.server_address[1],
        )
        self._control_thread = threading.Thread(
            target=self._control.serve_forever,
            kwargs={"poll_interval": 0.2},
            name=f"e2e-control-{self.ports.control_port}",
            daemon=True,
        )

    def start(self) -> "LaneProxy":
        self._lwd.start()
        self._rpc.start()
        self._control_thread.start()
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
    ) -> None:
        self._lwd.close_active_connections()
        self._rpc.close_active_connections()
        self._lwd.set_target("127.0.0.1", lwd_upstream_port)
        self._rpc.set_target("127.0.0.1", rpc_upstream_port)
        self._control.set_config(
            {
                "scenario": scenario,
                "backend": backend,
                "nu63_height": int(nu63_height),
                "nu7_height": int(nu7_height),
                "nu8_height": int(nu8_height),
                "pq_height": int(pq_height),
                "birthday_height": int(birthday_height),
                "lightwalletd_url": self.ports.lwd_url,
                "zcashd_rpc_url": self.ports.rpc_url,
            }
        )

    def clear_run(self) -> None:
        self._lwd.clear_target()
        self._rpc.clear_target()
        self._lwd.close_active_connections()
        self._rpc.close_active_connections()

    def stop(self) -> None:
        self._lwd.stop()
        self._rpc.stop()
        self._control.shutdown()
        self._control.server_close()
        self._control_thread.join(timeout=2.0)

    def __enter__(self) -> "LaneProxy":
        return self.start()

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.stop()
