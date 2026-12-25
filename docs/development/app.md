# Developing the Mac app

Needs macOS 26 and Swift 6.2 or later. The Command Line Tools are enough; Xcode is not required.

## Commands

From the root of the repository:

```sh
make build        # build the package
make test         # tests (Swift Testing); one suite: make test ARGS="--filter ForecastTests"
make lint         # style, with swift-format in strict mode
make format       # fix the style
make run          # build app/build/Shizumi.app and open it on the "dev" data profile
make snapshots    # draw every screen to PNG in app/build/snapshots, without opening a window
make launch-check # open the app in front and hidden; fails on no window, high CPU or high memory
make smoke        # click through the real app
make bench        # launch time, idle memory and idle CPU
```

`make smoke` uses the accessibility API. It needs an unlocked screen, takes over the keyboard and mouse for about 25
minutes, and Terminal needs the Accessibility permission. One script alone: `make smoke SCRIPTS=finance`.

## Data profiles

Each profile has its own folder (`Shizumi-dev`, `Shizumi-smoke`), so development and tests never open real data. Real
data opens only when the app is launched directly, without `-profile`.

## Modules

| Folder in `app/Sources` | Role |
|---|---|
| `Shizumi` | The executable and the updater. |
| `ShizumiApp` | Screens and view models, in a library so the tests can reach them. |
| `ShizumiCore` | Pure domain: rules, schedule and finance engines, contracts. Imports neither GRDB nor SwiftUI. |
| `ShizumiStore` | SQLite database (GRDB), migrations, adapters for AI providers, GitHub, weather and the portal. |
| `ShizumiDesign` | Visual tokens and components. |
| `ShizumiLocalization` | Interface language and the English table. |
| `ShizumiSnapshots` | Tool behind `make snapshots`. |
| `ShizumiProbe` | Durability checks and reference data for tests and measurements. |

## Scripts

| Folder in `app/scripts` | What it does |
|---|---|
| `bundle` | Assembles `Shizumi.app`, with its `Info.plist` and entitlements. |
| `release` | Signs, packs and publishes a version. See [Releasing](releasing.md). |
| `checks` | Launch check and launch benchmark. |
| `smoke` | Click-through scripts of `make smoke`, one per area. |
| `localization` | Keeps the English table in step with the code. |
| `scenes` | Films the clips of the Home landscape from the painting. |

## Sounds

The `nature-*` and `office-*` sounds are not in the repository: they were generated with ElevenLabs, whose terms do not
allow redistributing the files on their own. Without them the app works, says in Settings that the set is not
installed, and plays only the Focus bell. To use your own, put `.caf` files with those names in `app/Resources/Sounds/`.
