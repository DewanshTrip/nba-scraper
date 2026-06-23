# Project page

A standalone, recruiter-facing page for the NBA stats pipeline: architecture
overview, the key engineering tradeoffs, and four embedded charts.

## Files

- `index.html` — the whole page, self-contained.
- `plotly.min.js` — charting library, vendored locally so the page has zero
  external dependencies (works offline and on any static host).

## Hosting on GitHub Pages

Pages can only serve one site per repo from a single folder, so the simplest
setup is to move these two files to the repo root (or a `/docs` folder) and
point Pages at it:

1. Repo **Settings → Pages**.
2. Source: **Deploy from a branch**, branch `main`, folder `/ (root)` or
   `/docs` depending on where you put the files.
3. Save. The site goes live at `https://<user>.github.io/<repo>/`.

> Note: the rest of this repo (the scraper, Terraform, Docker) is a backend
> service that Pages cannot run — only this page is meant for Pages.

## Using your real data

The charts currently use clearly-labeled sample numbers so the page renders
on its own. To plot your actual scrape, export the `player_leaders` table and
wire it into the chart calls in `index.html` — there's a comment block in the
`<script>` with the exact SQL and where to hook in `fetch('data.json')`.
