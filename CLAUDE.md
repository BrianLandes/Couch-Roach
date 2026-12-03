# CLAUDE.md

Guidance for Claude Code when working in this repo.

**Couch Roach** is a **Flutter desktop** app (Windows 11 first, Linux later) — a
single-machine, one-click **home media center** for a TV PC. It's an *orchestration
shell*, not a media engine: the Flutter app **coordinates**, a torrent daemon
**acquires**, and libmpv **plays**. Full design in [docs/HANDOFF.md](docs/HANDOFF.md);
resolved decisions and deltas in [docs/DECISIONS.md](docs/DECISIONS.md) — **read
DECISIONS.md first when resuming**, it's the source of truth for what's been settled.

The core stack is wired up and **must be used** for the concerns below:

- **drift** (`drift`) — local SQLite store (library, watch history, storage config);
  schema + `AppDatabase` in [lib/src/data/db/database.dart](lib/src/data/db/database.dart).
  This is the only persistence layer for app data — there is **no** remote/Supabase data
  backend; the app is single-machine and single-trust-boundary (no auth, no RLS). The one
  exception is the write-only **cloud error log** (see Error Handling).
- **injectable + get_it** — dependency injection; container in
  [lib/src/injection.dart](lib/src/injection.dart). All services and singletons register
  here (see Services).
- **json_serializable** — serialization for anything crossing the **network** boundary
  (TMDB / OpenSubtitles JSON). Local rows use drift, not this. Reference model:
  [lib/src/data/tmdb/tv_show_summary.dart](lib/src/data/tmdb/tv_show_summary.dart).
- **flutter_riverpod** — UI state; `ProviderScope` at the app root in
  [lib/main.dart](lib/main.dart) (see State management).
- **go_router** — navigation; all routes in
  [lib/src/router/app_router.dart](lib/src/router/app_router.dart) (see Navigation).
- **media_kit** (libmpv) — playback, embedded in-process; player in
  [lib/src/features/player/player_screen.dart](lib/src/features/player/player_screen.dart).
  **Don't build a video player** — codecs, containers, subtitles, and resume position are
  delegated to libmpv.

The app is built in milestones (M1 local player → M2 discovery → M3 subtitles →
M4 acquisition; see HANDOFF §7). Sections describing not-yet-built pieces say so inline.
Dev work is tracked in **[TASKS.md](TASKS.md)** at the project root (see Task tracking).
The coding-style guidelines are adapted from a sibling Flutter project so both codebases
stay consistent.

---

## Task tracking

Dev tasks for this repo live in **[TASKS.md](TASKS.md)** at the project root — a plain
Markdown board, checked into git. It is the **source of truth** for what's queued, in
flight, and done. Read it first when resuming work, and keep it current from the repo:
add new work, and move tasks between sections as their status changes. There is **no**
external tracker (no Todoist, no Jira) — everything lives in the file so it travels with
the branch and shows up in diffs.

### Structure

`TASKS.md` has four `##` sections, in order of flow:

| Section         | Meaning                                             |
| --------------- | --------------------------------------------------- |
| **In Progress** | Actively being worked (aim for one at a time)       |
| **To Do**       | Queued and ready to pick up                         |
| **Backlog**     | Captured but not yet queued for current work        |
| **Done**        | Recently finished, kept only as a short-lived record |

Each task is a `###` heading ending with a priority tag (`· p1` highest … `· p4` default,
plus an optional `· due YYYY-MM-DD`), followed by a `- [ ]` checkbox line and any detail
(decisions, design notes, follow-ups) underneath.

### Lifecycle

- **Add a task** → write a new `###` entry under **To Do** (or **Backlog** if it isn't
  queued yet). Give it a priority tag and enough detail to pick up cold.
- **Start work** → move the entry up to **In Progress**; aim for one at a time.
- **Advance / reprioritize** → move the entry between sections, or edit its priority tag.
- **Finish** → tick the checkbox and move the entry to **Done**; prune old **Done** entries
  freely, since git history is the real archive. Deleting a finished task outright is fine.

### Conventions

- Priorities are `p1`–`p4` (`p1` highest, `p4` default), written as a `· pN` suffix on the
  task's `###` heading.
- Keep detail that's load-bearing (schema decisions, design constraints, caveats,
  follow-ups) and drop the rest — the file should stay skimmable.
- Editing `TASKS.md` is a normal file edit (Read/Edit/Write) — no MCP tools, no ids.

---

## Working Through a Task

