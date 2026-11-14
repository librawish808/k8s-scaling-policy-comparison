import json
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
import sys


MOCK_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(MOCK_DIR))

from mock_server import MockHandler  # noqa: E402


class MockServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), MockHandler)
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=2)

    def request_json(self, path: str, method: str = "GET", body=None):
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}",
            data=data,
            method=method,
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request, timeout=2) as response:
            return response.status, json.loads(response.read().decode("utf-8"))

    def test_health(self) -> None:
        status, payload = self.request_json("/health")
        self.assertEqual(status, 200)
        self.assertEqual(payload["status"], "ok")

    def test_work_and_metrics(self) -> None:
        status, payload = self.request_json(
            "/work", method="POST", body={"delay_ms": 1}
        )
        self.assertEqual(status, 200)
        self.assertTrue(payload["success"])

        with urllib.request.urlopen(
            f"http://127.0.0.1:{self.port}/metrics", timeout=2
        ) as response:
            metrics = response.read().decode("utf-8")
        self.assertIn("mock_work_requests_total", metrics)
        self.assertIn("mock_work_duration_seconds_count", metrics)


if __name__ == "__main__":
    unittest.main()

