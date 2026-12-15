# Backend diagnosis and recovery plan

## Read-only findings

### 1. Is Lovable Cloud currently connected?

**No.** Lovable's read-only session check explicitly reported that **this project has no Lovable Cloud backend**. A separate schema lookup also found no configured or accessible backend. There is therefore no current Lovable Cloud project ref or URL to report for this project.

The connector catalog shows Cloud as available in the workspace, but explicitly says that availability does **not** mean it is connected to this project.

### 2. Was `boembmgwjjdqgkcokapx` this project's backend, and what happened to it?

The repository records that `boembmgwjjdqgkcokapx` was the **originating app's Lovable-managed database**, which this project was configured to reuse—not a database provisioned as this project's own Cloud backend. The change pointing this client at that catalogue was committed on **2026-08-19**.

Confirmed now:

- `boembmgwjjdqgkcokapx.supabase.co` does not resolve in DNS.
- HTTPS fails before a connection is made because the hostname cannot be resolved.
- This project currently has no managed backend of its own.

**Not determinable from this project:** whether the old originating database is paused, disconnected, deleted, or migrated. DNS failure alone does not distinguish those states, and no migration record or replacement managed ref was found here.

### 3. Are the Supabase environment variables set?

In the project environment visible to these tools:

- `VITE_SUPABASE_URL`: **not set**
- `VITE_SUPABASE_PUBLISHABLE_KEY`: **not set**
- The four supported aliases (`VITE_POCKET_DB_URL`, `VITE_PUBLIC_DB_URL`, `VITE_POCKET_DB_KEY`, `VITE_PUBLIC_DB_KEY`): **not set**

The project secret list contains none of these names, and they are also absent from the preview runtime. The transformed preview client consequently uses the committed fallback URL for **`boembmgwjjdqgkcokapx`**. No secret values were exposed during this check.

### 4. Is backup or restore available for the old data?

**No backup or restore facility for that old database is exposed through this project's current backend settings**, because this project has no attached Cloud database.

Lovable's documented options, if the database is still accessible from its **originating project**, are:

- **Backups:** automatic daily backups, retained for roughly 14 days, under **More → Database → Manage → Backups**. Restoring replaces that database's current schema and data and discards later changes.
- **Export:** **More → Database → Manage → Settings → Export project data**, while the database is running. The PostgreSQL export includes table data and auth users/password hashes, but not storage files, functions, secrets, or API keys.
- **Paused database:** data is retained, but the database must be woken before export or normal access.
- **Removed database:** Lovable documents removal as permanent; its daily backups and exports stored in Cloud are also deleted. There is no documented self-service restore after removal.

The reported historical counts of about **2,071 `public.sites` rows and 167 auth users** could not be queried and remain unverified.

## Proposed recovery plan — approval required first

1. **Keep this project unchanged.** Do not enable Cloud, create a replacement database, run migrations, or alter environment variables during recovery investigation.
2. **Inspect the originating Lovable project**, which is present in this workspace, read-only. Check its Database, Users, Storage, and Backups views to establish whether `boembmgwjjdqgkcokapx` is paused, present, or removed.
3. **Preserve before repairing.** If the old database is running, request a full export first and download it outside Cloud. If it is paused, report the stated pause reason before proposing a wake-up.
4. **Verify the actual data.** Once read access exists, run exact `count(*)` queries for `public.sites` and `auth.users`; do not rely on dashboard estimates.
5. **Choose recovery from evidence.** Prefer exporting/reusing the intact original. Use a listed backup only after a fresh export and explicit approval because restore is destructive. If the database was removed, request an internal recovery assessment from Lovable; self-service restoration is not documented for that state.
6. **Only after data is secured**, select the destination, update the client's environment configuration, publish deliberately, and verify the feed and sign-in against the recovered data.