Read and analyze the task in [TASKS.md](TASKS.md) before touching any code. Follow these
steps in order.

### 1. Read the task

Find the task's `###` entry in `TASKS.md` and read its checkbox line and detail. Note
requirements, explicit decisions, and open questions.

### 2. Move it to In Progress

Move the entry up to the **In Progress** section of `TASKS.md` so the file reflects what
you're actively working on. Aim for only one task in In Progress at a time.

### 3. Audit existing code

Before planning any new code, search the codebase for anything that already addresses the task:
- Existing tables/columns in [lib/src/data/db/database.dart](lib/src/data/db/database.dart)
- Existing service, repository, or model code that overlaps the requirements
- Screens or widgets adjacent to the feature area (under `lib/src/features/`)

### 4. Assess data-model changes

For every proposed schema change (new table, new column):
- **New table:** Ask whether the data can live as column(s) on an existing table. Only add a
  new table if the entity is genuinely distinct and would otherwise violate normalization.
- **New column:** Prefer adding to an existing drift table when the data is a direct property
  of that entity.
- Every schema change means **bumping `schemaVersion`** and adding a step to the drift
  `MigrationStrategy` (see Local database below). Document the rationale for any decision that
  deviates from the task's proposal.

### 5. Gap analysis

Produce a concise list of what the task requires versus what already exists — already
implemented (no action), partially implemented (needs extension), missing (build from
scratch). Present it and get alignment before writing code.

### 6. Implement in dependency order

Work bottom-up so each layer compiles before the next depends on it:

1. **drift schema + migration** — add/extend tables, bump `schemaVersion`, add the migration
   step; run `build_runner`
2. **Models** — add or extend `json_serializable` DTOs for any new API shapes; run `build_runner`
3. **Repository interface** — add method signatures to the relevant repository
4. **Repository implementation** — implement against the drift `AppDatabase` / HTTP client
5. **Service** — add orchestration methods in the relevant `@LazySingleton` service
6. **State + widgets** — Riverpod providers and UI components
7. **Screens + routes** — wire widgets/services together; register a `GoRoute` for new screens
8. **Tests** — repository/service tests against an in-memory drift DB; widget tests for
   complex rendering

Mark each layer done before moving to the next.

### 7. Record and complete

After implementation **and after the user has approved it**, capture a brief summary in the
task's detail (what was implemented, deviations and why, follow-up gaps) — this is the
record that survives into the commit. Then finish it: tick the checkbox and move the entry
to the **Done** section of `TASKS.md`, pruning it (or leaving a one-line trace) as fits.

---

## Coding Guidelines

### Local database (drift)

drift is the only store. **Prefer drift's typed query API / DAOs over raw SQL** — use the
generated table classes and `.select()` / `.into()` / `managers`. Reach for `customSelect`
only when a query genuinely can't be expressed in the builder.

Schema changes go through drift's migration mechanism, not ad-hoc mutation:
- Edit the table classes in [database.dart](lib/src/data/db/database.dart).
- **Bump `schemaVersion`** and add an `onUpgrade` step to a `MigrationStrategy`.
- **Never** change what an already-shipped migration step did — add a new step for the new
  version. (Pre-release, before any DB exists in the wild, editing v1 tables directly is fine.)
- Regenerate with `dart run build_runner build` after any table change.

There is **no RLS / row-level auth** — this is a single-machine app the app itself is the only
client of. Don't add multi-user access-control machinery.

### Services

All services register with the DI container using `injectable` annotations. Use
`@LazySingleton()` for services that hold state or are expensive to create, and `@Singleton()`
for services that must be eagerly initialized.

```dart
import 'package:injectable/injectable.dart';

@LazySingleton()
class ExampleService {
  ExampleService(this._db); // constructor deps are auto-wired by injectable
  final AppDatabase _db;
}
```

Retrieve services via `getIt<ServiceName>()` in widgets, or declare them as constructor
parameters in other services. App-wide services live under `lib/src/` in their feature or
`core/` area. The container is [lib/src/injection.dart](lib/src/injection.dart): `getIt` is the
locator and `configureDependencies()` (called in `main()` after `MediaKit.ensureInitialized`)
registers everything. `RegisterModule` there provides manually-constructed singletons
(`AppDatabase`, `StorageManager`) so a service can just take them as constructor parameters.
After adding or changing an annotated service, regenerate with `dart run build_runner build`.
`injection.config.dart` is generated — **never edit it by hand**.

### Data Models & Serialization

