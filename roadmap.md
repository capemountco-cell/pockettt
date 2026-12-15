# Backend recovery roadmap

- [x] Confirm this project's Cloud attachment and environment overrides.
- [x] Inspect the originating project's read-only code snapshot for its backend ref and migration evidence.
- [ ] Inspect the originating project's live Database, Users, Storage, and Backups views — blocked: cross-project tools cannot read another project's live backend settings.
- [ ] Export the old database and verify exact site/user counts — blocked: requires access to the originating project's running database.
- [ ] Choose and execute a restore or migration destination — waits on the live backend inspection and a separate destructive-action approval.
