# Migrations

Give each temporary migration one entry under **Active migrations**. Add it with the code and
update it whenever the implementation changes. Someone removing it should be able to work from
the entry alone.

| Field | What to record |
| --- | --- |
| Added | Date (`YYYY-MM-DD`) and commit SHA that introduced the migration. |
| Purpose | Which old state it repairs, when it runs and which files, keys or records it touches. |
| Safe to remove when | What makes the migration unnecessary, including what happens if someone skips the update. |
| Remove | Exact paths and symbols for the implementation, every call site and any helpers, flags, tests, fixtures, strings or docs used only by this migration. |
| Keep | Shared code, data and behavior that must survive removal. |
| Verify | Search terms and tests that prove the cleanup is complete and the retained behavior still works. |

When removing a migration, work through its checklist. Search the repository for the listed symbols
and keys, inspect every remaining match and run the [affected checks](testing.md#definition-of-done).
Replace the active entry with a single history row below. Fill in commit SHAs once they are known,
using the squash commit if the change was squashed.

## Active migrations

The fork retains `com.tinycast.app` and its beta and dev channels. It ships no handoff and runs no
bundle identifier migration.

### Developer extension preferences

- **Added** on 2026-12-19, commit `7a4d6d198455`.
- **Purpose** — When the store opens, move a regular `installed-extensions.json` in the
  current channel's Application Support folder to `extensions.json`. An existing destination
  wins and both files stay intact. A failed move retries on the next open.
- **Safe to remove when** active developers have opened this build. A developer who skips it
  can move the old file manually with Tinycast closed if the destination is absent.
- **Remove** the move and its logging from `InstalledExtensionStore.recordsURL(in:)` in
  `Tinycast/Features/Extensions/Service/InstalledExtensionStore.swift` and the tests
  `movesExistingDeveloperRecordsOnFirstOpen` and `existingDestinationWinsWithoutOverwritingEitherFile`
  in `Tests/TinycastTests/Features/Extensions/Installation/InstalledExtensionStoreTests.swift`.
- **Keep** the new filename, record format, file selections, Keychain and normal store tests.
- **Verify** by searching for `installed-extensions.json`, reviewing protection fixtures separately,
  and running `InstalledExtensionStoreTests` including a fresh save and reopen.

### Legacy extension removal

**Added** on 2026-12-19, commit `7a4d6d198455`.

**Purpose**

The main app removes the earlier extension runtime's data for its own channel, but only after the
user chooses to. Upstream asks only when an installed extension is recognized and otherwise cleans up
at every launch. This fork deliberately differs: nothing a user made is deleted without an answer.
The test host, Settings process, color sampler and development builds never ask or clean up.

`LegacyExtensionChoice.prepareLaunch` runs before anything opens the data. A stable or beta build asks
when `userContent` in `LegacyExtensionFiles` or `LegacyExtensionMigration` finds something the cleanup
would delete: a recognized install, a link, extension data or support files, saved shortcuts, aliases,
favorites, hidden items, search paths, appearances, launcher learning, or synced payloads. A location
that cannot be read or listed counts as found. Detection and deletion share the same lists. Switches,
bookkeeping, empty folders and folders holding only `.DS_Store` do not ask, and stay until a
cleanup the user chose.

With no recognized install the dialog asks about old extension data and lists nothing.
`LegacyExtensionChoiceSession` runs in place of `TinycastApp`, so no store or sync touches the data
before the answer or during the cleanup. It is the one dialog presented outside `DialogController`.
`LegacyExtensionChoiceView` builds a wide dialog from `DialogPanel`, `DialogSymbol` and the modal
action buttons: the installs with their icons, one line per choice, and Quit leading the actions. It
stays up when another app is active.

- **Keep Extensions** installs the channel's last release that runs them through
  `UpdateInstaller`, with the code-signing checks of any update. In this fork that is
  0.22.0-composer.37, from this fork's own releases. It never shipped a beta, and that release has no
  universal archive, so on a beta build or an Intel Mac Keep fails and
  changes nothing. It leaves automatic update checks as the user set them, but rewrites the
  update-check record with `UpdateCheckStore.postponeChecks` as last checked on
  `LegacyExtensionChoice.updateChecksResume` (February 1, 2027). The older release then offers no
  update until that date passes, and Settings → About reads "Last checked in N days" until then.
  The rewrite also drops the record naming this build as installed, which the older release would
  report as a failed update. A Check for Updates, or a release announced by a release script on the
  same Mac, ends the pause, and a later upgrade asks again. A
  failure offers Try Again, the release's disk image or a return to the question.
- **Remove Extensions** or **Remove Data** allows one cleanup, which `LegacyExtensionChoice.remove`
  runs at once, in the same process and before relaunch. It first reads everything again. If anything
  was added or replaced since the question, down to a file in a listed folder, it deletes nothing and
  asks again. No local answer is saved, so whatever a crash or a failed deletion leaves, and anything
  put back later, gets a new question. `prepareLaunch` never deletes this data. If an item cannot be
  deleted, the dialog names it and leads back to the question, where Quit and Keep still work.
- `prepareLaunch` discards the answers earlier builds saved, `legacyExtensionRemovalConfirmed`,
  `legacyExtensionRemovalContent` and `legacyExtensionCloudRemovalConfirmed`, without acting on them.
- With iCloud Sync on, the dialog mentions iCloud, and a completed cleanup saves
  `legacyExtensionCloudRemovalConsent`. Only that key lets sync delete records. It outlives the local
  cleanup, because sync has to retry, and has no time limit: records that reach iCloud later are deleted
  too, without a new question, until a later answer with sync off clears it. An answer with sync off
  stays local even if the user turns sync on later.
- **Quit** changes nothing, and the next launch asks again.

The cleanup does the following:

- Leave the local `extensionsEnabled` preference untouched. If the key is absent, the switch
  stays off by default.
- Remove `extensionsShowInLauncher`,
  `extensionPackageManager`, `extensionCustomSearchPaths`, `extensionAppearances`,
  `boundExtensionCommandEntryIDs`, `raycastBackupNoticeAcknowledged`,
  `hotkey.extensionCommand.extension:*` and the old commands' `NSStatusItem` keys.
- Strip `extension:` keys from `favoriteApps`, `hiddenLauncherItems`, `launcherAliases` and
  launcher ranking, including expired visits. Remove `extensionCommand` from `hiddenLauncherKinds`
  and `extensions` from `iCloudSyncDisabledCategories` and `iCloudSyncOptedInCategories`.
- Remove old packages under Application Support's `extensions/`. The install
  root can alias `Extensions/`. Skip native bundles, unlink symlinks without following them and
  remove the root only if empty. Match the install folder to the manifest name with `/` replaced
  by `-`. Require macOS support and a command with a name and title. Keep one matching compiled
  command and `package.json` until the other files are gone so a retry can recognize the install.
  Remove a lone valid manifest last. Leave unrecognized projects alone.
- Remove `extension-data/`, `extension-support/`, `extension-commands.json`,
  `extension-versions.json` and temporary `tinycast-install-<UUID>` workspaces. Sweep retired
  sync files in Caches' `CloudSync/` and Application Support's `CloudSync/Deferred/`. A payload
  can reach disk before `CloudSync/state.json` records it. A shortcut hash alone cannot identify
  a retired command, so only remove shortcuts with a matching key.
- Remove deferred payloads from the sync index.

These apply whether or not a cleanup ran:

- Backup restore filters the same launcher data from the imported copy. Leave exported backup archives
  alone.
- An import of the settings mirror ignores `extensions.showInLauncher` and `extensions.enabled` without
  rewriting the file. Preserve unrelated fields and report invalid JSON.
- Turning sync off keeps retired deferred payloads.
- Drop stale local uploads. Without iCloud confirmation, including on a Mac
  with no installs, discard pending migration deletes and ignore retired records. Keep the old
  commands out of local favorites. Save their keys and positions in the sync state so subsequent
  edits to other favorites preserve them in iCloud.
- With iCloud confirmation, the catalog marker requests a full fetch. Delete `extensions.*`
  records, the hashed `settings` record for `extensions.showInLauncher` and verified
  `launcherShortcuts` records for `extension:` entries. Save cleaned `launcherLists` favorites in
  order, including an empty list if necessary. Retry deletes until acknowledged and repeat for
  late arrivals. An older Mac may uninstall an extension when it receives the deletion.

**Safe to remove when**

Remove the choice and the sweep together, with the release that enables native Store installation
(planned for late January or early February 2027). After that, a Mac still on 0.22.0 that upgrades
is not asked: its old extensions stop working and their files stay unused. A Mac skipping all cleanup
builds can retain local leftovers. Cloud cleanup requires a Mac that confirmed removal from iCloud
to sync. Old clients can publish retired data again after retirement.

**Remove**

- [ ] Delete `Tinycast/Migrations/LegacyExtensionMigration.swift`, `LegacyExtensionFiles.swift`,
  `LegacyExtensionSync.swift`, `LegacyExtensionChoice.swift`, `LegacyExtensionChoiceSession.swift` and
  `LegacyExtensionChoiceView.swift`, plus the corresponding five suites in
  `Tests/TinycastTests/Migrations/`. Make `DialogSymbol` in `DialogView.swift` private again.
  Remove `UpdateCheckStore.postponeChecks` and its test
  `aPostponedRecordSkipsChecksAndForgetsTheInstallUntilItsDate` in `UpdateCheckTests.swift`.
  Delete `MigrationsSuite.swift` if no other migration tests use it.
  Remove the `LegacyExtensionChoice` branch from `Tinycast/App/TinycastApp.swift`. The
  `legacyExtensionCloudRemovalConsent` key stays in user defaults, unread.
- [ ] Remove the keys only the choice uses from `Tinycast/Resources/Localizable.xcstrings`, after a
  search shows no other use: "Keep your Raycast extensions?", "Sorry, this version of %@ can’t run
  them. I’m building native Tinycast extensions that are more secure and use less memory.", "Keep
  Extensions", "Remove Extensions", "Quit", "Keep them to stay on version %@ until native Tinycast
  extensions arrive.", "Remove them to delete them and their data from this Mac and iCloud.",
  "Remove them to delete them and their data from this Mac.", "Keep your old Raycast extension data?",
  "Sorry, this version of %@ can’t use it. I’m building native Tinycast extensions that are more secure
  and use less memory.", "Keep Data", "Remove Data", "Keep it to stay on version %@ until native
  Tinycast extensions arrive.", "Remove it to delete old extension data, settings and shortcuts from
  this Mac and iCloud.", "Remove it to delete old extension data, settings and shortcuts from this
  Mac.", "Going back to %@ %@…", "Couldn’t go
  back to version %@" and "Download %@ %@". Keep "Try Again" and "Back", which other screens use.
- [ ] Under `Tinycast/Features/` remove the import filters from
  `Backup/Service/SettingsBackup+Stores.swift` and `Backup/Service/BackupApplier.swift`, and the
  `cleanedSettings` call from `Settings/Service/SettingsFileRepository.swift`. Remove the
  `extensions.showInLauncher` test input in
  `Tests/TinycastTests/Features/Settings/SettingsFileTests.swift`.
- [ ] Under `Tinycast/Features/CloudSync/` remove the confirmation lookup in
  `UI/CloudSyncCoordinator.swift`, and let `reset()` in `Service/CloudSyncStateStore.swift` delete the
  whole `Deferred` folder again.
- [ ] In `Service/CloudSyncSession.swift` remove the `legacyExtensionRemoval` init argument,
  `removeLegacyExtensions`, the catalog marker and the `LegacyExtensionSync.prepare` call, and
  restore a fixed `static let catalog` built from the sources and synced setting keys. Remove the
  retired record branches in `receive`, the `legacyExtensionFavorites` reset when the favorites
  record is deleted, favorites handling in `merge` and retired delete failure handling. Remove
  `payload(for:)` and let the record builder call `sources[entry.source]?.payload(for:)` again.
- [ ] Remove `legacyExtensionFavorites` in `Service/CloudSyncStateStore.swift`. A saved
  `CloudSync/state.json` that still holds it must keep decoding.
  Review the deferred upsert selection and inline `key(of:)` in `Service/CloudSyncRecordCodec.swift`
  when only `item(from:)` uses it.
- [ ] In `CloudSync/Model/SyncLedger.swift` remove `legacyExtensionDeletes` and its decoding,
  `isEmpty`, `pendingChanges` and `didDelete` contributions, the retired entry filter,
  `deleteLegacyExtension` and `republishFavorites`. Verify the saved ledger still decodes.
- [ ] Remove the five migration suite rows in `docs/testing.md` and "a postponed record" from its
  `UpdateCheckTests` row. Remove the dialog exception in `docs/ui.md`
  and the temporary paragraphs in `docs/features/{launcher,settings-file,icloud-sync,backup}.md`.
  Remove empty migration directories and move this entry to the history table with the removal SHA.

**Keep**

Keep the `extensionsEnabled` preference, `extension-command:` entries, native records and secrets, `.tcext`
bundles, `DeveloperExtensions/`, `ExtensionData/`, native schedules, snapshots, normal sync retry
and unknown-source handling. Keep capability grants out of backups and the settings file.
Keep the standalone importer, custom commands and widgets. Keep `DialogPanel.placeOnCursorScreen`,
which `DialogController` uses too, and `UpdateCheckStore.cacheURL`, the store's default path. The native preferences move above has its own retirement decision.

**Verify**

Search without case sensitivity for `LegacyExtension`, `republishFavorites`, `postponeChecks`,
`updateChecksResume`, `remove-legacy-extensions`, `raycastBackupNoticeAcknowledged`,
`extension-commands.json`, `extensions.showInLauncher`, `extension:` and `Raycast`. The first term
also finds `legacyExtensionDeletes`, `legacyExtensionFavorites`, `legacyExtensionRemoval` and the
answer keys. Review every hit; the Raycast import feature keeps its own.
Relaunch with a saved `CloudSync/state.json` that still holds `legacyExtensionFavorites` and
confirm sync resumes.
Run the full scheme and lint, then build Release. Check a fresh launch, an upgrade, a relaunch,
backup restore, sync off and on, and two test Macs including an older client rejoining.
Choose **Keep Extensions** on one Mac and upgrade another with no local installs. Verify the
first Mac keeps its synced extensions, shortcuts and favorites after the second edits its favorites.
Repeat with **Remove Extensions** while sync is off, then turn it on. Only removal confirmed
with sync on should delete the extensions on the first Mac.
Put an old extension back after **Remove Extensions** and confirm the next launch asks again. Launch
with only old data left, choose **Quit**, and confirm it is still there. Lock a file in
`extension-support/`, choose **Remove Data**, and confirm the dialog names it and can still be left.
Confirm unrelated projects and native bundles survive. Retry with a previously locked asset
and check a deferred payload missing from the index. In both builds, verify that
`extensionsEnabled` stays on, off or absent across cleanup. In Tinycast Dev, change the switch
and check it again after relaunch. Release and public beta show only **Coming Soon** in the
Extensions pane. Settings search lists the pane in all builds and its controls only in Debug.

## Removed migrations

| Migration | Added (date and commit) | Removed (date and commit) |
| --- | --- | --- |