Use `json_serializable` for any class serialized to/from **JSON** (TMDB, OpenSubtitles). Local
persistence uses drift row classes, not this.

```dart
import 'package:json_annotation/json_annotation.dart';

part 'my_model.g.dart';

@JsonSerializable()
class MyModel {
  @JsonKey(name: 'db_column_name')
  final String fieldName;
  MyModel(this.fieldName);
  factory MyModel.fromJson(Map<String, dynamic> json) => _$MyModelFromJson(json);
  Map<String, dynamic> toJson() => _$MyModelToJson(this);
}
```

See [tv_show_summary.dart](lib/src/data/tmdb/tv_show_summary.dart) for a worked reference.
DTOs live under the client's directory (`lib/src/data/tmdb/`, etc.). Regenerate `*.g.dart`
with `dart run build_runner build` after adding/changing a model. When a field can arrive as an
unexpected type from the API, add a top-level converter and wire it via `@JsonKey(fromJson: …)`
rather than editing the generated file.

### State Management (Riverpod)

Use **Riverpod** for UI-facing reactive state. `ProviderScope` wraps the app in
[lib/main.dart](lib/main.dart). Define state as providers; `ref.watch` them in `build` (rebuilds
on change) and `ref.read` them in callbacks. Prefer a `StreamProvider` fed by a **drift watch
query** (`.watch()`) so screens update live as the library / watch history changes.

Keep the layers distinct: **services and singletons** live in get_it/injectable (the backend-y
work — scanning, storage, clients); **UI state** lives in Riverpod providers that read from
those services. Put providers in the relevant feature directory.

### Navigation (go_router)

All navigation goes through **go_router**. Routes are declared in one place —
[app_router.dart](lib/src/router/app_router.dart) — each with its path as a constant on
`Routes`. Navigate with `context.go(...)` / `context.push(...)` and the `Routes.*` constants;
**never** hardcode a path string at a call site, and don't use a bare
`Navigator.push(MaterialPageRoute(...))` in feature code. Register a new screen by adding a
`GoRoute` (and a `Routes` constant).

### Error Handling

Any operation that can fail (network calls, DB access, file I/O, spawning the daemon) must both
**surface the failure to the user** (an error state / snackbar in the 10-foot UI) and **log it**
through `ErrorLogService`
([lib/src/core/logging/error_log_service.dart](lib/src/core/logging/error_log_service.dart)) —
the single sink every system opts into:

```dart
try {
  await risky();
} catch (e, st) {
  getIt<ErrorLogService>().logError(e, stackTrace: st, source: 'PlayerScreen.play');
  // …then show the user an error state.
}
```

It appends human-readable entries to local text logs under `<app-support>/logs/` (shown in
the Settings screen). Each launch writes a **pair**:
`couch_roach-<stamp>.log` (everything) and `couch_roach-<stamp>.errors.log` (warnings and
errors only); the last 10 launches are kept and older ones pruned at startup. **`info` is
verbose-only** — routine tracing is dropped unless "Verbose logging" is on in Settings
(`ErrorLogService.verbose`, synced from `SettingsService` in `main()`), while `warn` and
`logError` always write. So use `info` freely for tracing, but never for something the user
must see. Uncaught framework/async errors are captured automatically: `main()` installs `FlutterError.onError`,
`PlatformDispatcher.onError`, and a guarded zone that all route here. Always pass a `source`
(`Class.operation`) so entries are traceable. Capture any `BuildContext`-derived objects
(`ScaffoldMessenger`, `GoRouter`) before an `await` when the widget may be unmounted by the time
the call returns.

**Cloud error log.** When `CLOUD_LOG_URL` / `CLOUD_LOG_KEY` are set (`dart_define.json`),
`CloudLogSink` ([cloud_log_sink.dart](lib/src/core/logging/cloud_log_sink.dart)) also copies every
`warn`/`logError` — never `info` — to the `public.app_logs` table in the **couch-roach Supabase
project** (schema: [tool/supabase/app_logs.sql](tool/supabase/app_logs.sql)), tagged with machine
and launch id. The publishable key is insert-only (RLS, no read policy); read the table through the
Supabase tools when chasing a bug. Batched, capped, and repeat-limited; never put secrets in a log
message, since it leaves the machine.

---

## Project-specific invariants (read this)

These are load-bearing for this app specifically — don't violate them without discussion.

