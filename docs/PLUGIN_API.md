# NathPlayer Plugin API — version 1

NathPlayer has **no music source of its own**. Everything it can search or play comes from *plugins*: small
programs, written by anyone, that the user imports as a single `.mplugin` file.

This document explains, for plugin authors **and** for users who want to know what a plugin can do:

1. [How a plugin is packaged](#1-package-format)
2. [The manifest](#2-manifest-manifestjson)
3. [How the app runs the code](#3-how-the-app-reads-and-runs-a-plugin)
4. [The `host` object](#4-the-host-object)
5. [The functions a plugin implements](#5-functions-a-plugin-implements)
6. [Limits](#6-limits)
7. [Security model — what is enforced, and what is not](#7-security-model)
8. [Writing, testing and sharing a plugin](#8-writing-testing-and-sharing-a-plugin)
9. [Your responsibility](#9-your-responsibility)

The data shapes are intentionally close to the [OpenSubsonic](https://opensubsonic.netlify.app/docs) "Child"
song object (`id`, `title`, `artist`, `album`, `duration` in seconds), so wrapping a Subsonic-style server in a
plugin is straightforward.

---

## 1. Package format

A `.mplugin` file is a plain **ZIP archive** with a flat layout (no folders):

| File            | Required | Notes                                                    |
| --------------- | -------- | -------------------------------------------------------- |
| `manifest.json` | yes      | Identity, capabilities and permissions. Max 32 KiB.      |
| `<entry>.js`    | yes      | The code; its name is set by `entry` in the manifest. Max 512 KiB, UTF-8. |
| `README.md`     | no       | Free text for humans.                                    |
| `LICENSE`       | no       | License text.                                            |
| `icon.png`      | no       | Icon.                                                    |

Any other file name makes the package invalid. Other limits: **at most 16 files, 2 MiB per package, 4 MiB
unpacked**. Names may only contain letters, digits, `.`, `_`, `-`, and must not start with a dot.

Build one with the helper script:

```bash
python tool/pack_plugin.py examples/internet-archive out/internet-archive.mplugin
```

The output is reproducible: the same folder always gives the same bytes and therefore the same SHA-256.

## 2. Manifest (`manifest.json`)

```json
{
  "apiVersion": 1,
  "id": "com.example.myplugin",
  "name": "My Plugin",
  "version": "1.2.0",
  "author": "Your Name",
  "license": "MIT",
  "description": "What it does, in a sentence or two.",
  "homepage": "https://example.com/myplugin",
  "entry": "plugin.js",
  "capabilities": ["search", "stream"],
  "permissions": {
    "network": ["api.example.com", "*.cdn.example.com"],
    "storage": false
  }
}
```

| Field          | Rules                                                                                          |
| -------------- | ---------------------------------------------------------------------------------------------- |
| `apiVersion`   | Must be `1`.                                                                                   |
| `id`           | Reverse-DNS, lowercase: `^[a-z0-9]+(\.[a-z0-9][a-z0-9-]*)+$`. Unique per plugin; it also names the plugin's songs. |
| `name`, `author`, `license`, `description` | Required text. No control or bidirectional-override characters.        |
| `version`      | `MAJOR.MINOR.PATCH`, numbers only.                                                             |
| `homepage`     | Optional, `https://` only.                                                                     |
| `entry`        | One `.js` file at the root of the package.                                                     |
| `capabilities` | Non-empty subset of `search`, `suggest`, `stream`, `lyrics`. The app only calls what you declare. |
| `permissions.network` | List of up to 16 host rules (see below). Empty or absent = **no network at all**.       |
| `permissions.storage` | `true` lets the plugin keep a small private key/value store (1 MiB).                    |

**Unknown fields or permissions are refused**, so a future permission can never be silently ignored by an older app.

### Network rules

A rule is a host name: `api.example.com` (exactly that host) or `*.example.com` (any subdomain, **not** the bare
domain). Not allowed: IP addresses, ports, paths, schemes, a lone `*`, single-label names such as `localhost`,
and top-level wildcards such as `*.com`.

The rules cover **everything the app does for the plugin**: the plugin's own requests, but also the cover images
and the audio URLs it returns. A URL on a host you did not declare is dropped.

## 3. How the app reads and runs a plugin

1. **Import** — the user picks a `.mplugin` file. The app parses the ZIP and validates the manifest. **Nothing is
   executed and nothing is stored yet.**
2. **Consent** — the app shows a dialog generated from the validated manifest: name, author, license, what the
   plugin can do, every website it may contact, and whether it can store data. The user must tick a box to continue.
3. **Install** — the file is saved, together with its **SHA-256** and the **permission fingerprint** the user
   approved.
4. **Run** — each time a plugin is started the app re-hashes the file and re-checks the fingerprint. If anything
   changed on disk, the plugin is refused ("modified") until it is imported and approved again.
   The code then runs in a **QuickJS** JavaScript engine inside its **own isolate** (a separate thread of the app).
5. **Updating** — importing a plugin with the same `id` shows the consent dialog again, with the new permissions.

### What the JavaScript environment looks like

* Standard ECMAScript (QuickJS): `Promise`, `async`/`await`, `JSON`, `Map`, `RegExp`, …
* **Not available**: `fetch`, `XMLHttpRequest`, `WebSocket`, `require`, `process`, file access, `window`, DOM,
  timers that outlive a call. The only way out of the sandbox is the `host` object below.
* The script is evaluated **once** at start-up. It must call `host.register({...})` to hand its functions to the app.
* The app later calls those functions with plain JSON arguments and expects a JSON-serializable result.

## 4. The `host` object

A global, **frozen** object. Every call goes to the app, which checks it against the manifest.

```js
host.apiVersion                       // 1

host.register({ search, suggest, getStream, getLyrics })   // once; all keys optional

host.http.get(url, { headers })       // Promise<{ status, contentType, body }>
host.http.post(url, body, { headers })// body is a string

host.storage.get(key)                 // Promise<string|null>   (needs permissions.storage)
host.storage.set(key, value)          // Promise<void>          value: string
host.storage.remove(key)              // Promise<void>

host.log(level, message)              // for debugging; visible in the app's logs
```

### `host.http`

* Only `GET` and `POST`. `body` of the response is text (UTF-8, response size capped).
* The URL must be `https://`, with no credentials and no custom port, and its host must match `permissions.network`.
* Redirects are followed (max 3) and **every hop is checked again**.
* The app resolves the host name itself and refuses it if **any** answer is a private, loopback, link-local,
  carrier-grade-NAT, multicast, documentation or cloud-metadata address (the local network and the device itself are
  unreachable). The connection is then made to the address that was checked, so DNS tricks cannot swap it afterwards.
* You cannot set `Host`, `Content-Length`, `Connection`, `Transfer-Encoding`, `Upgrade`, `Expect`, `TE`, `Trailer`,
  `Keep-Alive`, `Proxy-Authorization`, `Proxy-Connection`, `Cookie2`. At most 20 headers, each value at most 2000 characters.
* A failed request **rejects** the Promise with an `Error` whose message says why. Handle it, or let it propagate.

## 5. Functions a plugin implements

All functions may be `async`. Throwing (or rejecting) reports an error to the app for that call only.

### `search(query)` — capability `search`

The query is trimmed; a query longer than 200 characters is not sent to plugins. Returns an array of songs
(**at most 50 per plugin** are used):

```js
[{
  id: "abc-123",            // required. Only A–Z a–z 0–9 . _ -  (1–128 chars)
  title: "Song title",      // required
  artist: "Artist name",    // optional
  album: "Album",           // optional
  duration: 215,            // optional, seconds
  image: "https://…/cover.jpg",  // optional, https on a declared host
  isLive: false             // optional
}]
```

Entries that do not follow these rules are silently dropped. Text is trimmed and control characters are removed.
Maximum lengths: `title` 300, `artist` 200, `album` 200 characters; URLs 2000 characters. `duration` must be a
number from 0 to under 86400 (seconds); anything else is ignored.

### `suggest(query)` — capability `suggest`

Returns an array of strings (search-box suggestions). Each is trimmed, limited to 120 characters, and at most 10
per plugin are used.

### `getStream(id, quality)` — capability `stream`

`id` is the song id you returned from `search` (without the plugin prefix). `quality` is `"low"`, `"medium"` or
`"high"`, according to the user's audio-quality setting.
Returns:

```js
{
  url: "https://cdn.example.com/stream.mp3",   // required, https, declared host
  mimeType: "audio/mpeg",                      // optional
  bitrate: 128,                                // optional, kbit/s, 1–9999 (else ignored)
  isLive: false,                               // optional
  headers: { "user-agent": "…", "referer": "…" }   // optional
}
```

Only the headers `user-agent`, `referer` and `origin` are forwarded to the player (values up to 500 characters);
any other header is dropped.
The audio is played (or downloaded for offline use) from this URL; before playback the app refuses URLs whose host
currently resolves to a non-public address.

### `getLyrics(id)` — capability `lyrics`

Reserved. The capability is accepted so that plugins can already declare it, but the app does not call it yet.

## 6. Limits

| What                                 | Limit                           |
| ------------------------------------ | ------------------------------- |
| Package size                         | 2 MiB (4 MiB unpacked), 16 files |
| Script size                          | 512 KiB                         |
| Start-up time                        | 10 s                            |
| One call                             | `search` 15 s, `suggest` 5 s, `getStream` 20 s. On timeout the plugin is **stopped and unusable until the app restarts** |
| Simultaneous calls per plugin        | 4                               |
| Network requests                     | 60 per minute, 8 at a time, 20 s each |
| Request body / response body         | 256 KiB / 5 MiB                 |
| Result of one call                   | 2 Mi characters of JSON         |
| Storage                              | 64 KiB per value, 1 MiB per plugin |
| Log messages                         | 200 per session                 |

## 7. Security model

**Principle: the plugin is never trusted. Every rule is enforced by the app, in Dart, outside the plugin's
sandbox — not by the plugin or by its own bootstrap code.**

### Enforced by the app

* **Deny by default.** No permission in the manifest = no access.
* **Explicit, informed consent** before anything runs, generated from the validated manifest.
* **Integrity pinning.** The approved SHA-256 and permission fingerprint are checked before every start.
* **Network allow-list** on every request, redirect hop, image and audio URL; **HTTPS only**; public addresses only;
  pinned connections; rate limits and size limits.
* **Output validation.** Whatever a plugin returns is re-validated and sanitized before it reaches the UI or the
  database. A plugin cannot inject ids that escape file names, URLs on undeclared hosts, or oversized text.
* **Isolation of data.** A plugin has no access to your library, settings, files, other plugins or the app's
  database. Its storage is namespaced and capped.
* **Containment.** A plugin that hangs is killed and quarantined; one plugin cannot slow the app down.
* **No native code.** Plugins are text; the package may contain no executables.

### Honest limits — read this

No software can promise "impossible to bypass". What you can rely on, and what you cannot:

* A plugin runs inside a JavaScript engine (QuickJS). A **bug in that engine** could in theory let hostile code
  escape the sandbox. The engine is widely used and the plugin has no powerful objects to abuse, but the risk is not
  zero. **Install only plugins from people you trust**, and keep the app updated.
* A plugin that is stuck in an endless loop is stopped by the app, but the worker thread may keep using one CPU core
  until you close the app.
* Audio is played by the platform's media player, which the app cannot pin to a verified IP address. The app checks
  the audio host right before playback, which defeats ordinary mistakes and simple attacks, but a determined
  attacker who controls DNS for a host they declared could still try to race that check.
* A plugin sees what you search for, and the sites it contacts see your IP address and what the plugin sends them.
  A plugin can therefore leak **your search terms** to the sites it declared. It cannot reach anything else.
* A plugin cannot be verified for legality or quality by the app: see [section 9](#9-your-responsibility).

## 8. Writing, testing and sharing a plugin

```bash
# 1. write manifest.json and plugin.js in a folder
# 2. pack
python tool/pack_plugin.py my-plugin out/my-plugin.mplugin
# 3. validate with the exact code the app uses
dart run tool/validate_plugin.dart out/my-plugin.mplugin
# 4. (optional) exercise your code with canned answers, no app needed:
node tool/test_example_plugin.js        # see this script as a template
# 5. import it: Settings → Plugins → Import plugin
```

`examples/internet-archive/` is a complete, working plugin that searches the Internet Archive's audio collection.
Copy it as a starting point.

Tips for authors:

* Declare the **smallest** list of hosts you need. Users read it.
* Never ask for `storage` unless you use it.
* Bump `version` when you publish a change. If permissions change, users will be asked again.
* Handle errors: network calls fail. Return an empty array rather than throwing when a search finds nothing.
* Do not try to detect or work around the sandbox. It will not work and it will make users distrust your plugin.

## 9. Your responsibility

NathPlayer is a neutral player. **The NathPlayer project does not write, host, review, recommend or endorse any
plugin**, and does not include any plugin that accesses protected content.

* As a **user**, you decide which plugins you install and what you play or download with them. Make sure it is legal
  where you live and that it respects the rights of the content owners and the terms of the services involved.
* As a **plugin author**, you are responsible for your plugin: what it accesses, what it distributes and whether
  you have the right to. Do not use another person's name, logo or trademark in a way that suggests their approval.

This is not legal advice.
