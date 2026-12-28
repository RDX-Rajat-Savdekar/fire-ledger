# fire-ledger

**Question:** four agencies describe the same California wildfire with different names, sizes and dates. Can they become
one record per fire, without hiding the disagreement, and reach a phone that is often offline?

```mermaid
flowchart TD
    A[CAL FIRE list<br>points, no shared id] --> R
    B[FRAP<br>final outlines] --> R
    C[WFIGS<br>federal outlines] --> R
    D[Aircraft perimeters<br>many per fire] --> R
    E[DINS<br>building inspections] --> R
    F[VIIRS<br>satellite detections] --> R
    R[Raw files, unchanged<br>source, time, checksum] --> S[One shape<br>UTC, acres, WGS 84]
    S --> M{Same fire?}
    M -->|same| G[One fire<br>every losing value kept]
    M -->|not sure| Q[Review: a person decides]
    M -->|separate| G
    G --> P[(PostGIS)]
    P <-->|changes since N<br>actions with their own id| T[Offline phone]
    X[firerisk-la<br>weather grid, fire spread] -->|copied once| P
```

The iPhone app is in [ios/](ios/README.md): risk map, spread, fires, and field reports that work without signal.

![Three screens of the app](ios/docs/overview.png)

## Run it

```bash
docker compose up -d --build --wait     # database and API, on this computer only
uv sync
uv run python -m fireledger.fetch       # about 78 MB from public servers
uv run python -m fireledger.load        # clean rows into PostGIS
uv run python -m fireledger.merge       # one record per fire
uv run python -m fireledger.review      # settle doubtful pairs on a map: http://127.0.0.1:8011
uv run python -m fireledger.evaluate    # how often is the matching right?
uv run python -m fireledger.simulate    # phones on a bad network
uv run python -m fireledger.risk        # optional: weather and spread from a running firerisk-la
uv run pytest -q                        # needs only the database, no downloads
```

API docs: http://127.0.0.1:8010/docs. The VIIRS files are optional (`fetch import-viirs <folder>`); without them every fire
says satellite `"checked": false`.

## What came out (measured 2026-12-27)

| | |
|---|---|
| Source records | 2,529 fire records (CAL FIRE 1,121, WFIGS 887, FRAP 521), 556 aircraft perimeters, 32,293 inspected buildings, 7,247 satellite detections |
| Seasons | 2025 and 2026; FRAP and DINS have no 2026 fires yet, the aircraft layer has only 2026 |
| Fires after merging | 1,901, of which 514 have two or three agencies behind them |
| Waiting for a person | 241 pairs, touching 164 fires |
| Could not be placed | 75 aircraft perimeters and 84 inspected incidents (642 buildings, 2.0%) |
| Second run | 0 rows added, 0 fires changed |

The sources do disagree. The chosen value is bold; the API returns all of them with source and time.

| Fire | CAL FIRE | FRAP | WFIGS |
|---|---|---|---|
| Eaton, acres | 14,021 | **14,056** | 14,021 |
| Palisades, acres | 23,448 | **23,449** | 23,448 |
| Kenneth, acres | 1,052 | **1,012** | 999 |

### How a fire grew

`GET /v1/fires/{id}/outlines` returns the aircraft outlines of one fire, oldest first. 160 fires have at least one and 58 have two
or more. All are from 2026.

| Bouquet Fire, October 2026 (UTC) | Acres | Flown for |
|---|---|---|
| 3 Oct 23:49 | 710 | USFS |
| 4 Oct 00:26 | 843 | USFS |
| 4 Oct 04:09 | 1,048 | FIRIS |
| 4 Oct 23:37 | 1,040 | USFS |

An outline can shrink, because each flight maps again from scratch. The numbers are shown as published, not smoothed.

Each fire also has `reported_location`, the point an agency gave (1,695 of 1,901 fires). It is where the fire was reported,
often a road junction, not where investigators say it began. CAL FIRE's point is used first: the federal one is missing in 53 of 887
records and more than 5 km from the mapped fire in 83.

### Is the matching right?

| Test | Merged correctly | True pairs merged automatically | Merged or sent to review |
|---|---|---|---|
| WFIGS and FRAP, official ids hidden from the rule, then used as truth (614 pairs) | 188 of 192 | 188 of 192 | 191 of 192 |
| CAL FIRE pairs, labels drafted by an AI, not yet confirmed by a person (112 pairs, chosen to be hard) | 45 of 45 | 45 of 72 | 70 of 72 |

