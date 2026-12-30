# Features

## Dashboard (`lib/features/diary/pages/dashboard_page.dart`)

The dashboard is the app's entry point and shows at a glance:

- **Upcoming treatments** — appointments over the next few days, from the 90-day plan
- **Premedication timer** — starts a countdown with audio alarms; foreground notification with a live display
- **Low-stock warnings** — colour-coded list of every medication and supply below its threshold
- **Quick statistics** — last infusion, next planned infusion, current stock coverage

### Premedication timer

The timer (`premedication_timer_modal.dart`) runs through `BackgroundService` and survives the app being minimised:

- Every minute: 3 × `bell.mp3`
- On expiry: `ping.mp3`
- A foreground notification shows the remaining time in real time
- Duration and whether it is suggested at all come from `PremedTimerSettings`, shared by the timer and the settings page

---

## Diary (`lib/features/diary/pages/diary_page.dart`)

A chronological timeline of events that have already happened:

- Completed infusions (from `InfusionLog`)
- Diary entries (from `DiaryEntries`)
- Delivered orders (from `PendingOrders`, filtered on `isConfirmed`)
- Prescriptions and discontinuations (`MedicationEvent`, derived from `Medications.createdAt` / `discontinuedAt`)

The four streams are merged in `DiaryProvider.combinedEntriesStream` via `Rx.combineLatest4` and sorted by date, newest first.

> Planned appointments (`PlannedInfusions`) and still-open orders do **not** appear in the
> diary — they live on the dashboard and the planning page.

### Log an infusion (`add_infusion_page.dart`)

- Date and time
- Dose (pre-filled from the plan)
- Optional: batch number, body weight, photo, notes
- On save: stock and linked supplies are deducted automatically (transactionally)

### Diary entry (`add_diary_entry_page.dart`)

Records:
- Vital signs: blood pressure (systolic/diastolic), heart rate, temperature, weight
- CIDP symptom scores (1–10 each, or not rated): muscle strength, sensation, fatigue, pain, balance
- Free-text notes

### Treatment schedule (`add_schedule_page.dart`)

Schedules can be created with:

| Frequency type | Description |
|----------------|-------------|
| `daily` | Every day |
| `interval` | Every N days |
| `weekly` | Specific weekdays |
| `weekdays` | Mon–Fri |

Optionally several intake times per day. `SchedulerService` expands these into 90 days ahead.

Weekday chips take their abbreviations from `intl`, so they follow the active language rather than a hard-coded list.

### Insights (`insights_page.dart`)

Opened from the diary's app bar. Leads to the pages below, which are all worked out from the diary.

### Statistics (`statistics_page.dart`)

Monthly dose and a summary per medication, built with `fl_chart`. Doses of different medications are never added up.

### Wearing-off radar (`wearing_off_page.dart`)

Opened from the insights page. Shows one symptom over the days since the last infusion, and whether it gets worse before the next one. The rules live in `WearingOffAnalysis` (`services/wearing_off.dart`), which has no Flutter dependency:

- Infusions on consecutive days are one course; a cycle runs from the end of one course to the next. The usual length is the median, and up to 12 recent cycles count.
- Each cycle is compared only with itself: its last third against the days before.
- "Worse towards the end" needs at least 3 comparable cycles, an average change of at least 1 point, and at least 75 % of the cycles getting worse. This is a rule of thumb, not a statistical test.
- Whether 10 is good or bad is ambiguous for strength, sensation and balance. The diary form asks at the first rating, and this page asks too while there is no answer (`DiaryProvider.highIsGood`, stored in `SharedPreferences`); it draws no conclusion before that. The form then shows what 1 and 10 mean above the buttons; for fatigue and pain, where 10 is always bad, it does so from the start. The diary cards use the same answer for their colours and stay neutral until it is given.

### Nerd stats (`nerd_stats_page.dart`)

Opened from the insights page. The numbers come from `services/nerd_stats.dart`, which has no widgets in it:

- `LifetimeStats` — infusions, different batches, diary entries, longest diary streak, usual gap and most common weekday, plus the total dose per medication. Only what the app records: needles, pump hours or grams would be guesses.
- `YearCalendar` — the past year in whole weeks, drawn by `YearHeatmap`. Colour is the average score of one symptom, a dot marks an infusion. The squares are small, so two full-size buttons step from day to day.
- `StockForecast` — days until each medication runs out, with and without open orders. Uses the same average consumption as the inventory, so both show the same date.

### Report for the doctor (`doctor_report_page.dart`)

Opened from the insights page. Creates a PDF for the last 3, 6 or 12 months to share or save. It is made on the device with the pure Dart package `pdf`; nothing is uploaded.

