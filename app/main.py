"""
Entry point for the scraper job.

This is meant to run once and exit -- as a docker container, an ECS
scheduled task, or just `python main.py` on your machine. It reads its
settings from the environment, checks the database is reachable, scrapes,
writes, and reports how it went through the exit code (0 = fine,
1 = something broke).

Environment variables:
    DATABASE_URL   postgresql+psycopg2://user:pass@host:5432/db   (required)
    START_YEAR     first season's start year   (default 2010)
    END_YEAR       last season's start year    (default 2019)
    MIN_DELAY      shortest pause between requests, seconds  (default 5)
    MAX_DELAY      longest pause between requests, seconds   (default 40)
    LOG_LEVEL      INFO, DEBUG, etc.           (default INFO)
"""

import logging
import os
import sys

from db import get_engine, healthcheck, write
from scraper import default_seasons, scrape


def env_int(name, default):
    """Read an env var as an int, falling back to a default if it's unset."""
    return int(os.environ.get(name, default))


def env_float(name, default):
    """Same as env_int but for floats (the delay knobs)."""
    return float(os.environ.get(name, default))


def main():
    logging.basicConfig(
        level=os.environ.get("LOG_LEVEL", "INFO"),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    log = logging.getLogger("nba")

    seasons = default_seasons(env_int("START_YEAR", 2010), env_int("END_YEAR", 2019))

    # Check the database first. If we can't reach it there's no reason to
    # spend several minutes scraping, so bail out early with an error.
    try:
        engine = get_engine()
        healthcheck(engine)
        log.info("Database connection looks good")
    except Exception:
        log.exception("Couldn't connect to the database, giving up")
        return 1

    # Now do the actual work. Any failure here -- a 403 from the NBA, a write
    # error, whatever -- gets logged with a full traceback and turns into a
    # non-zero exit so the scheduler knows the run didn't succeed.
    try:
        df = scrape(
            seasons=seasons,
            min_delay=env_float("MIN_DELAY", 5.0),
            max_delay=env_float("MAX_DELAY", 40.0),
        )
        rows = write(df, engine)
        log.info("All done -- %d rows saved", rows)
    except Exception:
        log.exception("Scrape or write failed")
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
