"""A small client for the sidetree index process, shared by the end-to-end checks.

Starts the executable, sends one JSON request per line, and reads responses and events
from its standard output. Run the checks with: python3 tests/index/e2e.py
"""
import json
import os
import queue
import subprocess
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
EXECUTABLE = os.environ.get(
    "SIDETREE_INDEX", os.path.join(HERE, "..", "..", "index", "sidetree-index")
)


class Index:
    def __init__(self, log=None):
        """`log` is an open file that receives the process's standard error."""
        self.process = subprocess.Popen(
            [EXECUTABLE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log, bufsize=0
        )
        self.lines = queue.Queue()
        self.events = []
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for raw in self.process.stdout:
            self.lines.put((time.perf_counter(), json.loads(raw)))
        self.lines.put((time.perf_counter(), None))

    def send_raw(self, text):
        self.process.stdin.write(text.encode() + b"\n")
        self.process.stdin.flush()

    def _next(self, timeout):
        at, message = self.lines.get(timeout=timeout)
        if message is None:
            raise EOFError("the index process closed its output")
        return at, message

    def wait_response(self, wanted_id, timeout=60):
        """Returns (seconds since call, response); events seen meanwhile go to self.events."""
        started = time.perf_counter()
        while True:
            at, message = self._next(timeout)
            if message.get("id") == wanted_id:
                return at - started, message
            self.events.append(message)

    def request(self, op, timeout=60, **fields):
        self.next_id += 1
        self.send_raw(json.dumps({"id": self.next_id, "op": op, **fields}))
        return self.wait_response(self.next_id, timeout)

    def wait_event(self, matches, timeout=60):
        """Returns the first event for which matches(event) is true, from now or earlier."""
        for event in self.events:
            if matches(event):
                self.events.remove(event)
                return event
        deadline = time.perf_counter() + timeout
        while True:
            _, message = self._next(max(0.01, deadline - time.perf_counter()))
            if "event" in message and matches(message):
                return message
            self.events.append(message)

    def close(self):
        _, response = self.request("close")
        return response, self.process.wait(timeout=10)