- **Acquisition is a single, swappable seam.** All torrent sourcing goes through
  `AcquisitionResolver` in
  [lib/src/services/acquisition/acquisition.dart](lib/src/services/acquisition/acquisition.dart).
  Only **legal-source** resolvers belong in this repo (Internet Archive, Academic Torrents,
  distro feeds). A **Jackett/Prowlarr Torznab resolver is permitted** as *content-agnostic*
  infrastructure the user points at their **own legal / public-domain indexer configuration**
  (personal, single-machine): it **hardcodes no indexers** and ships **no commercial-piracy
  trackers in code or default config** — indexer selection lives in the user's own Jackett
  instance, not this repo, and the legal responsibility for that choice sits with the user.
  Jackett runs as an **invisible localhost child** (the qBittorrent-nox pattern; .NET 9
  self-contained build). **Do not add** a resolver — or a default/hardcoded indexer — that
  targets piracy trackers for commercial content; that remains out of scope (HANDOFF §8;
  DECISIONS §D). The play flow must never reference where a magnet came from.
- **All file placement goes through `StorageManager`.** The machine has multiple disks; content
  spreads across them by free space. Never hardcode a single library root — scan every root the
  manager reports, and pick download targets via `chooseTarget`. See
  [lib/src/core/storage/storage_manager.dart](lib/src/core/storage/storage_manager.dart).
- **Cleanup lifecycle.** The configured library folders are the app's to manage: files that land
  there get hydrated (metadata + subtitles) and then reaped after a full watch + grace period,
  deleting the video and its `.en.srt` sidecar. A file pinned `keep = true` is never
  auto-deleted. Only touch files that are `completed` and past grace. See
  [lib/src/services/cleanup/watched_reaper.dart](lib/src/services/cleanup/watched_reaper.dart).
- **Secrets via `--dart-define`.** API keys (TMDB, OpenSubtitles) are read through `AppConfig`
  ([lib/src/core/config/app_config.dart](lib/src/core/config/app_config.dart)); **never**
  hardcode a key in source. Local values live in `dart_define.json`, passed via
  `--dart-define-from-file=dart_define.json`. That file **is** committed but **encrypted at rest
  with git-crypt** (see `.gitattributes`) — never commit it as plaintext, and never commit the
  git-crypt key itself (it lives in the password manager, not the repo). Setup/unlock steps are
  in [README.md](README.md) § Secrets.
- **The daemon is invisible.** The app spawns qBittorrent-nox as a child process bound to
  localhost on a fixed port and shuts it down on exit. The user launches one thing.
- **`MediaKit.ensureInitialized()`** must run in `main()` before any player is created.

---

## Design system — "Liquid Glass", 10-foot / TV UX

Full guide in **[docs/STYLE.md](docs/STYLE.md)**. The look is **liquid glass**:
translucent frosted surfaces floating over a dark, softly-glowing ambient background, with
bright focus rings for the remote.

- **Use the tokens — never hardcode.** All colors/spacing/radii/type live in
  [lib/src/theme/](lib/src/theme/) (`AppColors`, `AppSpacing`, `AppRadii`, `AppTypography`,
  `AppGlass`, `AppTheme`); import the [theme barrel](lib/src/theme/theme.dart). No raw hex,
  magic sizes, or font names in widgets. Prefer `Theme.of(context).textTheme.…`.
- **Glass over glow.** Wrap foreground content in `GlassSurface` (not a plain `Card`), and put
  an `AmbientBackground` behind each screen so the blur has color to refract. Glass on a flat
  black void reads dead.
- **Dual input — focus *and* pointer.** The remote acts like a mouse, so every interactive
  element must work with **both** arrow-key/D-pad focus **and** the pointer: highlight on focus
  **or** hover, and activate on Enter/Space **or** click. Use `FocusableCard`
  ([lib/src/widgets/focusable_card.dart](lib/src/widgets/focusable_card.dart)) rather than
  hand-rolling this. Bright cyan focus ring + glow (`AppColors.focus` / `focusGlow`); honor
  `AppSpacing.minTouchTarget`.
- **Focus follows scroll.** Moving the selection to an off-screen item must scroll it *fully*
  into view (`Scrollable.ensureVisible` on focus — `FocusableCard` does this).
- **Back button on every screen except the landing page.** Use `AppBackButton`
  ([lib/src/widgets/app_back_button.dart](lib/src/widgets/app_back_button.dart)); it pops the
  nav stack (`context.pop()`). The landing page is the root and has none.
- **Continue Watching is the top rail** on the landing page — the highest-value surface.

