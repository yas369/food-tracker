# Plate Check 3: migration and signing

**Do not uninstall the legacy app before checking your migrated data.** The
legacy signing key was exposed and must not be reused. Cutting a new release
with the same package and an unrelated new key would block updates to the
legacy install. Plate Check 3 therefore uses the separate application ID
`com.yas369.platecheck.secure`. The old app is `com.yas369.platecheck`.
Source namespaces and Android component class names remain unchanged.

## 1. Set up private signing as the repository owner

Run the following on your own Windows computer from a checkout of this branch,
with PowerShell 7, a JDK's `keytool` on PATH, and `gh` authenticated as the
repository administrator. Use `gh auth login --hostname github.com` if needed.

```powershell
pwsh -File .\scripts\setup-android-signing.ps1
```

The script uses a private PKCS12 keystore outside the checkout (by default
`%LOCALAPPDATA%\PlateCheckSigning\plate-check.p12`). Choose a unique, strong
password and save it separately, and back up the encrypted keystore to a
trusted user-controlled location. **GitHub cannot return stored secret
values, so GitHub Actions is not your key backup.** Never post the keystore
or password in chat, a commit, an artifact, or an issue.

The script creates the GitHub Actions environment `android-signing` if it
doesn't exist, with branch rules for only `dot/plate-check-signing` and `main`.
It refuses an existing environment with broader access. Values in the
environment: two secrets (`ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASSWORD`)
and two nonsecret variables (`ANDROID_KEY_ALIAS`, `ANDROID_CERT_SHA256`).
Restrict write access to both allowed branches. Consider a required reviewer
on the environment if another trusted maintainer can approve the signing run.

## 2. Produce and verify a candidate without publishing

In **Actions → Android APK → Run workflow**, select
`dot/plate-check-signing` for the first rehearsal. The workflow checks Flutter,
builds the APK, verifies the new certificate fingerprint and application ID,
and uploads a candidate and its SHA-256 checksum. The workflow never creates
a GitHub release. A successful debug-only check is not a signed candidate.

Keep the legacy app and its backup:

1. Open **Me → Export backup** in the legacy app and save the file locally.
   Treat it as private: it can include food, activity, and profile details.
2. Install the verified Plate Check 3 candidate beside the legacy app. Open
   **Me → Import backup** in Plate Check 3 and select the saved file.
3. Check the profile, custom foods, dated log entries, and movement history.
   Restart Plate Check 3 and check that they persist. Re-enable reminders
   and activity permissions in the new app as desired. The app can only
   migrate entries that exist in the exported backup.
4. Build a second candidate with the same key and a higher version. It should
   install over Plate Check 3 and keep all its data. Do not retire the legacy
   installation until the owner verifies this workflow.

## 3. Publish intentionally after approval

Once the owner has verified the migration and approved a public release,
merge the reviewed branch. Re-run the signing workflow for `main` and inspect
its package, certificate, checksum, and source commit. Create a new release
manually for that exact commit, tag it as a new v3 release, and attach only the
verified `plate-check-3.apk` and checksum. Explain the side-by-side data
transfer in release notes. Do not overwrite the legacy APK; keep its old
release and download available at the version-specific legacy URL while its
existing users migrate. Update the recommended download only after verification.

No history rewrite is necessary for this move. Removing the exposed file from
the active branch does not make earlier copies private. Do not rely on the
legacy signing identity for new installs.

[Android app signing](https://developer.android.com/studio/publish/app-signing)
