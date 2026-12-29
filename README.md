<h1 align="center">
  <img src="site/public/img/en/banner.webp" alt="Shizumi: a quieter way to run your day. Tasks, schedule, projects and money in one Mac app.">
</h1>

<p align="center">Shizumi shows what matters today and keeps the rest within reach.<br>Free, open source, and your data stays on your Mac.</p>

<p align="center">
  <a href="#download"><b>Download</b></a> ·
  <a href="https://shizumi.app">Website</a> ·
  <a href="docs/README.md">Documentation</a> ·
  <a href="docs/CONTRIBUTING.md">Contributing</a> ·
  <a href="docs/README.pt-BR.md">Português do Brasil</a>
</p>

![Home: a greeting, today's focus, the schedule and the inbox](site/public/img/en/tela-inicio.webp)

## Download

Free, for macOS 26 or later on Apple Silicon. Shizumi updates itself after that.

**Terminal** (recommended: macOS opens the app without a first-launch warning)

```sh
curl -fL -o ~/Downloads/Shizumi.dmg "$(curl -fsSL https://api.github.com/repos/Lapo-Bardotti/shizumi/releases/latest | grep -o 'https://[^"]*\.dmg')" && open ~/Downloads/Shizumi.dmg
```

Then drag Shizumi to the Applications folder (*Aplicativos* in the window).

**Browser**: get the `.dmg` from the [latest release](https://github.com/Lapo-Bardotti/shizumi/releases/latest).

<details>
<summary>macOS says that Shizumi could not be opened?</summary>

Shizumi is signed, but not notarized by Apple, so macOS stops copies that come from a browser. It can stop twice:
first the `.dmg`, then the app.

1. Click **Done**, not **Move to Trash**.
2. Open **System Settings › Privacy & Security**, scroll to **Security** and click **Open Anyway**.
3. Confirm with your password or Touch ID. If nothing opens, open it again.

</details>

## Features

- **Home** with up to three priorities, an inbox for quick notes and what comes next.
- **Activities** in a list or on a board, with saved views, dependencies and an undo for every change.
- **Schedule** that plans work around the busy times of your calendars and warns when the week does not fit.
- **Projects** with deliverables, milestones, files, notes and risks.
- **Finance**, optional: contracts, payments, instalments, recurring bills and reminders.
- **Focus**: a pomodoro timer and guided breathing.
- **Clients**, optional: a [web portal](portal/) where clients follow only what you publish.
- **Assistant**, optional: a local model or a provider you choose. It suggests; nothing changes until you confirm.
- **GitHub**, optional: commits and pull requests linked to tasks.
- Data in a SQLite file on your Mac. No account.
- English and Brazilian Portuguese.

## Requirements

- macOS 26 or later
- Swift 6.2 or later to build it (the Command Line Tools are enough)

## Building

```sh
git clone https://github.com/Lapo-Bardotti/shizumi.git
cd shizumi
make run
```

This builds `app/build/Shizumi.app` and opens it on a separate "dev" data profile. Every other command is in
[Developing the app](docs/development/app.md).

## What is in this repository

| Folder | What it is |
|---|---|
| [`app/`](app/) | The Mac app (Swift, SwiftUI, GRDB) |
| [`portal/`](portal/) | The client portal (Next.js, PostgreSQL) |
| [`updates/`](updates/) | The update service behind the app (Node.js) |
| [`site/`](site/) | The shizumi.app site (static files) |
| [`docs/`](docs/) | Guides for developing, contributing, deploying and releasing |

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](docs/CONTRIBUTING.md) and the
[guidelines](docs/guidelines/). For a security problem, see [SECURITY.md](docs/SECURITY.md).

## License

[AGPL-3.0](LICENSE). Whoever changes Shizumi and offers the result, including as a network service, must offer its source
code too.

Not covered by the AGPL:

- **The Shizumi name, logo and paintings**: all rights reserved. They are in `app/Resources/Brand`,
  `app/Resources/Icon`, `app/Resources/Scenes`, `app/scripts/scenes/painting.html`, `site/public/img`,
  `site/public/pedra/assets` and the scenes in `portal/src/assets`.
- **Zen Maru Gothic**: SIL Open Font License 1.1, in the `OFL.txt` beside the fonts.
- **Site icons**, derived from Tabler Icons: MIT, in `site/public/licencas.txt`.
