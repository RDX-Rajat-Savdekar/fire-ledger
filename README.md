# fire-ledger

**Agencies describe the same wildfire with different names, sizes and dates. This makes one record per fire, keeps every
disagreement, and gets it to an iPhone that is often offline.**

[![Three screens of the Emberlog app](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/ios/docs/overview.png)](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/demo/emberlog-demo.mp4)

| ▶ [Watch the app work, 100 seconds](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/demo/emberlog-demo.mp4) | ▶ [The idea explained, 100 seconds, with sound](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/demo/fire-ledger-explainer.mp4) |
|---|---|
| [![Play the demo](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/watch-demo.png)](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/demo/emberlog-demo.mp4) | [![Play the explainer](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/watch-explainer.png)](https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/demo/fire-ledger-explainer.mp4) |

| No signal? Write anyway | Two people, one report | How a fire grew |
|---|---|---|
| <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/offline.gif" alt="A report waits offline, then is sent" width="250"> | <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/conflict.gif" alt="Both texts kept, a person decides" width="250"> | <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/growth.gif" alt="Five flights over the Summit Fire" width="250"> |
| It waits, then is sent once | Both texts are kept, a person decides | Only what aircraft mapped, nothing invented between |

| Is my home inside a warning? | The January 2025 windstorm | 10 simulated fires |
|---|---|---|
| <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/alert.gif" alt="A saved place gets a message" width="250"> | <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/storm.gif" alt="Fire weather hour by hour" width="250"> | <img src="https://cdn.jsdelivr.net/gh/RDX-Rajat-Savdekar/fire-ledger@b28f1f3e0be85c5633c98141db624634d8948f06/docs/media/spread.gif" alt="Simulated Palisades fire" width="250"> |
| Test data shown. The place never leaves the phone | Replay, not live | From [firerisk-la](https://github.com/RDX-Rajat-Savdekar/firerisk-la) |

## Who is right about the Eaton Fire?

| CAL FIRE | FRAP | WFIGS |
|---|---|---|
| 14,021 acres | **14,056 acres**, used | 14,021 acres |

All three stay in the record, with source and time.

```mermaid
flowchart LR
    S[CAL FIRE, FRAP, WFIGS<br>2,529 fire records] --> M{Same fire?}
    M -->|sure| G[1,901 fires<br>every value kept]
    M -->|not sure| Q[241 pairs<br>a person decides]
    X[Aircraft outlines, inspections,<br>satellite detections] --> G
    G --> P[(PostGIS)]
    N[Live warnings<br>and fires] --> P
    P <-->|only what changed| T[Offline iPhone]
```

## Does it hold up?

| Question | Measured |
|---|---|
| Does sync lose anything? | 72 simulated phones, 4,120 actions, connections cut on purpose: **0 lost, 0 stored twice** |
| Is the matching right? | 188 of 192 merges right against official ids |
| And on the hard cases? | 45 of 45 merges right, but 27 of 72 true pairs were not merged by themselves. Labels were drafted by an AI, not yet confirmed by a person |

## The basics

```bash
docker compose up -d --build --wait     # database and API, on this computer only
uv sync && uv run pytest -q             # no downloads needed
open ios/Emberlog.xcodeproj             # press Run, no Apple account needed for the simulator
```

Loading the real data, how sync works, all numbers and limits: [docs/DETAILS.md](docs/DETAILS.md). The app: [ios/README.md](ios/README.md).

| Decision | Why |
|---|---|
| When unsure, ask a person | A wrong merge hides a fire; a question does not |
| Never throw a value away | Agencies disagree for real reasons |
| The phone makes each action's id | A resend after a lost answer cannot count twice |
| First change wins, the second is told | Nobody's text disappears silently |
| Saved places stay on the phone | A server that knows where people live must protect it |

Every choice with its alternatives: [DECISIONS.md](DECISIONS.md).

**Not an official source, not for safety decisions.** There is no sign-in, so it runs on one computer only, and the app was tried only in the simulator.

My code is under the [MIT licence](LICENSE). Libraries, map data and the agencies' records keep their own terms.
