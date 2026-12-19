# Viewdex Release & In-App Update Setup Guide

Viewdex includes a built-in GitHub Releases updater that checks for newer versions, selects the smallest compatible APK for the user's device ABI (`arm64-v8a`, `armeabi-v7a`, `x86_64`, or `universal`), verifies `SHA256SUMS.txt`, and launches Android's package installer.

---

## 1. One-Time GitHub Secrets Setup (Repo Owner)

Only the repository owner (`bhoiparth358-beep`) or a repo admin can add GitHub Actions secrets.

Go to: **GitHub Repo → Settings → Secrets and variables → Actions → New repository secret**

Add these 4 secrets using the values generated outside the repository (`E:\Projects\ViewDex-Signing\SIGNING_CREDENTIALS.txt`):

| Secret Name | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Full contents of `viewdex-release-base64.txt` |
| `ANDROID_KEYSTORE_PASSWORD` | Release keystore password |
| `ANDROID_KEY_ALIAS` | `viewdex` |
| `ANDROID_KEY_PASSWORD` | Release key password |

> **Important:**
> - **Never** commit `viewdex-release.jks`, `viewdex-release-base64.txt`, `SIGNING_CREDENTIALS.txt`, or `android/key.properties` to GitHub.
> - Keep an encrypted backup of the keystore and passwords. If lost, existing users cannot install future updates without uninstalling the app first.

---

## 2. How to Publish a New Update

1. Bump the version in `pubspec.yaml`:
   ```yaml
   version: 1.0.1+2
   ```
   *(Increment both the semantic version and the `+buildNumber`.)*

2. Commit and push to `main`:
   ```sh
   git add pubspec.yaml
   git commit -m "chore: bump version to 1.0.1+2"
   git push origin main
   ```

3. Create and push a matching `v*` tag:
   ```sh
   git tag v1.0.1
   git push origin v1.0.1
   ```

4. GitHub Actions (`.github/workflows/release.yml`) will automatically:
   - Verify the tag matches `pubspec.yaml`
   - Verify all 4 release signing secrets are set
   - Run `flutter analyze` and `flutter test`
   - Build signed Universal + Split ABI APKs
   - Generate `SHA256SUMS.txt`
   - Publish a GitHub Release with auto-generated release notes

Users running older signed Viewdex builds will receive the update automatically (or via **Settings → Updates → Check for Updates**).

---

## 3. Optional Local Signed Release Build

Create `android/key.properties` locally (already in `.gitignore`):

```properties
storePassword=YOUR_STORE_PASSWORD
keyPassword=YOUR_KEY_PASSWORD
keyAlias=viewdex
storeFile=E:/Projects/ViewDex-Signing/viewdex-release.jks
```

Then run:
```sh
flutter build apk --release
flutter build apk --release --split-per-abi
```
