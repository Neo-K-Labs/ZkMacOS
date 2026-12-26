# ZkMacOS telemetry

## Player controls

Open **Settings → Telemetry**. Quit the game before changing **Completely disable telemetry**. This setting stops all Sentry reports, feedback, sessions, metrics and performance traces. It clears the local SDK queue. On the next run it prevents SDK startup, including in direct engine mode. It cannot retract data already received.

The launcher pauses telemetry when macOS reports Low Data Mode. It cancels active uploads and stops Sentry. When the connection is unrestricted again, it checks your saved choice and resumes automatically if allowed. The macOS network restriction applies to Sentry retries and release verification too. A hotspot alone does not trigger this behavior. Normal game downloads and Sparkle update checks have separate network settings.

Only public GitHub release artifacts qualify. The launcher verifies its version, build number and executable digest against the signed update feed for its tag. It stores the signed feed locally for offline verification. The first run needs a working connection to GitHub. If verification fails, Sentry stays off and retries on an unrestricted network change or the next launch. Development builds, unpublished packages and local recompilations do not qualify.

### What the launcher sends

- **Usage** includes a random, cached installation ID, session ID, timing, status, app release and build. Opening the launcher counts even if you never press Play. A return from the background can start another session after 30 seconds. A session does not record gameplay or your screen.
- **Performance** includes timings for startup, compatibility checks, local file preparation, Steam startup, launching Chobby, settings, updates and listing local replays. The launch counters distinguish online and offline attempts, results and broad hardware groups. The local lobby signal contains a one-time random value. It never leaves your Mac.
- **Compatibility** reports a confirmed engine or lobby version block on the current stable build. This works even if you turn automatic errors off. It has no log files, player details or attachments.
- **Automatic crashes** uses native launcher crash capture and selected macOS game crash reports. Turning this off lets you review eligible Apple crash reports before sending. The importer selects relevant frames and binary identifiers. It does not send the raw Apple file.
- **Automatic errors** sends recognized launcher and macOS port failures, plus Apple MetricKit diagnostics for hangs, high CPU use and disk writes. Apple can deliver these later. Restart after enabling the option to activate MetricKit. Both automatic reporting settings default to on when absent. Saved choices take priority.
- **Report a Bug** sends your description to Sentry and links it to a technical report. It can include a related launch trace when available. You can inspect attachments before submitting. The reference identifies a queued report. It does not guarantee delivery.
- **Optional files** include a replay and match details, full logs, an engine screenshot and filtered configuration. These default to off. Your saved choices also apply to automatic game reports. Each file has a 20 MB limit and the total limit is 35 MB. Files can reveal names, chat, paths and other private details. Review them carefully. A full log can contain information excluded from the standard hardware fields.

Technical reports include the Mac model, chip name, RAM and macOS version. The launcher removes CPU architecture, core count, display details and personal device names from hardware context. It does not ask for your Steam or Zero-K account. Sentry receives a connection IP. There are no presence heartbeats, session recordings, structured log streams, profiles or feature flag reports.

The SDK can cache a report for later delivery when offline. Automatic and manual diagnostic reports share a limit of ten attempts per UTC day. Routine sessions, measurements and compatibility notices are separate. Turning off all telemetry discards pending work. Re-enabling it may generate a new installation ID.

## Maintainer guide

### Count active installations

