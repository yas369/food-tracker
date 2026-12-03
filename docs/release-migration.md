# Move off the legacy Android signing key

**Status: not migrated.** The old signing key was distributed in the public
repository. Treat prior copies of that key as exposed. Do not use it for a new
distribution or advertise the legacy APK to new users. No credentials are
needed to review or test the application changes on a non-release branch.

## Recommended route if the app is still sideload-only

1. Confirm which devices have the legacy app, whether any Play track already
   exists, and who owns the publishing account. Leave the legacy app installed
   on each device. Open **Me → Export backup** and save each device's backup
   to a location the user controls. The file can contain health, activity, and
   profile information, so don't commit or post it.
2. For a clean migration, make a new application ID and sign that build with
   a fresh key. The distinct ID allows the app to be installed alongside the
   legacy one. For Play, use Play App Signing and a private upload key. For
   sideload-only distribution, keep the new signing key and passwords in
   protected release secrets. Do not copy them into this repository or chat.
3. Configure the release workflow to use only the new signing credentials and
   fail if they are missing. Version and distribute the new app separately
   during migration. Do not overwrite the old download as part of a test.
4. On a real Android phone, keep the old app installed while installing the
   new one and importing the backup. Verify the profile, several dated food
   entries, a custom food, and step/workout history, then restart the new app
   and verify the data again. Re-enable app permissions and notifications in
   the new install. Test that a second new-key build updates the new app
   without deleting data.
5. Only after migration is verified, retire the old public download, stop
   automatic release builds using the legacy key, and remove the key and
   credentials from active source. Removing old copies from history may
   reduce accidental reuse, but cannot make an exposed key private again.
   Do not remove the old installation until its data is verified in the new
   one and the user is ready.

If the app is already distributed through Google Play, check the actual
app-signing certificate and the upload certificate before choosing a route.
A reset of an upload key and an upgrade of the app-signing key are different
operations. If keeping the application ID and in-place updates is essential,
verify the available rotation path against the Android versions already in
use before changing anything.

[Android app signing documentation](https://developer.android.com/studio/publish/app-signing)
