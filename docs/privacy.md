# Privacy in Meldryn

**Share crash reports** starts on. **Share usage** starts off. Dismissing the invitation leaves both settings unchanged. You can change either in **Settings › Privacy** and use the app with both off.

Updates keep your saved choices. If you dismissed the earlier invitation with **Keep sharing off**, crash reporting stays off.

## What stays on your Mac

Meldryn saves chats under `~/Library/Application Support/Harness` and preferences in macOS settings. A local log in `Diagnostics/replies.jsonl` records per-reply measurements such as model, timing, token counts and outcomes even when sharing is off. Meldryn never uploads that log or a full macOS crash report.

Your chosen models receive messages and relevant context through their own tools. Team members can receive shared memory, files and findings from other models. Connected services receive data when used. Update checks contact GitHub. These connections work independently of the two sharing switches.

## Shared chat links

Choosing **Share chat** previews the whole conversation in that chat, including folded team replies. Highlighting a passage does not limit what you share. **Create link** uploads the snapshot to the sharing service. Official builds use [share.meldryn.designtechie.com](https://share.meldryn.designtechie.com), hosted on Vercel. The service stores the title, the preview text, model names, providers, roles and creation time in private Vercel Blob storage. The service can read the snapshot. Later edits and replies do not change it.

Attachments, tool logs, hidden reasoning, drafts, memory records and account details are excluded. Any of those details already written in a message or title will be visible to readers. Check the preview for sensitive text before creating the link.

Anyone with the link can read and copy the snapshot without signing in. The link card uses a fictional conversation. A messaging app that fetches the full page to generate its preview can read the text too.

Meldryn saves a separate management key in this Mac’s Keychain. Opening **Manage shared link** checks its status. **Stop sharing** removes the hosted snapshot and disables the URL. The service retains the link ID to prevent a delayed upload from restoring it. This cannot recall copies people have saved. Revoke the link before deleting the chat or losing access to the original Mac. Usage and crash reporting preferences do not control these links.

## Optional reports

The official build sends these reports to PostHog EU over HTTPS. PostHog receives network requests and timestamps. The project discards IP addresses, and Meldryn disables location enrichment and person profiles. Automatic reports exclude chat text, files, paths, credentials, account details and raw error messages.

- **Share usage** sends app version, active days, connected providers and counts for setup, chats, collaboration and updates. Reply summaries include model, effort, team composition, role, outcomes, retries, timing and available token totals. Meldryn batches these locally. A batch may cover a single reply. A random installation ID lets us measure return visits.
- **Share crash reports** checks for fatal Meldryn crashes on later launches. Meldryn only sends reports for crashes that occurred in the last seven days while sharing was on. Turning sharing back on starts a new reporting period. Meldryn sends the crash time and type, app version and build, and available app code locations and binary details. Each crash uses a separate random ID. Some crashes leave no usable report.

Turning either option off clears its pending delivery state. **Reset usage ID** discards unsent usage and starts a new ID. Neither action can recall reports already in transit or delete data already received. Delivery can fail, so counts may be incomplete.

## Feedback

Open **Settings › Help & setup › Send feedback**. Clicking **Send** shares your category, message and any email or report you add, using a separate random ID. Leave secrets out of your message. You can preview the optional report before attaching it. It includes Meldryn and macOS versions, outcome counts and median timings from up to 100 recent replies. You can also copy the feedback or save the report locally. Meldryn never retries feedback automatically.
