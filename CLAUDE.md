# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

**CIDPbuddy** is a Flutter healthcare app for patients with Chronic Inflammatory Demyelinating Polyneuropathy (CIDP). It manages infusion schedules, medication inventory, diary entries, and treatment reminders. Targets Android, iOS, macOS, Windows, Linux, and Web.

## Common Commands

```bash
# Install dependencies
flutter pub get

# Regenerate Drift database code (required after schema changes)
dart run build_runner build --delete-conflicting-outputs

# Regenerate localizations (required after editing lib/l10n/*.arb)
flutter gen-l10n

# Verify everything CI checks: generated code, translations, analyzer, tests
tool/verify.sh

# Lint only (must pass before finishing any task)
/opt/homebrew/bin/flutter analyze

# Run app
flutter run

# Build release APK
flutter build apk --release --build-name=X.X.X --build-number=N
```

`tool/verify.sh` is the single gate — it is what CI runs, so a green run locally means a green run on GitHub. It also runs `dart run tool/ui_lint.dart`, the static UI rules described below.

### Tests

- `test/widget_test.dart` — localization setup (locale coverage, lookup per language, placeholder substitution, widget rendering).
- `test/database/migration_test.dart` — opens a database of every earlier schema version. **A new migration step must be added to its `_undo` map.**
- `test/services/` — backup/restore round trip and failure cases, overlapping syncs, quiet hours, reminder ids.
- `test/features/` — batch number parsing, timer settings, and form behaviour that once lost or invented data.
- `test/ui/l10n_consistency_test.dart` — cross-checks the five ARB files: placeholders per translation, empty strings, orphan keys, ICU `other` branches, translations left identical to English.
- `test/ui/accessibility_test.dart` — every screen in `test/support/page_catalog.dart`, light and dark, against Flutter's `androidTapTargetGuideline`, `labeledTapTargetGuideline` and `textContrastGuideline`.
- `test/ui/layout_robustness_test.dart` — every screen at phone width in all five languages, on a 320 dp phone, at text scale 1.3 and on a dark tablet; fails on any `RenderFlex overflowed` or build exception, listing the culprit widget with file:line.

`test/support/app_harness.dart` renders a page with the production provider tree over an in-memory Drift database (`AppDatabase.forTesting`) seeded with one of everything (`seedDatabase`). **A new page must be added to `page_catalog.dart`** — a page that is not listed is a page that is not checked. The four tabs are rendered through `MainScreen(initialIndex:)` so they sit on the real gradient and under the real navigation bar.

### UI rules enforced by `tool/ui_lint.dart`

Beyond the analyzer, CI fails on: an `IconButton` without `tooltip:`, an empty `onPressed`/`onTap`, `VisualDensity.compact`, `fontSize` below 11, `Colors.grey/red/green/orange/blue` in the UI layer (use `colorScheme.*` or `AppStatusColors.of(context).success/warning/inactive` from `lib/core/theme/app_colors.dart`), string literals with letters in user-visible slots, literal `DateFormat` patterns, `withOpacity`, `const Theme.of`, and `print`. A line can opt out with `// ui-lint: allow <rule>` plus a reason. `dart run tool/ui_lint.dart --explain` prints the rationale per rule.

## Architecture

### State Management
- **Provider pattern** (`ChangeNotifier` + `ChangeNotifierProxyProvider`) for UI state
- **Drift streams** (reactive SQLite) as the data source — providers wrap `watchXxx()` streams
- **RxDart `combineLatest`** merges multiple streams (see `DiaryProvider.combinedEntriesStream` — infusion logs, diary entries, *delivered* orders, and medication create/discontinue events; planned infusions are deliberately not in the diary)

### Database (`lib/core/database/`)
- **Drift ORM** with schema version 15 and explicit migration steps (no step 8 — the number was skipped)
- Tables: `Medications`, `Accessories`, `MedicationAccessories`, `InfusionLog`, `InfusionSchedules`, `PlannedInfusions`, `PendingOrders`, `PendingOrderItems`, `DiaryEntries`, `PlanningZones`
- **Singleton pattern** (`AppDatabase`) — critical for backup/restore to avoid connection leaks
- Auto-backup triggers from `tableUpdates().debounceTime(30s)`

