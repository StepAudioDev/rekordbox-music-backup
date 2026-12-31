# Rekordbox Music Backup

A native macOS app for backing up music referenced by a rekordbox XML export and preparing a rekordbox 6 collection for transfer to another Mac. Store backups on a local disk or connect your own Yandex Disk account. The interface is in Russian.

**Version 13.6 U8.3** · Xcode version field 13.6.3 · Build 11 · [Changelog](CHANGELOG.md)

## Why I Built This Project

I'm a practicing DJ. When I prepare a set, I choose the tracks, arrange them into playlists, and mark the cues and loops I want to use live. If a drive fails, getting the audio files back is only part of the job. I also need to recover those decisions and make sure the playlists still point to the right files.

I built Rekordbox Music Backup to answer two questions before I need to play a set on another Mac. Did every track make it into the backup? Can I recover the collection with the preparation intact?

That distinction shapes the backup workflows below. An XML export helps locate and check the audio. For a rekordbox 6 transfer, I pair the full XML export with a native library backup made from the same collection, then verify the set before restoring it to a new folder.

## Choose a workflow

| Goal | Inputs | Result |
| --- | --- | --- |
| Copy audio files locally | Collection XML and readable source tracks | Music files, a CSV report and hidden resume state |
| Move a rekordbox 6 library | Native Backup Library ZIP without music, full XML and source tracks | A versioned transfer set with the ZIP, XML and music |
| Recover older cloud backups | A connected account and existing backup folder | Selected files reconstructed in a new folder |

An audio-only copy cannot restore cues, loops or application settings by itself. Keep an independent backup of the current library before restoring anything.

## Build on macOS

Use Xcode 27.3 with its Swift toolchain. The target specifies macOS 12.0. The build was checked on Apple silicon running macOS 26.7.3. Older systems and Xcode versions have not been verified.

Open **Rekordbox Music Backup.xcodeproj**, select the **Rekordbox Music Backup** scheme and choose **My Mac**. For an unsigned local build from the repository root, run

```sh
xcodebuild -project "Rekordbox Music Backup.xcodeproj" \
  -scheme "Rekordbox Music Backup" -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build CODE_SIGNING_ALLOWED=NO build
```

The app is in `.build/Build/Products/Release/`. Distribution requires separate signing configuration. The project uses a placeholder bundle identifier and has App Sandbox disabled.

## Make and verify a local backup

1. Export the collection to XML in rekordbox. Connect any drives referenced by the export.
2. Select **Локально** (Local), choose the XML and select a dedicated destination folder outside the source collection.
3. Review missing tracks, duplicates and free space. Start the backup with **Начать резервное копирование**.
4. Review the CSV and run **Проверить целостность** (Verify integrity). Keep `.rekordbox_backup_state.json` in place. Reuse the same XML path and destination for subsequent runs.

For FAT32, each file must be smaller than 4 GiB. If the drive disconnects, reconnect the same drive before resuming.

## Transfer a rekordbox 6 collection

1. In rekordbox 6, use **File → Library → Backup Library** without music and export the entire collection as XML. Keep the collection unchanged between exports.
2. Open **Перенос RB6** (RB6 transfer) → **Сохранить комплект** (Save set). Choose both exports and the destination. Supply fresh exports after editing cues or loops.
3. In **Проверить / восстановить** (Verify / restore), select the original destination and find the snapshot. Verify it and restore into a new folder.
4. Check the restored tracks before using **Restore Library** in rekordbox. If track paths changed, use **Auto Relocate** as needed. Keep the old copy until the restored library is verified.

## Yandex Disk and privacy

Local backups require no account. For cloud storage, select **Яндекс.Диск**, use the in-app OAuth links and enter your own token in the secure field. The app stores the token in macOS Keychain. Folder preferences and the optional client ID are stored in user defaults.

Use a private destination. Exports, catalogs, reports and archives can contain original file paths, track metadata and settings. Cloud verification downloads data and can consume significant bandwidth. The in-app API speed test writes files to the account and leaves them there.

## Run the automated tests

On Apple silicon with Xcode selected, run from the project root

```sh
env -u RB6_TEST_VOLUME -u RB6_TEST_ZIP -u RB6_EXPECT_FAT bash Tests/run.sh
```

The script compiles two Swift executables. They generate temporary tracks, XML, database fragments and ZIP files. The cloud suite uses a custom URLProtocol with simulated responses and a mock token. No account or installed rekordbox library is needed.

The checks cover repeat backups, corruption detection, interrupted writes, resume, restore, playlist references and invalid cloud responses. The FAT32 size check is simulated. Physical drive behavior, live OAuth and the graphical interface require separate validation.

## Development Roadmap

My next priority is making recovery easier to test and verify. These are planned improvements.

- **Automate macOS checks.** Run the Release build and synthetic backup and restore tests in GitHub Actions for pull requests.
- **Test more failure scenarios.** Interrupt a transfer repeatedly, simulate a full destination disk, and check that a retry preserves files that already passed verification.
- **Make recovery easier to follow.** Add an English interface and a step-by-step guide for rehearsing a restore with a small test collection before moving a working library.

## Contributing

Include the macOS and Xcode versions, steps to reproduce and the test result. Use synthetic fixtures. Remove tokens, signed URLs, personal paths and library data from diagnostics before sharing them.

## License

Rekordbox Music Backup is available under the [MIT License](LICENSE). Copyright © 2026 StepAudioDev.

## Disclaimer

Rekordbox Music Backup is an independent open-source utility developed by StepAudioDev. It is not affiliated with, endorsed by, sponsored by or officially connected to AlphaTheta Corporation or Pioneer DJ.

rekordbox is a trademark or registered trademark of AlphaTheta Corporation. References to rekordbox describe compatibility with its library exports and backup formats. All other trademarks and product names belong to their respective owners.
