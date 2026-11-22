# Idrici Brain backup archive — format

Format name: `idrici-brain-backup`
Format version: **1**  (container layout; independent of the database schema version)
File extension: `.idrici`  (a standard ZIP file; any unzip tool opens it)

## File name

`idrici-brain-backup-<YYYYMMDDTHHMMSSZ>-<first 8 hex of backupId>.idrici`

Backups are never overwritten; a name collision aborts the run.

## Archive structure

A ZIP (PKZIP 2.0, no ZIP64, no encryption) with **exactly three** entries, all plain
file names at the archive root (no directories, no `/`, no `..`), all method **STORED**
(not compressed), UTF-8 flag set, fixed DOS timestamp 1980-01-01 so equal content gives
equal bytes:

| Entry | Content |
| --- | --- |
| `manifest.json` | UTF-8 JSON describing the backup (below) |
| `checksums.sha256` | `sha256sum` layout, one line `<64 hex>␣␣<name>` for `manifest.json` and `brain.sqlite` |
| `brain.sqlite` | A complete, consistent SQLite database snapshot of the Brain (all tables, WAL content included, single file, `journal_mode=delete`) |

Entry order written: `manifest.json`, `checksums.sha256`, `brain.sqlite`.

## manifest.json

```json
{
  "format": "idrici-brain-backup",
  "formatVersion": 1,
  "backupId": "<32 hex>",
  "createdAt": "2026-11-20T10:11:12.345Z",
  "appVersion": "0.3.0+3",
  "database": {
    "entry": "brain.sqlite",
    "sizeBytes": 123456,
    "checksumAlgorithm": "sha256",
    "sha256": "<64 hex>",
    "schemaVersion": 2,
    "brainId": "<32 hex, from brain_meta>",
    "brainCreatedAt": "<from brain_meta>",
    "tableCounts": { "memories": 10, "knowledge": 4, "...": 0 }
  },
  "entries": ["manifest.json", "brain.sqlite", "checksums.sha256"]
}
```

* `formatVersion` – version of THIS container format. A reader must refuse a version it
  does not know.
* `database.schemaVersion` – `PRAGMA user_version` of the snapshot (the Brain schema
  version). A future restore must compare it with the app's schema.
* `tableCounts` – row count of every user table in the snapshot (domain tables, link
  tables, `brain_meta`, `schema_migrations`), taken from the snapshot, not the live file.
* `createdAt` – UTC, milliseconds.

## Integrity

1. `brain.sqlite` SHA-256 is stored in both `manifest.json` and `checksums.sha256`.
2. `manifest.json` SHA-256 is stored in `checksums.sha256` (the manifest cannot contain
   its own hash).
3. ZIP CRC-32 of every entry (standard ZIP check).
4. Before the archive is published the engine re-reads it and checks entry set, CRC-32,
   both SHA-256 values, size, and format version. The snapshot itself is opened read-only
   first and must pass `PRAGMA integrity_check`, `PRAGMA foreign_key_check` (empty), have
   the live `user_version` and `brain_id`.

Manual check: `unzip -p x.idrici brain.sqlite | sha256sum` must equal the `sha256` in
`checksums.sha256`; `sqlite3 brain.sqlite 'PRAGMA integrity_check'` must print `ok`.

## How the snapshot is taken (consistency)

`VACUUM INTO '<temp file>'` on the live connection. SQLite reads one consistent view of
the database, including committed frames still in the `-wal` file, writes a new file, does
not modify the live files, does not checkpoint them, and does not block writers in WAL mode.
The live database file is never copied. Uncommitted data is not included. SQLite refuses to
run it inside an open transaction (the run then fails with `BackupSnapshotException`).

## Delivery

Everything is built in `<destination>/.tmp/.tmp-backup-<id>/`, verified, then atomically
renamed to its final name. Failure or cancellation deletes the temp directory.
Leftovers from a killed process are removed by the next run or by
`cleanupStaleTemporaryFiles()` (only `.tmp-backup-*` directories).

Default internal destination: `<application support>/brain_backups/` — a sibling of the
live `brain/` directory, never inside it.

## Compatibility rules for future parts (restore / migration)

