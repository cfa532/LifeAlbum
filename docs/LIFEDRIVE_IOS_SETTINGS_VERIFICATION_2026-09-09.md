# LifeDrive Settings interaction verification — 2026-09-09

Status: manually exercised the actual signed iOS app in the existing paired
**iPhone 17 simulator, iOS 26.4.1**, against **MiniPC**. These were live UI
interactions, including the software keyboard and real service responses, not
compilation-only checks or mocked screen data. No XCTest suite was added or run.

## Reproduced fault and correction

The profile and storage popovers opened almost entirely clipped above the
screen, with their title and Save/Cancel controls outside the visible region.
Moving the popover anchor to the center made the initial popup visible but still
clipped its controls when the software keyboard appeared. Both failures were
observed on screen.

The final implementation presents both editors from one stable Settings
container using a native sheet with a 380-point initial height and a larger
size. It expands around the software keyboard. Each presentation constructs a
fresh draft from saved state, and the full setting row is a button. Save waits
for the service response; errors remain in the editor. Cancel discards the draft.

## Observed checks

| Check | Result |
|---|---|
| Tap Display name | Profile editor opens with the saved name and About text; Save and Cancel visible |
| Tap About after dismissing the name editor | Profile editor opens again with fresh saved values |
| Type a temporary display name, then Cancel | Saved name remains unchanged |
| Profile software keyboard | Fields and Save/Cancel remain visible and tappable |
| Save a temporary About value | MiniPC returns success, panel closes, row updates, and “Profile saved.” appears |
| Clear About and save | Original empty About value restored; name preserved |
| Open storage | Saved 700 GB appears; both adjustment buttons enabled |
| Tap + then − | Draft changes 700 → 701 → 700 |
| Type 100000 | Accepted as a valid draft with Save enabled |
| Numeric software keyboard | Number, adjustment controls, Save and Cancel remain visible |
| Cancel the 100000 draft and reopen | Saved limit remains 700 GB |
| Enter 0 | Validation appears and Save is disabled |
| Submit 1 GB, below usage | MiniPC rejects it; draft stays open with `lifedrive.storage.limit_below_usage` |
| Correct the rejected draft | Error clears and controls enable again |
| Save 701 GB | Panel closes, row updates, restart toast is displayed |
| Restore 700 GB | Save succeeds and original quota returns |
| Relaunch app and reload Settings | Original profile and 700 GB quota load again from MiniPC |

The simulator's existing pairing was preserved. Profile content and quota were
restored after live writes. No Leither restart was performed. The signed tested
build is installed in this simulator; this record does not claim verification
or installation on a physical iPhone.

## Build

The signed Debug simulator build completed successfully with Xcode using the
LifeDrive scheme. Code and whitespace checks also passed. An unsigned compiler
build cannot access the simulator's existing pairing in Keychain, so interaction
verification used normal simulator signing.
