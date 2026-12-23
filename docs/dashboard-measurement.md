# Dashboard speed and freshness: what is logged

Goal: the slowest 5% of dashboard loads under 0.5 s, without worsening these two figures.
Both come from production log lines (Orchard log search, `q` = the first word of the line). No names or IDs are in them.

## Freshness: `hackatime_freshness`

    hackatime_freshness via=page elapsed=1.240 outcome=success changed=true
    hackatime_freshness via=page elapsed=2.010 outcome=skipped changed=unknown error=RetryableError code=rate_limited
    hackatime_freshness via=page elapsed=0.900 outcome=failed changed=unknown error=KeyError

One line per background sync a dashboard request queued (at most one per player per minute).
`elapsed` is seconds from the request until the hours were credited, or the failure.
`via` is `page` (a dashboard shown to the player), `background` (the page's own 45-second check) or `prefetch` (hover).
`outcome=not_run` means the player or the Hackatime source was gone by the time the job ran.

- Freshness delay: the median and 95th percentile of `elapsed` where `outcome=success`; also the share of lines that are not `success`.
- Stale dashboards: among `via=page outcome=success` lines, the share with `changed=true`. It is a ceiling: a sync that
  finished before the page was drawn counts too (compare `elapsed` with the page's server time).

## Page complete: `dashboard_timing`

    dashboard_timing kind=load ttfb=180 dom=420 load=910 complete=930
    dashboard_timing kind=turbo complete=310

Milliseconds, one line per dashboard view. `load` is a full page load, `turbo` an in-site link (timed from the click).
`complete` is when fonts and non-lazy images are in too. Figure: the 95th percentile of `complete`, for each `kind`.
A player who leaves before the page is complete, or whose tab was hidden on the way, sends nothing.
