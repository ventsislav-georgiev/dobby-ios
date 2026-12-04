# Mac share contract (#709)

The macOS app shares its finished video downloads (and their subtitle files) with Dobby on a TV
on the same network, so a big film plays from the Mac's disk instead of the remote source. This
page is the whole contract the TV side follows. The Mac side is `Dobby/MacShare/MacShare.swift`;
its checks are `Tests/MacShareCheck.swift` and the `MACSHAREGUARDPY` guard in `Tests/run-checks.sh`.

## Roles

- **Mac**: the macOS Dobby app with sharing on (menu Dobby > Share Downloads with TVs, on by
  default). It runs an HTTP/1.1 server on a port the system picks at each start.
- **TV**: Dobby on a TV, already paired with the Mac through Type on TV (`TvLink`, the 6-digit
  code or the QR), so the Mac holds the TV's link token. No second pairing exists.

## Discovery

- The Mac advertises DNS-SD service type `_dobby-share._tcp` (default domain), instance name
  = the Mac's computer name, for as long as sharing is on and the app runs.
- The Mac browses `_dobby-link._tcp` (the TV's Type on TV service, advertised only while Dobby
  is in front on the TV). Every time a TV with a saved link token appears, the Mac announces
  itself to that TV (below). A TV that leaves and comes back is announced to again.

## Announce (Mac to TV) — the TV endpoint to build

`POST /v1/share` on the TV's link server (the address and port `_dobby-link._tcp` resolves to,
the same server that answers `/v1/pair` and `/v1/state`).

Request headers:

| header | value |
|---|---|
| `X-Dobby-Link` | the TV's link token (64 lower-case hex), as for `/v1/state` |
| `Content-Type` | `application/json` |

Body:

```json
{"port": 50123, "key": "<64 lower-case hex>", "service": "<the Mac's DNS-SD instance name>"}
```

`service` may be absent when the Mac announced before its DNS-SD registration finished.

