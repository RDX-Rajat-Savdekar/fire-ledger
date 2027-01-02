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

## One server for the phone; results are copied in (status: proposed)
Choice: `fireledger.risk` asks a running firerisk-la once, keeps its raw answers, and stores two finished documents that
`/v1/risk` and `/v1/spread` serve. Alternatives: a proxy (the phone fails when either server is down); installing the
firerisk-la package here (geopandas, rasterio and 955 MB of data for three days of results).
Reason: the phone knows one address and one schema, and the server stays small. Checked: both answer with firerisk-la switched off.
Cost: data is as old as the last import, and nobody can start a new simulation from the phone.
Change if: weather updates every hour, then the import becomes a scheduled job.

## Whole documents with a checksum, not a row per square (status: proposed)
Choice: one 0.9 MB (compressed) download for all squares, hours and layers; the phone sends its checksum and gets an empty 304
when nothing changed. Alternatives: one request per hour or per square; map tiles. Reason: the play bar and every square's charts
then work without signal, and numbers and squares can never be from two different versions. This is also why there is no
one-square endpoint: the phone already holds that column. Change if: more than a few days, then one document per day.

## Phone app: SwiftUI, iPhone, Apple frameworks only (status: proposed)
Choice: SwiftUI, MapKit, Swift Charts, URLSession and the SQLite inside iOS; no outside packages. iOS 26 or later.
Alternatives: React Native (shares skills with a web team; the big map layer would still be native code); a generated API client
(three packages for six requests). Reason: fewer parts to explain and to update. Shared test files keep both sides honest instead.
Change if: Android is needed, or the API grows past what is comfortable by hand.

## SQLite, not SwiftData (status: proposed)
Choice: about 100 lines around SQLite, used by one actor. Alternatives: SwiftData. Reason: sync depends on "these rows and this
bookmark together or not at all", which is one visible transaction here. Cost: more code. Change if: most screens become simple lists
of editable objects.

## One action per report under way at a time (status: proposed)
Choice: a second edit waits for the answer to the first; edits not sent yet are combined. Alternatives: send all at once.
Reason: found while building. Two offline edits say "version 1" and "version 2". If someone else wins version 2, the first edit is a
conflict, but the second one matches and silently overwrites their text. A test fails without this rule.
The server still allows it for other clients. Change if: the server learns to refuse actions that follow a conflict.

## A person settles conflicts (status: proposed)
Choice: both texts on one screen; use mine, use theirs, or combine and edit. The choice names the version that was on screen, so an even
newer change is a conflict again. Alternatives: newest wins; automatic merge. Reason: a lost sentence in the field can matter.
Change if: conflicts turn out to be frequent.

## Start again keeps the old picture (status: proposed)
Choice: on 410 the phone drops only its bookmark; old rows stay until the first new page replaces them in one step. Unsent reports are never
touched. Alternatives: wipe first, which leaves an empty map if the signal drops at that moment.
Change if: keeping wrong rows for a few seconds is worse than showing none.

## An edit for a report the server lost (status: proposed)
Choice: after three "earlier action has not arrived" answers the phone asks the person: send as new, or drop.
Alternatives: retry for ever. Reason: this phone sends in order, so the usual cause is a rebuilt database. Change if: the server can say "gone".

## 10,995 squares as one layer that paints itself (status: proposed)
Choice: one MapKit overlay; changing the hour only repaints. Alternatives: one shape per square; a ready-made picture per hour.
Reason: MapKit keeps books for every shape. Measured in the simulator, Release build, while playing, dragging and zooming: 1 of 900 frames
late, slowest tile 5.8 ms. The first 300 frames, which include starting the app, had 11 late, the longest 136 ms. **Not measured on a real iPhone.** Change if: a real phone drops frames, then pictures.

## Class names that do not sound official (status: proposed)
Choice: Lowest, Low, Middle, High, Highest with the numbers beside them; fixed limits; US units on screen.
Alternatives: Low to Extreme. Reason: those words belong to agencies, and nobody tested where danger starts here.
By day dark means more, at night bright means more; patterns and words always go with the colour. Change if: limits are set from years of data.

