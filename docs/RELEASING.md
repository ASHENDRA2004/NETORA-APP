# Releasing NETORA

1. Bump `CFBundleShortVersionString` (and `CFBundleVersion`) in `Config/Info.plist`.
2. Add a section to `CHANGELOG.md`.
3. Run the tests and build the DMG:
   ```bash
   scripts/test.sh
   scripts/build_app.sh --dmg
   cp build/NETORA.dmg build/NETORA-<version>.dmg
   shasum -a 256 build/NETORA-<version>.dmg
   ```
4. Optional, for a download without Gatekeeper warnings (needs an Apple Developer ID):
   ```bash
   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build_app.sh --dmg
   xcrun notarytool submit build/NETORA.dmg --keychain-profile <profile> --wait
   xcrun stapler staple build/NETORA.dmg
   ```
5. Commit, tag and push:
   ```bash
   git tag -a v<version> -m "NETORA <version>"
   git push origin main v<version>
   ```
6. Create the GitHub release from the tag, paste the changelog section and the SHA-256, and attach
   `NETORA-<version>.dmg`:
   ```bash
   gh release create v<version> build/NETORA-<version>.dmg --title "NETORA <version>" --notes-file <notes.md>
   ```
