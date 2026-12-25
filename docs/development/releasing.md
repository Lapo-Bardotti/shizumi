# Releasing a version of Shizumi

Everything runs on the Mac, from the root of the repository. The site and the downloads are static files:
`shizumi.app` (the `site/` folder) and `dl.shizumi.app` (the `shizumi-downloads` bucket, with the Sparkle appcast and
the DMGs).

## Once only

1. **Signing identity.** `app/scripts/release/signing-identity.sh` creates "Shizumi Release" in the Keychain. Back it up
   (Keychain Access › My Certificates › Export). Without it the next versions change signature and macOS stops seeing
   the app as the same one (container data and Keychain items).
2. **Sparkle key.** On the first `release.sh`, `generate_keys` creates the EdDSA key in the Keychain. Back it up:
   `app/.build/artifacts/sparkle/Sparkle/bin/generate_keys -x ~/shizumi-sparkle-key.txt`, and keep the file off the Mac.
   Losing this key means installed apps stop accepting updates.
3. **Publishing login.** `npx wrangler@4 login` (`release.sh --publish` and the site deploy use it).

## Each version

1. Write `app/scripts/release/notes/<version>.html` (Sparkle shows this text) and add the version to
   `site/public/notas.html`.
2. `app/scripts/release/release.sh 0.1.0`: builds in release, signs, and makes `app/build/updates/Shizumi-0.1.0.dmg` and
   the appcast. Open the DMG and test it.
3. `app/scripts/release/release.sh 0.1.0 --publish`: does the same and sends the DMG, the deltas, `Shizumi.dmg` (the
   site's Download button) and `appcast.xml` to `dl.shizumi.app`. Installed apps find the new version within a day, or
   at once through the Shizumi › Check for Updates menu.
4. Keep `app/build/updates/` between versions: `generate_appcast` uses the old DMGs to make smaller updates.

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
