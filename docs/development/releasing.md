# Releasing a version of Shizumi

A version is built, signed and packed by the [Release workflow](../../.github/workflows/release.yml) on GitHub, which
leaves a draft release to test and publish. The same script also runs on a Mac. The disk images live in the GitHub
releases, and `dl.shizumi.app` is the [update service](../../updates/), which reads the releases and serves the Sparkle
appcast, the downloads and the changelog. The `shizumi.app` site is static files (the `site/` folder).

## Once only

1. **Keys.** `app/scripts/release/keys.sh create` makes the "Shizumi Release" signing identity and the Sparkle key in the
   Keychain, and a backup of both in `~/Shizumi-keys`. Keep a copy of that folder and its password away from the Mac.
   Without the identity, macOS stops seeing the next versions as the same app (container data and Keychain items);
   without the Sparkle key, installed apps stop accepting updates.
2. **Secrets.** With the repository public and `gh auth login` done, `app/scripts/release/keys.sh upload` creates the
   `release` environment and stores the backup in it. The environment accepts only the `main` branch, and each run waits
   for approval. Pull requests, forks included, never reach it.

   | Secret | What it holds |
   | --- | --- |
   | `SIGNING_CERTIFICATE` | The signing identity, a `.p12` file in base64 |
   | `SIGNING_CERTIFICATE_PASSWORD` | The password of that file |
   | `SPARKLE_PRIVATE_KEY` | The Sparkle private key |

3. **Update service.** Running at `dl.shizumi.app`, following [its README](../../updates/README.md).
4. **Site.** `npx wrangler@4 login`, only for the site deploy.

## Each version

1. Write `app/scripts/release/notes/<version>.html` (it becomes the text of the GitHub release, which Sparkle and
   `dl.shizumi.app/changelog` show), add the version to `site/public/notas.html`, and merge both into `main`.
2. In Actions › Release › Run workflow, type the version. With "rehearsal" on, every step runs with throwaway keys and
   nothing is created. Turn it off for the real one, and approve the run.
3. Download the DMG from the draft in [Releases](https://github.com/Lapo-Bardotti/shizumi/releases), install it and test it.
4. Press Publish on the draft. The update service ignores drafts and shows a published version within 10 minutes (at once,
   with the webhook); `dl.shizumi.app/Shizumi.dmg`, the site's Download button, becomes that version. Installed apps find
   it within a day, or at once through the Shizumi › Check for Updates menu.

The workflow downloads the last three versions to make small updates (deltas) from them.

## On a Mac

`app/scripts/release/release.sh 0.1.0` builds, signs and leaves `Shizumi-0.1.0.dmg`, the deltas and the manifest with the
signatures in `app/build/updates/`. With `--draft` it also creates the draft release, and with `--publish` it publishes at
once. The commit has to be on GitHub already. Keep `app/build/updates/` between versions: the deltas come from the old DMGs.

## The disk image window

`app/scripts/release/dmg/` has the picture (`window.tiff`, 1x and 2x), the layout (`settings.py`) and the Finder file made
from it (`layout.DS_Store`), which `release.sh` copies. After changing `settings.py`, or the name of the volume, the app or
the Applications link, make that file again from a built app,
with no other Shizumi disk image open (Finder would record its path):

```sh
cd app/scripts/release/dmg && mkdir -p /tmp/window
uvx dmgbuild@2.0.0 -s settings.py -D folder="$PWD" -D app="$PWD/../../../build/Shizumi.app" Shizumi /tmp/layout.dmg
hdiutil attach -nobrowse -mountpoint /tmp/window /tmp/layout.dmg
cp /tmp/window/.DS_Store layout.DS_Store && hdiutil detach /tmp/window
```

## Site

`cd site && npx wrangler@4 deploy`. To preview: `npx wrangler@4 dev` and open `http://localhost:8787`
(`?cena=manha`, `?cena=tarde` or `?cena=noite` forces the hero scene).

## Signing with an Apple Developer ID

Create the "Developer ID Application" certificate in Xcode and a notarytool profile
(`xcrun notarytool store-credentials shizumi`), then:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=shizumi \
  app/scripts/release/release.sh 0.2.0 --publish
```

Changing the identity changes the signature once: updates keep working through the Sparkle key, and macOS may ask to
let the app reach its own data again. The "Open Anyway" steps on the site apply only to builds that are not notarized.
