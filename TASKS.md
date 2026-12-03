# TASKS

The task board for **Couch Roach**. This file is the source of truth for dev
work — read it first when resuming, and keep it current as work progresses.

**Status** is tracked by which section a task sits in. Move a task down the list
as it advances: `Backlog` → `To Do` → `In Progress` → `Done`. When a task is
finished and the change is committed, delete it from here (git history is the
archive) or move it under `Done` if it's worth a short-lived record.

**Priority** — `p1` (highest) … `p4` (default), shown as a tag on each task.

_Format: each task is a `###` heading with a checkbox line and optional detail
underneath. Keep the detail that matters (decisions, design notes, follow-ups);
drop the rest._

---

## In Progress

_Aim for one task here at a time._

### Cloud error log (Supabase `app_logs`) · `p2`

- [ ] Copy warnings/errors to a hosted table so they can be read off-machine (by Claude via the
  Supabase tools, or from another PC). Chosen over a synced app database: logs only.
- **Implemented (app side):** `CloudLogSink` (`lib/src/core/logging/cloud_log_sink.dart`) fed by a
  new `ErrorLogService.remote` hook — warn/error only (never `info`), structured fields + machine
  + launch id, batched (15s / 50 rows), buffer capped at 500, same source+message ≤5×/launch,
  failures re-queued and logged locally at `info` only (no recursion). Off unless
  `CLOUD_LOG_URL` + `CLOUD_LOG_KEY` are set; flushed on window close. Tests added.
- **Schema:** `tool/supabase/app_logs.sql` — RLS on, insert-only policy for the publishable key
  (no read), 30-day purge via pg_cron.
- **Blocked on:** the `couch-roach` Supabase project, in the **Professional Bad Guys** org (the
  user's choice) — that org isn't visible to the Supabase connector yet (only GobbleGo). Once it
  is (or the project exists), apply the SQL and add the URL + publishable key to the
  git-crypt'd `dart_define.json`.

### Landing tiles missing poster art · `p2`

- [ ] Many landing-page tiles render without a poster even when another tile of the same show has
  one.
- **Causes found:** (1) rows that arrive already carrying a TMDB id — acquired episodes and
  everything the downloaded-episode registrar writes — never get art from the startup matcher
  (it only takes rows with *no* id); the only fill was a one-shot `matchItem` at acquire time,
  lost on any TMDB hiccup and never called by the registrar. (2) `upsert`'s conflict update wrote
  the incoming file's null poster/name over an existing match whenever an acquire re-registered a
  known file (e.g. playing it again) — actively wiping art.
- **Implemented (awaiting check):** `upsert` only ever adds name/poster. New
  `LibraryMatchService.backfillPosters` (repo: `titlesMissingPosters` / `posterFor` /
  `fillPoster`): per title, copy a sibling row's poster (no network), else fetch by id once. Runs
  after the startup match and whenever the registrar adds rows. Tested.

### Player "Next Episode" button stopped updating mid-playback · `p2`

- [ ] While watching, the halfway prefetch downloads the next episode but the button doesn't flip
  to "Play Next Episode".
- **Causes found:** the player checked the library for the next episode **once, at open**;
  afterwards the button only knew about it through the torrent, and the completed-torrent
  cleanup removes finished torrents — so it fell back to "Download Next Episode" for a file on
  disk. And the episode registrar skipped a finished single-episode file whose name has no
  `SxxExx`, so such an episode never reached the library at all.
- **Implemented (awaiting check):** the player watches `watchLocalEpisodes` live for the next
  episode; the registrar registers the lone video of an episode-tagged torrent under the tagged
  S/E. (Pack episodes are still read per file and need a parseable name.)

### Seek-bar frame previews (hover / drag thumbnails) · `p3`

- [ ] Hovering or dragging the player's seek bar shows a small frame from that point, like
  YouTube / Netflix.
- **Implemented (awaiting real-machine check):** "trickplay" sheets, built once per file.
  - `trickplay.dart` (pure): bundled ffmpeg decodes **keyframes only** (`-skip_frame nokey`),
    one 192×108 letterboxed tile per 10s, packed 10×10 into JPEG sheets (`sheet_000.jpg`…);
    manifest written last = done. Cache key = FNV of path + size + mtime, so a downscale or a
    still-downloading file never serves stale/partial thumbnails.
  - `TrickplayService`: `<app-support>/trickplay/<key>/`; sweeps newest library files first
    (2 min after launch, then every 10 min), skips files our torrents haven't finished and
    files modified in the last 5 min, writes into `<key>.partial` and renames on success;
    **never runs while a video plays** and kills its ffmpeg the moment one starts. Prunes
    cache dirs no library file maps to after a full pass. Failures aren't retried until the
    file changes or the app restarts.
  - Player: an observe-only Listener maps the pointer onto media_kit's seek bar (geometry in
    pure `seek_preview_layout.dart`, mirroring media_kit's default theme metrics) and floats
    `SeekPreview` (crop of the cached sheet + timestamp) above it; a press that starts on the
    bar keeps scrubbing the preview while dragged. Hovering repaints only the overlay
    (ValueNotifier).
  - Tests: trickplay pure logic, seek-bar geometry, service cache lookup, SeekPreview widget.
- **Trade-offs:** first run works through the whole existing library (one file at a time, two
  ffmpeg threads, only while idle) — add a Settings toggle if that proves too busy. Files with
  no previews yet (just downloaded, still downloading) simply show none. If media_kit's seek-bar
  metrics are ever overridden in `_controlsTheme`, update `seek_preview_layout.dart` with them.

### Episode downloads: season packs, stuck progress, retry reusing a bad pack · `p2`

- [ ] (1) Downloading one episode sometimes pulls the whole season, and the other episodes then sit
  at "Downloading 0%" forever. (2) After rejecting a pack for one episode, the next episode
  picks the same pack again. (3) An episode reads "<100% / downloading" in Couch Roach while
  qBittorrent says the torrent is 100% (sometimes even after cleanup).
- **Root causes found by reading the code:**
  - `QbittorrentTask` kept the "wanted files" set **in memory on the task object**, and a new
    object is made on every reattach (another episode of the pack, a prefetch, a restart). So
    focusing E2 set E1 to *skip* mid-download → E1 frozen below 100% while the torrent (which
    only counts wanted files) hit 100% and was cleared by the completed-torrent reaper. → (3)
  - `prefetchEpisode` / background retry added a pack and **never focused it** (only the
    foreground `prepareFile` did) → whole season downloaded. A pack whose `prepareFile` failed
    (episode not in it) also kept downloading everything. → (1)
  - `prefetchEpisode` and bulk `_tryPack` treated "a pack for this season exists" as "covered",
    though a pack fetched for one episode has every other episode skipped → nothing downloaded.
  - `episodeFileProgress` listed skipped (priority 0) files → every other row "Downloading 0%". → (1)
  - Rejected sources were only excluded **per episode**; the remembered pack was forgotten but
    the resolver found the same pack again for the next episode. → (2)
  - "Try another source" / "Cancel" on a pack-served episode removed the **whole pack with
    `deleteFiles: true`** — deleting every other episode's file already in the library.
  - `AcquisitionController` runs weren't ordered: a superseded run (start → "Choose source…")
    could rebind progress to the removed torrent (read as a frozen %) or overwrite the new
    state. The task's `progress` stream also yielded 0% forever once the torrent was gone, and
    showed the whole pack's % for one episode.
- **Implemented (awaiting real-machine check):**
  - Wanted files are read back from the daemon's file priorities (pure `focusPlan` /
    `wantedFileIndices`); only a *fresh* add starts from "nothing wanted". New task ops
    `selectEpisode` (want one episode without buffering; waits for metadata, `timeout` vs
    `noVideo` distinguished), `dropEpisode`, `wantAll`. `progress` follows the focused file and
    ends when the torrent disappears.
  - acquire_play.dart consolidated: one `acquireKeysFor`, one `_addSource` (tried/disk/key/pack
    memory), one `releaseCurrentSource` behind retry, choose-source and cancel. Background pack
    adds select their episode; a freshly-added torrent that lacks the episode is removed (keeping
    files); prefetch / Download All select the episode in an existing pack (or fetch the single
    episode if the pack lacks it); bulk "Download season" un-skips an existing pack.
  - Releasing a pack episode drops only its file (deleted from disk, row flagged missing); the pack
    goes (files kept) only when nothing else in it is wanted. Retry rejects the pack
    **season-wide** for the session (`AcquisitionSession.rejectedPacksFor`); the source picker
    hides rejected packs.
  - `episodeFileProgress` skips priority-0 files unless complete; the player's Next Episode
    button reads the episode's file progress inside a pack.
  - `AcquisitionController`'s three run methods collapsed into one generation-guarded `_run`.
  - Tests: `acquire_play_test.dart` (release paths, prefetch into a pack), daemon selection /
    progress tests, `episodeFileProgress` skip test, Next Episode pack tests.
- **Still open / needs data:** pack rejection is session-only (a restart forgets it — persist on
  `SeasonPackSources` if it bites); a library row is still written when the file is merely
  *streamable*, not complete (by design for streaming, but worth confirming it isn't what
  reads as "done" elsewhere). If (3) recurs, grab the verbose log around `AcquirePack` /
  `QbittorrentTask.resolveFile` lines for that episode.

### Landing page: library rows above the recommendation lanes · `p2`