* Never extract entry names blindly: only the three names above are valid.
* Reject `formatVersion` greater than the app knows; additive changes inside version 1 may
  only add optional manifest fields.
* A newer `schemaVersion` than the app supports must be refused (as `BrainDatabase` already
  does for live files); an older one is migrated by the normal migrator after restore.
* The archive is portable: it contains no absolute paths and no device identifiers other
  than the random `brainId`.

## Known limitations (format v1)

* Not compressed (STORED); archive size ≈ database size.
* Not encrypted.
* ZIP32: each entry and the archive must be < 4 GiB.

## Validation (Part 3C2-A)

`BackupValidator` (`lib/backup/backup_validator.dart`) inspects an archive without restoring it.
It rejects: unreadable/truncated/corrupt ZIPs, unsafe or duplicate or extra entry names,
missing `manifest.json` / `checksums.sha256` / `brain.sqlite`, malformed manifests or missing
required fields, unsupported format version (supported: **1**), unsupported schema version
(supported: **1–2**), absent or wrong SHA-256 / CRC-32 / size, a database that is not a
single-file SQLite snapshot, missing required tables (v1: 2, v2: 11), failing
`integrity_check` / `foreign_key_check`, and manifest claims (`schemaVersion`, `brainId`,
`tableCounts`) that differ from the database itself. Result codes are `BackupValidationCode`.
Details and limits: IDRICI_PROGRESS.md §26. Validation does not restore, stage, activate or migrate.

## Staging (Part 3C2-B1)

`BackupStagingEngine` (`lib/backup/backup_staging.dart`) calls `BackupValidator.validate` first, then extracts
**only** the `brain.sqlite` entry (looked up by its constant name) to
`<application support>/brain_restore_staging/.tmp/staging-<id>/brain-staged.sqlite`, compares size and SHA-256
with the validated report, writes `staging-session.json` (`verified: false`, `activated: false`) and renames the
directory atomically to `staged-<id>/`. The extracted file is an exact copy: it is not opened, checked, migrated
or activated (Part 3C2-B2 / 3C3). The other two entries are never extracted; no entry name is used to build a path.
Finished sessions are kept until `discardStagedSession` is called explicitly. Details: IDRICI_PROGRESS.md §27.

## Vérification de base du staging (Part 3C2-B2A)

`StagedDatabaseVerifier.verify(StagedBackup)` ouvre `brain-staged.sqlite` en **lecture seule** avec une poignée indépendante (jamais la base active) et vérifie : fichier (taille + SHA-256 de B1), en-tête SQLite non-WAL, lecture de `sqlite_master`, `PRAGMA integrity_check`, `user_version` supporté (1..2, égal à celui de B1, **jamais migré**), tables requises, index attendus (13 en v2) et définitions `CREATE` identiques à `brainMigrations`. Format d'archive et schéma inchangés. Relations, enregistrements, `foreign_key_check`, `brain_id` : Part 3C2-B2B.

## Vérification des relations du staging (Part 3C2-B2B1)

`StagedRelationshipVerifier.verify(StagedBackup, {baseline})` lance d'abord `StagedDatabaseVerifier` (B2A, inchangé), puis rouvre `brain-staged.sqlite` en **lecture seule** (poignée indépendante, jamais la base active) et vérifie les relations touchant Memories, Knowledge, Experiences, Skills. Le graphe est **dérivé** du schéma réel (`PRAGMA foreign_key_list`/`table_info`) : en v2, 9 types de relations (3 tables de liens `knowledge_memories`, `skill_knowledge`, `skill_experiences` à 2 clés étrangères chacune ; 3 références `memories.project_id`, `experiences.project_id`, `experiences.task_id`). Contrôles : tables de relation présentes, relations interrogeables (comptage + jointure), références manquantes, liens orphelins, `PRAGMA foreign_key_check`, accessibilité des enregistrements (id, `created_at`/`updated_at`, `metadata` JSON valide) et, **si une base de référence est fournie**, préservation des comptes de tables, des comptes de relations et des identifiants (empreintes SHA-256 des clés primaires triées). Tous les contrôles s'exécutent ; toutes les erreurs sont rapportées. Rien n'est écrit ni réparé. Format d'archive et schéma inchangés. Intégration au workflow de staging, état « vérifié » des métadonnées, politique `brain_id`, migration : Part 3C2-B2B2 et suivantes.


