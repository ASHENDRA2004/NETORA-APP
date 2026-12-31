# Releasing NETORA

1. Bump `CFBundleShortVersionString` (and `CFBundleVersion`) in `Config/Info.plist`.
2. Add a section to `CHANGELOG.md`.
3. Run the tests and build the DMG:
   ```bash
   scripts/test.sh
   scripts/build_app.sh --dmg
   ```
4. Optional, for a download without Gatekeeper warnings (needs an Apple Developer ID). Do this **before**
   copying or hashing, because it rebuilds and staples `build/NETORA.dmg`:
   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build_app.sh --dmg
   xcrun notarytool submit build/NETORA.dmg --keychain-profile <profile> --wait
   xcrun stapler staple build/NETORA.dmg
   ```
   Then copy the final file, check it and record its hash. This is the exact file you will attach:
   ```bash
   cp build/NETORA.dmg build/NETORA-<version>.dmg
   hdiutil verify build/NETORA-<version>.dmg
   shasum -a 256 build/NETORA-<version>.dmg
   ```
5. Commit, tag and push:
   ```bash
   git tag -a v<version> -m "NETORA <version>"
   git push origin main v<version>
   ```
6. Create the GitHub release from the tag, paste the changelog section and the SHA-256, and attach
   the same `NETORA-<version>.dmg` you hashed in step 4:
   ```bash
   gh release create v<version> build/NETORA-<version>.dmg --title "NETORA <version>" --notes-file <notes.md>
   ```
7. Download the asset back and confirm its SHA-256 matches the one in the notes:
   ```bash
   curl -sL -o /tmp/check.dmg https://github.com/ASHENDRA2004/NETORA-APP/releases/download/v<version>/NETORA-<version>.dmg
   shasum -a 256 /tmp/check.dmg
   ```
