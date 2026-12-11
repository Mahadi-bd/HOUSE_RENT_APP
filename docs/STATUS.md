# Rent Solution: status (after Phase 3)

## Finished and tested in the cloud build (green)
Owner/Admin/Manager/Caretaker/Tenant roles, properties and units, tenants, payments with receipts (PDF, WhatsApp), extra charges, expenses, household
and private details, encrypted documents, OCR with review, legal records and erasure, police form (English and Bengali), deleted-items archive,
encrypted local database, audit chain, real email confirmation, permanent LIFE EASY branding, GitHub APK builds, Firebase sign-in.

## Written, built green, NOT yet proven on real phones
- Sync between phones (keys per scope, invitations, member removal with key rotation, erase propagation, Sync card).
- Offline lock (Owner never; Admin 14, Manager and Caretaker 7, Tenant 30 days; a refused or clock-cheating phone is locked).
- Bengali receipts and police form (the font is downloaded by the build; if the download fails the forms stay English).

## Backup and restore (built, step 3.7)
Dashboard > Backup: one password-protected file (records, encrypted documents, keys) is made and the share menu opens (save to Google Drive, email, a computer).
On a new phone: sign in with the same account > "Restore from a backup" > choose the file > password. The dashboard reminds the Owner/Admin when the last backup is older than 14 days.
A wrong password or a changed file writes nothing. If the password is forgotten nobody can open the backup.

## Not built yet (in this order of importance)
1. **Monthly bills, due list, reminders, dashboard numbers and reports** (Phase 4), next.
2. **Release APK** with your own signing key (stable updates, Google sign-in): see GITHUB_APK_GUIDE.md.
3. Member screens: change a member's role or properties, cancel an unused invitation, rename.
4. Phase 5: fingerprint/face lock; Phase 6: tickets and notifications.
5. iPhone: Sign in with Apple, Associated Domains, Mac build. Not planned until you ask.