The TV:
- checks `X-Dobby-Link` like every token call; a token it does not know is `401` (the Mac then
  drops that TV's token, as the phone does, and announces again only after a new pairing);
- validates `port` (1-65535) and `key` (64 lower-case hex), else `400`;
- stores `{host, port, key, service}`, where `host` is the **remote address of the announce
  connection** (the body carries no address). One Mac entry per `service` (or per host when
  `service` is absent); a newer announce replaces the older one;
- answers `200` with any body. Any other status is taken as "not stored"; the Mac does not retry
  a non-401 answer until that TV disappears from DNS-SD and comes back.

The key is valid until the Mac's server restarts (app relaunch, toggle off and on), after which
the Mac announces a new port and key. A TV older than this endpoint answers 404; the Mac ignores it.

The key and the token are secrets: the TV never logs or shows them, the host or the port.

## Requests (TV to Mac)

`http://<host>:<port><path>`, where `<host>` is the stored literal (bracket an IPv6). Every
request carries:

| header | value |
|---|---|
| `X-Dobby-Share` | the key from the announce |

The key is accepted only in this header, never in the query string (so it stays out of logs).
The Mac checks the key before the route: without it every path is `401`, so a `404` is only
ever seen with a valid key.

Methods: `GET` and `HEAD`. Every response carries `Connection: close`: one request per
connection (ExoPlayer opens a new connection per seek anyway).

### `GET /v1/share/list`

```json
{"items": [
  {"id": "<the PWA's offline id>", "title": "<title>",
   "url": "/v1/share/file/<id>/<file name>", "mime": "video/x-matroska", "size": 41234567890,
   "subs": [{"url": "/v1/share/file/<id>/<file name>", "mime": "application/x-subrip", "size": 51234,
             "lang": "en", "label": "English"}]}
]}
```

- `id` and `title` are the entry's `videoId` and `title` in the offline index (`OfflineStore`),
  the same id the PWA keys its offline downloads by; the share does not interpret it. The TV
  matches a title to a shared copy by this id, exactly as the PWA's offline lookup does.
- Only finished downloads are listed: kind video, status complete, the file on disk. A download
  still in progress, a failed one, an audiobook, or a file whose path leaves its `Offline/<id>/`
  folder (including through a symlink) is not listed.
- `url` paths are percent-encoded per segment; use them verbatim.
- `mime` by extension: `video/mp4` (mp4, m4v), `video/x-matroska`, `video/webm`,
  `video/quicktime`, `video/mp2t`, `application/x-subrip`, `text/vtt`, `text/x-ssa`, else
  `application/octet-stream`. `size` is in bytes. Items are sorted by id.
- `Cache-Control: no-store`: read the list fresh when choosing a source.

### `GET` / `HEAD /v1/share/file/<id>/<name>`

Only a file named in the list. `Accept-Ranges: bytes` and `Content-Type` on every 200/206.

Range (RFC 9110, single range):

| request `Range` | answer |
|---|---|
| none | `200`, `Content-Length: <size>`, whole file |
| `bytes=a-b` (a ≤ b, a < size) | `206`, `Content-Range: bytes a-min(b,size-1)/size`, that length |
| `bytes=a-` (a < size) | `206`, to the last byte |
| `bytes=-n` (n > 0) | `206`, the last n bytes (the whole file when n ≥ size) |
| `bytes=a-` / `a-b` with a ≥ size, `bytes=-0`, any range of an empty file | `416`, `Content-Range: bytes */<size>`, no body |
| malformed, multi-range (`a-b,c-d`), b < a, unit other than bytes | ignored: `200` whole file |

`HEAD` answers the same status and headers as the `GET`, with no body. Offsets are 64-bit
(files over 40 GB).

## Errors

| status | meaning | TV action |
|---|---|---|
| `400` | malformed request head (or over 16 KB) | bug; play the remote source |
| `401` | missing or wrong `X-Dobby-Share` | drop the stored key; play the remote source until the next announce |
| `404` | not a listed file (unfinished, deleted, traversal) or unknown path | play the remote source |
| `405` | method other than GET/HEAD (`Allow: GET, HEAD`) | bug |
| `416` | range not satisfiable | per HTTP |
| connection refused / timeout | Mac asleep, app quit, sharing off, Mac left the network | play the remote source (fall back within a few seconds; never wait for the Mac) |

A connection that sends no complete head within 10 s is closed.

## Sleep and availability

- While any file body is being sent the Mac holds an idle-sleep assertion
  (`ProcessInfo.beginActivity(.idleSystemSleepDisabled)`), released when the last body ends
  (last byte, client close, error, or sharing turned off). The list, HEAD and refusals never
  hold it. A paused player that keeps its connection open with unread data keeps the hold
  until it closes the connection.
- With no stream the Mac may sleep. Then connections fail or time out; the DNS-SD record may
  linger (a sleep proxy can keep answering for it), so its presence is not proof the Mac is
  up. A TV that finds the Mac unreachable mid-film resumes from the remote source at the same
  position. A lid close or a manual sleep is not prevented.
- Turning sharing off stops the server, cuts streams in flight and removes the advertisement.

## Not in this version

- **Playback while still downloading.** Downloads run as a background `URLSessionDownloadTask`,
  whose bytes stay in the system's private temp file until the transfer completes; the app is
  only handed the file at the end, so there is nothing on disk to serve. An in-progress
  download is simply not listed. The smallest path, if wanted: on macOS only, download the
  video with a data task into `Offline/<id>/video.part` (macOS does not suspend the app), keep
  `bytesOnDisk` in the index entry, list it with `"complete": false` and `size` = expected
  total, and answer a range past `bytesOnDisk` by holding the response until the bytes land
  (or `416` after a timeout).
- TLS: the share is plain HTTP on the home network; the key authorizes, nothing encrypts.
