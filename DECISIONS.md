# Decisions

"proposed" means suggested by Claude and not yet confirmed by the owner.

## Sources: FRAP and WFIGS for 2025, aircraft layer for 2026 (status: proposed)
Choice: CAL FIRE list, FRAP, WFIGS, DINS, the FIRIS/NIFC aircraft layer, VIIRS.
Alternatives: only the aircraft layer. Reason: it holds the current season only, so it has nothing for January 2025.
Change if: a public archive of 2025 flights appears.

## CAL FIRE list fetched once, never polled (status: proposed)
Choice: one download per season. Alternatives: skip it; poll it. Reason: the server's robots.txt asks crawlers to stay out, yet
it is the only source with public names and all counties. Change if: the project becomes a running service; then ask CAL FIRE.

## Raw files as snapshots with a manifest written last (status: proposed)
Choice: one folder per download, checksum per file, row count compared with the server's own count.
Alternatives: overwrite; store bytes in the database. Reason: a wrong parser can be fixed and replayed; a half download has no
manifest and is ignored. Change if: several machines need the files, then object storage.

## Private DINS fields are never requested (status: proposed)
Choice: no address, parcel, value or year built; the API serves counts per fire, not building points.
Alternatives: download all and drop later. Reason: what was never fetched cannot leak.
Change if: a crew with a right to it needs single buildings, behind sign-in.

## Missing is not zero (status: proposed)
Choice: 0 acres becomes "not reported"; "not inspected" and "no satellite file" are `checked: false`.
Alternatives: keep 0. Reason: these feeds write 0 before a size is known. Change if: a source documents a real 0.

## Days: local for times, untouched for plain dates (status: proposed)
Choice: a time is turned into its Los Angeles day; FRAP and DINS dates are already days and are not shifted.
Reason: Eaton began 02:18 UTC on 8 January, which is the evening of the 7th. FRAP says the 8th and DINS says the 7th, so the match
allows one day of difference. Change if: FRAP documents its rule.

## Matching: written rules, three answers (status: proposed)
Choice: same, separate, or review. With an official id: same, if place and time agree. Without: strong name, 1 day, 5 km.
Alternatives: a trained model; one score with a cut-off; a language model. Reason: each answer comes with a readable reason, and
there are only about 100 labels. Ids are checked too: one shared id joins two fires 259 km apart.
Change if: the review queue is too long for a person and there are several hundred confirmed labels to train on.

## A number in a name matters (status: proposed)
Choice: LILAC and LILAC 2 go to review, never straight to same. Alternatives: plain text likeness, which calls them alike.
Reason: numbers tell fires of one storm apart (6-2 and 6-5). Cost: true pairs wait in review.
Change if: the confirmed reviews show the number is nearly always noise.

## One source, one record per fire (status: proposed)
Choice: joining is refused when a fire would hold two records of the same agency; the pair goes to review.
Reason: chains (A matches B, B matches C) can pull two fires together. Cost: an agency's own duplicates stay apart.
Change if: agencies' duplicates turn out to be common.

## Which value wins (status: proposed)
Choice: per field. Acres and shape: FRAP, then WFIGS. Name and county: CAL FIRE. Start: the earliest reported. Never an average.
Without a mapped record, acres come from CAL FIRE before the newest flight, because a flight may catch a fire half way.
Alternatives: newest wins; average. Reason: the sources measure different things.
Change if: a live map matters more than the final record, then the newest flight should win for active fires.

## People's answers live in a file (status: proposed)
Choice: `reviews/decisions.csv`, under version control, beats the rule. Alternatives: a database table with a screen.
Reason: readable, can be undone, survives a rebuild. Change if: more than one person reviews.

## The review page is a separate local program (status: proposed)
Choice: `python -m fireledger.review` on 127.0.0.1:8011 writes the two files. It refuses other host names and anything but JSON, so
another web page in the same browser cannot write. Alternatives: a page inside the API; editing the CSV by hand.
Reason: the API has no sign-in, and whoever settles a pair changes what every phone sees.
Change if: there are real accounts, then reviewers can work in the API.

## A person's answer is binding (status: proposed)
Choice: "separate" holds even if a third record matches both; "same" may join two records of one agency.
Alternatives: treat it as one more hint. Reason: otherwise the rule would quietly undo what a person decided.
A decision about a record that has disappeared is counted in the merge output. Change if: people turn out to be wrong often.

## Growth shows flights only (status: proposed)
Choice: the aircraft layer also repeats agency outlines (124 of 556, from WFIGS and NIFC) dated by their last edit. They are left out.
Alternatives: show all. Reason: they would show a size on a day when nobody flew. Change if: those rows gain a mapping time.

## Reported location, not origin (status: proposed)
Choice: serve the agencies' point as `reported_location`. Alternatives: call it the origin. Reason: it is often the nearest road.
Change if: an investigated origin is published.

## PostGIS from the official Postgres image (status: proposed)
Choice: postgres:17 plus the PostGIS package. Alternatives: postgis/postgis (no arm64 build), a community image.
Reason: runs on Apple silicon and in CI from one file. Change if: postgis/postgis ships arm64.

## Plain SQL, no ORM (status: proposed)
Choice: psycopg and SQL files. Alternatives: SQLAlchemy with GeoAlchemy. Reason: the hard parts are SQL (locks, spatial joins).
No migrations tool yet: the schema file creates what is missing but cannot alter. Change if: the schema changes after real data exists.

## Change numbers behind one lock (status: proposed)
Choice: a database lock taken before the number and held until commit. Alternatives: hide rows newer than the oldest open
transaction (`pg_snapshot_xmin`); logical replication. Reason: easiest to explain and to test; without it a test shows a lost change.
Cost: one writer at a time. Change if: writes queue up; then the first alternative.

## Cursor tied to area and database (status: proposed)
Choice: a changed area or a rebuilt database answers 410, start again. Alternatives: a bare number.
Reason: a bare number would skip silently. Change if: areas change often, then keep one cursor per map tile.

## Conflicts: first change wins, second is told (status: proposed)
Choice: an edit names the version it was based on. Alternatives: last write wins (loses text silently); merge per field; CRDT.
Reason: in the field a person should see that someone else changed the report. Both texts are stored.
Change if: most conflicts touch different fields, then merge per field.

## Bad actions do not block good ones (status: proposed)
Choice: each action gets its own answer: applied, conflict, retry or rejected. Alternatives: refuse the whole batch.
Reason: one bad item would stop a phone's outbox for ever.

## No sign-in yet (status: proposed)
Choice: named as a gap; ports open on this computer only. Alternatives: a shared key, which looks safe and is not.
Change if: anything is deployed. Then real accounts, and the server sets who wrote a report.

## Typed API, one list per kind (status: proposed)
Choice: every request and answer is described in OpenAPI; a pull returns `fires`, `reports` and `removed`; times are whole UTC seconds.
Alternatives: one mixed list; free-form JSON; fractions of a second. Reason: a typed phone app can be built from the schema, and
some standard date decoders refuse fractions. Order comes from the cursor, never from a time.
Change if: a second kind of record grows large enough to need its own endpoint.
