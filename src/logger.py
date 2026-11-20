"""Logging setup for standalone entrypoints.

Convention: a module only does `logger = logging.getLogger(__name__)` and never attaches
handlers. The root logger is configured once, by the entrypoint being run, through
`configure_logging()`; module loggers propagate their records up to it.

Do not call `configure_logging()` from code running under an orchestrator (e.g. Airflow) —
it already configures the root logger and collects task logs itself; our handlers on top
of that would emit every record twice and write a second, redundant log file.
"""

import logging
import sys
import time
from datetime import UTC, datetime

from config import PROJECT_ROOT

LOG_DIR = PROJECT_ROOT / "logs"
LOG_FORMAT = "%(asctime)s | %(levelname)s | %(name)s | %(message)s"
# ISO-8601 with an explicit `Z`: a timestamp without a zone cannot be correlated with
# database or cloud logs, which are all kept in UTC.
DATE_FORMAT = "%Y-%m-%dT%H:%M:%SZ"


def _utc_formatter() -> logging.Formatter:
    formatter = logging.Formatter(LOG_FORMAT, datefmt=DATE_FORMAT)
    # Set on this instance only. Assigning `logging.Formatter.converter` would switch every
    # formatter in the process, including ones owned by other libraries.
    formatter.converter = time.gmtime
    return formatter


def configure_logging(level: int = logging.INFO) -> None:
    """Send root-logger records to stdout and to a daily file in `logs/`, all in UTC.

    Does nothing if the root logger already has handlers (for example under pytest):
    `logging.basicConfig` refuses to reconfigure on its own, so no hand-written guard.
    """
    LOG_DIR.mkdir(exist_ok=True)
    formatter = _utc_formatter()

    # One file per UTC day, opened lazily (`delay=True`): runs on the same day append to a
    # single file, and a process that never logs does not leave an empty file behind.
    file_handler = logging.FileHandler(
        LOG_DIR / f"pipeline_{datetime.now(UTC):%Y-%m-%d}.log",
        delay=True,
        encoding="utf-8",
    )
    stream_handler = logging.StreamHandler(sys.stdout)
    for handler in (stream_handler, file_handler):
        handler.setFormatter(formatter)

    logging.basicConfig(level=level, handlers=[stream_handler, file_handler])