- `DoctorReport` gathers and averages (no Flutter dependency), `DoctorReportPdf` lays it out: medication and schedules, monthly symptom averages with what a 10 means, the wearing-off comparison, vital signs, and every infusion with batch number.
- Tablets are counted, not listed one by one.
- Notes are left out unless the patient turns them on. The name is typed in each time and never stored.

### Recall search (`recall_search_page.dart`)

Opened from the insights page. Shows whether and when a recalled batch was used; several numbers can be separated by commas. The matching lives in `BatchSearch` (`services/batch_search.dart`):

- Case, spaces, punctuation and a leading "LOT" or "Ch.-B." do not matter.
- Similar numbers are listed separately: one contains the other, characters that look alike (O/0, I/1, S/5 …), one character missing, or two swapped. A plainly different digit does not count, because neighbouring batches differ by just that.
- "Not recorded" is never presented as an all-clear, and infusions without a batch number are listed as unchecked.

---

## Inventory (`lib/features/inventory/`)

### Inventory overview (`inventory_page.dart`)

- List of all active medications and supplies
- Colour-coded stock indicator: green (plenty) → amber (running low) → red (below minimum)
- A medication that is running low stays amber while an order is on the way; intakes missed in the last 7 days are shown as overdue
- QR code scanning for quickly adding new items
- OCR (Google ML Kit) for reading label text

### Medication details (`medication_details_page.dart`)

A full editor for one medication:

- Master data: name, dose, PZN, unit, package size
- Options: track batch numbers, track body weight, use timer
- Supply bill of materials: which supplies, and how many per infusion?
- Price info, notes
- History of every infusion of this medication

### Shopping assistant (`shopping_wizard_dialog.dart`)

The assistant analyses:
1. Current stock of every medication and supply
2. Consumption implied by the 90-day plan
3. Existing outstanding orders

and works out **exact order quantities** (in whole packages) for every item that would run out before the end of the plan or fall below its minimum.

The result is stored as a `PendingOrder` with individual line items.

### Travel mode (`travel_page.dart`)

Opened from the inventory's app bar. For a trip with dates and reserve days it lists what to pack; the trip and its ticks are stored in `SharedPreferences` (`services/travel_plan.dart`).

- Amounts come from the same dates the scheduler plans (`SchedulerService.datesFor`), plus appointments made by hand. Linked supplies count once per dose.
- The stock is reduced by what is used until departure. Open orders are not counted.
- A tick belongs to an amount: when more is needed, the item has to be ticked again.

### Changing time zones (`core/services/plan_time_zone.dart`)

Planned intakes are stored as points in time. `PlanTimeZone` compares the phone's zone with the one the plan was made for and moves scheduled intakes and schedule starts to the same time of day, before each sync and when the app is opened. Appointments made by hand stay at their point in time. While the zone cannot be told (background isolate), no new intakes are planned.

---

## Reminders (`lib/features/reminders/`)

### NotificationService

Manages all local notifications via `flutter_local_notifications`:

| Type | Trigger |
|------|---------|
| Treatment reminder | Planned infusion (7-day look-ahead, set by `SchedulerService`) |
| Premedication | From BackgroundService |
| Low stock | `MedicationService.getLowStockItemsSummary()` |
| Missed treatment | `SchedulerService.checkMissedTreatments()` |

**7-day window**: `SchedulerService` plans 90 days of appointments but only registers
notifications for the next 7 days (`notificationLookAhead` in `scheduler_service.dart`). That
keeps the number of concurrently registered alarms small — Android caps exact alarms per app.
The `BackgroundService` 24 h sync advances the window daily.

**Quiet hours** (22:00–06:00 by default) silence the follow-up reminders. The first reminder always
comes at the intake time the patient chose.

Notification text is localized without a `BuildContext`: the service resolves the stored language through `LocaleProvider.l10nForBackground()`, so alarms fired from a background isolate use the same language as the UI. Android notification *channel* names are translated too; because a channel's name can only be updated by re-creating it with the same ID, a language change takes effect on the next app start.

Android 13+ permissions: `POST_NOTIFICATIONS` and `SCHEDULE_EXACT_ALARM` are requested at runtime.

---

## Settings & backup (`lib/features/settings/`)

See [Backup & restore](Backup-and-Restore) for the backup logic in detail.

The settings page lets you:
- Pick the appearance (device, light or dark)
- Pick the app language (system, English, German, French, Italian, Spanish) — see [Localization](Localization)
- Choose or clear the backup destination (a local folder or a SAF folder; exactly one is active at a time)
- Enable or disable auto-backup
- Run a manual backup test
- List backups and start a restore
- Run the reliability check: last success, last errors, failure counter
