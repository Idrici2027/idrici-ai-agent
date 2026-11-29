# Idrici native Android layer — SAF foundation (Part 3B1)

Optional access to a user-chosen external folder (SD card included) through the
Storage Access Framework. Purpose: future backup files (Part 3B2+).

**Never** used for the operational SQLite database: the database stays in internal
storage (Part 3A `BrainStorage`). No SQLite file is ever opened through a SAF URI.
No hardcoded SD-card path. No manifest permission is needed for SAF.

## Layout
| Path | Role |
| --- | --- |
| `kotlin/com/idrici/ai/saf/SafModels.kt` | error codes, status strings, flag and URI helpers, failure classification |
| `kotlin/com/idrici/ai/saf/SafCoordinator.kt` | all SAF logic, no Activity/Intent (JVM-testable) |
| `kotlin/com/idrici/ai/saf/AndroidSafResolver.kt` | ContentResolver / DocumentsContract (API 21+) |
| `kotlin/com/idrici/ai/saf/SafZipImporter.kt` | `pickZip`: copies the user-chosen ZIP into the app cache |
| `kotlin/com/idrici/ai/saf/SafChannelHandler.kt` | MethodChannel `idrici/saf`, picker Intent, activity result |
| `test/com/idrici/ai/saf/*.kt` | JVM unit tests (JUnit 4, fake resolver) |
| `../../tools/patch_android_saf.py` | CI step: copies the Kotlin files into the generated `android/` project and registers the handler in `MainActivity` |

The repository has no `android/` folder (CI runs `flutter create`). The CI step
`python3 tools/patch_android_saf.py build_app` is therefore what activates this code.

## Channel contract — `MethodChannel("idrici/saf")`, channelVersion = 1
Arguments are a Map; results are Maps (Dart: `Map<Object?, Object?>`).

| Method | Arguments | Result |
| --- | --- | --- |
| `getInfo` | none | `{channelVersion: int, apiLevel: int}` |
| `pickFolder` | none | `{result: "cancelled"}` or `{result: "selected", ...status fields}`; the permission is persisted before returning |
| `pickZip` | none | `{result: "cancelled"}` or `{result: "selected", path, displayName, size}`; opens Android's file browser (`ACTION_OPEN_DOCUMENT`) for one project ZIP, copies it into the app cache (`nasiyah_import/`, max 512 MB) and returns the local `path`; no network, no persisted permission |
| `getPersistedPermissions` | none | `List<{uri, canRead, canWrite, persistedTimeMillis}>` (folder/tree URIs only) |
| `getStatus` | `{uri: String?}` | status fields (below); `uri` absent/blank means "no folder chosen" |
| `releasePermission` | `{uri: String}` | `{uri, released: bool, status: "not_persisted"}`; idempotent; deletes nothing in the folder |
| `writeFile` | `{uri, fileName, sourcePath, mimeType?}` (C58: `mimeType` optional, default `application/zip`) | `{written: true, documentUri}`; copies a local file into the chosen folder tree |

Status fields: `uri`, `folderSelected`, `hasPersistedPermission`, `accessible`,
`canRead`, `canWrite`, `status`, `message` (English, for logs), `persistedCount`.

`status` values: `ok` (read+write), `read_only`, `no_folder`, `invalid_uri`,
`not_persisted`, `revoked` (permission lost), `unavailable` (folder/volume/provider gone,
e.g. SD card removed). Revoked/unavailable/cancelled are **data**, not errors. Dart must store
the `uri` string exactly as returned and pass it back unchanged.

## Error codes (`PlatformException.code`)
`INVALID_ARGUMENT` (missing/ill-typed argument) · `INVALID_URI` (not a folder tree URI) ·
`NO_ACTIVITY` · `PICKER_BUSY` (a picker is already open) · `PICKER_UNAVAILABLE` (no
`ACTION_OPEN_DOCUMENT_TREE` handler) · `PERMISSION_DENIED` (Android refused to persist) ·
`STORAGE_UNAVAILABLE` (reserved: classification of future file operations) ·
`ACTIVITY_DESTROYED` (activity died while the picker was open) · `UNEXPECTED`.

## Android 8.1 (API 27) notes
* `ACTION_OPEN_DOCUMENT_TREE` and the persisted-permission APIs exist since API 21; only
  `DocumentsContract` calls available since API 21 are used (no `androidx.documentfile`).
* The picker shows only the providers the device exposes; no SD card is assumed.
* The URI string returned by the picker is the key; Android keeps a per-app cap on persisted
  URIs, so release folders that are no longer used.
* The APK is never moved to SD; the manifest is not modified.
