# Emberlog, the phone app

One iPhone app over the fire-ledger server: live warnings and fires, saved places, a replay of the January 2025 storm, merged
fire records and how they grew, a scorecard of past forecasts, and field reports that work without signal.
**Not an official source. For evacuation or safety, follow local officials.** Only the Now tab is live. Replay shows January 7 to 9, 2025.

| Risk | A square | Spread | Dark |
|---|---|---|---|
| ![Fire weather index over the county](docs/risk.png) | ![Trend and wind rose of one square](docs/square.png) | ![Simulated spread with the final mapped outline](docs/spread.png) | ![Risk map at night](docs/risk-dark.png) |

| Who said what | Offline | Conflict | Sync |
|---|---|---|---|
| ![Every agency's value](docs/fire.png) | ![Reports waiting](docs/offline.png) | ![Both texts](docs/conflict.png) | ![Sync status](docs/sync.png) |

| Checks, dark | A test day against the fire |
|---|---|
| ![Scores of the index and the trained models](docs/checks-dark.png) | ![Model chances with the burning squares outlined](docs/testday.png) |

## Run it

1. Start the server in the main folder: `docker compose up -d --build --wait`, and load the data as its README says.
2. Copy the weather, spread and scorecard in. In the firerisk-la folder: `uv run uvicorn --factory firerisk.api:create_app`. Then here:
   `uv run python -m fireledger.risk`. firerisk-la can be stopped afterwards.
3. Open `ios/Emberlog.xcodeproj` in Xcode, choose an iPhone simulator, press Run. No account is needed for the simulator.

A real phone cannot reach `127.0.0.1` on a Mac. That needs a server with sign-in first; see the limits in the main README.

## How it is built

```mermaid
flowchart LR
  V[Screens<br>SwiftUI] --> M[AppModel<br>copy for the screens]
  M --> S[(Store<br>SQLite on the phone)]
  M --> E[SyncEngine]
  E --> S
  E <-->|one address| A[fire-ledger server]
```

For someone who knows React: `AppModel` is the shared state the screens watch, and a screen is a function of it. The truth is in `Store`; screens never wait
for the network. An `actor` is an object whose functions run one at a time, so two threads cannot corrupt the storage.

| Folder | What |
|---|---|
| `Core/` | Storage, sync, weather arithmetic. No screens, so its tests run in under a second |
| `Emberlog/Map` | The map, the layer of 10,995 squares, the time bar |
| `Emberlog/Now`, `Fires`, `Checks`, `Reports` | One folder per tab |
| `Emberlog/Risk`, `Spread` | The two maps under Replay |
| `Emberlog/Sync` | Sync status, opened from Reports |
| `EmberlogUITests/` | Main flows against a small web server inside the test |

## A report's life

```mermaid
stateDiagram-v2
  [*] --> Waiting: saved on the phone
  Waiting --> Waiting: no answer, try again with the same id
  Waiting --> Sent: accepted
  Waiting --> Decision: someone else changed it, or refused
  Decision --> Waiting: my text, or a new report
  Decision --> Sent: their text
```

## Tests

```bash
cd Core && swift test        # storage, sync, weather
./test.sh                    # screens, on one simulator
```

`Core/Tests/EmberlogCoreTests/Fixtures` is shared with the server's tests: if a field is renamed, one side fails.

## Limits

- Tried only in the simulator, never on a real iPhone. No photos. Messages are made by the phone itself, not pushed; iOS decides when a closed app may check, and that was not seen running.
- What each agency said about a fire is kept only after that fire was opened once with signal.
- Map pictures come from Apple and need signal the first time; squares and outlines do not.
- English only. iPhone only.