## Workflow de staging complet (Part 3C2-B2B2)

`RestoreStagingWorkflow.stage(File)` (`lib/backup/backup_staging_workflow.dart`) enchaîne, sans les réimplémenter : validation 3C2-A et extraction 3C2-B1 (`BackupStagingEngine.stage`), puis `StagedRelationshipVerifier.verify` (3C2-B2B1, qui exécute lui-même la vérification de base 3C2-B2A : ouverture lecture seule, `integrity_check`, version de schéma, tables requises, index et structures, puis relations, `foreign_key_check`, accessibilité des enregistrements, comptes de lignes mesurés par 3C2-A). Une étape n'est tentée que si les précédentes ont réussi. `RestoreStagingResult.isSuccess` est **dérivé** des statuts des 8 étapes (`passed` / `failed` / `notRun` / `notApplicable`) : il ne peut pas être vrai si une étape obligatoire a échoué. Succès : la session `staged-<id>/` est **conservée** (`brain-staged.sqlite`, `staging-session.json` inchangé, `staging-result.json` = codes et statuts seulement). Échec après extraction : la session est supprimée (sauf `keepFailedSessions`) et aucun accès à la base n'est renvoyé. Cycle de vie : `listSessions`, `inspectSession` (re-vérification lecture seule, ne se fie jamais à `staging-result.json`), `cleanupSession` (explicite), `cleanupStaleTemporaryFiles`. Aucune activation, aucun remplacement de la base vivante, aucun rollback. Format d'archive et schéma inchangés. Détails : IDRICI_PROGRESS.md §30.

## Brain foundation snapshot (B129A)

Format name: `idrici-brain-foundation` — format version **1**.

This is an INDEX of the Brain, not a second backup engine and not a second store. The content
of the items stays where it already lives (the `.idrici` archive's `brain.sqlite`, the app's
`idrici_backup.json` server copy, and the server `/backup` lists). The snapshot is produced by
`BrainBackupFoundation.collect` (read-only) and is not yet written into the archive.

Top level: `format`, `formatVersion`, `createdAt`, `complete`, `sources` (`phone`, `server`:
`state` = `included` | `partial` | `unavailable`), `counts`, `items`, `relations`, `versions`,
`tombstones`, `excluded`, `notes`.

Item: `kind` (memory | knowledge | experience | skill), `store` (`phone` | `server`), `id` (original
id, never renumbered), `key` (`<store>:<id>`), `identityId`, `linkState`, `sharedId`, `pairedKey`,
`source` (learning source, null when the store does not record it), `origin`, `lifecycle`,
`activity`, `type`, `createdAt`, `updatedAt`, `contentSha256`, `version`, `versionKind`
(`history` = server `skill_versions`, `template` = phone skill template).

Rules: a permanent-deletion tombstone always wins — an item covered by a tombstone (by ref, shared
id, or its linked copy in the other store) is left out of `items` and listed in `excluded`; tombstones
are carried whole and without content. Unreadable tombstones abort the collection.

Server side: `GET /backup` now also returns `brain_index` (`idrici-brain-index` v1), read-only.

## B129 — اللقطة الموحدة داخل الحزمة (إضافة اختيارية داخل الإصدار 1)

- المدخلات الثلاثة كما هي. اللقطة في `brain_meta` تحت المفتاح `unified_backup_foundation` (JSON `idrici-brain-foundation`)، داخل `brain.sqlite` المضمَّن، فهي مشمولة ببصمته.
- المانيفست: حقل اختياري `brainFoundation` = `{format, formatVersion, sha256, sizeBytes, complete, itemCount, tombstoneCount, counts}`. غيابه = حزمة قبل B129. وجوده يجب أن يطابق بصمة ما في القاعدة وإلا رُفضت الاستعادة.
- عند الاستعادة تُطبَّق علامات الحذف (الحزمة ∪ السجل الحيّ) على القاعدة المجهَّزة قبل المعاملة والتفعيل.
