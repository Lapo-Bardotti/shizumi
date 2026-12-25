# Contributing to Shizumi

Thank you for taking the time. Bug reports, fixes, translations and documentation are all welcome.

## Reporting a bug

Search the [issues](https://github.com/Lapo-Bardotti/shizumi/issues) first, then open one with the bug form. Say what
you did, what you expected and what happened, with the versions of Shizumi and macOS. Remove names, clients and amounts
from screenshots. For a security problem, follow [SECURITY.md](SECURITY.md) instead.

## Proposing a change

Small fixes can go straight to a pull request. For a new feature, a new dependency or a change that touches several
modules, open an issue first so nobody works for nothing.

## Setting up

```sh
git clone https://github.com/Lapo-Bardotti/shizumi.git
cd shizumi
make hooks     # checks each commit before it is made
make build
```

| To work on | Read |
|---|---|
| The Mac app | [Developing the app](development/app.md) |
| Texts and translations | [Languages](development/languages.md) |
| The portal | [portal/README.md](../portal/README.md) |
| The update service | [updates/README.md](../updates/README.md) |

## Writing the change

1. Create a branch from `main`, with one subject.
2. Follow the [guidelines](guidelines/). They are short.
3. Add or update tests.
4. Run the checks of what you changed:

   ```sh
   make check                                    # always
   make lint test snapshots launch-check         # Mac app
   cd portal && npm run typecheck && npm test    # portal
   cd updates && npm run typecheck && npm test   # update service
   ```

   After changing a screen, open the PNGs in `app/build/snapshots` in light and dark, and run `make smoke` with the
   screen free.
5. Open the pull request in English and fill in the template. CI has to pass.

You are responsible for what you submit, whatever tools helped you write it: understand it, run it, and be ready to
explain it.

## License

By contributing you agree that your contribution is distributed under the [AGPL-3.0](../LICENSE).
