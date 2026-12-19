# Privacy in Meldryn

**Share usage** and **Share crash reports** are separate choices in **Settings › Privacy**. Both start off. Dismissing the invitation leaves them off. You can use the app and send feedback with both off.

## What stays on your Mac

Meldryn saves chats under `~/Library/Application Support/Harness` and preferences in macOS settings. A local log in `Diagnostics/replies.jsonl` records per-reply measurements such as model, timing, token counts and outcomes even when sharing is off. Meldryn never uploads that log or a full macOS crash report.

Your chosen models receive messages and relevant context through their own tools. Team members can receive shared memory, files and findings from other models. Connected services receive data when used. Update checks contact GitHub. These connections work independently of the two sharing switches.

## Optional reports

The official build sends these reports to PostHog EU over HTTPS. PostHog receives network requests and timestamps. The project discards IP addresses, and Meldryn disables location enrichment and person profiles. Automatic reports exclude chat text, files, paths, credentials, account details and raw error messages.

- **Share usage** sends app version, active days, connected providers and counts for setup, chats, collaboration and updates. Reply summaries include model, effort, team composition, role, outcomes, retries, timing and available token totals. Meldryn batches these locally. A batch may cover a single reply. A random installation ID lets us measure return visits.
- **Share crash reports** checks for recent fatal Meldryn crashes on later launches. Only supported macOS reports from the last seven days and after consent qualify. Meldryn sends the crash time and type, app version and build, and available app code locations and binary details. Each crash uses a separate random ID. Some crashes leave no usable report.

Turning either option off clears its pending delivery state. **Reset usage ID** discards unsent usage and starts a new ID. Neither action can recall reports already in transit or delete data already received. Delivery can fail, so counts may be incomplete.

## Feedback

Open **Settings › Help & setup › Send feedback**. Clicking **Send** shares your category, message and any email or report you add, using a separate random ID. Leave secrets out of your message. You can preview the optional report before attaching it. It includes Meldryn and macOS versions, outcome counts and median timings from up to 100 recent replies. You can also copy the feedback or save the report locally. Meldryn never retries feedback automatically.