There's a **living component gallery** at
[lib/src/features/dev/style_showcase_page.dart](lib/src/features/dev/style_showcase_page.dart)
(route `Routes.styleShowcase`, `/style`). Use it as the palette when building UI, and **add each
new shared widget to it** so the reference stays current.

---

## Testing

New features and non-trivial widgets should be accompanied by tests. Run everything with
`flutter test`.

### Layout

Tests live in exactly two directories, split by whether they mount a widget — nothing sits
loose in `test/`:

| Directory     | Holds                                                              |
| ------------- | ------------------------------------------------------------------ |
| `test/unit/`  | Pure logic, repositories, services — **no** `testWidgets`           |
| `test/widget/`| Anything that mounts a widget (`testWidgets` / `WidgetTester`)      |
| `test/support/`| Shared fakes and helpers — no test files                           |

A file that's mostly one kind with a stray case of the other goes by its dominant kind.
Name a test after the source file it covers (`foo_bar.dart` → `foo_bar_test.dart`) and keep
one test file per source file — don't split one subject across two files.

### What to test

- **Repository / service logic** — test against an **in-memory drift database**:
  `AppDatabase.forTesting(NativeDatabase.memory())`. This exercises the real schema and query
  shapes — it catches migration and constraint issues that mocks can't.
- **Widgets** — widget tests for components with significant conditional rendering; there's a
  baseline shell test in [test/widget/app_shell_test.dart](test/widget/app_shell_test.dart).
  **Don't put a real drift database behind a widget test.** `testWidgets` runs in a fake-async
  zone, so a drift query stream never emits and the test hangs until the suite times out —
  with no error to point at the cause. Register fakes in `getIt` (see
  [library_detail_screen_test.dart](test/widget/library_detail_screen_test.dart)) or override the
  Riverpod provider, and leave the real schema to the repository tests in `test/unit/`. For the
  same reason, prefer a few bounded `tester.pump(...)` calls over `pumpAndSettle()` on screens
  with continuous decorative animation.
- **Shared fakes** live in `test/support/` (not a test directory — no `_test.dart` files there).
  [FakeAppConfig](test/support/fake_app_config.dart) is the important one: `--dart-define` values
  are compile-time constants and always empty under `flutter test`, so any path behind a
  `hasTmdbKey` / `hasAlexaInbox` gate is unreachable unless the service takes its `AppConfig` as
  an injected dependency and the test passes a fake. New key-gated services must follow that
  pattern rather than constructing `const AppConfig()` inline.
- **Anything libmpv touches** — `media_kit` can't be driven in a test (it needs a real libmpv),
  so [player_screen.dart](lib/src/features/player/player_screen.dart) is not directly testable.
  Cover it by extracting each decision into a **pure sibling file** and testing that instead —
  see [audio_selection.dart](lib/src/features/player/audio_selection.dart),
  [player_controls_visibility.dart](lib/src/features/player/player_controls_visibility.dart),
  [player_sources.dart](lib/src/features/player/player_sources.dart). New player logic belongs
  in a sibling, not inline in the widget.

> **Sandbox note:** `flutter test` runs in the Claude Code cloud container (drift's in-memory
> `NativeDatabase` works there). Occasionally the first run fails while fetching the native
> `libsqlite3` binary through the proxy (a checksum mismatch) — that's environmental, not a code
> problem; retry, and it runs normally on a real machine regardless.

---

## Key Conventions

- **Codegen.** `drift`, `injectable`, and `json_serializable` all generate code. After changing
  a drift table, an `@injectable` service, or a `@JsonSerializable` model, run
  `dart run build_runner build`. **Never hand-edit** `*.g.dart` or `injection.config.dart`.
  Generated files are committed so the repo builds without a codegen step; keep them in sync.
- **Dependency pinning.** `drift` / `drift_dev` are pinned **`<2.32.0`** on purpose: 2.32.1–2.34.0
  ship a codegen bug and the 2.34.2 fix requires analyzer 13, which `injectable_generator`
  (analyzer ≤10) can't use. Bump the drift toolchain and injectable together once injectable
  supports analyzer 13. Resolved set: drift 2.31.0, analyzer 10.2.0, injectable_generator 2.12.1,
  json_serializable 6.14.0.
- **Environment.** Built with **Flutter 3.44.5 / Dart 3.12.2**. Windows is the primary target;
  Linux runner exists; Android/macOS are not set up.
- **Build loop.** `flutter pub get` → (`dart run build_runner build` if codegen changed) →
  `flutter analyze` → `flutter run -d windows --dart-define=…`. See
  [README.md](README.md) for the full setup.
