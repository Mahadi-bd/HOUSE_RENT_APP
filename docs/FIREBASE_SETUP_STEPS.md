# Firebase: what to switch on, step by step

Project: **rent-solution-2dd62** (free Spark plan). Do these once. Nothing here costs money.

## 1. Register the Android app and get the one file
1. console.firebase.google.com > open the project > the gear icon > **Project settings**.
2. Scroll to **Your apps** > **Add app** > the Android robot icon.
3. Android package name, exactly: `com.rentsolution.app`. Nickname: Rent Solution. Press **Register app**.
4. (You can skip the SHA box now. Needed later for Google sign-in, see step 6.)
5. Download **google-services.json**. Open it with Notepad / any text app, select everything, copy.
6. GitHub: your repository > **Settings** > **Secrets and variables** > **Actions** > **New repository secret**.
   Name `GOOGLE_SERVICES_JSON`, value: paste the whole text. Save.
7. Actions tab > **CI and debug APK** > Run workflow. The new APK is connected to Firebase. (The old one, built without the file, cannot sign in:
   it now says so on screen.)

## 2. Switch on sign-in
Firebase console > **Authentication** > **Get started** > **Sign-in method**:
- **Email/Password**: Enable. Inside it also switch on **Email link (passwordless sign-in)**. Save.
- **Google** (optional, needs step 6): Enable, choose a support email, Save.
- **Settings** tab > **Authorized domains**: `rent-solution-2dd62.firebaseapp.com` must be in the list (it is by default).

## 3. Create the database
**Firestore Database** > **Create database** > Standard edition / Native mode > location **asia-south1 (Mumbai)** (closest) > **Production mode** > Create.

## 4. Rules, index, auto-cleanup
- **Rules** tab: delete everything, paste the whole text of `firebase/firestore.rules`, **Publish**.
  (Only after the GitHub job "Firestore rules tests" is green.)
- **Indexes** tab > Composite > Add index: collection `ops`, fields `scopeType` Ascending, `scopeId` Ascending, `createdAt` Ascending, scope Collection.
  (Or just run the app once: Firestore prints a link in the error that creates it with one click.)
- **TTL** (Firestore > Time-to-live): create policy, collection group `ops`, field `expireAt`. Old encrypted operations then delete themselves.

## 5. How sign-in works in the app
Type your email > "Send sign-in link" > open the email on the SAME phone > tap the link: the app opens and signs you in.
If the link opens in a browser instead (no automatic opening yet), copy the full link and paste it in the app's box.

## 6. Google sign-in (optional)
Needs the signing key's fingerprints in Firebase (Project settings > your Android app > Add fingerprint, both SHA-1 and SHA-256).
Get them from the keystore you make for the release build (see GITHUB_APK_GUIDE.md). The debug APK built on GitHub gets a new random key every
time, so Google sign-in only works in the **Release APK** (made with your own keystore). Email-link sign-in works in both.

## If sign-in still fails, the app now tells you why
- "not connected to Firebase yet": the build has no `GOOGLE_SERVICES_JSON` (step 1.6, then rebuild).
- "Email sign-in is switched off": step 2.
- "link address is not allowed": step 2, Authorized domains.
- "check your internet": really the network.
