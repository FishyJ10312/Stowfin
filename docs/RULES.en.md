English · [简体中文](RULES.zh-CN.md)

# Stowfin cleanup rules

Stowfin lists a file as removable only when it matches **both** a known location and that tool's known file structure. Everything else is "manual review" or "unidentified". This page lists every rule; the code is in [`Sources/Classification.swift`](../Sources/Classification.swift) and [`Sources/KnownCaches.swift`](../Sources/KnownCaches.swift).

Cleanup only moves files to the Trash, records each batch and can restore it from Cleanup History. Media, photos, documents and projects are recognised and protected before any rule runs, and are never recommended.

| Rule | Location | Matches only | Scope | Effect of removing | Official docs |
| --- | --- | --- | --- | --- | --- |
| Old installers `old-installer` | Downloads and other scanned folders | `.dmg` / `.pkg` named with a version older than the installed app, untouched for 7 days | Recommended | Download again to roll back | — |
| pip `cache-pip` | `~/Library/Caches/pip` | `http-v2` / `http` hash files and `wheels/*.whl`, 7 days old | Recommended | Re-downloaded or rebuilt | [pip](https://pip.pypa.io/en/stable/topics/caching/) |
| Homebrew `cache-homebrew` | `~/Library/Caches/Homebrew/downloads` | Downloads named with a 64-character hash, 7 days old | Recommended | Re-downloaded on reinstall | [Homebrew](https://docs.brew.sh/Manpage#cleanup-options-formulacask-) |
| Go `cache-go-build` | `~/Library/Caches/go-build` | `xx/<64-hex>-a/-d`, 7 days old | Recommended | First build is slower | [Go](https://pkg.go.dev/cmd/go#hdr-Build_and_test_caching) |
| Yarn 1 `cache-yarn` | `~/Library/Caches/Yarn/v*` | Package folders starting with `npm-`, 7 days old | Recommended | Re-downloaded on install | [Yarn](https://classic.yarnpkg.com/en/docs/cli/cache) |
| CocoaPods `cache-cocoapods` | `~/Library/Caches/CocoaPods/Pods` | `Release`, `External`, `Specs`, 7 days old | Recommended | Re-downloaded by `pod install` | [CocoaPods](https://guides.cocoapods.org/terminal/commands.html#pod_cache_clean) |
| npm `cache-npm` | `~/.npm/_cacache` | `content-v2` and `index-v5` hash layout | Recommended | Re-downloaded on install | [npm](https://docs.npmjs.com/cli/commands/npm-cache) |
| Cargo `cache-cargo` | `~/.cargo/registry/cache` | `.crate` archives | Recommended | Re-downloaded when needed | [Cargo](https://doc.rust-lang.org/cargo/guide/cargo-home.html) |
| Gradle `cache-gradle` | `~/.gradle/caches/modules-2/files-2.1` | Dependency files, 30 days old | Recommended | Re-downloaded on first build | [Gradle](https://docs.gradle.org/current/userguide/dependency_caching.html) |
| iOS Simulator `cache-simulator` | `~/Library/Developer/CoreSimulator/Caches` | `dyld` shared cache | Optional | First simulator launch is slower | — |
| Xcode intermediates `cache-xcode-intermediates` | `~/Library/Developer/Xcode/DerivedData` | `*/Build/Intermediates.noindex` | Optional | Next build is a full rebuild | [Xcode](https://help.apple.com/xcode/mac/current/en.lproj/deva52afe8a4.html) |
| Chrome / Edge `cache-chrome` `cache-edge` | Profiles under `~/Library/Caches` | Web, code and GPU cache hash files | Optional | Web resources re-download; cookies, passwords and history untouched | [Chrome](https://support.google.com/chrome/answer/2392709) |
| Firefox `cache-firefox` | `~/Library/Caches/Firefox` | SHA-1 files in `cache2/entries` | Optional | Web content re-downloads | [Firefox](https://firefox-source-docs.mozilla.org/networking/cache2/doc.html) |
| Slack / VS Code / Discord | `Cache`, `Code Cache`, `GPUCache`, `CachedData` under each app's Application Support | Chromium / Electron cache layout | Optional | Rebuilt on next launch | — |
| Spotify `cache-spotify` | `~/Library/Caches/com.spotify.client/Data` | Streaming cache | Optional | Re-downloads when played; offline songs excluded | — |
| Camera Raw `cache-camera-raw` | `~/Library/Caches/Adobe Camera Raw*` | `Cache_*.dat` | Optional | First photo open is slower | [Adobe](https://helpx.adobe.com/camera-raw/desktop/get-started/overview-and-setup/introduction-camera-raw.html) |
| DaVinci caches and proxies `resolve-*` | `Movies/CacheClip`, proxy folders | `.dvcc` and proxy video | Manual review | Re-render or regenerate proxies | — |
| Old logs `old-log` | `~/Library/Logs` | Older log files | Optional | Fewer records for troubleshooting | — |

**Nothing outside these rules is recommended.** Files in `~/Library/Caches` without a rule are "only known to be in Caches"; files in a known folder that do not match its structure are "not a verified cache layout"; archives, unidentified installers and everything else are "unidentified".

**Checked again right before cleanup:** the file is unchanged since the scan, no process has it open, related apps have quit (Stowfin asks them to quit normally; Review lists those apps and can skip their files), and no related install or build task is running.

**Explained, never cleaned:** "System Data and Other Space" on My Mac and Tools → Dependencies list local snapshots, purgeable space, device backups, Xcode, Docker and dependency folders in inactive projects, with where to handle each. They never move files.

Found a wrong rule or want a new one? [Open an issue](https://github.com/FishyJ10312/Stowfin/issues/new?template=bug_report.md) with a link to the tool's official docs.
