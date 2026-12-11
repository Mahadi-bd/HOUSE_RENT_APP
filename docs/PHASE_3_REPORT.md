# Phase 3 report, step 3.0: the sync engine

Source code and tests only. Not compiled or run here: the GitHub run is the first real check (send me the log).

## What it does
Changes made on one phone travel to the others through the relay (Firestore, free plan), end-to-end encrypted.
1. **Outbox.** Every record that is `pending` is turned into one operation: the whole row, encrypted with the key of its scope
   (org, property, tenant or vault), stored in the local `sync_ops` table, then sent. No change in the repositories was needed.
2. **Pull.** For every scope this member holds a key for, new operations are fetched (a cursor per scope, a few seconds of overlap).
   Known operations (including your own coming back) are ignored.
3. **Apply.** Each incoming operation is opened with the scope key and checked: same organization, same record, same clock, the scope the
   record itself names, the sender's role (table-level), and the clock not far in the future. The **newest clock wins**; older copies are skipped.
   Cancelled records (soft delete) travel like any other change. Operations that cannot be opened yet (no key) wait and are retried.
4. **Offline.** If the relay is unreachable nothing is lost; the next round delivers.

## Tests (test/sync_engine_test.dart, 12 cases, simulated phones with one shared relay)
Records reach another phone; syncing twice changes nothing; the relay holds no readable names or numbers; newest clock wins; cancelled payment
travels; scoped manager and tenant get only their scope; vault only with the vault key; a removed member cannot read data created after the key
rotation; a changed ciphertext is refused; a caretaker can send payments but not tenant changes; wrong-scope and far-future-clock records are refused;
offline then online; a member without a key keeps that record local.

## Known limits (honest)
- **Not wired to the app yet.** Still to do (step 3.1): the member's key pair and published public key, handing out and fetching key bundles
  (`grants`), the member directory (so phones can check each other's roles), the Sync button and status, invitations. Until then the engine
  runs only in tests.
- **Erasures and the 2-year purge are not synced.** They delete rows for good; other phones keep their copy. Needs an "erase" operation (step 3.2).
- Sender check is by table, not by field: it cannot tell a first save from a later edit of a payment.
- Two phones that record the same receipt number or the same TrxID offline: the second one is refused on arrival ("conflicts with local data").
- Documents travel as records only; the encrypted files stay on the phone that made them (no file storage on the free plan).
- Foreign keys are switched off while applying (a tenant phone never receives the property row). The sending phone already enforced them.
- One query per scope per round: with many tenants this will be optimized (grouping scopes) after a real-phone test.
- Firestore needs the composite index in `firebase/firestore.indexes.json` (deploy it, or click the link Firestore prints once).

## Step 3.1: keys and the Sync button (written, not yet tried on a phone)
- `KeyService`: each phone makes one key pair (private half only in secure storage) and publishes the public half. The Owner or an Admin makes a key for
  every property and tenant that exists, wraps the right keys for each member for that member's public key, and stores the bundles (`grants`). A bundle is
  rewritten only when its content changed. A member fetches their own bundle and adds its keys to their ring (kept in secure storage).
- **Removing a member** (`removeMember`): new keys for everything, new bundles for everybody left, and the member's status change, all in ONE commit.
  The rules refuse a removal without the new key version. If the commit fails, the new keys are forgotten again.
- Firestore: public keys (`pubkeys/{uid}`) and a roster everybody can read (`directory/{uid}`, mirrors the member document). 60 rules tests.
- App: a **Sync** card on the dashboard (one automatic sync when it opens, plus a button). It does: create the organization online (owner, first time),
  publish key, fetch key bundle, hand out keys (owner/admin), send and receive records. Messages: not connected to Firebase, offline, waiting for keys, refused.
- **Not built yet:** screens to invite or remove members (the removal logic exists but has no button), and the erase operation for hard deletes.

## Step 3.2: members and invitations (written, not yet tried on two real phones)
- **Owner/Admin:** dashboard > "Members and invitations": list of members from the server roster (email label, role, status), "Invite someone"
  (email, role, vault access, which properties, which tenant for a tenant invitation). The result is ONE line of text (`RS1....`) to copy or send on WhatsApp.
  It works once, only for that email address, for 6 days. "Remove" gives the member's access away and rotates every key in one commit.
- **Invited person:** install the app, sign in with the invited email, on the first screen choose "I have an invite code", paste, Join.
  The phone is then set up as that member (role, vault access, properties). Then press "Sync now" on the new phone (it publishes its key), on the owner's
  phone (it hands out the keys) and again on the new phone (it receives keys and data).
- The code carries role, scope and vault flag, but the server compares them with the real invitation, so a changed code is refused.
- Roster labels: the member's email appears in the roster (optional field, 80 characters at most).
- **Known limits:** no screen yet to change a member's role or properties after joining, or to cancel an unused invitation; a "tenant" invitation links to a tenant
  record the new phone does not have yet (it arrives by sync); a Google/email account can belong to one organization on one phone.

## Step 3.3: backup and restore (written; not yet tried on a real phone)
- **Dashboard card "Backup and restore"** (Owner/Admin) shows the last backup date and turns red after 14 days. "Create backup" asks for a password (8+ characters,
  typed twice), makes ONE file (`rent-solution-backup-DATE.rsbk`) and opens the share menu so it can be saved to Google Drive, emailed, or sent to a computer.
- The file holds all records, the encrypted documents, and the keys (key ring, vault key, device key). It is encrypted with AES-256-GCM using a key made from the
  password (PBKDF2-SHA256, 210,000 rounds). The password is not stored anywhere: **forgotten password = unreadable backup.**
- **New phone:** install, sign in with the SAME account, first screen > "Restore from a backup", choose the file, type the password. Everything is checked before
  anything is written (wrong password, damaged or cut-off file, other account, a phone that already has data are all refused and leave the phone untouched).
  Unsent changes stay marked pending and are sent after the first sync.
- Tests: restore into an empty phone (counts, keys, document opens, audit chain valid, foreign keys valid), no readable data inside the file, wrong password,
  changed file, cut-off and junk files, other account, non-empty phone, weak password.
- Limits: the backup is made by hand (no automatic upload; no cloud storage on the free plan); records of other members that this phone cannot read
  (other scopes) are not in it, so the Owner's phone should be the main backup.
