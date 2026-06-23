"""
Saves the scraped data into Postgres.

The connection string comes entirely from DATABASE_URL, which is the one
knob that differs between running on a laptop and running in the cloud.
Everything else here is the same in both places.
"""

import logging
import os

import pandas as pd
from sqlalchemy import create_engine, text

log = logging.getLogger(__name__)

TABLE_NAME = "player_leaders"


def get_engine():
    """
    Build the SQLAlchemy engine from DATABASE_URL.

    pool_pre_ping is on because RDS quietly drops connections that have been
    idle for a while. Without it, the first query after a lull blows up with
    a stale-connection error; with it, SQLAlchemy checks the connection is
    alive and transparently reconnects.
    """
    url = os.environ.get("DATABASE_URL")
    if not url:
        raise RuntimeError("DATABASE_URL isn't set -- I don't know where to write")
    return create_engine(url, pool_pre_ping=True)


def write(df, engine, if_exists="append"):
    """
    Push a DataFrame into the player_leaders table and return the row count.

    Each batch gets a run_inserted_at timestamp before it goes in. That way
    every scrape is appended as its own snapshot rather than clobbering the
    last one, so you can look back at how the numbers changed over time. If
    you'd rather keep only the newest pull, call this with if_exists="replace".
    """
    if df.empty:
        log.warning("Nothing to write -- the DataFrame came back empty")
        return 0

    # Copy first so we don't mutate the caller's DataFrame by adding a column.
    df = df.copy()
    df["run_inserted_at"] = pd.Timestamp.utcnow()

    df.to_sql(
        TABLE_NAME,
        engine,
        if_exists=if_exists,
        index=False,
        method="multi",   # bundle rows into multi-value INSERTs
        chunksize=500,     # ...but not so many per statement that we hit limits
    )

    log.info("Wrote %d rows to %s", len(df), TABLE_NAME)
    return len(df)


def healthcheck(engine):
    """
    Confirm we can actually reach the database before doing real work.

    There's no point spending several minutes scraping only to discover at
    the very end that the DB was unreachable the whole time. A trivial
    SELECT 1 fails fast if something's wrong with the connection.
    """
    with engine.connect() as conn:
        conn.execute(text("SELECT 1"))
    return True
