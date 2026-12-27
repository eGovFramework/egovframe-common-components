"""Shared primitives for the work sheet session and its independent supervisor."""
import datetime
from pathlib import Path
import sys
import time
import uuid


BASE = Path(__file__).resolve().parent


class SheetError(Exception):
    def __init__(self, code, run_id=None):
        super().__init__(code)
        self.code = code
        self.run_id = run_id


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z')


def new_id():
    return str(uuid.uuid4())


def valid_id(value):
    if not isinstance(value, str) or len(value) != 36:
        return False
    try:
        parsed = uuid.UUID(value)
    except ValueError:
        return False
    return parsed.version == 4 and str(parsed) == value


if sys.platform == 'darwin':
    # Darwin CLOCK_MONOTONIC_RAW includes sleep, unlike mach_absolute_time.
    def ticks():
        return time.clock_gettime(time.CLOCK_MONOTONIC_RAW)
else:
    def ticks():
        return time.clock_gettime(time.CLOCK_BOOTTIME)