- [x] **Implemented.** "My TV Shows" / "My Movies" (what's on the machine) sat *below* every recommendation lane.
  Move them up: Continue Watching → Recent → My TV Shows → My Movies → Favorites / Want to Watch
  → recommendation lanes. Continue Watching stays first (STYLE invariant).

### Remove a title from a landing lane (New Episodes, Recent, …) · `p2`

- [x] **Implemented** on New Episodes and the Recent lane, via the poster's long-press/right-click
  menu (with an Undo snackbar). `_DiscoverRail` takes a `dismissLane`; New Episodes stamps each
  tile with its newest *aired* episode date, Recent with the latest download/watch. Recommendation
  lanes keep "Not interested" only — add `dismissLane` to any of them to opt in. Pure
  `isDismissed` + repo tests.
- Need a per-lane "Remove from this row" — distinct from "Not interested", which hides a title
  from *every* rail (wrong for a show you're actively watching).
- **New table `RailDismissals`** `{rail, tmdbId, mediaType, dismissedAt}`, PK on all three keys.
  Deviates from "prefer a column": one title can be dismissed from several lanes independently,
  so a column-per-lane on `SavedTitles` doesn't scale to "possibly these others". schemaVersion
  11 → 12.
- **Dismissal expires on new activity.** Each lane can stamp a tile with an `activityAt`; a
  dismissal only hides it while `activityAt <= dismissedAt`. So a show removed from New Episodes
  comes back when its *next* episode airs, and a title removed from Recent returns when you
  download or watch it again. Tiles without an activity time stay hidden.

### "Recently Downloaded" → also include recently watched · `p2`

- [x] **Implemented** as "Recently Downloaded & Watched". New `watchRecentlyWatched` query
  (finished *and* unfinished, file present *or* reaped, matched titles, one per title) merged with
  recent downloads by pure `mergeRecentActivity` in `recentLaneProvider`, excluding anything in
  Continue Watching. Tests for the merge and the query.
- A watched show drops out of Continue Watching once an episode is *finished* (CW is
  in-progress only), its file is reaped, or it's dismissed — and then it's nowhere. Merge recently
  watched titles into the recent lane: newest activity (download or watch) first, one tile per
  title, excluding anything currently in Continue Watching.

### Recover playback after display sleep / HDMI loss · `p2`

- [ ] Paused video + monitor sleep / HDMI unplug → "this video can't be played" with "Try a
  different source"; going back and replaying works. Distinguish a **transient pipeline loss**
  (recoverable by reopening at the saved position) from a **genuinely unplayable file**.
- **Implemented (awaiting real-hardware check):** classify by *outcome*, not mpv's error text —
  pure `PlaybackRecovery` (`player_recovery.dart`): an error before the file ever played (or on a
  network stream) → error screen as before; an error after playback was running → reopen the same
  file at the last position tick, **keeping its paused/playing state**, after 1s/3s/6s, at most 3
  reopens per 2 minutes, then the error screen. Errors while a reopen is pending are ignored; a
  missing file abandons recovery. Audio + subtitle selection (incl. a sidecar `.en.srt`, re-added
  by path) is restored on the reopened file. Logged as a `warn` under `PlayerScreen.recover`.
- **Still failed on hardware** with "couldn't play episode — could not open/initialize audio
  device -> no sound". That mpv error is *non-fatal* (the file stays open, video plays silently),
  but it went through the reopen path; with the HDMI audio device still gone every reopen failed
  the same way, and after 3 tries the error screen showed. **Fix:** `isAudioOutputError` routes
  audio-device errors around recovery entirely — no error screen, no reopen; the player keeps the
  file and retries the audio output (`ao-reload`, checking `current-ao`) every 5s and immediately
  on Play until the device returns. Logged under `PlayerScreen.audio`.
- **Next report:** video now resumes, but **no sound until leaving the player and resuming**.
  The retry stopped as soon as `current-ao` was non-empty — after a sleep it can still name the
  old, dead output. **Fix:** `ao-reload` every 5s for up to 10 min without trusting that check;
  and reopen the file in place (keeping position + tracks) — what leaving/resuming does — on the
  next Play after a loss, or at once if the loss is reported while already playing (once per
  loss, re-armed on pause, so a still-missing device can't loop).

### Media Play/Pause still intermittent, worse in fullscreen · `p2`

- [ ] Sometimes no effect, sometimes reaches Couch Roach *and* a background app
  (YouTube/Spotify). More likely in fullscreen.
- **Cause:** a press reaches us by up to three routes — the raw key (Flutter view focused), SMTC
  `ButtonPressed` (only when Windows picks us as current session), and `WM_APPCOMMAND` (the key lands
  on the top-level window — common after a fullscreen restyle). We swallowed the raw key and relied
  on SMTC alone, so a press was lost whenever SMTC routed elsewhere, and in the focus-on-window case
  the shell forwarded the command to the background app.
- **Implemented (awaiting real-hardware check):** the player acts on *every* route through one
  `MediaKeyDebouncer` (first arrival wins, echoes within 400ms dropped; explicit play/pause vs
  toggle via `playingAfter`), on all platforms. Runner claims `WM_APPCOMMAND` media commands while
  the session is enabled (returns TRUE → shell never forwards them) and sends them as `'toggle'`.
  `Win32Window` hands focus back to the Flutter view on `WM_SIZE` when the window is in front, so
  fullscreen no longer strands keyboard focus. Each press logs its route under
  `PlayerScreen.mediaKey` (verbose) for diagnosis.
- **Reported worse after that change.** Likely cause: the raw key toggles and updates the SMTC
  status, then SMTC delivers its (slower) echo of the *same* press — computed from the new
  status, so as the opposite command — after the 400ms window, undoing it. **Fix:** after a
  raw-key action OS-route buttons are treated as echoes for 1.5s (`MediaKeyDebouncer.accept
  (fromKey:)`); OS-only presses keep the short window. If it still misbehaves, the verbose
  `PlayerScreen.mediaKey` lines show each route + whether it acted or was dropped.
- **Then "only works on a double press".** The logs showed every single press acting once
  (`os:toggle → pause`) yet the next press still saying "→ pause": media_kit's own default
  shortcut (`mediaPlayPause → playOrPause`) was toggling it straight back. A `HardwareKeyboard`
  handler returning true does **not** stop the focus system delivering the key to
  `CallbackShortcuts` (the earlier assumption was wrong) — which also explains the original
  intermittency. **Fix:** the controls theme gets our own `playerKeyboardShortcuts` (media_kit's
  set minus the media keys; F/Esc on our window_manager fullscreen via new `leaveFullscreen`).

### Search by person: an actor's or director's name lists their films · `p2`

- [ ] Typing a person's name into search should surface everything they acted in or directed,
  not just titles whose *name* matches the query.

**Audit — already there:** `personCredits(id)` (`/person/{id}/combined_credits`), the
`PersonCredit` model, `DiscoverTile` + `openDiscoverTile`, and the search screen's TMDB section.

**Gap 1 (the important one):** `personCredits` reads only the **`cast`** array, so a
**director returns nothing** — directing credits live in `crew` with `job: "Director"`. No model
change needed: filter the raw `crew` maps by job *before* `PersonCredit.fromJson`, which ignores
unknown keys.

**Gap 2:** there is no `/search/person` call at all.

**Gap 3:** the `PersonCredit → DiscoverTile` mapping is inline in `favoriteActorProvider`;
extract it to a shared pure helper so search and the rail can't drift.

**No schema change** — all live TMDB, no drift table/column, no migration.

**Implemented:**
- `PersonSummary` (`@JsonSerializable`) for `/search/person`; `DiscoveryClient.searchPeople`.
- `personFilmography(id)` returns `({acted, directed})` from **one** `/combined_credits` call.
  `directed` filters the raw `crew` maps on `job == "Director"` **before** `PersonCredit.fromJson`
  — the model has no `job` field and drops unknown keys, so filtering afterwards is impossible.
  `personCredits` now delegates to it (`.acted`), so the two can't diverge.
- Pure `bestPersonMatch` — a result only counts when the query matches the person's **name**
  (whole name or one part), because TMDB's person search is fuzzy and returns something for
  "batman". Among qualifying matches the most popular wins, which is what makes a bare surname
  ("Anderson") resolve to who you meant.
- Pure `tilesFromCredits` — popularity order, one tile per title, skips unplayable media types
  and untitled credits, honours an exclude set. Extracted from `favoriteActorProvider`, which
  now calls it (Gap 3 closed).
- `personSearchProvider` excludes titles the name search already matched, so nothing is listed
  twice, and **fails soft**: any error is logged and the section is dropped rather than taking
  the title results down with it.
- Search screen gains two labelled sections after the title grid — "Movies & shows with X" and
  "Directed by X" — so an actor-director reads correctly in both roles.

Tests: 13 covering both pure helpers (full/partial name, popularity tie-break, title-query
rejection, empty/nameless input; ordering, dedupe, exclusion, media-type and title filtering,
year passthrough, limits).

**Codegen now runs in CI.** Both `test.yml` and `windows-build.yml` gained a `build_runner build
--delete-conflicting-outputs` step after `flutter pub get`, so a commit that adds a model or an
annotated service compiles even when its `*.g.dart` hasn't been generated yet — which is the
normal case for work done in a container with no Flutter SDK. Generated files stay committed
(the invariant is unchanged); a non-fatal "in sync" check warns when the committed output drifts
from what codegen produces, rather than failing and blocking the very commit that introduced the
model. Still run `dart run build_runner build` locally before `flutter run` — CI's copy isn't
committed back.


### Disable "Download next" when the next episode hasn't aired · `p4`

- [x] The player's Next Episode button now reports when an unaired episode is due instead of
  offering a Download that can only fail — and the automatic prefetch stops trying too.

**The task's half.** `NextEpisodeButton` takes an `airDate`; in its not-yet-fetched state an
unaired episode renders a disabled pill reading "Airs Mar 4, 2026" (or "Not yet released"
when TMDB has no date). Only the *download* action is replaced — an episode already on disk
or mid-download still plays, whatever TMDB claims about its date. `player_screen` resolves
the date in `_resolveNextEpisode`, and skips the lookup when the episode is already local.

**The half that wasn't in the task.** `prefetchEpisode` had no aired guard either, so the
halfway-mark auto-prefetch would try to fetch an unaired episode — a wasted resolver
round-trip at best, latching onto a mislabelled fake at worst. Both the button and the
prefetch funnel through that one function, so the guard went there: one place, impossible to
bypass.

**Fails open, deliberately.** `episodeHasAired` treats an episode TMDB doesn't list, a season
it has no details for, a throwing lookup, and an unparseable date as *aired*. The guard exists
to avoid pointless fetches, not to become a new way for downloads to fail on a poorly-dated
show or an offline TMDB. Only a date TMDB actually gives us, in the future, blocks anything.
Same reasoning in the button: a null `airDate` leaves Download enabled and lets
`prefetchEpisode` make the authoritative call.

Also extracted `airDateLabel` into `new_episodes.dart` next to `isAired` and pointed the show
detail page's `_UnreleasedBadge` at it, so an unreleased episode reads identically in both
places instead of via a second copy of the month table.

**No schema change.** Tests: 5 button states (unaired disabled, aired enabled, unknown-date
enabled, and downloaded / downloading both beating a future date), 7 on `episodeHasAired`
covering every fail-open route, `episodeAirDate`, and `airDateLabel`. 743 green.

### `_splitYear` in LibraryMatchService is dead for the common path · `p4`

- [x] Took the "better" option: candidates now carry the year, so it actually sharpens the
  search instead of being silently dropped.

`_splitYear` tried to pull a trailing year off a candidate to send TMDB a `year=` filter,
but `tmdbSearchCandidates` ran `cleanShowName` first, which had already stripped it — so
`"Dune 2021"` arrived as `"Dune"` and the filter was never sent. Dead code with a real cost:
a bare "Dune" is ambiguous across three films, and remakes couldn't be told from originals.

- `tmdbSearchCandidates` now returns `List<SearchCandidate>` — a
  `({String query, int? year})` record — instead of `List<String>`.
- New `splitShowNameYear(raw)` returns `cleanShowName`'s output **unchanged** plus the year
  it removed, recovered from the trimmed tail rather than re-parsed. That's deliberate: the
  search text is byte-for-byte what it was, so this change can only *add* a filter, never
  alter a query. Keeps the two permanently in step.
- The folder candidate reads its year off the raw basename, since `showFolderName` had
  already stripped it.
- `_splitYear` deleted.
- Dedupe is on the query alone (the same title from filename and folder is one search,
  keeping the first year seen).

Only one lib caller, so the blast radius was the tests. **No schema change.**

Tests: the year-carrying cases (bare and parenthesised, folder-sourced, none-named) plus
guards that a title merely *ending* in digits keeps them — `Apollo 13`, `Se7en`, and `2012`
(a year-shaped title is the title, not a suffix). The old match-service test that pinned the
broken behaviour now asserts `year=2021` **is** sent. 728 green.

### Title matching: a very short query false-matches anything · `p3`

- [x] Fixed in two places — the length floor the task described, plus the root-name
  candidate that turned out to be the more common trigger.

**1. Containment floor.** `pickBestMatchIndex` fell back to substring containment with no
length rule, so a stray short query swept up whatever TMDB returned (`'m'` matched
`'Something Entirely Different'`; `'It'` matched `'Titanic'`, which really does contain
"it"). Containment now requires the **contained** side to be ≥ `kMinContainmentChars` (4) —
guarded on whichever string is the contained one, since a short *result* inside a long query
is exactly as weak. Genuinely short films (*M*, *Up*, *It*) are unaffected: they're caught by
the exact-match pass, which has no length rule.

**2. The bigger one the task understated.** The floor fixes `/m/…` and `/tv/…`, but the
canonical layout is `/movies/Inception.mkv` — `movies` normalizes to 6 chars, sails past any
floor, and contain-matches a result named "Movie". Root cause: `tmdbSearchCandidates` added
the containing folder unconditionally, so a file sitting **loose in a library root** got
searched for by the root's own name. It now takes `rootPaths` and skips the folder candidate
via the existing `isLooseInRoot` — the same structural helper `library_grouping` already
uses, so no denylist of folder names. `LibraryMatchService` takes `StorageManager` to supply
them; `main()` awaits `StorageManager.load()` before `matchUnmatched()`, so the roots are
populated when it runs. Omitting `rootPaths` keeps the old behaviour for callers that know
the file is foldered.

Note this is a **different path** from the earlier "Stop matching a longer title that merely
contains the target" task — that one hardened *torrent release* matching
(`titleMatches`/`titleMatchesStrict` in `filename_media_info.dart`). This is the TMDB
search-result validation in `library_path_parse.dart`; the two don't share code.

**No schema change.** Tests: 11 on `pickBestMatchIndex`/`tmdbSearchCandidates` (both floor
directions, the boundary at 3 vs 4, short-titles-still-match, loose-in-root vs foldered,
season folders, dedupe) + 3 end-to-end through the match service, including the `/movies`
case the floor alone wouldn't catch. 721 green; `library_path_parse.dart` 95.7%.

Not verified on-device: whether the real library has titles that *depended* on the loose
containment. The exact-match pass covers short titles, and nothing in the suite regressed,
but a title that only ever matched by a ≤3-char containment would now stay unmatched (and
retry on the next pass, so it fails soft).

### Show detail: reflect a just-ready episode's Play button live (season download) · `p3`

**Device test FAILED — reopened.** Episodes still don't flip to Play during a season
download, even after navigating away and back. The provider fix below was correct but
insufficient: it made the *query* live, while nothing ever **creates the rows**.

**Actual root cause (two, both from a season pack being invisible to per-episode UI):**
1. `_tryPack` queues the pack fire-and-forget, and the acquire flow only writes a library
   row for the **one** episode it was asked to prepare (`_finishPrepared`). Every other
   episode in the pack stays unknown to the library — and so to the live query — until
   someone plays it or the next launch's disk scan picks it up.
2. Each episode's `AcquireButton` adopts a running download via `downloadForTagProvider(tag)`
   keyed on the **episode** dedupe key, but a pack is tagged with the **season** key. So the
   button can't see the pack either — which is why there's no progress meter.

**Fix for (1) — shipped:** new `DownloadedEpisodeRegistrar` reads finished files straight off
the daemon and registers a library row for each. Sweeps every 10s from `main()`. Only our
tagged torrents, only numeric-tmdb-id keys, only fully-downloaded playable video whose name
parses to a season+episode (the filename is authoritative — a pack's key names one season but
its files are what actually landed). A path already in the library is skipped entirely, so
sweeps are idempotent and can never clobber an existing row. Supporting changes:
`TorrentStatus.savePath` (parsed from `/torrents/info`, needed to build absolute paths),
`torrentFiles` promoted onto the `TorrentDaemon` interface, and a pure `parseAcquisitionKey`
that recovers tmdbId/season/episode from a tag — refusing to guess on title-keyed fallbacks,
since a title can contain the key's own separators. 11 registrar tests + 5 parser tests.

Not an `@LazySingleton`: constructed in `main()` instead, because this container has no
Flutter SDK to re-run `build_runner` with and `injection.config.dart` must never be
hand-edited. **Follow-up:** convert it to an annotated service next time codegen runs.

**Fix for (2) — shipped:** each episode covered by an in-flight pack now shows its own
progress meter instead of a Download button. New pure `episodeFileProgress(files)` maps a
torrent's file list to `(season, episode) → progress` (filename authoritative, non-video and
marker-less files ignored, furthest-along file wins so a sample can't drag progress
backwards), and `packEpisodeProgressProvider` polls it on the existing 1.5s cadence,
autoDispose so the extra per-file polling stops with the page. It considers **pack torrents
only** (key with `episode == null`): episode-tagged downloads stay with `AcquireButton`, which
already drives them with retry/cancel — so the two can never double-render the same download.
`_EpisodeDownloading` mirrors the acquire button's own progress styling. 6 helper tests.

- [x] (superseded detail) While a season downloads, an episode that finishes now flips its row to Play with no
  manual refresh.

Root cause was one word: `localEpisodesProvider` was a `FutureProvider`, so "what's on disk"
was read **once** when the page opened and never again. The drift query behind it was already
the right shape — it just called `.get()` instead of `.watch()`.

- `LibraryRepository.watchLocalEpisodes(tmdbId)` added alongside the existing one-shot
  `localEpisodes`. Both go through one private `_localEpisodesQuery`, so the live and
  one-shot views can't drift apart on what counts as "on disk". The one-shot stays for the
  imperative callers (the player's next-episode lookup, prefetch) — those aren't UI state.
- `localEpisodesProvider`, `localShowItemsProvider` and `localTitleProvider` are now
  `StreamProvider`s over it. **Scope note:** `localTitleProvider` wasn't in the task but had
  the identical bug — acquire a movie with its detail page open and Play never appeared —
  and was the same one-line change.
- Deleted the two hand-rolled `ref.invalidate(localEpisodesProvider(tmdbId))` calls in
  show_detail_screen; they only existed because the provider wasn't live, and the liveness
  now covers deletes in both directions.

**No schema change** — pure read-side, no `schemaVersion` bump.

Tests: 6 repository tests against real drift (emits on arrival, on delete, on a file going
missing, scoped per show, empty-not-silent, and agreement with the one-shot) + 3 widget tests
driving a controllable fake stream to prove a row flips Download → Play mid-download, that
episodes flip independently, and that a delete flips it back. 703 green;
`library_repository.dart` 94.5%.

Two testing gotchas worth remembering, both now handled in
`test/widget/show_detail_screen_test.dart`: a fake stream repo must **replay its current
value to each new listener** (as drift's `.watch()` does) or late-subscribing providers sit
in `loading` forever; and `DetailScaffold` lays out in a lazy `ListView`, so on the default
800x600 test surface the episode rows never build — the test sets a taller viewport.

Not verified on-device: the end-to-end season download. The liveness is proven at the
repository and widget layers, but the real path also depends on the scanner registering the
finished file promptly.

### Alexa inbox consumer (poll-and-drain voice-added titles) · `p2`

- [ ] App-side consumer for the Alexa voice inbox (Cloudflare Worker + KV queue; upstream already built/deployed). Poll-and-drain on demand: startup + landing-page re-entry, throttled 30s.

Implemented:
- SavedTitles gets nullable `source` column (schemaVersion 6→7 + migration). Voice titles land on the Want-to-watch list tagged `source='alexa'` (decision: fileless watchlist, not the file-backed LibraryItems).
- `AppConfig.alexaInboxBaseUrl` (defaulted to public Worker URL) + `alexaInboxToken` (secret via `--dart-define`; `hasAlexaInbox` guard).
- `AlexaInboxService` (`@LazySingleton`): `drain()` (GET /pending → resolve each → POST /ack successes; `_busy` + 30s throttle; silent on network blips) and `addFromAlexa()` (top TMDB hit, movies-first then TV fallback; no-match logged+swallowed+acked; dedupe inherent via `{tmdbId,mediaType}` PK upsert).
- `setWantToWatch` gains optional source; origin is first-write-wins (never relabels an already-saved title).
- Startup drain in `main()`; landing-page re-entry via RouteObserver + RouteAware on LibraryScreen.

Tests: `alexa_inbox_service_test.dart` (resolve/fallback/no-match/dedupe/source-preservation/guard) + extended saved_titles. Full suite 468 green, analyze clean.

Caveat: TmdbClient swallows network errors → a TMDB outage reads as no-match (acked/dropped); drain gates on `hasTmdbKey` to reduce that window. End-to-end drain vs live Worker is the handoff's manual curl plan.

Follow-up (not done): requires `ALEXA_INBOX_TOKEN` in `dart_define.json` before the feature activates.

---

## To Do

_Queued and ready to pick up._

### Player overlay still strands sometimes after a while · `p2`

- [ ] The title / back / Next Episode overlay still **sometimes** fails to come up after long playback — a recurrence of the bug the paused-persistence + global-key reveal fix (commit 32ef09d) was meant to close.
- **Stab taken** (unverified — device-only, intermittent): broadened the reveal to a canonical `MouseRegion` (`onEnter`/`onHover`, fires even when the raw Listener's hover is shadowed by media_kit's own regions) layered over the existing `Listener` (hover/move + now pointer-signal/scroll), plus the existing `HardwareKeyboard` key reveal and play-state persistence. **Needs on-device confirmation it actually fixes it.**
- If it recurs, go deeper: (1) does `_controlsVisible` get stuck `false` while `_isPlaying` stays true (neither idle-reveal nor paused-persistence kicks in)? (2) does media_kit's own controls visibility diverge from ours (theirs shows, ours doesn't)? Consider driving our overlay off media_kit's own controls-visible signal instead of a parallel timer, or a periodic re-assert. Repro on both mouse and remote.

- [ ] Add the app icon to the Windows launcher.

### Large videos (7–8 GB) play at a poor frame rate · `p2`

- [ ] Big files stutter / drop frames in Couch Roach, but the *same file* plays smoothly in PotPlayer on the same machine — so it's not raw hardware capacity. NOT transcoding — PotPlayer isn't transcoding either; it's hardware decode.

**Correction on what the existing setting does** (read the media_kit 1.2.6 / media_kit_video 1.3.1 source to confirm): the "Hardware video acceleration" toggle is **not** hwdec. It's media_kit's `enableHardwareAcceleration`, which is passed to the native `VideoOutputManager.Create` and selects the hardware vs software **rendering / video-output texture** path. Hardware **decoding** is a separate knob: `NativeVideoController.create` sets `hwdec: configuration.hwdec ?? 'auto'` **unconditionally on desktop**, regardless of that toggle. So hwdec has been `auto` all along, and the toggle the user flipped only ever changed rendering.

**First cut shipped (diagnostic, not yet a fix):**
- New `SettingsService.hwdecMode` (default `'auto'` — exactly what media_kit already applied, so no behaviour change) passed through as `VideoControllerConfiguration.hwdec`. Settings → Video performance gets a "Hardware decoder" dropdown (`auto`, `auto-copy`, `auto-safe`, `d3d11va`, `d3d11va-copy`, `vaapi`, `nvdec`, `no`). The old toggle is relabelled "Hardware video **rendering**" so the two stop being confused.
- The player now logs what libmpv *actually* chose: `_logDecodeDiagnostics` samples mpv properties 3s in (`hwdec`, `hwdec-current`, `hwdec-interop`, `video-codec`, `video-params/pixelformat`, `width`/`height`, `container-fps`) and again at 63s (`frame-drop-count`, `decoder-frame-drop-count`, `estimated-vf-fps`). Logged at info level under `PlayerScreen.decode`.

**DIAGNOSED (2026-09-01) — it's the render path, not decode.** Decode log from a stuttering
4K file:

```
selected  hwdec=auto hwdec-current=d3d11va-copy hwdec-interop=- video-codec=hevc
          video-params/pixelformat=p010 width=3840 height=1920 container-fps=23.976
after 60s hwdec-current=d3d11va-copy frame-drop-count=791 decoder-frame-drop-count=0
```

`decoder-frame-drop-count=0` with `frame-drop-count=791` (≈55% of ~1440 frames in 60s) means
the **decoder keeps up and the video output drops the frames**. `hwdec-interop` is empty, so
libmpv can't hand GPU surfaces to media_kit's renderer and falls back to `d3d11va-**copy**`:
every frame is read back to system memory and re-uploaded. At 4K 10-bit (p010) that's ~12 MB
per frame, ~290 MB/s each way — the wall. Explains why swapping decoders barely moved it:
decode was never the problem.

Ruled out on-device: "Hardware video rendering" was already ON (turning it OFF was somewhat
smoother but introduced artifacts), so zero-copy isn't reachable through that toggle on this
GPU. Nothing else was running/downloading, so contention is out too.

**Mitigation shipped: output-size cap.** New `maxVideoHeight` setting (0 = uncapped default;
1080p / 720p) → pure `videoOutputCap()` → `VideoControllerConfiguration.width/height`. mpv
letterboxes into the box preserving aspect, so a 16:9 box bounds any ratio: the 2:1 4K film
renders 1920x960 instead of 3840x1920 — a quarter of the pixels for the output stage. Opt-in
because it also upscales a source *smaller* than the cap.

**Output cap tested — barely helped.** With `maxVideoHeight=1080`: drops went 791 → **695**
(~12% better, still ~48% of frames). As predicted, it only cuts the upload-and-draw half; the
GPU→CPU readback still happens at the full decoded 4K resolution and that's the dominant cost.
Setting kept — it's a real if small win, and free — but it isn't the fix.

**The actual fix, shipped: don't fetch 4K for this box.** New `maxDownloadHeight` setting
(0 = any, 2160/1080/720) with a "Maximum download quality" dropdown. Feeds
`rankedTorznabResults(maxHeight:)`, which now ranks within-cap releases **above** over-cap ones
— ahead of seed health, deliberately: a beautifully-seeded 4K file this box can't play is worse
than a 1080p one it can. New pure `FilenameMediaInfo.releaseHeight(title)` parses
`2160p`/`1080p`/`720p`/`480p`/`1080i` plus `4K`/`UHD`, word-bounded so `Apollo 13` and
`Blade Runner 2049` aren't misread.

Two deliberate choices: it's a **preference, not a filter** (if only 4K exists you still get it,
rather than the download failing), and a release naming **no** resolution is **never demoted**
(plenty of good releases don't say, and guessing them to be 4K would push them below genuinely
worse ones). Threaded through all six resolver call sites. Tests: 4 on `releaseHeight` incl.
the bare-number guards, 5 on the ranking (cap beats seeders, no-cap keeps old order, unknown
not demoted, preference-not-filter, within-cap still ranks by seed health).

**Note this only affects new downloads.** The existing 4K file on disk still stutters —
re-download it at 1080p to benefit.

**Earlier device test (superseded):** User tried several Hardware decoder values;
Direct3D 11 seemed *slightly* better but nowhere near watchable, the rest made no difference.
Confirmed nothing else was running or downloading, so daemon/CPU contention is ruled out —
which also rules out the "pause torrents while watching" lever for this. **Still need the
`PlayerScreen.decode` log lines** (verbose logging is now on) — without `hwdec-current` and the
drop counters this is guesswork. If `hwdec-current` is a real decoder and drops are still
climbing, decode isn't the bottleneck and the next suspect is the **render path**: media_kit's
`vo=libmpv` texture hand-off, and the "Hardware video rendering" toggle in both positions.

**VERDICT (2026-09-01): this box cannot play 4K through the Flutter texture pipeline.**
Evidence from mpv's own render log, both decode modes:

- **The zero-copy interop exists but will not load.** mpv tries `d3d11-egl`, `dxva2-egl`
  (→ "Failed to create EGL surface"), `d3d11va`, `dxva2-dxgi`, `dxva2-dxinterop`, `cuda` —
  **all fail**, then falls back to `d3d11va-copy`. So it isn't a missing feature in the bundled
  libmpv; it fails to initialize. media_kit creates its ANGLE display with `EGL_DEFAULT_DISPLAY`
  (ANGLE makes its own D3D11 device), and mpv's `d3d11-egl` needs EGL extensions
  (`EGL_ANGLE_device_d3d`, the `EGL_KHR_stream` family) to reach it. Blocker is ANGLE's
  capabilities, **not** media_kit's wiring — so patching media_kit may not even be sufficient.
- **ANGLE is on real D3D11 hardware** (`ANGLE (Intel, Intel(R) UHD Graphics Direct3D11…)`), not
  WARP or D3D9. That earlier theory is dead. The GPU is an **Intel UHD iGPU**.
- **The upload is sized by the source, not the output.** Even with the output at 1920x1080, the
  log shows `Texture for plane 0: 3840x1920` — mpv uploads full 4K planes and scales when
  drawing. That is why the output cap could never fix this, only shave the draw. (The log also
  shows the output reverting to 3840x1920 ~200ms in, so the cap may not even stick — moot,
  given the above.)
- **Software decode (`hwdec=no`) removes the readback and is measurably smoother, still choppy.**
  ~22 MB/frame of `yuv420p10` planes still has to be uploaded every frame (~530 MB/s at 24fps)
  on top of CPU-decoding 4K HEVC 10-bit.

Remaining options are only: **(C)** play in a native window with direct D3D11 presentation
(PotPlayer's architecture — bypasses the texture upload entirely; 1–3 days, and the player
overlay can no longer be Flutter widgets over the video), or **(D)** don't play 4K — the
download cap now avoids it, and a one-time ffmpeg downscale would handle the 4K-only case.
**Recommended: D.** Not worth C's cost for a rare case.

Two unrelated errors this surfaced, both worth their own look:
- `mkv: Failed to create file cache.` — a real error on every open; possible I/O stalls.
- The test file is **Dolby Vision with a malformed RPU**: `RPU validation failed:
  0 <= el_bit_depth_minus8 = 32 <= 8` / `Error parsing DOVI NAL unit`, **every frame**. Not the
  cause of the drops (the decoder keeps up), but it exposed a real bug — mpv error lines route
  through `logError`, which always writes, so one DV file would bury the errors-only log. Fixed
  by de-duplicating mpv log lines (commit 21cf709).

**Fix (D) shipped: downscale a too-large file after download.**
- **ffmpeg was already being downloaded and discarded.** `fetch_ffprobe_*` pulls BtbN's full
  static archive and extracted only ffprobe; it now vendors ffmpeg too — same download, same
  pin, same SHA, same LGPL posture and `LICENSE-ffmpeg.txt` already shipped. The launcher stages
  `ffmpeg.exe` and folds it into the sidecar content hash so existing bundles re-download.
  `ffmpegCommand()`/`ffmpegAvailable()` resolve it exactly like ffprobe.
- **`DownscaleService`** sweeps every 5 min, one file per sweep. Keyed off `maxDownloadHeight`
  (off when the cap is off), skipped entirely while `playbackActive` — it encodes on the same
  GPU that's drawing video. Encodes to a temp file beside the original and only swaps on a
  plausible non-empty result, so a crash leaves the watchable file intact. The path is unchanged
  by the swap, so watch history, subtitles and the cleanup lifecycle all still line up.
- **No schema change, deliberately.** State *is* the file: a downscaled file measures at the cap,
  so the next sweep sees nothing to do — idempotent and self-terminating. Failures are remembered
  in memory only, so a transient failure gets one retry next launch instead of looping. (This
  also sidesteps needing `build_runner`, which the authoring container has no SDK for.)
- **Hardware encoder only.** The LGPL build ships no x264/x265, and software-encoding 4K on this
  box would take hours — so `pickHardwareEncoder` picks `hevc_qsv`/`nvenc`/`amf`/`vaapi` and the
  feature stays **off** if none exist, rather than falling back to something that never finishes.
- **HDR is preserved, not tone-mapped.** Output stays HEVC 10-bit (`p010le`); only the video is
  re-encoded (`-map 0 -c copy -c:v <enc>`), so the Atmos track and subtitles are copied
  bit-for-bit. Tone-mapping to SDR needs filters the LGPL build may lack, is slow, and looks
  washed-out when wrong — and the entire win is the 4× pixel drop, which survives keeping HDR.
- Tests: encoder pick (preference order, substring guard, none-available), arg construction
  (stream mapping, even-width scale, 10-bit, no stdin), ffprobe height parsing, and the
  needs-downscale margin (never re-encode to shave 8 pixels; unknown height means leave alone).

**Visible progress.** The encode reports live on the **Downloads screen** — a glass banner
reading "Making \"<title>\" play smoothly" with a percentage and bar, hidden entirely when idle.
ffmpeg runs under `-progress pipe:1 -nostats` and the service streams stdout, so progress is the
real elapsed output time over the probed container duration rather than a guess; an unknown
duration renders an indeterminate bar instead of a wrong number. stderr is drained so a chatty
encode can't fill the pipe buffer and wedge. `DownscaleService` exposes a
`ValueListenable<DownscaleJob?>` and is registered in `getIt` by hand (no codegen needed).

**On-device to verify:** `ffmpeg -encoders | findstr qsv` actually lists `hevc_qsv`; that a
downscaled file still looks HDR-correct (colour metadata should carry, but that's the part most
worth eyeballing); and how long an episode takes.

**Superseded investigation notes below.**

**Next step — read the log while a big file stutters.** `hwdec-current` is the tell:
- `hwdec-current=no` → silent software fallback; force `d3d11va` (or `d3d11va-copy`) from the new dropdown and re-check.
- `hwdec-current` set but drop counts climbing → decode is fine, so the bottleneck is elsewhere: the **copy-back vs zero-copy** render path (media_kit hands frames through its own texture; `-copy` variants add a GPU→CPU readback that's expensive at 4K), demuxer/cache sizing for large files, or disk/CPU contention from the torrent daemon seeding while playing (see the "pause torrents while watching" backlog item). Also worth trying the "Hardware video rendering" toggle in both positions now that it's understood to be the *rendering* path. [windows]

### Trailer / YouTube playback stopped working (regression) · `p2` — RESOLVED by opening the browser

**Root cause, finally.** With yt-dlp's stderr surfaced, the real error appeared:
`ERROR: [youtube] …: Requested format is not available.` That's `-f best` matching nothing —
YouTube has largely stopped serving the pre-muxed progressive formats a single-file fetch needs.
Every earlier symptom (the 403s, the "failed to open") was downstream of trying to play a
YouTube URL in libmpv at all.

**Decision: trailers open in the default browser.** `showTrailerPicker` now calls `openUrl` with
the YouTube watch URL instead of pushing the player; its `title` parameter went away with the
player args. The picker itself is unchanged, so multiple previews still list and are chosen the
same way.

Rationale: resolving a YouTube URL for libmpv is a permanently moving target — YouTube binds each
playback URL to the extracting client, the source IP and an expiry, rotates which client yt-dlp
may use, and changes which formats exist. Three separate fixes (per-format headers, download-then-
play, newer yt-dlp) each held briefly and broke again on YouTube's schedule. A browser is the one
client YouTube always intends to serve. **Local playback is untouched** — this only moves where
*previews* play.

Kept from the chase (all worth having independently): yt-dlp and ffmpeg now track their latest
releases instead of stale pins, and `downloadNetworkVideo` reports yt-dlp's exit code and stderr
instead of failing silently.

### Remove the now-dead network-playback path from the player · `p3`

- [ ] With trailers opening in the browser, **nothing** launches the player with an `http(s)`
  URL any more — archive playback hands it a local file from the torrent daemon, and every other
  call site is a library file. So the whole `_isNetworkSource` branch is dead: the yt-dlp
  resolve/download, `_applyStreamHeaders`, `_configureYtdlp`/`ytdl_hook` wiring, the trailer
  caption fetch and temp dir, and the network-only verbose mpv logging.
- Left in place for now rather than deleted blind — it's ~200 lines across `player_screen.dart`
  and `ytdlp_resolver.dart`, and this container has no analyzer to confirm nothing else reaches
  it. Delete it in a session with a working SDK, in its own commit.
- Keep `downloadNetworkVideo`/`pickDownloadedVideo` only if something else wants them; otherwise
  they go too. yt-dlp itself stays bundled — the caption fetch may still be wanted if trailers
  ever come back in-app.


**DIAGNOSED + FIXED (2026-09-01).** yt-dlp resolves the stream fine, then mpv's fetch of the
googlevideo URL returns **HTTP 403 Forbidden**. Root cause visible in the log: the resolved URL
carries `c=ANDROID_VR` (yt-dlp extracted with the Android VR client — YouTube has been forcing
clients around, which is why this broke with no change on our side), while we set a
**desktop-Chrome User-Agent**. YouTube ties a playback URL to the extracting client and rejects
a mismatched UA with 403.

Two fixes:
1. `parseYtDlpJson` now prefers the **selected format's own** `http_headers` over the top-level
   set, falling back when the format carries none. The top-level set is generic and can name a
   different client than the format actually chosen — exactly the mismatch here.
2. `_applyStreamHeaders` sends **all** the headers, not just the UA. They used to be dropped
   because `http-header-fields` is comma-separated and values like `Accept` contain commas;
   `NativePlayer.command(['change-list', 'http-header-fields', 'append', …])` appends them one
   at a time, which sidesteps that entirely. The list is cleared first so a re-open can't
   accumulate stale headers. `mpvHeaderFields` excludes User-Agent (set via its own property)
   and the per-connection headers mpv must own (Accept-Encoding, Host, Connection,
   Content-Length, Range).

Tests: per-format header preference (matching format wins, falls back when absent/headerless/no
formats array) and `mpvHeaderFields` (formatting, the exclusion list, case-insensitivity, empties).

**STILL FAILING after the header fix (2026-09-07) — different approach taken.** A later log
(build containing the header fix) shows the same `stream: Failed to open` on a `c=ANDROID_VR`
URL, this time IPv4-bound (`ip=65.130.49.37`), so matching yt-dlp's headers was **not**
sufficient. Root problem is structural: the signed googlevideo URL is bound to the extracting
client, the source IP *and* an expiry, and YouTube 403s a fetch that mismatches on any axis —
while YouTube keeps rotating which client yt-dlp must use.

**Fix: download the trailer, then play it from disk.** New `downloadNetworkVideo` runs yt-dlp
with `-f best --no-part -o <temp>/trailer.%(ext)s`; the player opens the resulting file. yt-dlp
already holds whatever headers that format needs, so the entire class of failure goes away.
Trailers are small (a couple of minutes of muxed ≤720p — the failing one was 8.6 MB), so the wait
is short. The download and the caption sidecar now share **one** temp dir (`_trailerDir`, was
`_trailerSubDir`), removed on dispose. Falls back to the direct stream URL, then the raw page URL,
so nothing regresses where streaming still works. Pure `pickDownloadedVideo` picks the largest
playable file, so the `.vtt` sidecar and any fragment can't be chosen (5 tests).

**Download also failed (2026-09-07, second attempt).** The new path ran and yt-dlp's own
download failed too, falling back to the stream, which failed as before. Two things came out of
that:

1. **The bundled yt-dlp was stale.** Pinned at `2026.07.04`; newest is `2026.08.19`. yt-dlp's
   entire value is tracking YouTube's constant extractor breakage, so a pin *guarantees* the
   Trailer feature dies every few weeks — the script's own comment said as much. Both yt-dlp
   fetch scripts now track the **latest** release (`releases/latest/download/…`, verified
   reachable) with the same optional-SHA pattern used for ffmpeg. The LICENSE fetch moved to
   `master`, since "latest" is a release alias and not a git ref.
2. **The failure was invisible.** `downloadNetworkVideo` discarded yt-dlp's stderr, so "download
   failed" carried no reason. It now takes an `onFailure` callback and reports the exit code plus
   the tail of stderr — a broken extractor, a 403, a geo block all read differently — and
   distinguishes "exited non-zero", "wrote no directory" and "wrote no playable file".

If a refreshed yt-dlp still fails, the stderr line will now say why.

Note the other errors in that log are unrelated: `property not found _setProperty(osc, 1)` is
media_kit noise, `dxva2-egl: Failed to create EGL surface` is the known interop failure, and the
`sub-add` failure is downstream of the stream never opening.

**Caveat — a second candidate cause is not ruled out.** The failing URL was bound to an **IPv6**
address (`ip=2a0e:d785:…`) despite `--force-ipv4` being passed to yt-dlp. If mpv then fetches
from a different address — plausible on a dual-stack box, or if the VPN reconnects between
extraction and playback — YouTube also answers 403. If trailers still fail after this, that's
the next thread to pull: log the `ip=` param and compare it against the egress address at fetch
time.

### Sidecars bundle must be republished before ffmpeg exists on the box · `p1`

**The first attempt failed: the pinned FFmpeg build had been pruned.** `fetch_ffprobe_*` pinned
`autobuild-2026-07-08-13-30`, and BtbN deletes those tags after a few weeks — the exact failure
the script's own comment predicted. Both scripts now use the **`latest`** rolling release, whose
asset names (`ffmpeg-master-latest-win64-lgpl.zip`, `…linux64-lgpl.tar.xz`) are stable and never
404. Verified both reachable.

**Trade-off, deliberately taken and reversible:** `latest` moves (BtbN rebuilds daily), so a
fixed checksum can't be kept in step. `ExpectedSha256`/`EXPECTED_SHA256` are now **optional** —
empty means the script reports the hash it downloaded without enforcing it, and setting one
restores hard verification. The download is still HTTPS from the known publisher and the archive
is still checked for the binaries we want. **If you'd rather keep a hard pin**, take the SHA the
next run prints and paste it in; it'll need refreshing whenever you take a newer build. That
choice is yours — the previous author pinned on purpose, and this weakens it to keep CI from
breaking every few weeks.

- [ ] **Action required (user):** run the **launcher-build** workflow manually. It's
  `workflow_dispatch:` only — it never fires on push — so vendoring ffmpeg into the fetch
  scripts did **not** publish a new sidecars zip. Until it's rerun, `ffmpeg.exe` isn't on the
  machine and the downscale feature reports itself unavailable. Adding ffmpeg to the bundle's
  content hash means the launcher will re-download once a new zip exists.
- Note the workflow clears the previous `sidecars` release before publishing, so a failed run
  leaves no sidecars asset — worth watching it through.

### Manual downscale trigger (episode menu) · `p3`

- [x] The Play button's overflow menu on the show detail page gained **"Make it play smoothly"**,
  shown only when a download-quality cap is set. `DownscaleService.requestDownscale(path)` runs
  it ahead of the periodic sweep and returns a short reason when it declines (no cap, busy,
  playing, missing file, no encoder, already small enough) — surfaced as a snackbar, because
  someone who asked explicitly deserves to be told why nothing happened rather than getting the
  silent no-op `sweep()` does. It re-probes rather than trusting the height cache and clears any
  earlier failure for that path, since an explicit ask should override both.


- [ ] Playing trailers / YouTube videos fails now — was working before, unclear when it broke; no error captured yet, but nearly everything tried recently fails.
- First step: reproduce and **capture the actual error** (ErrorLogService log + the player/network error). Likely causes to check: the YouTube extraction path (an `explode`/yt-dlp-style resolver whose API/endpoints drifted — YouTube changes break these often), a changed trailer URL/key from TMDB (`videos` endpoint → YouTube key), or the embed/stream handoff to mpv. Confirm where in the chain it dies (no trailer key? extraction fails? mpv can't open the resolved URL?) before fixing. [windows]

---

## Backlog

_Captured but not yet queued for current work._

### PC as host: local HTTP API + file streaming · `p3`

- [ ] Foundation for any second device. A `dart:io` HttpServer inside Couch Roach: JSON API over
  library / watch history / saved titles (+ write-back of progress), and video files with HTTP
  range requests (libmpv streams + seeks over HTTP). Bind to LAN/Tailscale only, shared-token
  auth. Testable from a browser before any client exists. Makes a synced cloud DB unnecessary:
  other devices read/write through the PC.

### Android client (talks to the PC host) · `p4`

- [ ] Same Flutter codebase; `flutter create --platforms=android .`. media_kit already supports
  Android (`media_kit_libs_android_video`), so the player isn't a blocker. Add HTTP-backed
  implementations of the repository interfaces (`LibraryRepository`, `WatchHistoryRepository`,
  …) next to the drift ones; phone/touch layout (screens are 10-foot today); guard the
  Windows-only pieces (SMTC, window_manager, WM_APPCOMMAND, qBittorrent/Jackett/VPN sidecars).
  Away from home via Tailscale (free personal plan) — a private tunnel, not a torrent VPN; the
  phone never torrents. Caveat: home upload speed caps remote streaming; big 4K files over
  mobile data won't be smooth (no realistic live transcode on this GPU). Depends on the PC host.

### Download-to-phone for offline viewing · `p4`

- [ ] On the Android client: copy an episode/movie from the PC host to phone storage while at
  home; play locally; sync watch progress back when reconnected. Depends on the Android client.

### Linux packaging · `p4`

- [ ] Mostly works already (dev/testing ran on Linux; Windows-only code is behind
  `Platform.isWindows`; qBittorrent-nox exists natively). Remaining: sidecar provisioning for
  Linux (qBittorrent-nox, Jackett, ffmpeg/ffprobe/yt-dlp), packaging (AppImage/.deb), a CI
  build job.

### Standalone Android (torrenting on the phone) — not planned · `p4`

- [ ] Recorded for completeness: possible (`libtorrent_flutter`, FFI, GPL-3, built-in HTTP
  streaming), but Jackett can't run on Android, it needs a phone VPN, foreground service and
  phone storage management. Low value next to the client model above.

### Synced app database across machines (Turso etc.) — not planned · `p4`

- [ ] Turso embedded replicas / Turso Sync are the slimmest SQLite-in-the-cloud fit for drift,
  but `drift_libsql` is a 0.1.0 community package, Turso Sync's conflict resolution was
  immature, and most rows (file paths, storage roots) are machine-specific anyway. The PC-host
  model covers the "same records on another device" need without sync.

### perf: pause torrent activity during playback (weak box) · `p3`

- [ ] Biggest remaining perf lever for the low-end TV box (follow-up to commit 9919819). While a video plays, the qBittorrent daemon seeding/downloading in the background contends for CPU + disk + network and causes stutter. Pause non-essential torrents during playback, resume on exit.

Design (the tricky part is not pausing the torrent that feeds a LIVE stream):
- On player open: snapshot active torrents, pause all EXCEPT the one downloading the currently-playing file; on player dispose: resume exactly those.
- Mapping the current file → its torrent needs the torrent save path. `TorrentStatus` doesn't carry `save_path` today; either add it (from `/torrents/info`) and match by prefix, OR thread an explicit `isLiveStream` flag through `PlayerArgs` (archive_play sets it true; local library playback false → safe to pause everything). The PlayerArgs flag is simpler + reliable.
- Gate behind a setting "Pause downloads while watching" (default ON is reasonable for this box). SettingsService pattern already established.
- Daemon already has `setPaused({hash, paused})` + `listTorrents()`; may want a `pauseAll`/`resumeAll` convenience.

Secondary perf ideas (lower impact, note only): stagger the landing page's concurrent TMDB provider loads + poster decodes on startup; reduce/throttle background polling (VPN 5s, downloads ~1.5s) while a video plays; consider capping qBittorrent global connection/rate limits on a weak box.

### Discovery: learn which TMDB categories to show · `p4`

- [ ] Follow-up to the category-rows feature (commit 2e62a08). Landing rows are a FIXED starter set today: TV Shows (trending), Movies (trending), Documentaries (genre 99). Make categories smarter / personalized:
- Derive from watch history (favor genres the user watches; TMDB `genre_ids` are on each result).
- Or let the user pick which rows to show (ties into the Settings screen).
- Possibly rotate/seasonal ("Top rated", "New this month" via discover date filters).

Wiring extends easily: add a provider (`discoverMovies(genreId:)` / trending / popular) → map to `DiscoverTile` → add a `_DiscoverRail` on the landing. The hard part is the selection logic. Overlaps the deferred personalization fork (HANDOFF §9) and the "For You" rail.

### Windows: first-run "unknown developer" SmartScreen alert · `p4` · due 2026-08-01

- [ ] Running the exe for the first time comes up with a red Windows alert saying "unknown developer" and I have to hit "Run anyways". [windows]

### Jackett opens a command prompt on top of the window (Windows) · `p4`

- [ ] Jackett on Windows opens a command prompt on top of my window when I open it. Should run hidden (the qBittorrent-nox pattern).

### qBittorrent still prompts for its update (Windows) · `p4`

- [ ] qBittorrent on Windows still asks if I want to download the update. Should be suppressed for the invisible daemon.

---

## Done

_Finished work worth a short record; prune freely — git history is the archive._

### Structure + coverage pass · `p2`

- [x] Fresh audit of file/code structure and test coverage; fix what it turned up.

569 → 690 tests, 47.1% → 50.2% line coverage (excl. generated). Analyze clean throughout.
Layering already held and there were no route-string leaks, so the findings were narrower
than the file sizes suggested — the real gap was **testability**, not structure.

- **player_screen** 1,978 → 1,954 lines, decisions extracted into four pure siblings, all
  100%: `player_controls_visibility` (overlay auto-hide), `player_progress` (resume, the 5s
  save throttle, the 95% watched / 50% prefetch thresholds), `player_sources`,
  `player_input`. `audio_selection` absorbed the label/channel helpers → 100%. The widget
  stays at 0% — libmpv can't be driven in a test; that's now the documented pattern.
- ⚠️ **One deliberate behaviour change**, not a pure extraction:
  `ControlsVisibility.onIdleElapsed` re-checks `playing` before hiding, so a timer armed
  just before a pause can no longer fire after it and hide the overlay on a paused video.
  Narrow race, but it's the stranding mode — **still wants on-device confirmation** before
  the overlay task counts as closed.
- **PosterScrim** — `AppColors.posterScrim{Clear,,Strong}` + a widget in `poster_art.dart`,
  replacing 4 raw-hex copies whose stops had drifted (0.5/0.5/0.45). In the style showcase.
- **resume_button** → `features/discover/`, fixing the one shared-layer-imports-features
  inversion.
- **test/ layout** — `test/unit/` vs `test/widget/` split on widget mounting, plus
  `test/support/` for shared fakes; nothing loose in `test/`. Convention in CLAUDE.md.
- **The root cause worth remembering:** `AppConfig` was constructed inline in services, and
  its `--dart-define` values are compile-time constants that are *always empty* under
  `flutter test` — so every key-gated path was unreachable and the old tests said so in
  their comments. Injecting it (+ `test/support/FakeAppConfig`) took `AlexaInboxService`
  45.9% → 96.9% and `LibraryMatchService` 8.1% → 79.0%. New key-gated services must follow
  this pattern. Also `library_detail_screen` 0% → 83.2%.
- Two bugs the new tests surfaced are queued separately (short-query false match;
  `_splitYear` dead for the common path) — both change matching behaviour.

### Hydrate Alexa-queued titles with their TMDB id for the details page · `p3`

- [x] Titles from the Alexa voice queue carry their TMDB id + media type, and the details
  page fills in the full TMDB profile from it.

**(1) The id already persisted** — `addFromAlexa()` writes `tmdbId`/`mediaType` onto the
SavedTitles row; now asserted end to end by the drain tests (movie path, TV fallback,
re-delivery). No change needed.

**(2) The details page did not hydrate — the real bug, and wider than Alexa.** `_savedTile`
builds a `DiscoverTile` from a saved row with only `{tmdbId, title, mediaType, posterPath}`,
and `MovieDetailScreen` rendered `overview`/`year`/`voteAverage` straight off that tile
without ever fetching by id. So **every** movie opened from Want-to-watch, Favorites or
Recently Downloaded showed a bare page — Alexa titles were just the most visible case. TV
was already fine (`ShowDetailScreen` takes only `(tmdbId, name)` and fetches details itself).

Fix: pure `hydrateTile(base, fetched)` in `discover_tile.dart` — base wins on identity
(`tmdbId`/`mediaType`), fetched wins field-by-field on everything it has.
`MovieDetailScreen` watches `movieTileProvider(tmdbId)` and renders the merged tile, so the
page paints instantly off what it was pushed with and a miss or partial response degrades
rather than blanking. The hydrated title/poster also feed `SaveTitleButtons`,
`AcquireButton` and the trailer picker, so re-saving stores canonical name/art and
acquisition searches the canonical title.

Tests: `hydrate_tile_test.dart` (9 pure) + `movie_detail_screen_test.dart` (5 widget,
including the sparse-Alexa-tile regression).

TV path closed too: `show_detail_screen_test.dart` (4 widget) pins that the screen hydrates
its whole profile from just `(tmdbId, name)` — there's no sparse tile to merge on this side,
it's hydration by construction — plus the header staying usable during the fetch and both
degraded states (TMDB error → local-only fallback, TMDB miss → "Not found"). Guards against a
refactor quietly starting to render off the sparse route args.

Coverage landed: `discover_tile` 100%, `movie_detail_screen` 0% → 84.4%,
`show_detail_screen` 67.4% → 69.6%. Suite 694 green, 51.2% overall.

### Logging overhaul: verbose gate, split error log, per-launch rotation · `p3`

- [x] Two tasks done together, since they touch the same file.
- **Verbose gate.** `ErrorLogService` gained a `verbose` flag; `info` entries are now dropped unless it's on, while `warn`/`logError` always write. New `SettingsService.verboseLogging` (default off) with a "Verbose logging" toggle in Settings; `main()` syncs `log.verbose` from it and re-syncs on every settings change (`SettingsService` is a `ChangeNotifier`), so flipping the toggle takes effect immediately.
- **Deliberately did NOT mass-delete the ~106 `info`/`warn` call sites.** Each is a `source`-tagged debug trace; with the gate they cost nothing by default, and deleting them would gut diagnostics for the bugs still on the board (trailers, downloads, sleep/resume). The poll-loop ones are already throttled to one line / 4s. Gating was the actual fix; revisit deletion only if verbose output proves unreadable.
- **Split + rotation.** Each launch now writes a **pair** under `<app-support>/logs/`: `couch_roach-<stamp>.log` (everything) and `couch_roach-<stamp>.errors.log` (warnings/errors only — same entries, filtered copy, so the combined stream stays complete). Replaces the single ever-growing file and its 5 MB rename-to-`.1` rotation. Stamp is `YYYY-MM-DD_HH-mm-ss` so lexicographic order is chronological; startup prunes all files of the oldest sessions beyond the newest 10, matched by filename prefix (unrelated files in the dir are untouched). Pruning runs before the new pair is opened and is fully best-effort — it can never break a launch.
- **Bonus signal.** mpv's own `error`/`fatal` log lines (mirrored for network/trailer playback) now go through `logError` instead of `info`, so real libmpv failures always land in the log and the errors file even with verbose off — directly useful for the trailer regression.
- Settings screen shows both paths and notes the retention. Docs updated (CLAUDE.md, DECISIONS.md).
- Tests: verbose gating (info dropped/kept, warn+error always), errors-only file contents, pre-init buffering routed to both files, pruning (deletes oldest beyond 10, both files per session, leaves foreign files and under-limit dirs alone), plus settings persistence. (Validated via CI — no Flutter SDK in this container.)
- Caveat: `init()` runs before settings load, so the few `info` entries emitted during early startup are dropped even with verbose on. Documented on the field.

### Input-mode based focus: mouse drift no longer hijacks arrow-key selection · `p2`

- [x] While arrow-navigating, any mouse movement (the remote is an air-mouse, so a resting hand jitters the cursor) would hover-hijack the selection. Now selection is **mode-based**. New `lib/src/core/input/input_mode.dart`: an app-wide `InputModeController extends ValueNotifier<InputMode>` (`keyboard`|`pointer`, defaults pointer) + a global `inputMode` instance. A global `HardwareKeyboard` handler (`inputModeKeyHandler`, registered in `main()`, never consumes) flips to **keyboard** mode on a nav key (arrows/Tab); an app-level `Listener` in `app.dart` (`MaterialApp.router` `builder`) flips to **pointer** mode on a deliberate `onPointerDown`/scroll (`PointerScrollEvent`) — never on movement. `FocusableCard._onHoverHighlight` now requests focus only when `inputMode.isPointer`, so cursor drift in keyboard mode is inert; a click (`_onTap`) requests focus + activates (pointer mode already set by the ancestor Listener). `_onFocusHighlight` skips the scroll-into-view only for pointer-mode hover, so keyboard nav always centers. `FocusableCard` is the single shared seam (the only hand-rolled hover-focus; `ContinueWatchingCard`'s MouseRegion only reveals overlay buttons, doesn't move selection). Tests: `input_mode_test.dart` (controller transitions + notify-on-change; handler switches on nav-key-down only, never consumes) and `focusable_card_input_mode_test.dart` (hover selects in pointer mode, not in keyboard mode). (Validated via CI — no Flutter SDK in this container.) On-device: confirm arrow nav ignores cursor jitter and a click still selects.

### Fix episode/pack search mixing up numbered-sequel series (Planet Earth I/II/III) · `p2`

- [x] Searching "Planet Earth" pulled down "Planet Earth II"/"III" releases (and vice-versa). Root cause: TV episode + season/show-pack verification in `jackett_resolver.dart` used `FilenameMediaInfo.titleMatches`, loose containment on the fully-stripped normalized title — `normalizeTitle("Planet Earth II")` = `"planetearthii"`, which *contains* `"planetearth"`, so the base-series query matched the sequels; `SxxExx` can't disambiguate since all three are S01 on TMDB. New `FilenameMediaInfo.titleMatchesSeriesAware` — the TV counterpart of `titleMatchesStrict`: the query's parsed title tokens must be a **prefix** of the release's (so region/edition qualifiers like "The Office US" still match), but a **bare number immediately after** the matched tokens is treated as a sequel marker the query lacks and rejected, so "Planet Earth" ≠ "Planet Earth II"/"III" (and a sequel query needs the matching number). Roman-numeral sequels fold to digits ("Planet Earth II" ↔ "Planet Earth 2"). Swapped into all three TV filters (verified episodes, season packs, show packs); the movie path keeps `titleMatchesStrict`. Tests: new `titleMatchesSeriesAware` group (base-vs-sequel both directions, roman/digit folding, region qualifier still allowed, shorter/unrelated rejected, empty-query fallback). (Validated via CI — no Flutter SDK in this container.)

### Auto-play next when the next episode downloaded mid-playback · `p2`

- [x] Auto-play-next didn't fire if the next episode finished downloading *during* the current one: `_maybeAutoAdvance` read `_nextLocalItem`, resolved once at open by `_resolveNextEpisode` — null if the next episode wasn't on disk then, and never refreshed. Now `_maybeAutoAdvance` is async and, when the cached item is null, re-queries the library (`_resolveNextLocalNow` → `localEpisodes(tmdbId)` for the already-resolved next `(season, ep)`) so a just-arrived episode still auto-plays. Guarded on `_autoAdvanced` after the await. (Verified via CI — no Flutter SDK in this container instance.)

### Show detail opens on the season you were last watching · `p3`

- [x] The show detail always opened on season 1 (`_season` defaulted to `seasons.first`). New `WatchHistoryRepository.lastWatchedSeason(tmdbId)` (newest watch-history row for the show — in-progress or finished — its season) + `lastWatchedSeasonProvider`; `_contentChildren` defaults the selected season to it when it's a real season of the show, else the first. A chip tap still sets `_season`, which wins. Repo tests: newest-wins, null-when-none, show-scoped. (Verified via CI.)

### Four new recommendation rails on the landing page · `p2`

- [x] Added four single-signal (no-ensemble) discovery rails, each reusing `_DiscoverRail` (so they honor the owned filter + "Not interested"):
  - **More like \<favorite\>** (`moreLikeFavoriteProvider`) — TMDB recommendations seeded from your newest favorite alone, as a named/legible rail (vs. the blended "Recommended For You").
  - **Because you watch \<Actor\>** (`favoriteActorProvider`) — the actor recurring across the most of your watched+favorited titles (pure `topRecurringPerson` over `tvCast`/`movieCast`), then their `personCredits` ranked by popularity.
  - **Acclaimed in \<genre\>** (`acclaimedInGenreProvider`) — top-rated in your #1 inferred genre via `discover` (`sort_by=vote_average.desc`, `vote_count.gte=300`), a quality axis next to the popularity genre rows. `discoverMovies/discoverTv` gained `sortBy`/`minVotes`.
  - **Finish the Franchise** (`finishFranchiseProvider`) — for owned/favorited movies in a TMDB collection, the other released films of that collection you don't own. New client calls `movieCollectionId` + `movieCollection`.
- All filter out owned titles (`ownedTmdbIdsProvider`) and the seeds themselves; each returns null/empty until there's enough signal, so no empty rows. Tests: `topRecurringPerson` (recurrence/cutoff/ties), the acclaimed discover params, and collection parsing. 544 green, analyze clean. Device-verify the rails populate as expected.

### Rework "New Episodes" — only truly-new episodes for caught-up shows · `p2`

- [x] The rail used to surface any show with a later aired episode than the one you watched — so a half-watched season showed your *backlog* as "new." Now a show qualifies only when **(1)** your furthest *finished* episode was the latest aired when you finished it (you were caught up) **and (2)** a new episode has aired since. **No new persisted metadata** — computed from data we already had: `LibraryItems.season/episode` + `WatchHistory.lastWatchedAt`/`completed` + TMDB air dates (live). `latestWatchedEpisodePerShow` now filters to `completed = true` (so in-progress and `advanceToNextEpisode`-seeded rows don't inflate "furthest") and carries `lastWatchedAt` on `WatchedShow`. New pure helper `hasNewEpisodeSinceCaughtUp({higherRankedAirDates, lastWatchedAt, now})` replaces `hasNewerAiredSeason`/`hasLaterAiredEpisode`: caught-up = nothing ranked above aired by `lastWatchedAt`; new-since = something ranked above aired after. `newEpisodesProvider` feeds it the air dates of later episodes of the watched season (season details) + later seasons (season-level dates). Caveat: judged from *current* TMDB air dates (assumes they're historically stable — bulletproofing would need a `wasCaughtUp` snapshot on completion; deemed not worth it). Tests: helper (caught-up/backlog/new-since/undated/empty/equal-instant), completed-filter + lastWatchedAt on the query. 536 green, analyze clean.

### Watched indicator on episodes (show detail) · `p3`

- [x] Each episode row on the show detail page now shows a green `check_circle` (and dims the title) when the episode has been watched. New `WatchHistoryRepository.watchCompletedEpisodes(tmdbId)` — a live left/inner join returning the show's `completed` `(season, episode)` pairs, **including episodes whose file was since reaped** (the row is flagged missing but history is kept), so the mark survives auto-cleanup. `completedEpisodesProvider` (family, live) feeds `_EpisodeList`, which passes `watched` to each `_EpisodeRow`. Watched = watch history `completed` (an in-progress episode isn't marked — it's on Continue Watching). Repo tests: completed-only, show-scoping, reaped-survival. Widget test omitted (drift stream doesn't emit reliably under the widget tester's fake clock; logic is unit-tested). 535 green, analyze clean.

### "Recently Downloaded" rail: newest N, drop only when watched · `p3`

- [x] The rail shows the **newest N (20) app-acquired titles and keeps them until watched** — no time window (an earlier `maxAge`/60-day cutoff was removed per feedback: things should stay for a while). Left join on `watchHistory` so it's reactive to both new downloads and titles getting watched; a title drops when watched **since it was downloaded** (`lastWatchedAt >= its addedAt`) — "since *this* download" (not "ever watched") so a since-reaped, freshly re-downloaded title reappears. Collapsed one entry per show; a watched episode drops the whole show (Continue Watching covers it). Tests: no-window/old-download-stays, watched-since exclusion, old-history re-download reappears, whole-show exclusion, limit. (Validated via CI — no Flutter SDK in this container.)

### Media Play/Pause key leaks to background apps (Spotify/YouTube) · `p2`

- [x] The hardware media Play/Pause key paused Couch Roach *and* propagated to background media apps (Spotify/YouTube would start). Root cause: Couch Roach never owned the OS media session, so Windows delivered the key both to the focused window (media_kit) and, via the System Media Transport Controls (SMTC), to whatever app owns the current session (Spotify). Fix: own the SMTC session while a video plays, so the key routes to Couch Roach only.
- **Native (windows/runner):** new `MediaSession` (C++/WinRT) gets `SystemMediaTransportControls` for the window (interop `GetForWindow`), enables Play/Pause, marshals `ButtonPressed` to the UI thread via `PostMessage` → a `couch_roach/media_session` method channel (`onButton`). Methods: `enable`(title)/`setPlaybackStatus`(playing)/`disable`. Wired in `flutter_window`; CMake adds the source, links `windowsapp.lib`, and disables `/WX` (+ explicit `/EHsc`) for that TU since the WinRT headers aren't warning-clean.
- **Dart:** `MediaSessionController` (Windows-only; no-op elsewhere) — the player `enable`s on open, `setPlaying` on every play-state change, `disable` on dispose, and routes `onButton` → play/pause. `_onHardwareKey` now swallows the raw media Play/Pause key **on Windows** so media_kit doesn't *also* toggle (double-toggle) — SMTC's `onButton` is the single driver (verified media_kit uses `CallbackShortcuts`, which a `HardwareKeyboard` handler returning true preempts).
- **Windows CI build: green** (after a follow-up fix — the C++/WinRT headers pull in `<experimental/coroutine>` under C++17, so the runner needed `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`). Compiles clean; release published. Dart analyze + 528 tests green.
- ✅ **Device-verified (mostly):** the remote's Play/Pause now drives Couch Roach and Spotify/YouTube no longer react. **Residual:** occasionally the button does nothing, or still reaches a background app. User is gathering instances to characterise when/why — likely a window-focus or SMTC-session-ownership gap (we claim the session on play and release it on dispose, so a paused/backgrounded player may be handing it back). Revisit with concrete repro steps.

### "Cancel download" in the inline acquire menu · `p3`

- [x] The inline acquire control's ⋮ menu (next to "Try a different source" / "Choose source…") now has a red **"Cancel download"** while a title is still downloading (`preparing` phase only — not `ready`, where cancelling would delete an already-registered, playable library file). New `cancelDownload(...)` removes the episode's own torrent (deleting partial files) or, if it's streaming from a season pack, the pack; `AcquisitionController.cancel` calls it and drops the control back to idle (a Download button). The remembered season pack is left intact (cancel ≠ "bad source"). Auto-adopt is race-safe: it only re-starts on `phase == idle` with a *live* torrent, and cancel removes it. Snackbar "Download cancelled." Test: `cancelDownload` key handling (single episode / pack-served / movie). 528 green, analyze clean.

### Season chips: download-coverage indicator · `p3`

- [x] Each season chip on the show detail page now carries a small leading icon showing how much of the season is on disk: nothing when none is downloaded, a muted download arrow (`Icons.download_rounded`) when *some* episodes are, and a green `download_done` when *all* are. A tooltip reads "N of M downloaded" / "All episodes downloaded". Pure classifier `seasonDownloadState({downloaded, total})` (total from `SeasonSummary.episodeCount`; unknown total never reads as "all"); `_SeasonChips` takes the live `localEpisodes` map so it updates as episodes land, counts per season, and drops the default selected-checkmark so the indicator is the only leading icon. Tests: classifier (none/some/all/extras/unknown-total) + a widget test asserting the chip indicator. 525 green, analyze clean.

### Prefer season packs for single episodes, and remember the pack per season · `p2`

- [x] Two changes so single-episode acquisition rides a whole-season pack (better-seeded, one consistent A/V source) and other episodes reuse it.
- **(1) Pack-first for episodes.** Flipped `JackettResolver.resolve`'s episode tiers: Tier 1 now prefers a verified **season pack** (the daemon extracts just the requested episode's file from it), Tier 2 falls back to a single-episode release, Tier 3 null. Bulk downloads already went pack-first; the source picker still lists everything.
- **(2) Remember the pack per season (persistent).** New `SeasonPackSources` table keyed `{tmdbId, season}` (schemaVersion 10→11 + migration) + `SeasonPackSourceRepository` (find/remember/forget). `acquire_play._resolveEpisodeSource` is now cache- and pack-first: a remembered pack for the show+season is reused directly — skipping the re-search and surviving a restart / the pack leaving the client — else it resolves (pack-first) and **remembers** a freshly-found pack. Also remembered when a season pack is queued by the bulk "Download" (`_tryPack`) or picked from the source list (`prepareChosenSource`); **forgotten** when the user "tries another source" off a pack-served episode (so the whole season moves off a bad pack; session-exclude also blocks re-picking it). Daemon-level Tier-0 reattach still handles the case where the pack is still live.
- **(3) Skip the pack path for a still-airing season.** A complete season pack can't exist while episodes are still to air, so `_resolveEpisodeSource` now fetches the season's TMDB episodes and, if any hasn't aired (`seasonPackWorthTrying` — false when any episode is unaired/date-less, true for an unknown/empty list so behavior is unchanged), skips the pack search and grabs the single episode (`AcquisitionResolver.resolve` gained `allowSeasonPack`, threaded through composite/IA/Jackett). Ordered cache-first so later episodes of a *complete* season reuse the remembered pack without the air-date fetch (only cache-miss pays it). Bulk season download self-corrects (a fruitless pack query falls back to per-episode), left as-is.
- Tests: resolver tier reorder + `allowSeasonPack:false`, `seasonPackWorthTrying` (complete / airing / date-less / empty), `SeasonPackSourceRepository` (remember/replace/independent keys/forget). 519 green, analyze clean. Device-verify: an episode of a *finished* season grabs the pack and a second episode reuses it; an episode of a *currently-airing* season skips the pack and grabs the single episode.

### Show detail: play local files when TMDB details won't load · `p2`

- [x] A matched show tile (correct name + poster on the landing page, from the cached row) opened a detail page that fetches `tvDetails` live; when that returned null (offline, rate-limited, no key, or a stale/wrong match) the page showed a dead-end "Not found on TMDB" and dropped the playable local files entirely. Now the null- and error-branches render `_LocalOnlyFallback`: a minimal poster/name header (from the library rows' cached `tmdbName`/`tmdbPosterPath`) plus a playable list of every local file for that tmdbId (new `localShowItemsProvider` → `LibraryRepository.localEpisodes`, season/episode-sorted, keeps loose matched files), each with a Play button. Falls back to the bare notice only when there's genuinely nothing local, so an unmatched show still reads as such. Widget test: a 404 tvDetails + a matched episode on disk renders the note + `S01E03` + Play (not the dead notice). 510 green, analyze clean.

### Remember manual audio / subtitle track per video · `p2`

- [x] Only the subtitle *offset* persisted per file; a manual audio-track or subtitle-track choice was runtime-only and reverted to the auto-pick every re-watch. Now both persist per library file and, once set, win over the auto-pick (auto still governs untouched videos). Two nullable columns on `LibraryItems` (`preferredAudioTrackId`, `preferredSubtitleTrackId`; schemaVersion 9→10 + migration); `LibraryRepository.setPreferredAudioTrack/setPreferredSubtitleTrack`. The player persists on manual `_selectAudio`/`_selectSubtitle` (skipping the synthetic "auto") and restores in `_onTracks` via `_restorePreferredTracks`: audio + embedded-subtitle tracks match by libmpv id; **"off"** (`'no'`) and embedded choices suppress the auto-English fetch (`_suppressAutoSubtitleSelect`, decided at open so there's no race); a **sidecar** subtitle (id is the `.en.srt` path — stable across sessions, detected by `_isSidecarSubId`) is left to the auto path, which reloads the same file and selects it. Manual "Download English subtitles" is unaffected (it's the explicit override). Repo test for persist/clear. 509 green, analyze clean. Device-verify the three cases: pick an alternate audio track, pick an alternate embedded subtitle, and turn subtitles off — each should stick on re-open.

### Favorite / Want-to-watch for owned movies · `p2`

- [x] An owned movie's detail page (`LibraryDetailScreen`, where `_openDetail` sends any owned movie) only had Play / Keep / Trailers / Delete — no way to Favorite or Want-to-watch it, even though the *discovery* movie page and the Favorites/Want rails already supported movies. Added `SaveTitleButtons` (Favorite + Want-to-watch, per the decision to show both) to that page's action row for a matched movie (`item.tmdbId != null`), folding the existing buttons into its `leading` slot so it's one wrapping row. Extracted `_buildActions`; matched-TV items are unchanged (they link out to the show page, which carries its own toggles). No schema/repo change — `setFavorite/setWantToWatch` already handle `mediaType: 'movie'`.

### "Recently Downloaded" landing rail · `p2`

- [x] New rail just under Continue Watching listing app-acquired titles, one tile per show, most-recently-downloaded first. `LibraryRepository.watchRecentlyDownloaded` (live drift watch): `managed = true` + present rows, ordered by `addedAt` desc, collapsed in Dart to one entry per `'<mediaType>:<tmdbId>'` (else title) keeping each show's newest file; mapped to a `DiscoverTile` off the show's canonical `tmdbName`/`tmdbPosterPath`. **Made `managed` meaningful:** it was a designed-but-never-written column, so added a `managed` field to `ScannedFile`, stamped it in `_insert`, and set `managed: true` from both acquire paths (`acquire_play`, `archive_play`); `_onConflict` now stamps `managed` one-way (an acquire sets it true even if a plain scan inserted the row first; a scan never clears it), mirroring the tmdbId rule. Only matched rows become tiles (the poster routing keys off a TMDB id) and the rail reuses `_DiscoverRail`, so it also honors the "Not interested" filter. Repo tests: managed/present filter, show-collapse + ordering, movie/tv id-namespace split, limit, scan-then-acquire race. 508 green, analyze clean.

### "Not interested" — hide a show/movie from the landing page · `p2`

- [x] Flag a show/movie **Not interested** to drop it from *every* landing-page discovery row while keeping it in search. Backed by `SavedTitles.notInterestedAt` (nullable timestamp, schemaVersion 8→9 + migration), mirroring the `keptAt` pattern; `SavedTitlesRepository.setNotInterested` + `watchNotInterested` (live `{'<mediaType>:<tmdbId>'}` set) + `watchNotInterestedTitles` (rows for the un-hide surface). Filtering is a **single point**: `_DiscoverRail` (now a `ConsumerWidget`) subtracts the not-interested set from its tiles, so all rails — trending, personalized genre rows, etc. — honor it and a rail that empties out doesn't render. `tmdbSearchProvider` unchanged (still searchable). Marking UI: a "Not interested" toggle in `SaveTitleButtons` (detail pages) **and** a long-press / right-click context menu on `DiscoverPosterCard` (new `onContextAction` on `FocusableCard` → `onLongPress`/`onSecondaryTap`). Un-hide path: a live chip list in Settings → Home screen, each chip restoring one title. Repo tests (flag/coexist/cleanup/key-set/title-list); 471+ green, analyze clean.

### Manual "find subtitles" from the player, even when auto is on · `p3`

- [x] The player's right-click "Download English subtitles" item was gated on auto-download being *off*. But auto can be on and still leave a bad/empty English track, with no way to force a re-search. Now shown whenever there's a library item + an OpenSubtitles key (dropped the `!autoDownloadSubtitles` gate). `_manualDownloadSubtitles` already re-runs the OpenSubtitles search and reports the outcome.

### Auto-play the next episode when one finishes · `p2`

- [x] There was no auto-advance — the next episode was a manual button. Now, when a TV episode finishes (`stream.completed`), the player rolls straight into the next one if it's **already downloaded** (`_maybeAutoAdvance` → `_openEpisode(_nextLocalItem)`), guarded to fire once and only for a local TV episode. Off-switch: a "Auto-play next episode" toggle in Settings → Playback (`SettingsService.autoPlayNextEpisode`, default on). When the next isn't on disk yet, the "Play Next Episode" button still stands in. Device-verify.

### "Choose source" picker + dedupe torrent candidates · `p3`

- [x] For a hard-to-find episode, blind "Try another source" felt like flip-flopping between two bad sources. Added **"Choose source…"** to the acquire button's ⋮ menu: a 10-foot picker listing every verified, ranked, deduped candidate — episode releases *and* the season packs that contain it — with size / seeders and a "Season pack" badge; picking one downloads exactly that (`AcquisitionResolver.candidates` → `sourceCandidates` → `controller.chooseSource` → `prepareChosenSource`, sharing the prepare tail via `_finishPrepared`). **Dedupe**: `dedupeTorznabResults` collapses the same torrent re-listed by several indexers (magnet infohash via `torrentInfohash`, else normalized title+size), so both the picker and blind retry offer genuinely distinct content. Extracted `rankedTorznabResults` from `pickBestTorznabResult`. Tests for infohash/dedupe/ranking/candidates. 500 green, analyze clean.

### Continue Watching: advance to the next episode when one finishes · `p2`

- [x] Finishing an episode (played to the end, or backed out during the credits past the 95% "completed" threshold) dropped the show off Continue Watching — and an *older* half-watched episode would resurface in its place, tricking a rewatch. Now the player seeds a near-zero resume on the **next** episode (when it's downloaded — usually so, since we prefetch it) via `WatchHistoryRepository.advanceToNextEpisode`, so the show stays on the rail pointing at the next episode; being most-recent, it also supersedes the older episode in the by-show dedupe. No-op if the next episode already has progress (never clobbers). Repo tests cover both. Residual edge (next episode not downloaded) unchanged — noted, not fixed.

### Manually delete downloaded shows / seasons / episodes / movies · `p2`

- [x] Delete controls at three granularities: **movie** (Delete in the LibraryDetail action row; also a "Remove from library" when the file is missing), **show** (a "Delete…" in the show detail action row → scope dialog "Season N" / "All episodes"), and **episode** (in the local Play button's overflow "more" menu, mirroring the acquire button's ellipsis). Shared: extracted the reaper's file-delete into `deleteMediaFileAndSidecars` (both the reaper and manual delete use it); new `MediaDeleter` service (`deleteItem`/`deleteItems`) hard-removes via `removeByPath` (cascades watch history — an explicit delete forgets the title, vs. the reaper's markMissing); `confirmAndDelete` UI helper (destructive dialog + count snackbar). An explicit delete ignores the keep pin; a whole-show delete also clears the show-level `keptAt`. `MediaDeleter` tests (delete + sidecar + row, missing-file, batch, isolation); reaper still green on the shared helper. 494 tests, analyze clean.

### Prefer whole season / show packs for the bulk "Download" button · `p3`

- [x] The show detail "Download…" button is now **pack-first**: one season → tries a whole-season pack before per-episode; all seasons → tries a whole-**series** pack, else each season (pack-first, else per-episode). Per-episode paradigm unchanged for inline episode Downloads + next-episode prefetch. New: `FilenameMediaInfo.isShowPack` + `showPackResults` + a `showPack` tvsearch query shape; `AcquisitionResolver.resolveSeasonPack`/`resolveShowPack` (null defaults; Jackett implements; composite fans out; IA switched to `extends` for the defaults). `acquire_play` gained `_tryPack` + `_acquireSeason` and returns a `BulkDownloadResult` (packs vs episodes) the snackbar reports. Skips already-local/already-downloading; a pack keyed per-season (or per-show) so its episodes dedupe. Downloaded pack → existing scan + folder-fold hydrates episodes. Content-agnostic (just new query shapes). Tests: isShowPack, showPackResults, buildTorznabUri showPack, resolveSeasonPack/resolveShowPack. 490 green, analyze clean.

### Move keyed Windows builds to a private dist repo (Option A) · `p1`

- [x] Publishing was moved off the public repo so the keyed exe is never world-downloadable. `windows-build.yml` re-enabled (push→main) but now publishes the app release to **`BrianLandes/couch-roach-dist`** via a `DIST_REPO_TOKEN` PAT (removed the public keyed `upload-artifact`; dropped the job to `contents: read`). `launcher-build.yml`'s sidecars prerelease also publishes to the dist repo (same repo the launcher reads both from). The launcher already supported a private repo — just repointed `_defaultRepo` → `couch-roach-dist` and updated the token help + README. Launcher tests + analyze green; workflow YAML validated.
- **Remaining (user):** add the `DIST_REPO_TOKEN` secret (fine-grained PAT, Contents:read+write on couch-roach-dist) to the public repo's Actions secrets; put a read-only PAT for couch-roach-dist in the machine's `launcher.json`; then verify end-to-end — a release build lands in couch-roach-dist and the launcher installs it. Longer-term, Option C (keyless Worker proxy) would remove the baked keys entirely.

### Stop matching a longer title that merely contains the target · `p2`

- [x] The movie resolver path did **no** title verification (ranked by seeds only), so a search for "Descendants" could grab "Descendants Wicked Wonderland"; the TV path's `titleMatches` was containment-based. Added `FilenameMediaInfo.titleMatchesStrict` — parses both sides (year/quality stripped by the existing `parse`), requires the title *tokens* to be equal (rejecting a longer title with extra words), requires matching years when both name one (remake guard), and reconciles roman-numeral sequels (Frozen II ↔ 2) and `&`↔"and"; a year-only title (e.g. "2012") falls back to the loose match. Applied via a new `verifiedMovieResults` filter in the resolver's movie branch (mirrors `verifiedEpisodeResults`). Left the **TV** path on loose `titleMatches` on purpose — release naming legitimately appends region/qualifier words ("The Office" → "The Office US") that strict would wrongly reject; SxxExx already disambiguates episodes. Tests cover Descendants/The Descendants, Blade Runner 2049 vs 1982, Frozen II/2, Fast & Furious, year-only fallback, plus the movie filter.

### Add a CI workflow that runs the test suite · `p2`

- [x] `.github/workflows/test.yml` runs `flutter test` on push-to-main, PRs, and manual dispatch, on `ubuntu-latest` (suite is pure-Dart/drift — no Windows toolchain or dart_define.json needed). Mirrors the build workflows' Flutter setup (subosito/flutter-action @ 3.44.5, cache); concurrency cancel-in-progress. Free now that the repo is public. Green gate the build workflows assume.

### Keep a TV show (like keeping a movie) · `p3`

- [x] Show-level "Keep" toggle on the show detail page (shown once you own any episode), pinning the whole show against auto-cleanup — the TV counterpart to a movie's per-file Keep. The pin is a per-show fact on `SavedTitles.keptAt` (schemaVersion 7→8 + migration), set via `SavedTitlesRepository.setKeep`; the reaper queries (`reapable` / `watchReapCandidates`) left-join SavedTitles and exempt any episode whose show has `keptAt` set — so **episodes downloaded after pinning are spared too**, not just the ones present when you pinned. Live off the `savedTitleProvider` stream; push-pin icon (as in the Settings cleanup queue). A keep-only row (no favorite/watchlist) is created/removed cleanly. Tests: SavedTitles keep coexistence/cleanup, and a reaper test proving a kept show spares a *later-added* episode. Per-file `LibraryItems.keep` still pins individual movies / loose files.

### Player overlay stranded after a show ends · `p2`

- [x] The back button + Next Episode overlay only revealed on mouse hover/move and idle-hid after 3s regardless of play state, so on a remote-driven TV they became unrecoverable at the end of a show (media_kit's own controls still showed). Now reveals on any activity (pointer down + a top-level `Focus` treating any key as activity, returning `ignored`) and stays up while paused/ended.

### Dedupe Continue Watching by show · `p4`

- [x] `watchContinueWatching` now collapses multiple in-progress episodes of the same show to the most-recently-watched one. Show identity is the matched TMDB id (else the clean show title); movies never collapse. The SQL limit moved into Dart (dedupe-then-take) so a binge-heavy show can't starve other titles off the rail. Covered by two repo tests.

### "Go back 10 seconds" button on the player · `p4`

- [x] Added a `replay_10` button to the player's bottom control bar (`MaterialDesktopCustomButton` → `_skipBack10`), seeking −10s clamped at the start. Fades with the rest of the controls.
