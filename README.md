<p align="center">
  <img src=".github/assets/NathPlayer-banner.png" alt="NathPlayer" width="100%">
</p>

# NathPlayer

A clean, ad-free music player for Android, Windows and Linux, built with Flutter, whose music sources come from
**plugins you import yourself**.

> **NathPlayer is a fork of [Musify](https://github.com/gokadzev/Musify) by Valeri Gokadze** and is released under the
> same license (GPL-3.0). The interface and the player come from his work. Thank you to him and to Musify's
> contributors. NathPlayer is an independent project and is not affiliated with or endorsed by Musify's author.

## What is different from Musify

|                       | Musify                  | NathPlayer                                   |
| --------------------- | ----------------------- | -------------------------------------------- |
| Music source          | Built into the app      | **None built in** — added through plugins    |
| Extensibility         | —                       | `.mplugin` files, documented API             |
| Plugin security       | —                       | Permissions, consent, sandbox, integrity pin |
| Look and feel         | Material You            | Same, with a new identity                    |

Kept from Musify: library, playlists, favourites, offline songs, synced lyrics, queue, notifications, themes,
backup/restore, many languages.

## Plugins

Out of the box the app can't search or play anything. Open **Settings → Plugins → Import** and pick a `.mplugin` file.
Before anything runs, NathPlayer shows what the plugin wants (which sites it may contact, whether it can store data)
and asks for your consent.

* Format, manifest and the JavaScript API: **[docs/PLUGIN_API.md](docs/PLUGIN_API.md)**
* A complete example (Internet Archive audio): [`examples/internet-archive`](examples/internet-archive)
* Tools: `tool/pack_plugin.py` (build a package), `tool/validate_plugin.dart` (check it with the app's own validator)

### Security in short

Plugins are untrusted. The app, not the plugin, enforces the rules: deny-by-default permissions, HTTPS-only network
allow-list, no access to local/private addresses, pinned connections, request and size limits, SHA-256 integrity check
before each start, output sanitization and quarantine on timeouts. No software can honestly promise that nothing can
ever be bypassed, so the [limits](docs/PLUGIN_API.md#7-security-model) are documented too. Only install plugins from
people you trust.

## Disclaimer

NathPlayer does not provide, host or endorse any content or plugin. Music is protected by copyright. You are
responsible for what you search, play or download with the plugins you install, and for complying with the law and
the terms of the services involved.

## Building

Requirements: a recent [Flutter](https://docs.flutter.dev/get-started/install) (stable, Dart 3.14+). On Windows,
enable Developer Mode (needed for plugin symlinks).

```bash
flutter pub get
flutter gen-l10n
flutter run                 # debug
flutter test                # unit tests
flutter build apk --release # Android
```

> Status: the code analyzes cleanly and the unit tests pass, but the plugin runtime has so far been tested through
> unit tests and Node-based tests only. Please report anything you find on a real device.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). For security problems, please
open a private security advisory on GitHub instead of a public issue.

## License

GPL-3.0 — see [LICENSE](LICENSE).

* Copyright (C) 2026 Valeri Gokadze (original Musify)
* Copyright (C) 2026 NathStudio (modifications — NathPlayer)

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, version 3. It is distributed without any warranty. Anyone who
distributes a modified version must also publish its source under the same license.
