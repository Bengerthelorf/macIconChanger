# IconChanger release signing

Run `bash scripts/release.sh <version>` from a clean checkout of a commit on
`main`. The script dispatches **Build Release Candidate** for that commit.
The workflow signs the app, its CLI, the embedded Sparkle framework and the
DMG. It also signs the finished DMG with the existing Sparkle EdDSA key.

Test the downloaded candidate. **Publish Tested Release** takes its successful
run ID and explicit approval. It verifies the exact DMG and packaged app again
before creating a tag. Publishing does not rebuild or re-sign the app.

## Keep the signing identity stable

Use the same certificate and private key for every channel. A user upgrading
from an ad-hoc build may need to grant App Management and Keychain access
again. A replacement certificate can prompt again even with the same name.
This self-signed workflow does not provide Developer ID or notarization.

The `release-signing` GitHub environment permits only the `main` branch.
Ordinary CI tests with a disposable certificate. If signing fails, stop and
restore the original identity. Never fall back to ad-hoc signing.

* Back up the encrypted PKCS#12 file outside the repository. Keep its
  password separately. The public certificate alone cannot sign a build.
* Compare the SHA-256 of the original DER certificate with
  `scripts/release-certificate.sha256`. The workflow checks the fingerprint
  both before import and after packaging.
* To restore from backup, run these commands in the repository and enter the
  PKCS#12 password at the hidden prompt. Keep the Sparkle key unchanged.

```sh
base64 -i /path/to/IconChanger.p12 | tr -d '\n' | gh secret set ICONCHANGER_SIGNING_P12 --env release-signing
gh secret set ICONCHANGER_SIGNING_PASSWORD --env release-signing
```

Build a fresh candidate after recovery. Verify the download on macOS with
`scripts/validate-release-artifact.sh IconChanger.dmg <version> <build>`.
Use the version and build number recorded in `candidate.json`.
