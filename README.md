# Pearcleaner — unofficial maintenance fork

> **Modified by [oldwinter/Pearcleaner](https://github.com/oldwinter/Pearcleaner).**
> This fork maintains the source of [Alin Lupascu's Pearcleaner](https://github.com/alienator88/Pearcleaner), a macOS app cleaner.
> The original author has [put upstream development, reviews and releases on hold](https://github.com/alienator88/Pearcleaner#project-status-on-hold).

<img src="https://github.com/user-attachments/assets/62cd5fcb-92d3-4d3a-9664-161a7deabd46" align="right" width="112" alt="Pearcleaner icon" />

**Looking for a download?** This fork provides source code only. [Upstream releases](https://github.com/alienator88/Pearcleaner/releases) and the [Homebrew cask](https://github.com/Homebrew/homebrew-cask/blob/HEAD/Casks/p/pearcleaner.rb) distribute the original app. They do not include fork-only changes.

The original author identifies [itsalin.com](https://itsalin.com) as their only website and [warns about unofficial download sites](https://www.reddit.com/r/macapps/comments/1ucstzy/psa_pearcleanercom_is_a_fake_site_pushing_macos/).

**Working on this fork?** Start with the [macOS verification guide](docs/verification.md) and [Architecture Decisions (中文)](docs/adr/README.md). Target `oldwinter/Pearcleaner` → `main` when opening a pull request. Include a reproducible example and the checks you ran. Keep fork-specific feedback on the [relevant pull request](https://github.com/oldwinter/Pearcleaner/pulls).

The features and screenshots below describe the original app. For background, see the [upstream README](https://github.com/alienator88/Pearcleaner#readme) and [translation discussion](https://github.com/alienator88/Pearcleaner/discussions/137).

## Features
### Core
- **App Uninstall • Orphaned File Search • Development Environment Manager • File Search • Homebrew Manager • App Lipo • PKG Manager • Plugin Manager • Services Manager • Apps Updater**
- Drag/drop apps, CLI support, and deep link automation [view](https://github.com/alienator88/Pearcleaner/wiki/Deep-Link-Guide)
- List or Grid view with badges for web/iOS apps
- Finder Extension for right-click uninstall
- Pearcleaner self-uninstall and other options

### Utilities
- Prune unused app translations, keeping only preferred languages
- Strip unneeded architectures from universal apps without requirement of lipo binary from xcode tools
- **Sentinel Monitor**: Automatic cleanup when apps hit Trash (~2MB RAM)
- Export app bundles and file lists
- Basic Steam games support

### Customization
- Theme system with custom colors
- Include/exclude directories for searching
- Adjustable search sensitivity

## Screenshots

<img src="https://github.com/user-attachments/assets/5095d30c-3665-4b24-bf00-756baac59026" align="left" width="400" />
<img src="https://github.com/user-attachments/assets/e9841914-613e-4206-b0bd-07963bf27507" align="center" width="400" />
<p></p>
<img src="https://github.com/user-attachments/assets/c35258c2-2886-412c-a4c4-3c5e343e7a2c" align="left" width="400" />
<img src="https://github.com/user-attachments/assets/e6253ce4-b1e4-4851-a2c2-46b1f1e128cb" align="center" width="400" />

## Requirements

The project targets macOS 13 or later. The original app uses Full Disk Access for file searches and a privileged helper for operations in system folders. Neither is needed for the local source checks.

## License

Pearcleaner is source-available under [Apache 2.0 with the Commons Clause](LICENSE.md). See the full terms, including the Commons Clause restriction on selling the software, in that file.

## Thanks

- [Alin Lupascu (alienator88)](https://github.com/alienator88) and the [upstream contributors](https://github.com/alienator88/Pearcleaner/graphs/contributors) for Pearcleaner
- Much appreciation to [Freemacsoft's AppCleaner](https://freemacsoft.net/appcleaner/) and [Sun Knudsen's app-cleaner script](https://github.com/sunknudsen/guides/tree/main/archive/how-to-clean-uninstall-macos-apps-using-appcleaner-open-source-alternative) for the inspiration
- [DharsanB](https://github.com/dharsanb) for sponsoring the original author's Apple Developer account

## Apps by the original author

[Pearcleaner](https://github.com/alienator88/Pearcleaner) - A source-available app cleaner with privacy in mind

[Sentinel](https://github.com/alienator88/Sentinel) - A GUI for controlling gatekeeper status on your Mac

[Viz](https://github.com/alienator88/Viz) - Utility for extracting text from images, videos, qr/barcodes

[PearHID](https://github.com/alienator88/PearHID) - Remap your macOS keyboard with a simple SwiftUI frontend
