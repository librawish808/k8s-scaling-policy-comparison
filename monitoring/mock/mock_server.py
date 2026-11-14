"""Dependency-free local API used while the real services are unavailable."""

from __future__ import annotations

import argparse
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any


class Metrics:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.requests_total = 0
        self.failures_total = 0
        self.duration_seconds_sum = 0.0

    def record(self, duration_seconds: float, failed: bool) -> None:
        with self._lock:
            self.requests_total += 1
            self.duration_seconds_sum += duration_seconds
            if failed:
                self.failures_total += 1

    def render(self) -> str:
        with self._lock:
            total = self.requests_total
            failures = self.failures_total
            duration_sum = self.duration_seconds_sum

        return "\n".join(
            [
                "# HELP mock_work_requests_total Total number of /work requests.",
                "# TYPE mock_work_requests_total counter",
                f"mock_work_requests_total {total}",
                "# HELP mock_work_failures_total Total failed /work requests.",
                "# TYPE mock_work_failures_total counter",
                f"mock_work_failures_total {failures}",
                "# HELP mock_work_duration_seconds_sum Total /work processing time.",
                "# TYPE mock_work_duration_seconds_sum counter",
                f"mock_work_duration_seconds_sum {duration_sum:.6f}",
                "# HELP mock_work_duration_seconds_count Number of timed /work requests.",
                "# TYPE mock_work_duration_seconds_count counter",
                f"mock_work_duration_seconds_count {total}",
                "",
            ]
        )


METRICS = Metrics()


class MockHandler(BaseHTTPRequestHandler):
    server_version = "Team09Mock/0.1"

    def _send_json(self, status: int, payload: dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/health":
            self._send_json(200, {"status": "ok", "service": "mock"})
            return

        if self.path == "/metrics":
            body = METRICS.render().encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        self._send_json(404, {"error": "not_found", "path": self.path})

    def do_POST(self) -> None:  # noqa: N802
        if self.path != "/work":
            self._send_json(404, {"error": "not_found", "path": self.path})
            return

        started = time.perf_counter()
        failed = False
        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length else b"{}"
            request = json.loads(raw.decode("utf-8"))

            delay_ms = max(0, min(int(request.get("delay_ms", 20)), 10_000))
            should_fail = bool(request.get("fail", False))
            time.sleep(delay_ms / 1000)

            elapsed_ms = round((time.perf_counter() - started) * 1000, 3)
            if should_fail:
                failed = True
                self._send_json(
                    500,
                    {"service": "mock", "success": False, "elapsed_ms": elapsed_ms},
                )
                return

            self._send_json(
                200,
                {"service": "mock", "success": True, "elapsed_ms": elapsed_ms},
            )
        except (ValueError, TypeError, json.JSONDecodeError) as exc:
            failed = True
            self._send_json(400, {"error": "invalid_request", "detail": str(exc)})
        finally:
            METRICS.record(time.perf_counter() - started, failed)

    def log_message(self, format: str, *args: Any) -> None:
        print(f"[{self.log_date_time_string()}] {format % args}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Run the Team 09 local Mock API.")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8000)
    args = parser.parse_args()

    server = ThreadingHTTPServer((args.host, args.port), MockHandler)
    print(f"Mock API: http://localhost:{args.port}")
    print(f"Health:   http://localhost:{args.port}/health")
    print(f"Metrics:  http://localhost:{args.port}/metrics")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping Mock API...")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()