- In the first test, the 4 "wrong" merges have the same name, place and day. They look like fires entered twice under two ids.
- 45 of 45 still allows a true rate as low as 92% (95% interval). Weighted back to all 1,870 CAL FIRE pairs, about 90% of
  true pairs merge automatically and 0.6% are missed silently.
- **Limits of the second test:** the labels were drafted by Claude, which also wrote the rule, and are **not yet confirmed by
  a person**. The review page has a second job for that, which hides the draft label until you answer. 8 more pairs were
  "unsure" and left out. The rule was written after looking at the same two seasons, so a new season could score lower.

### Does sync lose anything?

Six runs of the simulation: 72 phones and 4,120 actions, through a proxy that cut connections before the server (383), lost
the answer after the server had finished (66, 32 of them pushes) and delivered requests twice (45), while the server was killed 18 times.
**0 actions lost, 0 stored twice, all 72 phones equal to the database.** 1,272 actions met a conflict and were reported as one.

To check the checker, three faults were put in on purpose: no resend protection, a bookmark that skips, no lock on change
numbers. The simulation caught the first two in 2 of 2 runs each and the third in 1 of 2, so the lock also has its own test
that fails every time without it.

All fires for Los Angeles County: 88 fires, 55 KB compressed.

## How sync works

- **Pull:** `GET /v1/changes?bbox=…&cursor=…`. Every change gets the next number. The cursor is the last number seen, tied to
  the map area and to this database; if either changed, the answer is 410 and the phone starts again.
- **No skipped change:** a writer takes a lock before its number and keeps it until commit, so 41 can never appear after 42.
- **Removed:** deleted rows, and rows that moved out of the area, arrive as `remove`.
- **Push:** `POST /v1/ops`. The phone makes each action's id. The answer is stored with the change; a resend gets that answer.
- **Two people, one report:** first change wins. The second gets `conflict` with the current version. Both texts are kept.

- **For a typed client:** `/openapi.json` describes every request and answer. Times are UTC, whole seconds, ending in `Z`; ids are
  UUIDs made on the phone; shapes are GeoJSON, longitude first.

## Limits

- **There is no sign-in.** `device_id` is only a claim, and anyone who reaches the port can change any report. It listens on
  this computer only. Real accounts must come before any deploy.
- The phone app was tried only in the simulator. No photos, no push alerts, no background sync.
- A client that sends two edits of one report together can overwrite someone else's text: the first is a conflict, the second
  fits by accident. The app sends one at a time; the server does not enforce it.
- Tombstones and answered actions are kept forever. A real service would expire them.
- The review page writes files in this folder, for one person at this computer. It is not part of the API or the container.
- One lock means one writer at a time. Fine for field reports; not measured under heavy load.
- Satellite checks cover one box around Los Angeles in January 2025. Everywhere else says "not checked", never 0.
- Evacuation zones are left out: the public layer shows only the present and held 10 zones when checked.
- Not an official source. For evacuation or safety, use official channels.

## Privacy

DINS also publishes street address, parcel number, assessed value and year built. They are never requested. Inspected
buildings are exact locations of people's homes, so the API gives counts per fire, not points.

## Sources

[CAL FIRE incidents](https://www.fire.ca.gov/incidents/) · [FRAP perimeters](https://services1.arcgis.com/jUJYIo9tSA7EHvfZ/arcgis/rest/services/2025_California_Fire_Perimeters_View/FeatureServer) ·
[WFIGS perimeters](https://services3.arcgis.com/T4QMspbfLg3qTGWY/arcgis/rest/services/WFIGS_Interagency_Perimeters/FeatureServer) ·
[aircraft perimeters](https://services1.arcgis.com/jUJYIo9tSA7EHvfZ/arcgis/rest/services/CA_Perimeters_NIFC_FIRIS_public_view/FeatureServer) ·
[DINS](https://data.ca.gov/dataset/cal-fire-damage-inspection-dins-data) · [NASA FIRMS](https://firms.modaps.eosdis.nasa.gov/)

Choices and their alternatives: [DECISIONS.md](DECISIONS.md).
