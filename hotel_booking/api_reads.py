"""Read-your-writes routing for a short period after a successful write."""
import re
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from enum import Enum
from typing import Callable

from fastapi import Request
from fastapi.responses import Response

COOKIE_NAME = "hotel-wrote-at"
_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
_ONE_MS = timedelta(milliseconds=1)
_LATEST_MS = int((datetime.max.replace(tzinfo=timezone.utc) - _EPOCH) / _ONE_MS)
_WHOLE_MS = re.compile(r"[0-9]{1,15}")
READ_FROM_HEADER = "Hotel-Read-From"


class ReadFrom(Enum):
    REPLICA = "replica"
    PRIMARY = "primary"


@dataclass(frozen=True)
class ReadAnswer:
    result: Response
    read_from: ReadFrom


class ReadYourWrites:
    """Send this client's reads to primary briefly after a successful write."""

    def __init__(self, now: Callable[[], datetime], window: timedelta) -> None:
        self._now = now
        self._window = window

    def remember(self, response: Response) -> None:
        written_at = self._now().astimezone(timezone.utc)
        milliseconds = int((written_at - _EPOCH) / _ONE_MS)
        response.set_cookie(
            COOKIE_NAME,
            str(milliseconds),
            max_age=max(0, int(self._window.total_seconds())),
            path="/",
            samesite="lax",
            httponly=True,
        )

    def choose(self, request: Request) -> ReadFrom:
        value = request.cookies.get(COOKIE_NAME)
        if value is None or not _WHOLE_MS.fullmatch(value):
            return ReadFrom.REPLICA

        milliseconds = int(value)
        if milliseconds > _LATEST_MS:
            return ReadFrom.REPLICA

        try:
            written_at = _EPOCH + timedelta(milliseconds=milliseconds)
        except OverflowError:
            return ReadFrom.REPLICA

        age = self._now().astimezone(timezone.utc) - written_at
        if timedelta(0) <= age < self._window:
            return ReadFrom.PRIMARY
        return ReadFrom.REPLICA
