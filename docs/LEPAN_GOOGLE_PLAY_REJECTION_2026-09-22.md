# LePan Google Play rejection — September 22, 2026

Google rejected LePan under Broken Functionality for “Unresponsive UI elements,
such as buttons or icons.” The evidence screenshot highlights Settings → This
phone: Device name, Node, and LePan each display a dash. The screenshot shows
the unpaired state, with Set up users still available. It does not establish
whether the reviewer attempted pairing or encountered a pairing error.

Issue: https://play.google.com/console/developers/5409025064841357258/app/4972427127281417133/policy-center/issues/4986109855641152618/details

The Android source rendered these empty information rows before pairing.
Device name deliberately had no action without an identity; Node and the
server version were informational rows. The LePan value came from server
health rather than the installed Android version.

The local correction replaces the unpaired placeholders with instructions
and the existing Set up users action. Device name and node information appear
after pairing. About LePan always displays the installed app version and build
number from BuildConfig, independently of connectivity. The server version is
separately labeled Node version when available. New copy is present in English,
Simplified Chinese, Traditional Chinese, and Japanese in the shared catalog
and Android export; unrelated iOS work was preserved.

Release Kotlin compilation and whitespace checks passed. No tests or live
pairing checks were run. This is a correction to the specific evidenced state,
not confirmation that every reviewer experience is resolved.

## Corrected release preparation

At the user's request, Android was bumped to **0.1.13 (15)**. The release bundle
build and release lint passed; no tests were run. The bundle was signed with the
existing upload key and its certificate matches the previously submitted build
7. The unrelated iOS and identity-service changes are excluded from this commit.

Bundle: `/private/tmp/ledrive-store-assets/LePan-0.1.13-15.aab`

SHA-256: `136a4ea2a02457256f08ce71c0176b3d64af19e48d26fbe3ae2cc6118592a31e`

## Submission confirmed

Source commit: `09bbb73` (Fix unpaired Android settings for Google Play review).
Google accepted the signed bundle as `15 (0.1.13)`. English and three Chinese
release notes were saved. The previous build 7 is excluded from the new release.

The existing private sign-in instructions were clarified to begin with
Settings → Set up users. The identity JSON was preserved unchanged, and the
optional Google/partner feedback-testing switch remains off. The AV1 identity
service was confirmed active; no live pairing tests were performed.

Clicked Submit 14 changes for review and confirmed Send changes for review.
The Publishing overview visibly changed to **Changes in review**, including
**LePan 0.1.13 (15)** and the saved sign-in instructions. Managed publishing
remains off, with full rollout to the existing countries after approval.

Google's automatic quick checks were still running (up to 14 minutes shown).
The console says the changes proceed to review after those checks succeed.
This records submission, not approval or public availability. Two nonblocking
bundle warnings remain: no deobfuscation file and no native debug symbols.
The rejected release dashboard also showed an optimization recommendation
with a February 2027 deadline; this release does not enable code shrinking.

https://play.google.com/console/developers/5409025064841357258/app/4972427127281417133/publishing

No appeal or separate reviewer message was sent. The response below is a draft
for the user; the corrected release and updated access instructions were sent
through the normal submission process.

## Reviewer response draft

Thank you for identifying the Settings issue. We have addressed the highlighted
experience in LePan 0.1.13 (version code 15).

Before a phone is connected to a node, Settings now shows clear setup
instructions and a Set up users action instead of the empty Device name, Node,
and LePan rows shown in your screenshot. Device settings appear after pairing.
The installed app version is always visible under About LePan, and the node
version is labeled separately when available.

To review the connected features, please use the dedicated review identity
provided under Sign in details (formerly App access) in Play Console. Open Settings → Set up users,
enter a name, copy the complete identity JSON from the access instructions,
and tap Paste invitation. No server installation, payment, SMS code, or approval
from another device is required. After connecting, Files, Synced, and the
connected device settings are available.

Please review the updated build and its revised setup experience. Thank you.
