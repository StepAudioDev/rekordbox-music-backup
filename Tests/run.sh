#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
bin=$(mktemp -d)
trap 'rm -rf "$bin"' EXIT
cd "Untitled Project1"
swiftc -target arm64-apple-macos12 DiskSafety.swift BackupEngine.swift ../Tests/Local.swift -o "$bin/local"
"$bin/local"
swiftc -target arm64-apple-macos12 -D RESTORE_TESTS -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault DiskSafety.swift BackupEngine.swift ContentView.swift Restore.swift RestoreSheet.swift RestoreXML.swift Six*.swift ../Tests/Six.swift ../Tests/CloudWrite.swift ../Tests/Cloud.swift -o "$bin/cloud"
"$bin/cloud"