Use production [Release Health](https://docs.sentry.io/product/releases/health/) for adoption and session health. In the [session statistics API](https://docs.sentry.io/api/releases/retrieve-release-health-session-statistics/), filter to the launcher project and production. Request these fields with no release grouping.

| Question | Field and period |
| --- | --- |
| Daily, weekly and monthly active installations | Use the total for `count_unique(user)` over `24h`, `7d` and `30d` respectively |
| Session volume | Use `sum(session)` for the same window |
| Growth | Compare distinct totals with the preceding equal window |
| Daily reach | Divide the 24-hour total by the 30-day total |
| Mean active days in 30 days | Sum 30 daily distinct counts and divide by the distinct 30-day total |

Never sum per-release or daily unique counts to calculate distinct reach. Updates can move an installation between releases. Sharing a Mac profile, clearing caches, changing machines, opt-outs, offline delivery and old versions affect estimates. A gameplay session and a launcher session are different. Live concurrency, lifetime installs and cohort retention cannot be recovered from these totals.

### Read the launch funnel

| Signal | Interpretation |
| --- | --- |
| `game.launch.attempt` | One accepted Play request, including automatic launch. Group by mode, chip, RAM or macOS major version. These are shares of launches. |
| `game.launch.outcome` | `ready` means Chobby initialized its interface and drew the lobby. Other results include `blocked`, `unverified`, `preparation`, `process`, `early_exit`, `cancelled` and `unknown`. |
| `game.launch.ready` | Seconds from accepted Play to observed readiness. The launcher polls once per second. A helper fallback remains one attempt. |
| `compatibility.duration` | Check time in seconds, separated by result. |
| `game.launch` and `compatibility.check` | Inspect timelines for cached answers, lobby and Rapid requests, GitHub comparisons, file preparation, Steam and Chobby load. |

A missing readiness signal times out after 180 seconds. Keep unconfirmed, interrupted and cancelled launches separate from technical failures. An app exit can leave an attempt without an outcome. Imported Spring events can increment the current launcher session's error count. Use the source tag and game outcomes to distinguish them from native launcher crashes.

### Deferred analytics

Keep these questions for a future Cloudflare evaluation. The launcher sends no analytics to Cloudflare and keeps no extra event history for this list. Historical values that need presence or installation-level history would start with that rollout.

| Area | Questions to measure later |
| --- | --- |
| Live activity | How many launchers and games are open now, and what were the daily and all-time peaks? This would need expiring presence signals. |
| Growth | How many distinct installations have ever been observed? How many were new, returning or reactivated in each period? |
| Retention | What fraction of each weekly cohort returns on days 1, 7 and 30? |
| Engagement and inactivity | How do visit frequency, days active per month, gaps between visits and newly inactive installations change? |
| Recovery | Which failed launches are retried, and how often does the next attempt reach Chobby? |
| Adoption | How quickly do installations upgrade? How many stay behind or downgrade? |
| Hardware and reliability | How do chip generation, memory, macOS version and failures per 100 active installations break down across distinct installations? |

### Deployment checklist

1. Run `uv run --no-project --python python3 python scripts/fetch-assets.py` before opening the launcher Xcode project. Use `bash tests/check-launcher.sh` for the normal Swift checks. They use disposable profiles and an intercepted test DSN. The optional `build/check-reporting-release --test-native-crash` check intentionally crashes a child process and validates the report on restart.
2. Keep the official static Sentry Cocoa archive pinned. Version 9.38.0 bypasses `beforeSend` for feedback. The filter uses the SDK's private global event processor for this path. Rerun the payload, crash and opt-out tests before changing versions. The Chobby patches apply during packaging and leave the pinned checkout unchanged.
3. On the local release machine, configure the [Sentry CLI](https://cli.sentry.dev/commands/debug-file/) with `SENTRY_AUTH_TOKEN`, `SENTRY_ORG` and `SENTRY_PROJECT` to upload the matching launcher and Spring dSYMs during release creation. Keep credentials outside the app. If upload is skipped, preserve `build/symbols/<version>` and run `sentry debug-file upload <org>/<project> build/symbols/<version>` privately. Verify a readable frame for each binary. The remote workflow keeps symbols in a separate Actions artifact.
4. In Sentry, disable project IP storage, review scrubbing and retention and create an issue notification for a new production issue with `source=compatibility`. Select the maintainer's destination and test it. Issues group by build, component and required version. The client needs a fresh signed latest feed and a confirmed mismatch. Timeout, missing information, old builds and game-only updates do not qualify. An alert depends on a reporting client seeing the block. GitHub issue automation is separate.
5. On the first public release, verify repeat visits, an upgrade and a second profile against expected distinct totals. Check the actual span allowance and usage across projects. At 100% sampling, project monthly volume from observed spans per day. Lower trace sampling if needed. Sessions and launch metrics are independent of trace sampling.
6. Record the first rollout version. Keep the temporary upgrade notice through the next two stable releases. Remove `reviewMigrationIfNeeded`, its call and temporary defaults key in the third subsequent stable release. Keep the permanent Telemetry tab disclosures.
