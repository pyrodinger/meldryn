# Operating Meldryn analytics

The usage dashboard measures installations that opt in. Crash reporting starts on and uses a separate ID for each crash. Downloads, people and installations are different counts. One person can use several Macs, and resetting an ID starts a new series. See [Privacy in Meldryn](privacy.md) for the user controls.

## Reading the dashboard

| Signal | Interpretation |
| --- | --- |
| `first_seen`, `active_day` | First opt-in per ID and one activity marker per UTC day. Rolling windows count the markers, so a last-24-hour count can miss later activity on the same day. |
| `version_adopted`, `update_ready` | First observation after a version change and a separately counted verified download. The latter does not confirm installation. |
| `setup_started`, `setup_completed`, `provider_connected`, `first_success` | Independent milestones since opt-in. A returning installation may skip setup. A connection counts once per provider per ID. |
| `message_submitted`, invitations, plans, reviews and handoffs | Sum the `count` property. One submitted message can trigger multiple model attempts. A return counts when the requester completes a successful follow-up. |
| `reply_summary` | Sum `count` for attempts, `reported` for attempts with token data and `partial` for incomplete measurements. Rows can aggregate multiple attempts or correct a prior measurement with zero additional attempts. |
| Timing | Divide summed `first_ms` by summed `timed` and `total_ms` by summed `count`. These are means. Individual samples and percentiles cannot be recovered. |
| Tokens | Sum `input` and `output`. The cached and uncached split covers only `cache_reported` attempts. Never add cached tokens to total input. Corrections can have negative deltas. |
| `$exception` and `survey sent` | Separate IDs per crash or submission. Do not include them in retention. Feedback, including optional email, is visible to users with event access. Keep project access limited. |

The three owner alerts check the previous UTC day for any crash, any feedback and errors on at least three installations. Reports can arrive after the daily check, especially crashes recorded at their original time and sent on the next launch. Check the dashboard when investigating a release.

## Configuration and release checks

- The app uses the public write-only project token in `app/Resources/Info.plist`. Never add an admin key. Forks should remove the entire `MeldrynPostHog` dictionary or replace it with their own before distribution. Without it, usage and crash sharing are unavailable and feedback can still be copied locally.
- Keep IP discard enabled and session replay, heatmaps and autocapture off. The transport uses the [Capture v1 API](https://posthog.com/docs/api/capture-v1). Use a separate project when exercising submissions. Public ingestion can be spoofed. Treat submitted text as untrusted.
- The API survey uses four stable question IDs in order, Category, Message, Email and Diagnostic report. The last two are optional. Preserve the IDs for old clients. Automatic survey display is unnecessary.
- Run the free `report` parity kit after changing the schema. It covers consent, allowlists, payloads, aggregation, retry, crash fixtures and feedback. Never send sample crashes or feedback into the release inbox.
- Preserve the release build's dSYMs privately. Set `MELDRYN_SYMBOLS_DIR` outside disposable build directories. The packaging script checks binary UUIDs before archiving. To opt into [symbol upload](https://posthog.com/docs/error-tracking/upload-source-maps/ios), authenticate the PostHog CLI in the release environment and set `POSTHOG_CLI_HOST`, `POSTHOG_CLI_PROJECT_ID` and `MELDRYN_UPLOAD_SYMBOLS=1`. Verify the project and symbol UUIDs before relying on readable stack traces.