## Final outline beside the simulation (status: proposed)
Choice: the dashed line is the merged fire's final outline and is labelled "whole fire, not this hour".
Alternatives: leave it out; compare hour by hour (no outline per hour exists for January 2025). Reason: it shows the scale of the miss honestly:
Palisades is 23,449 acres mapped against 834 simulated after 12 hours. Change if: hourly outlines become available.

## Los Angeles time for fire data, always named (status: proposed)
Choice: every time on screen is Los Angeles time with PST or PDT beside it, even on a phone set to another zone; the server speaks UTC.
Alternatives: the phone's own zone. Reason: people on one fire must read the same hour. Change if: the app covers more than one time zone.

## Storage and sync in a package without screens (status: proposed)
Choice: `ios/Core` holds them, apart from the app. Alternatives: everything in the app. Reason: its 24 tests run on a Mac in under a second,
without a simulator; the 5 screen tests take about three minutes. Change if: never needed so far.

## The name Emberlog (status: proposed)
Choice: an original name, icon and colours. No trademark or App Store search was done. Change if: such a search finds a clash.

## The app shows its own bad scores (status: proposed)
Choice: a Checks tab with past results, including that the simple Fosberg index beat the trained models on big fire days.
The headline is worked out from the numbers, so it changes if they do. Alternatives: show only the model's risk map.
Reason: a user should know how far to trust a map. Change if: users mistake old scores for a live forecast.

## Checks travel as one document, already sorted into classes (status: proposed)
Choice: `GET /v1/checks` sends classes per square, not raw chances, and the phone draws them only if its squares are the same ones.
Alternatives: the phone computes classes. Reason: one place decides the limits. Change if: the app must show exact chances.

## Five tabs, with Sync inside Reports (status: proposed)
Choice: Sync opens from a button in Reports, and the Reports badge counts reports that wait or need a decision.
Alternatives: six tabs, which iPhone folds into "More". Change if: people cannot find Sync.

## Live data comes through our server, every five minutes (status: proposed)
Choice: a small program asks the National Weather Service and the federal fire list (WFIGS) and publishes one document, `/v1/now`.
Alternatives: each phone asks the agencies. Reason: one polite caller instead of thousands, and one place to fix when a feed changes.
Each part carries the time it was checked; after 30 minutes the app says "not known" instead of "no warning". Change if: minutes are too slow.

## A dispatch call is not a fire (status: proposed)
Choice: a record counts as confirmed only with a real name, a size or an outline. The rest is listed apart and never causes a message.
Reason: on 2026-12-28 the list held 21 open "fires" for the county; all 21 were bare call numbers, the oldest three days old.
Cost: a real fire is missed until someone names or sizes it. Change if: a source gives a better sign that a call is real.

## Saved places never leave the phone (status: proposed)
Choice: the phone downloads every warning and fire for the county and compares them itself. Alternatives: send the place, get matching alerts.
Reason: a server that knows where people live must protect it. Cost: no push message while the app is closed, only when iOS lets it check.
Change if: reliable alerts matter more; that needs a push service and sign-in.

## A warning without a known shape covers "maybe" (status: proposed)
Choice: if one zone's shape is missing, the app says "exact area not known" and still sends a message. Reason: a false "you are outside" is worse.

## Growth shows what was flown, nothing between (status: proposed)
Choice: step from flight to flight with the time between them. Alternatives: a smooth animation. Reason: that would invent a fire nobody measured.

## Replay is one tab, apart from Now (status: proposed)
Choice: weather and spread of January 2025 sit together under "Replay", with "Not live" on screen. Reason: five tabs is the limit, and an old map must
never look like today's.

## The public page is a dated snapshot (status: proposed)
Choice: `fireledger.export_site` reads the running API once and writes 88 fires as files. Reports from people, devices and the live feed are left out. Alternatives: publish the API.
Reason: a page that looks live but is late is dangerous, so it shows its date and says it is not for safety decisions. Change if: it becomes a running service; then ask CAL FIRE first.
