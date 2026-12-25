# October 10 migration collisions

These two files are preserved byte-for-byte from commit 648d572 outside the migration runner. Never replay this directory. The original profile grants and logged bodyweight migrations keep their existing numbers in the active chain.

- The production ledger records profile grants as 202610100001. It records the workout plan deletion objects in 202610230001. That migration supplies the owner policy, table, functions and trigger before the November serialization update. The earlier standalone script would create duplicate objects.
- The production ledger, tables, functions and notification columns inspected on December 25, 2026 show no web push installation. The bootstrap at 202610100004 retains the original statements ahead of the October 20 notification index. It stops if any web push objects are present so that the initial backfill cannot mark pending notifications as sent.

This resolves source ordering only. The production ledger diverges elsewhere, and the staging ledger could not be read. Before any remote migration, compare the full applied statements and schema in that environment. A preinstalled or partial web push schema needs separate reconciliation. Do not force a history repair or push all missing files.

Run `bash scripts/check_migration_versions.sh` and `bash scripts/release-gates.test.sh` from the repository root. Both 12-digit and 14-digit versions are checked.
