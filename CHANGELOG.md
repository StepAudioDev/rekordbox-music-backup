# Changelog

## Unreleased

### Licensing

- Adopted the [MIT License](LICENSE) with StepAudioDev as the copyright holder.

### Fixed

- Read local backup state after creating and checking the destination directory. This keeps the saved path consistent when macOS normalizes a newly created directory under `/private/tmp` to `/tmp`.

### Repository preparation

- Documented the build, local backup, rekordbox 6 transfer, cloud privacy and test workflows.
- Excluded developer settings, generated builds, credentials and library data from version control.
- Made the existing test runner executable.

## 13.6 U8.3 (13.6.3, build 11)

This baseline describes the supplied version. Earlier release history is unavailable.

- XML-based music backup with duplicate and missing-file reporting, resumable copies and integrity checks.
- Local and Yandex Disk transfer sets for rekordbox 6 using a native ZIP and collection XML.
- Cloud catalog and database snapshot recovery, including relocated XML generation.
- Automated checks with synthetic files and simulated cloud storage.
