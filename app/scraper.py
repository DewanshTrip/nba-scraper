"""
Pulls scoring leaderboards off stats.nba.com.

The NBA's stats site has an undocumented JSON API behind it. We hit the
leagueLeaders endpoint for each season and season type, then stack the
results into one DataFrame. Nothing fancy, but the headers matter a lot
(see below) and the site doesn't like being hammered, so we space the
requests out.
"""

import logging
import random
import time

import pandas as pd
import requests

log = logging.getLogger(__name__)

BASE_URL = "https://stats.nba.com/stats/leagueLeaders"

# Without a believable browser fingerprint stats.nba.com just returns a 403.
# This particular set (mobile Chrome on Android, the nba.com origin/referer)
# is what reliably gets through. If scraping suddenly starts failing with
# 403s, this is the first thing to check -- they change what they accept.
HEADERS = {
    "Accept": "*/*",
    "Accept-Encoding": "gzip, deflate, br, zstd",
    "Accept-Language": "en-US,en;q=0.9",
    "Connection": "keep-alive",
    "Host": "stats.nba.com",
    "Origin": "https://www.nba.com",
    "Referer": "https://www.nba.com/",
    "Sec-Ch-Ua": '"Chromium";v="122", "Not(A:Brand";v="24", "Google Chrome";v="122"',
    "Sec-Ch-Ua-Mobile": "?1",
    "Sec-Ch-Ua-Platform": "Android",
    "Sec-Fetch-Dest": "empty",
    "Sec-Fetch-Mode": "cors",
    "Sec-Fetch-Site": "same-site",
    "User-Agent": (
        "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) "
        "AppleWebKit/537.36 (KHTML, like Gecko) "
        "Chrome/122.0.0.0 Mobile Safari/537.36"
    ),
}

SEASON_TYPES = ["Regular Season", "Playoffs"]


def default_seasons(start_year=2010, end_year=2019):
    """
    Turn a span of years into NBA season strings.

    The NBA labels a season by the calendar years it straddles, so the
    season that tipped off in 2010 is "2010-11". Given 2010 through 2019
    you get every season string from "2010-11" up to "2019-20".
    """
    return [f"{year}-{str(year + 1)[-2:]}" for year in range(start_year, end_year + 1)]


def _fetch_one(season, season_type, session, timeout=30):
    """
    Grab a single leaderboard and hand it back as a DataFrame.

    The response is JSON with the column names and the rows stored
    separately, so we glue them together. We also tack on which season and
    season type the rows came from, since the API doesn't echo that back and
    we'd lose track once everything is concatenated.
    """
    params = {
        "LeagueID": "00",
        "PerMode": "PerGame",
        "Scope": "S",
        "Season": season,
        "SeasonType": season_type,
        "StatCategory": "PTS",
    }

    response = session.get(BASE_URL, params=params, headers=HEADERS, timeout=timeout)
    response.raise_for_status()

    result_set = response.json()["resultSet"]
    df = pd.DataFrame(result_set["rowSet"], columns=result_set["headers"])

    # Prepend the two columns we're adding so they read left-to-right first.
    df.insert(0, "season_type", season_type)
    df.insert(0, "year", season)
    return df


def scrape(seasons=None, season_types=None, min_delay=5.0, max_delay=40.0):
    """
    Walk every season/season-type combination and return one big DataFrame.

    Between each request we sleep for a random stretch of time. The
    randomness is deliberate -- a fixed interval looks like a bot and is
    easier to rate-limit, whereas jittered delays pass for a person clicking
    around. For local testing you'll want to pass tiny delays; for the real
    multi-year pull the defaults keep us well-behaved.
    """
    seasons = seasons or default_seasons()
    season_types = season_types or SEASON_TYPES

    collected = []
    started_at = time.time()

    # One session for the whole run so the TCP connection gets reused instead
    # of being torn down and rebuilt on every request.
    with requests.Session() as session:
        for season in seasons:
            for season_type in season_types:
                log.info("Scraping %s %s", season, season_type)
                collected.append(_fetch_one(season, season_type, session))

                pause = random.uniform(min_delay, max_delay)
                log.info("Waiting %.1fs before the next request", pause)
                time.sleep(pause)

    everything = pd.concat(collected, axis=0, ignore_index=True)

    # Lowercase the NBA's SHOUTING column names so they make for sane,
    # quote-free Postgres columns down the line.
    everything.columns = [c.lower() for c in everything.columns]

    minutes = (time.time() - started_at) / 60
    log.info("Got %d rows across %d seasons in %.1f min",
             len(everything), len(seasons), minutes)
    return everything
