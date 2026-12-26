import http.client
import json
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor

import gateway_session

PROVIDER, MODEL, PROMPT = "baze", "example/text", "공개 질문"


def post(session, barrier=None):
    body = json.dumps({
        "model": MODEL,
        "stream": True,
        "messages": [
            {"role": "system", "content": "Answer"},
            {"role": "user", "content": PROMPT},
        ],
    }, ensure_ascii=False).encode("utf-8")
    headers = {
        "Authorization": "Bearer " + session.nonce,
        "Content-Type": "application/json",
    }
    conn = http.client.HTTPConnection(session.host, timeout=5)
    try:
        if barrier is not None:
            barrier.wait(timeout=5)
        conn.request("POST", "/v1/chat/completions", body=body, headers=headers)
        resp = conn.getresponse()
        resp.read()
        return resp.status
    except (OSError, http.client.HTTPException):
        return None
    finally:
        conn.close()


class OneTurnGatewayTest(unittest.TestCase):
    def start_worker(self, session, count):
        session.timeout = 5

        def run():
            for _ in range(count):
                session.handle_request()

        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 10)
        return thread

    def test_simultaneous_valid_requests_on_same_session(self):
        calls = []

        def exchange():
            calls.append(1)
            return "ok"

        with gateway_session.Session(PROVIDER, MODEL, PROMPT, exchange) as s:
            thread = self.start_worker(s, 2)
            barrier = threading.Barrier(2)
            with ThreadPoolExecutor(max_workers=2) as pool:
                futures = [pool.submit(post, s, barrier) for _ in range(2)]
                statuses = [f.result(timeout=10) for f in futures]
            thread.join(10)
            self.assertFalse(thread.is_alive())
            self.assertEqual(sorted(statuses), [200, 403])
            self.assertEqual(len(calls), 1)
            self.assertTrue(s.used)

    def test_lost_response_blocks_retry(self):
        calls = []

        def exchange():
            calls.append(1)
            raise OSError("upstream lost")

        with gateway_session.Session(PROVIDER, MODEL, PROMPT, exchange) as s:
            thread = self.start_worker(s, 2)
            self.assertIsNone(post(s))
            self.assertFalse(s.sent)
            second = post(s)
            thread.join(10)
            self.assertFalse(thread.is_alive())
            self.assertEqual(second, 403)
            self.assertEqual(len(calls), 1)
            self.assertTrue(s.used)
            self.assertFalse(s.sent)