### Feature Modules (`lib/features/`)
- **diary/** — health tracking, symptom logging, dashboard, infusion timer with audio
- **inventory/** — medication/accessory management, QR scanning, shopping wizard, OCR
- **reminders/** — `NotificationService`; only the next 7 days get alarms registered (the window lives in `SchedulerService.notificationLookAhead`), keeping the count of concurrently registered exact alarms small
- **settings/** — ZIP-based backup/restore: a SAF tree on Android, a Files-app folder held by a
  security-scoped bookmark on iOS (`ios/Runner/BackupBookmarkPlugin.swift`, `DestinationKind.bookmark`),
  a plain directory elsewhere; reliability checks

### Background & Scheduling (`lib/core/services/`)
- **`SchedulerService`** — generates 90-day rolling treatment schedule; `_calculateDates` handles frequency rules (daily, interval, weekly, weekdays)
- **`BackgroundService`** — premedication timers and a 24h periodic sync. Android runs it as a real foreground service; on iOS the isolate is starved while backgrounded, so the countdown derives its remaining time from a persisted absolute end timestamp instead of decrementing
- **Periodic backup** — WorkManager on Android, `BGTaskScheduler` on iOS. The WorkManager *unique* name is the iOS task identifier, so `backup_worker.dart`, `BGTaskSchedulerPermittedIdentifiers` in `ios/Runner/Info.plist` and the registration in `AppDelegate.swift` have to name the same strings
- **`MedicationService`** — low-stock calculation: `stock ÷ daily-requirement` vs `minStock`

### Navigation
`main_screen.dart` — `IndexedStack` bottom-nav with 4 tabs (Dashboard, Diary, Inventory, Settings)

### Theme & Localization
- Material3 with custom colors: Blue `#0066FF`, Emerald `#00BFA6`, Gold `#FFB300`
- The UI font Outfit is bundled in `assets/google_fonts/` (OFL); `GoogleFonts.config.allowRuntimeFetching` is off in `main.dart`, so the app never contacts Google's font servers and looks right on a first launch offline. The widget tests load the same files
- Light and dark themes (`AppTheme.lightTheme` / `darkTheme`) via `ThemeProvider`; defaults to `ThemeMode.system`, picked in Settings and persisted
- **Five languages** — English, German, French, Italian, Spanish. Generated from ARB files (`lib/l10n/*.arb`) by `flutter gen-l10n`; generated code is committed
- **No user-visible string literals in Dart** — everything goes through `context.l10n` (`lib/core/l10n/l10n_ext.dart`)
- Follows the device language, falls back to English; explicit picker in Settings, persisted by `LocaleProvider`
- Dates/numbers are locale-aware via `AppDateFormat` — never hard-code patterns like `dd.MM.yyyy`
- Background isolates (notifications, backup, scheduler) use `LocaleProvider.l10nForBackground()` since they have no `BuildContext`
- Premium gradient backgrounds; glassmorphic bottom nav (`BackdropFilter`)
- Form fields and buttons get their look from the theme (`AppTheme`): do not set borders, fills, shapes or brand colours on a single one. Section headings are `SectionHeading`, fields that open a date or time picker `PickerField` (`lib/core/widgets/`)
- Status colours (success, warning, inactive) live in `AppStatusColors`, a `ThemeExtension` with light and dark variants; the light error colour is red 700 so error text passes WCAG AA
- `BackgroundService.isSupportedPlatform` gates everything that touches `flutter_background_service` — it exists on Android and iOS only, and the app also builds for desktop and web

### Platform IDs
Android `applicationId` and iOS bundle ID are both `de.fokuspunk.cidpbuddy`.

## Continuous Integration

Workflows live in `.github/workflows/`:

- **`ci.yml`** — on every push to `main` and every PR, except documentation-only changes. Runs `tool/verify.sh --check-generated` (regenerates Drift and l10n code and fails if the committed output is stale, fails on any untranslated ARB key, checks `dart format`, then `flutter analyze --fatal-infos`, `dart run tool/ui_lint.dart` and `flutter test`), followed by a debug APK build that catches Gradle/Kotlin breakage the analyzer cannot see — only for PRs touching `android/`, `pubspec.*` or `ci.yml`, and manual runs. Also callable from other workflows (`skip-android-build`).
- **`release.yml`** — on `v*` tags. Calls `ci.yml` first, so a tag cannot publish a release that does not verify, then builds and attaches the signed APK. The iOS job stays disabled until the App Store Connect secrets are restored.
- **`codeql.yml`** — CodeQL for `actions` (the workflows themselves) and `java-kotlin` (the Android sources, built with the Flutter toolchain). Weekly; `actions` also on pushes and PRs that touch a workflow.
- **`osv-scanner.yml`** — known vulnerabilities in `pubspec.lock`. CodeQL cannot see Dart, so this is what covers the dependency side; CocoaPods lockfiles are not scannable by it. Runs weekly and when `pubspec.lock` changes. PRs fail on newly introduced advisories; the scheduled scan only reports.
- **`publish-wiki.yml`** — mirrors `docs/*.md` into the GitHub wiki, pruning pages whose source file was deleted.

The Flutter version is pinned (`FLUTTER_VERSION` in `ci.yml`, and the same literal in `release.yml`); raise both together. Dependabot watches pub, Gradle and the actions themselves.

`dart format` is enforced by CI. Run `dart format .` before committing; generated code is already format-clean, so the formatter and the generators do not conflict. Linting is not a separate step — `analysis_options.yaml` pulls in `package:flutter_lints`, and CI analyzes with `--fatal-infos`, so every lint is a hard failure.

## Subagents

`.claude/agents/` defines five project subagents. Delegating to them keeps large, low-value output out of the main context — a single `flutter` command re-prints a 115-line dependency banner, and the five ARB files together are thousands of lines:

- **`flutter-verifier`** (Haiku) — runs `tool/verify.sh` and reports only the failures. Use it instead of running `flutter analyze` or `flutter test` directly.
- **`l10n-translator`** (Sonnet) — adds or changes UI strings across all five ARB files and runs `gen-l10n`. Use it whenever a change touches user-visible text.
- **`drift-migrator`** — schema change plus migration step, version bump and regeneration. Use it for anything that alters the shape of the database; patients' infusion logs cannot be recreated.
- **`ui-auditor`** (Sonnet) — runs the automated UI checks (`tool/ui_lint.dart`, the accessibility, layout and ARB suites in `test/ui/`) and reports the findings as deduplicated file:line lists. Use after any page or widget change.
- **`ux-reviewer`** — read-only review of a page or diff against the UX/accessibility checklist (states, feedback, confirmations, unsaved-changes protection, tap targets, labels, theme colours, text scaling, scrollable dialogs, locale formats). Use before finishing UI work; it finds what the automated checks cannot.

Rules of thumb: delegate work whose *output* is large but whose *answer* is small (verification, searching, translating); do the actual feature edits yourself so the reasoning stays in one place. Agents report conclusions, not file dumps.

## Code Rules (from AI_GUIDELINES.md)

1. **Always run `flutter analyze`** after changes — zero errors policy
2. **Never** use `const Theme.of(context)` — `Theme.of(context)` is not a constant expression
3. **Use `color.withValues(alpha: 0.5)`** instead of deprecated `color.withOpacity(0.5)`
4. **Pass `BuildContext context`** as first argument to `StatelessWidget` helper methods
5. **Check `mounted`** before using `context` after any `async` gap in `StatefulWidget`
6. **No hard-coded UI text** — add a key to `lib/l10n/app_en.arb` (with a `description`), translate it in the other four ARB files, then use `context.l10n.<key>`
7. **Run `flutter gen-l10n`** after touching any ARB file
