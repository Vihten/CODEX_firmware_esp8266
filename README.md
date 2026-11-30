# CODEX Firmware: ESP32-S3 N16R8

This repository now targets ESP32-S3-WROOM-1-N16R8 only: 16 MiB flash,
8 MiB octal PSRAM, GPIO18 LED data, 27 FPS LED output and a 30 Hz effect clock.

- `firmware.bin`: raw ESP32-S3 OTA application image.
- `manifest.json`: matching S3 board, version, byte size and SHA-256.
- [Standalone source and instructions](esp32-s3/README.md).
- [Windows application and LAN agent](https://github.com/Vihten/CODEX_app).

## Board chat rendering and automatic agent updates (2026-11-30)

ESP32-S3 OTA 1796052241124 keeps active air-alert corner pixels visible while
board chat scrolls. Registered agents on older versions receive a signed
update offer during their background poll. Compatible older agents receive
the bridge first, then agent 20261130180000. A sleeping agent can receive a
fresh offer after the previous request expires and the retry interval passes.

## Board connection checks (2026-11-30)

Signed Windows agent 20261130180000 checks the board roster at startup and
every 15 minutes while paired and idle. It checks every 30 seconds while the
diagnostics report is open or the agent is waiting for a board key. A rejected
key triggers a pairing attempt for the same board. The agent saves a new key
after the board confirms durable enrollment.

ESP32-S3 OTA 1796050806760 embeds this signed agent.

## Automatic board pairing for office chat (2026-11-30)

Signed agent 20261130170000 pairs with the board for matrix messages without the
manual "Підключити табло" form. Both sides derive the board chat key from the
per-agent update secret: `HMAC-SHA256(secret, "LFCHAT1-KEY\n<ID>\n")`. The agent
proves possession for the current boot at `/chat/auto-enroll`; no key travels on
the wire. It stores the key only after a signed, durable confirmation, runs only
while it has no board key or after the board rejected its stored key, and makes no
idle requests once paired. Existing manual bindings are never replaced (409).

Board text is therefore protected exactly as well as the agent update channel:
any LAN host that enrolls a PC's update ID can also derive its chat key. Keep the
controller on a trusted, isolated LAN. The board still holds at most 12 senders.

Firmware 1796047634452 adds only this route and embeds the agent. Firmware test
suites (860 tests), native relay vectors shared with the agent, agent chat, IPC,
UI, release and process regressions passed.

## Peer chat connectivity diagnostics (2026-11-30)

Signed agent 20261130160000 records why each LAN peer is or is not visible:
other subnet, clock offset, changed key, renamed peer, bad signature, plus the
last delivery error. The tray menu gains "Стан зв’язку" with a report that can
be copied or saved, and `agent.log` receives one `Chat:` line per state change.
While the report is open the agent asks the board for its paired-agent roster
every 30 seconds; idle agents still make no HTTP requests to the board.

Peer announcements now tolerate a clock offset of up to five minutes instead
of 15 seconds. A PC whose Windows clock drifted about 20 seconds was silently
invisible to its colleagues. Signatures, the per-key monotonic stamp check and
pinned mutual TLS are unchanged.

Firmware 1796043079622 only embeds this agent for the Agents page; device code
is otherwise identical to 1796031874055. Agents update individually from the
Agents page. Agent chat, diagnostics, IPC, UI, release and process regressions
passed; the agent was installed on one office PC and confirmed on the real LAN.

## Claude unused-window availability (2026-11-18)

Agent 20261118100000 accepts the authenticated API's explicit zero utilization
with a null five-hour reset as 100% available. It does not invent a reset time;
missing or malformed utilization, and nonzero use without a valid reset, remain
unknown. Freshness is bounded by the 90-second observation TTL, including an
unknown reset. Successful polling now runs every 60 seconds, inside that TTL,
so normal polling no longer creates a 30-second stale gap. Failure backoff and
rate-limit handling remain unchanged. Supplemental reset metadata is omitted
when no real reset exists.

Firmware 1795060000000 embeds the new compatible signed update. Native agent
parser/poller/identity/transport regressions and ESP32-S3 build passed. The local
agent was updated with backup and graceful worker restart; controller telemetry
confirmed fresh Claude quota and a real reset after use began. Controller OTA
was not performed. Existing identity, token state and autostart were preserved.

## Clearer portal and quota reset telemetry (2026-11-17)

Firmware 1795050000000 widens the desktop portal and aligns visible matrix
controls. Agent connections, ranking and history have icon navigation with
progressive JS sections and native anchor fallback. Color controls are collapsed;
Overview lists every online agent by descending activity. The weekly chart fills
its available width with seven accessible bars, exact-count tooltips and compact
labels. Missing daily quota percentages remain unknown, never inferred from tokens.
Unknown reset times are omitted; fresh samples read "updated just now" in the
Ukrainian UI. Rotation guidance is brief. Internal checkpoint chatter is hidden;
actual save failures remain visible. Brightness includes the power-limit note.

Signed agent 20261117180000 sends observed five-hour reset metadata for verified
marketing accounts through the existing LFR1 protocol. It retains the previous
publisher key and update/identity/accounting contracts. Update firmware first,
then online agents using the Agents page. The bootstrap archive is also updated.
The reset label explicitly names the five-hour window: Codex's historical
minimum-across-windows remaining value has not been redefined.

Validation: 99 native network contracts, 78 portal behaviors, history/generator,
web-bundle, alert/lighting regressions, agent reset/app-server checks, and ESP32-S3
build. Local browser QA at phone and 1440px desktop widths showed no horizontal
overflow. This release has not been installed on the physical controller by Codex.

## Restored Claude upper cloud (2026-11-17)

Firmware 1795040000000 restores the upper Claude cloud at its original position,
including sway and shimmer effect masks. Logo foreground protection, Codex
artwork, stable exposure and orange hue handling remain in place. Artwork,
logo-bank and generated-mask regressions, analysis and ESP32-S3 build passed.

## Latched exposure and low-light orange (2026-11-17)

Firmware 1795030000000 removes automatic current-limit gain recovery. Recent
peak attenuation stays latched until actual brightness changes, eliminating
repeated global dim/bright pumping between animated peaks. A stronger demand
still clamps immediately for supply safety; black frames do not clear the latch.
This trades maximum brightness after a transient for stable exposure.
Claude nonblack background uses a cached brightness-aware chromatic floor:
significant color channels target two PWM counts before final current limiting.
This keeps dim orange from turning red under ordinary attenuation; very low
brightness, transitions or a limiter below half gain still impose quantization
limits. Black night, fixed artwork and foreground silhouettes are preserved.
The cache uses fixed memory and runs its bounded search only on setting changes.
Native palette/output/render tests and the ESP32-S3 build passed. Physical
appearance still requires verification after installation.

## Stable sky brightness and orange hue (2026-11-17)

Firmware 1795020000000 compensates selected sky colors for output gamma so
orange retains its green component instead of shifting toward red. Black night
and neutral cloud details remain unchanged. The current limiter still clamps
unsafe demand immediately, holds recent peaks for eight seconds, and restores
brightness smoothly to avoid pumping as animated effects change frame load.
The envelope uses fixed memory and resets on actual brightness changes.
Current figures remain conservative estimates, not measured supply current.
Native output/palette/render regressions and the ESP32-S3 build passed;
visual stability on the physical matrix still needs post-install verification.

## Login scheduling and watchdog safety (2026-11-17)

Firmware 1795010000000 runs password derivation at temporary idle priority,
restoring HTTP priority on every return before session locks and response work.
It keeps PBKDF2-HMAC-SHA256 at 100,000 rounds and periodic blocking checkpoints.
New background TLS jobs defer while authentication is admitted; existing jobs
are allowed to finish and alert state is not cleared by this deferral.
Slow verification records warning 0x0304 with duration and HTTP stack headroom.
The request-body deadline also rejects a final form fragment received too late.
No credential migration, watchdog disabling or timeout increase is required.
Native tests verify scheduling policy and credential compatibility; real-device
repeated-login stability must be checked after installation.

## Exhausted quota night slots (2026-11-17)

Firmware 1795000000000 removes both lower-edge exhausted-quota pixel pairs.
A known fresh zero quota returns as a 60-second night slot; its positive peer
uses the configured rotation interval. Slots recur. Both zero quotas retain
night; unavailable zero data is not displayed as fresh. Short polling gaps do
not restart the positive slot, and an overdue returning zero starts a full slot.
The existing smooth provider transition is retained.

## Dated weekly accounting (2026-11-17)

Firmware 1794990000000 derives the weekly ranking from the same daily ledger as
the calendar. Missing evidence is marked incomplete; old cumulative reports stay
available in authenticated diagnostics. The portal also adds clearer alert tests,
agent-colored activity meters, explicit Codex labels and actual build dates.

[Agent installer/update archive](esp32-s3/agent/bootstrap.zip), version
20261117160000, preserves identity/settings and backs up accounting checkpoints.
Its signed update package is also embedded in the firmware for the existing
web-based agent update flow. Install the firmware, then update online agents from
the Agents page. [Accounting and migration details](esp32-s3/agent/TOKEN_ACCOUNTING_V2.md).

The former ESP8266 binary/compressed binary and root manifest have been replaced.
Old versions remain in Git history, but are no longer the active release. Do not
flash the current binary onto an ESP8266. The repository name is retained to avoid
breaking firmware URLs already stored in controllers.

The `esp32-s3/manifest.json` and `esp32-s3/firmware.bin` copies remain intentionally:
the installed S3 already polls that URL. Root and compatibility copies must always
contain the same image/version/hash. The published manifests currently point to
the compatible `esp32-s3/firmware.bin` endpoint.

## Current Release

Version `1794604000000` animates night stars with independent twinkle, smooth
subpixel drift, fading lifecycles and occasional flares. The bounded integer
sampler reconstructs the sky beneath moving stars, protects foreground artwork,
and allocates no per-frame memory. Both adjacent quota frames receive the same
animation clock before interpolation.

Version `1794602000000` reports preview stream contention as HTTP 409 so the
existing browser snapshot fallback can handle it without a false service-failure
entry. Remaining server failures record whitelisted route and cause identifiers
in the diagnostic archive. Raw request data and query parameters are excluded.

Version `1794600000000` adds bounded TCP queue and post-HTTPS memory observations
for diagnosing intermittent internal-RAM pressure. `/health` reports queue sizes,
connection counts and observation age. Low-memory events preserve numeric samples
in the existing diagnostic archive. Samples include concurrent task activity and
do not by themselves establish a leak in the measured request.

Version `1794522000000` opens the sky from night into day and closes along
the reverse path. The single lower-left orbit preserves the actual quota
endpoint, two opening settles and one closing settle.

Version `1794520000000` distinguishes Claude comets with a two-thirds tail,
20% slower travel, a soft wider body and subtle head illumination. Agent
`20261112160000` supplies separate Codex/Claude activity through bounded LFX1
supplements while retaining LFA3 compatibility. Each flight captures its origin
at launch, uses the owner color, and respects existing pair and owner limits.

Version `1794518000000` adds independent Codex and Claude sky color controls
in Settings. Palette values are stored in a separate versioned NVS record, with
validation, maintenance-guarded writes and retry after storage failures. The
renderer adapts sky and cool cloud spill while retaining neutral highlights,
and blends the two configured palettes during provider transitions.

Version `1794516000000` includes signed agent `20261112150000`, which reports
local Claude Code transcript activity to the meteor scheduler. Codex and Claude
activity share the existing agent identity and color. The bounded reader supports
partial lines and concurrent writers, with expiry after idle or completed output.

Version `1794514000000` removes inherited cloud motion and shimmer masks
from the cleared sky above the Claude logo. Cloud phases are retained only
where the current artwork still classifies a cloud.

Version `1794512000000` removes the upper cloud above the Claude starburst.

Version `1794510000000` activates the automatic black hole after 15 seconds
of controller Wi-Fi loss. Missing or stale account quota alone no longer triggers
it. The disconnected IP screen yields to the black hole, and reconnecting restores
the normal presentation after the existing recovery hold. Manual preview remains
available.

Version `1794508000000` narrows the inner shoulders of the Claude starburst rays
with a gradual radial falloff, making the central silhouette less dense.

Version `1794506000000` routes the pinned OTA manifest and image requests directly
through raw.githubusercontent.com, avoiding shared-IP GitHub API quotas. Published
manifest URLs retain compatibility with previously installed firmware. TLS trust,
redirect limits, image size and SHA-256 validation remain enforced.

The renderer now prepares the next frame while RMT DMA transmits the previous
frame, targeting up to 33 output frames per second on the existing single LED
chain. Actual cadence depends on transport duration. Authored effect timing remains
30 Hz; manifest targetFps retains its existing compatibility meaning. Persistence,
OTA and restart barriers drain pending output before acknowledging quiescence.
Hardware cadence and long-duration stability still require target-device checks.

## Claude Starburst

Version `1794502000000` replaces the sun with the Claude starburst in Claude
mode. Its alpha silhouette comes from the official https://claude.ai/favicon.ico
and is rasterized offline at the physical 7-by-12 mm LED pitch. The terracotta
mark follows the solar orbit and retains subtle type-2 illumination. The existing
provider transition blends both artwork banks before cloud sampling and shading.

The additional 804,000 bytes use boot-time PSRAM allocations with complete
failure cleanup. The Codex bank and fixed artwork retain their existing bytes.
Both additional binary banks and their embed configuration are included in the
standalone source. Physical appearance and target-device timing await OTA.

## Stale Quota Selection

Version `1794500000000` fixes exhausted-provider fallback during stale quota
intervals. Fresh positive sources take priority. If none are current, a unique
known positive provider remains selected with its actual stale status instead
of switching to a fresh zero-capacity provider. Both-zero and unknown states
suspend rotation. Both providers recovering starts a new five-minute interval.

## Zero Quota Selection

Version `1794498000000` skips providers with zero remaining quota while another
provider has fresh positive capacity. Five-minute rotation resumes when both
have capacity. When both report zero, the current provider remains visible at
zero. Provider balances and freshness stay available independently in the portal.

## Simultaneous Portal Quotas

Version `1794412000000` shows the remaining Codex and Claude quotas together
in the portal, alongside the provider currently displayed on the matrix.
Claude is explicitly labeled as the five-hour window. Both values refresh
with the existing status poll and distinguish missing and stale observations.

## Claude Palette

Version `1794410000000` adapts cool sky spill to the Claude palette after
cloud and sun modulation. Antialiased cloud, ray and moon edges now use warm
shading, including invariant blue border pixels. Neutral cores and existing
warm highlights retain their detail. The night visibility floor fades its
added blue with the provider blend. All operations use bounded integer math.

## Codex and Claude Quotas

Version `1794408000000` adds the Claude Code five-hour remaining quota for
`marketing@tiras.ua`. Codex and Claude alternate every five minutes while both
have fresh observations. The existing sky smoothly retargets the new remaining
percentage without replaying its entrance or quota-reset animation. Claude uses
an orange sky tint while classified artwork retains its colors. If only one
provider has current data, that provider stays visible.

Agent `20261111170000` polls Claude in a bounded background worker and verifies
the live account profile. Credentials stay on the PC. Samples expire at their
original 90-second deadline or quota reset, including during retransmission.
The signed update retains the existing publisher key and local agent state.
The portal identifies the active provider. Physical matrix verification is
pending installation of this release.

## City Threat Evidence

Version `1794390000000` adds the public Air Force Telegram channel `kpszsu` as
secondary evidence for objects explicitly over or inside Vinnytsia. Municipal
`vmroficial` remains the primary alert-state source. Strict city wording excludes
routes toward the city, regional reports, negation, quotes and forwarded posts.
During an active alert, recent city evidence pulses both corner icons once per
second. Evidence expires five minutes after publication and municipal all-clear
expires the previous city event. Repeated reads do not renew its deadline.
Source failures preserve evidence only within that lifetime and remain visible
in the web status. A manual city-blink test lasts 60 seconds.

Both feeds share the existing single TLS worker and memory-safe bundle backport.
The feature follows matrix power/schedule and the existing alert enable switch.
It is supplementary public-channel information, subject to message and polling
delays; missing or expired city evidence is not an all-clear.

## Cloud Sway

Version `1794324000000` moves clouds horizontally by one LED in either direction
on a six-second cycle, with Q8 subpixel interpolation and restored sky behind
the displaced clouds. The sun keeps a one-pixel sky clearance. The nearby cloud
is raised three rows for a distinct silhouette. Sampling uses bounded stack-only
operations and applies to both quota interpolation endpoints.

## TLS Memory Fix

Version `1794322000000` backports Espressif's cross-signed certificate bundle
memory-leak fix from commit `0d8ff68f8a47fc05a6b1d3a5bda24764a48e5fbd`.
The previous callback allocated ASN.1 buffers outside certificate-owned storage,
which accumulated in internal RAM during repeated HTTPS verification. The fixed
callback references persistent bundle and child certificate data with the normal
Mbed TLS cleanup lifecycle. Certificate and hostname verification remain enabled.
The project-local replacement is compiled into the mbedtls target with the pinned
IDF 6.0.1, without modifying the installed SDK. See `esp32-s3/source/patches`.

## Stronger Daylight Effects

Version `1794320000000` increases sun-ray contrast with distinct angular gaps
and a brighter outward pulse. Clouds use stronger travelling illumination
and a cool sheen. The marked cloud moves another ten columns right.

## Dynamic Daylight

Version `1794318000000` adds travelling cloud illumination, gentle golden sun
pulsation, and outward-moving warm halo bands. Halo phases are encoded offline
in effect masks, using the renderer sine lookup with sub-frame interpolation.
The upper-left cloud moves three columns right and 1.5 rows upward.

## Daytime Artwork

Version `1794316000000` restores the original golden sun and its orbit, adds
soft radial beams, and distributes five shaded cloud groups across the sky.
Artwork is precomputed offline.

## OTA Memory Recovery

Version `1794314000000` drains the HTTP server and its client sockets before
firmware HTTPS transfer to recover internal memory. Failed transfers restore
the server after HTTPS cleanup and reuse the existing preview worker. Failed
HTTP restart is retried at five-second intervals after maintenance releases.

## Daytime Artwork

Version `1794312000000` refreshes the daytime sky with natural blue tones, a
white sun and soft halo, and rounded cumulus clouds with blue-grey shadows.
Day artwork is precomputed; the night frame and fixed elements are preserved.

## Persistent Diagnostics

Version `1794310000000` persists the diagnostic journal in LittleFS under
`/www/diagnostics`. Four rotating files use at most 256 KiB. Fixed-size records
carry CRC32, firmware, boot identity, reset reason, and curated numeric context.
The archive recovers complete records before a torn/corrupt tail and retries
transient write failures. It retains the latest 256 unique cached records.

Password-protected `/logs` and `/logs.txt` show saved history and current RAM
events, including saved current-boot entries already evicted from RAM. Repeated
events update the same identity. Files remain outside both OTA web trees.
Writes run only after the renderer/preview flash-maintenance acknowledgement,
in bounded batches, normally every 30 seconds. Saved records survive power
loss. Recent pending records may be lost. Persistence status is included in
journal exports. The small RTC summary remains a separate warm-reset aid.

## Previous Network Recovery Release

Version `1793865051917` hardens network recovery while retaining GPIO18 and 30 FPS.
Wi-Fi reconciles association/netif/IP once per second when queued events are lost,
debounces negative samples and preserves reconnect backoff/DHCP bring-up. UDP
refuses to run if nonblocking setup fails. Preview streams allow a bounded FIN
grace period and shut down reads before releasing async ownership, leaving final
socket closure to HTTPD. The compiled lwIP socket budget is 16 (HTTP stays at four
clients). Health diagnostics include network stage/progress and minimum internal
heap. These changes do not prove the cause of an earlier unrecorded freeze.

## Previous Agent Recovery Release

Version `1793803002698` bundles signed LAN agent `20261104163700`.
The Windows recovery/logon task now uses a validated GUI launcher rather than
starting a console PowerShell directly every minute. Web-updated supervisors
migrate their own legacy recovery task once; foreign tasks/shortcuts are rejected
before mutation. Recovery stays enabled, with the same user and privileges.
The fixed launcher is generated from signed code; agent state and trust remain.

## Previous Polling Release

Version `1793801971740` bundles signed LAN agent `20261104161600`.
Update polling now uses one isolated background runspace instead of spawning
PowerShell every 15 seconds. Limit queries reuse one initialized Codex app-server
connection, with bounded failure cooldown and worker-shutdown cleanup. Agent
identity, statistics, signing trust and rollback checks remain unchanged.

## Previous Agent Release

Version `1793800016030` bundles signed LAN agent `20261104154800`.
Periodic update checks now launch PowerShell with `UseShellExecute=false` and
`CreateNoWindow=true`, preventing a console from appearing every polling cycle.
The publisher key, signature validation, rollback and saved agent state remain
unchanged. Existing bootstrapped agents can install this release through the web.

## Previous Web Reliability Release

Version `1793792992670` hardens authenticated web asset delivery: bounded 2 KiB
request headers and shorter firmware/bundle cache validators. This reduces
header pressure when a browser revalidates scripts and the device image.
Manifest downloads now release TLS/socket resources before JSON parsing to
reduce overlapping heap allocations during update checks.
Physical animation remains 30 FPS. Password verification and stored settings
are unchanged. This does not claim to resolve an unrecorded hardware reset.

## Previous Release

Version `1793785261989` adds independent lifetime and Kyiv weekly token rankings.
LFT2 snapshots include both totals and a persistent revision, allowing corrected
lower totals without re-adding inherited fork history. Weekly/lifetime tables and
revision authority share an atomic CRC-protected NVS blob; old weekly history is
retained and old LFT1 reports cannot overwrite a corrected LFT2 agent.

Bundled agent `20261104094100` rebuilds V1 checkpoints from available local logs,
backs up old state, accounts for inherited fork baselines and independent counter
resets, and keeps identity/name/color/settings. Lifetime is local-log usage, not
account billing. Identical reports do not churn controller NVS revisions.
Existing agents require one manual bootstrap update because the historical
signing private key is unavailable; signed web updates work after that bootstrap.
No signature checks or trust protections are disabled.

Telegram polling also distinguishes video-duration `time` elements from official
publication dates, fixing the reproduced HTTP-200 payload rejection. TLS,
forward/quote filtering and stale-state warnings remain enforced.

Validation: Windows PowerShell token/migration/HTTP/backlog/signing suites,
native firmware tests, native renderer export, ESP32-S3 build and Chromium
desktop/mobile ranking checks passed. Physical matrix remains 30 FPS. Actual
controller installation, live Telegram recovery and remote agent deployment
have not been confirmed.

## Previous Duplicate Panel Release

Version `1793717704114` hides the duplicate exterior-light panel below the device
when interactive device settings are available. LED mounting-platform clicks
continue moving the original light form into the modal, preserving settings and
restoring it to the hidden panel on close. Without JavaScript/native dialog
support the standalone panel remains available as a fallback.
Desktop/mobile browser checks verify the panel stays hidden through all four
platform clicks and modal close. Matrix rendering and brightness are unchanged.

## Previous CAD Contours Release

Version `1793714687229` replaces approximate hover outlines with contours traced
from CAD body-ID passes in the exact device render camera. Housing contours
respect occluding caps; each LED platform includes its matching shutter and
visible LED bodies. Four independent lighting hit targets remain unchanged.
The image, live matrix projection, colors, brightness and physical 30 FPS are
unchanged. Desktop/mobile browser checks click all four mounting platforms;
36 preview tests, native renderer export and S3 build pass.
Controller installation is not confirmed.

## Previous Interactive Mounts Release

Version `1793714006780` separates the housing hover contours from the exterior
LED mounting platforms. Each of the four platforms has an independent hit area
and opens the existing exterior-light form in the device settings dialog.
Closing restores the original form and focus without duplicating controls.
The matrix preview transform, RGB processing and physical 30 FPS are unchanged.
Validation: desktop/mobile browser checks click all four unobscured platforms
and verify the exterior-light modal. Native renderer export and S3 build pass.
Physical installation is not confirmed.

## Previous Device Model Release

Version `1793712299571` updates the gray device render from CodexLimiterNewFinalNew,
including the revised end caps and exterior LED mounting platforms. The live
matrix aperture transform and clickable housing contours match the new geometry.
Matrix frame colors, brightness processing and physical 30 FPS are unchanged.
Only the rendered asset is published; the original CAD model is not included.
Validation: antialiased gray asset checks, 36 preview tests, native renderer
export, desktop/mobile browser inspection and ESP32-S3 build passed.
Installation on the physical controller is unconfirmed.

## Previous TLS Memory Release

Version `1793709240897` moves mbedTLS dynamic allocations into the mandatory
8 MiB PSRAM to avoid TLS setup failures when internal RAM is fragmented.
Certificate and hostname verification remain enabled for Telegram and GitHub.
The same verified Telegram event ID and timestamp may now refine an unspecified
warning to yellow/red, without accepting an all-clear or a different known type.
Validation: 48 native air-alert tests, native renderer export and Dart analysis
passed. ESP32-S3 build/configuration verified; live recovery is not yet confirmed.

## Previous Alert-Level Release

Version `1793693656829` recognizes an explicit yellow alert level as the drone
indicator and an explicit red level as the missile indicator, without requiring
the additional threat-description phrase. Conflicting levels/descriptions remain
rejected; alerts without a stated level retain the unspecified warning symbol.
Official headline, forwarded-message and all-clear validation are unchanged.
Validation: 16 native parser scenarios and native renderer export passed;
ESP32-S3 build verified. Hardware installation is not confirmed.

## Previous Lighting Synchronization Release

Version `1793371461999` synchronizes follow-matrix exterior illumination with
the matrix power animation. GPIO4/5 smoothly reach the configured channel levels
over 700 ms before opening starts. They hold through the complete closing
animation, then fade out over 700 ms after a successfully transmitted black frame.
Rapid reversals continue from the current PWM envelope. Independent mode,
saved levels, GPIO assignments, matrix colors and physical 30 FPS are unchanged.

The renderer owns PWM writes; persistence pauses the envelope, OTA/restart force
it off, and a matrix output error forces it off by the next render iteration.
OTA progress cannot bypass the opening barrier after an aborted update. Web
status reports applied channel levels instead of their configured targets.

Validation: 576 firmware tests passed (two existing skips), 48 final focused
tests, targeted Dart analysis, ESP32-S3 build, and native renderer-loop checks
for complete power cycles, failed closing transfer and OTA abort/release passed.
Physical fade appearance and installation on the controller are unverified.

## Previous Login Format Release

Version `1793353196752` fixes a login request-format regression: browser
URLSearchParams emits `application/x-www-form-urlencoded;charset=UTF-8`, but
the previous handler required a space before `charset`. Correct credentials
were therefore rejected as an invalid form before password verification.
The bounded parser now accepts equivalent UTF-8 media-type spellings; the
client also sends an explicit compatible Content-Type. Passwords and settings
are unchanged. Authentication, CSRF and rate limits remain enforced.

Validation: 102 native authentication/network tests, including real browser-format
login and malformed media-type cases; targeted Dart analysis, native export,
ESP32-S3 build and desktop/mobile browser checks passed. Installation on hardware
is unconfirmed.

## Previous Login Reliability Release

Version `1793288180502` fixes retryable password login. Incorrect passwords keep
the form available, show an inline error and use the actual retry countdown.
Plain HTML retries retain the form and CSP within the HTTP response-header limit.

PBKDF2 keeps 100,000 SHA-256 rounds and the existing credential layout/digests.
A local software SHA adapter avoids per-block SHA/AES peripheral locking;
bounded scheduler yields leave time for network work. Persist admission and
active password operations now exclude each other atomically. Protected health
diagnostics add password-check duration and HTTP stack headroom, without secrets.
No saved password/configuration reset is required. Physical animation remains 30 FPS.

Validation: 553 firmware tests passed (two existing skips), native export,
targeted Dart analysis, ESP32-S3 build, and desktop/mobile login browser checks.
Actual S3 login latency and the reported reset/LED glitches remain unverified:
the controller was unavailable over Wi-Fi and no USB port was present. This
release does not claim to establish or fix the cause of those hardware symptoms.

## Previous In-place Controls Release

Version `1793277306745` adds in-place web control forms: brightness, power,
schedule, alert/memorial tests and agent actions no longer navigate or reload
the document. Accepted commands return HTTP 202; polling updates the applied
state without replacing the preview or edited fields. Plain forms retain their
redirect fallback. Commands are never automatically retried after a timeout.

Settings > Sound adds relative buzzer volume 0-100%, independently persisted
with flash-barrier protection and retry on save failure. PWM volume is nonlinear,
not calibrated in dB. GPIO6 and the physical 30 FPS animation are unchanged.

Validation: 549 firmware tests passed (two existing skips), native export,
targeted Dart analysis, ESP32-S3 build and desktop/mobile browser checks passed.
Browser coverage includes modal/preview continuity, submitters, duplicate and
latest-intent handling, dirty edits, validation, auth errors and timeout without
POST retries. Physical buzzer loudness and live installation have not been
verified on hardware.

## Previous Buzzer Test Release

Version `1793276184323` adds a manual passive piezo buzzer test on GPIO6.
Settings > Sound provides a password-protected button for one short 4 kHz,
250 ms tone. Hardware LEDC timer 1/channel 2 are isolated from external lighting;
there are no new tasks, blocking delays or persistence records. Startup is silent,
overlapping tests are ignored, and maintenance/restart cancels the signal.
No automatic air-alert sounds are enabled. Physical matrix animation remains 30 FPS.

Validation: 537 firmware tests passed (two existing skips), 90 focused driver/network
tests passed after final maintenance-gate changes, targeted Dart analysis, native
export, ESP32-S3 build and desktop/mobile browser checks passed. Actual buzzer
sound and installed firmware have not been verified on the physical controller.

## Previous External Illumination Release

Version `1793101714469` adds two independent external illumination channels on
GPIO4/GPIO5: 0-100 percent brightness, OFF-both, and optional follow-matrix
schedule/manual power. Hardware LEDC PWM is 1 kHz/10-bit without animation-core
work. The web controls are under Overview and remain password protected.

New installations default OFF, GPIOs start LOW, and saved settings restore only
after boot initialization. PWM failures latch both outputs OFF until reboot.
OTA and requested restart disable both outputs. A separate checksummed NVS blob
uses the existing flash-maintenance barrier; other settings and statistics are
unchanged. Physical matrix animation remains 30 FPS.

IMPORTANT: bare IRF520 is not guaranteed to switch from 3.3 V GPIO. Use a suitable
gate driver or 3.3 V-compatible logic-level MOSFET and retain individual LED
current limiting. See [wiring and electrical limits](esp32-s3/README.md#external-illumination).

Validation: 517 firmware tests passed (two existing skips), native export,
targeted Dart analysis, ESP32-S3 build and desktop/mobile browser checks passed.
The new physical power outputs have not been verified on hardware.

## Previous Corner Placement Release

Version `1792670992332` moves both compact alert silhouettes three LEDs outward
into the dark upper corners. Their centerlines are now x=3 and x=46 on the
50 x 20 matrix. The reference shapes, size, downward orientation, colors,
brightness and physical 30 FPS animation are unchanged.

Validation: 26 native glyph/renderer tests, native export, targeted Dart analysis
and ESP32-S3 PlatformIO build. Preview checked at physical LED spacing.

## Previous Reference Silhouette Release

Version `1792668398888` copies the supplied compact pixel reference directly.
The yellow drone uses row widths 5/3/1/1 (10 LEDs), and the red missile uses
1/3/1/1 (6 LEDs). Their existing upper-corner centerlines, alert colors and
brightness are unchanged. Physical output remains 30 FPS.

Validation: 26 native glyph/renderer tests, native export, targeted Dart analysis
and ESP32-S3 PlatformIO build. Preview checked at 7 x 12 mm pitch; hardware
appearance awaits installation.

## Previous Compact Silhouette Release

Version `1792665795068` makes both air-alert silhouettes more compact. The drone
shrinks from an 11 x 7 to a 9 x 6 LED bounding box, retaining its solid triangular
wing and short nose. The ballistic missile shrinks from 5 x 8 to 5 x 6 LEDs,
with a continuous narrow body, tapered nose and tail-only stabilizers instead
of mid-body wings. Both point down and stay in their existing upper corners.
Colors, brightness, alert handling and physical 30 FPS output are unchanged.

Validation: 26 native glyph/renderer tests passed, native export, targeted Dart
analysis and ESP32-S3 PlatformIO build passed. Hardware appearance awaits installation.

## Previous Login Optimization Release

Version `1792660054237` replaces the drone's small upper protrusions with a
clean symmetric triangular wing and a short tubular nose. The missile has a
continuous narrow body, restrained fins and a pointed nose. Both still face
straight down in the existing upper corner regions, at the same alert colors
and brightness, with physical 7 x 12 mm LED spacing accounted for.

Password verification reuses the HMAC inner/outer SHA-256 pad states via PSA
hash cloning, avoiding repeated pad hashing in every PBKDF2 round. Periodic
bounded yields replace running the entire derivation at idle priority. The
100,000-round PBKDF2-HMAC-SHA256 output and NVS layout are unchanged; saved
passwords, rate limits, sessions and CSRF checks remain compatible. Native
checks include independent known-answer vectors and stored-verifier login.
Live login speedup has not yet been measured after installation.

Validation: 496 firmware tests passed (two existing skips), native export,
targeted Dart analysis and ESP32-S3 PlatformIO build passed. Physical animation
remains 30 FPS.

## Previous OTA Progress Release

Version `1792652404748` redraws both corner alert silhouettes pointing straight
down: a solid delta-wing drone and a slim missile with short mid-wings and tail
stabilizers. Both are designed for the physical 7 x 12 mm LED pitch and retain
their existing corner locations, alert colors and brightness.

The OTA indicator no longer lights the empty perimeter. Its moving ribbon stays,
while newly filled LEDs rise linearly over 180 ms with fractional edge coverage.
Progress still represents successfully written bytes, capped at 99 percent;
verified green completion remains immediate. Rendering is restricted to the
existing flash-safe windows, so flash operations can hold the last frame.
Physical output remains 30 FPS. Settings, passwords and agent statistics are
preserved; no live installation or hardware appearance is claimed here.

Validation: 493 firmware tests passed (two existing skips), native export,
targeted Dart analysis and ESP32-S3 PlatformIO build passed.

## Previous Drone Silhouette Release

Version `1792593593246` redraws the yellow drone as a solid delta/flying-wing
silhouette with a short projecting nose, matching the supplied visual reference.
The bitmap is drawn directly for the physical 7 x 12 mm LED pitch and retains
its 13 x 8 corner region and inward/downward orientation. The rocket, colors,
brightness, air-alert state logic and physical 30 FPS output are unchanged.
Native checks cover the solid wing, mirroring and foreground/background behavior;
the preview was reviewed at the real LED spacing. Physical appearance is not yet
verified after installation.

Validation: 488 firmware tests passed (two existing skips), native export,
targeted Dart analysis and ESP32-S3 PlatformIO build passed.

## Previous Telegram Reliability Release

Version `1792590550056` reduces stack/internal-heap pressure during Telegram
polling and live preview. The preview worker no longer puts the full controller
snapshot on its small stack; `/status` uses PSRAM for its bounded 16 KiB body.
TLS certificate/hostname checks and TLS allocator policy are unchanged. The last
failed poll's TLS codes, timing and pre-handshake internal-memory/UTC samples
remain available under authenticated `air_alert.last_failure` through later
successful polls, until reboot. Poll-worker stack margin is also exposed.

The observed Telegram post 25582 is correctly classified as Yellow. Live HTTPS
had recovered and accepted the subsequent all-clear, but the earlier failure's
exact TLS code was lost; this release does not claim a confirmed historical root
cause. Active warnings remain retained on connection loss, with no inferred
all-clear. Passwords, settings, agents, artwork and 30 FPS remain unchanged.

Validation: 488 firmware tests passed (two existing skips), current Telegram HTML
fixture parsing, native export, targeted Dart analysis and ESP32-S3 build passed.

## Previous Web Password Release

Version `1792580756571` adds password protection for all browser pages, diagnostics,
preview frames and management actions. On the first visit, set the password at
`/login`; there is no default password. Only a salted PBKDF2-HMAC-SHA256 credential
is saved in separate NVS storage, after renderer/preview flash exclusion. Storage
errors fail closed; password changes do not erase Wi-Fi, agents or statistics.
Up to four random HttpOnly/SameSite browser sessions expire after eight hours.
Changing the password or signing out revokes sessions and preview streams.
Origin/form-token checks and bounded retry backoff protect browser mutations.

The existing LAN-agent telemetry/discovery and signed update transport remain
compatible; they do not use this browser password. HTTP is not encrypted: use a
trusted LAN, do not reuse an account password and do not expose this port publicly.
Forgotten passwords require local USB servicing. Physical animation stays at 30 FPS.

Validation: 477 firmware tests passed (two existing skips), including native auth,
storage-failure, CSRF and stream-expiry cases. Native export, targeted Dart analysis
and the ESP32-S3 build passed. Rendered setup/login forms were checked at 390 and
1280 px widths. On-device password entry remains for the owner after OTA.

## Previous Alert Silhouette Release

Version `1792571104322` simplifies the corner air-alert silhouettes for the
physical 7 x 12 mm LED pitch. The yellow drone has distinct swept wings and a
fuselage; the red rocket has a narrow body, pointed nose and rear fins. Both
remain in their existing 13 x 8 corner regions, facing inward/down toward the
pyramid. Colors, brightness, background protection, alert polling and 30 FPS
remain unchanged. Shape-only and mirrored rendering checks cover the new masks.
The preview uses the real LED spacing; physical appearance still needs observation
after the controller receives the update.

Validation: 450 firmware tests passed (two existing skips), including native
corner rendering, mirroring and foreground protection. Native export, targeted
Dart analysis and the ESP32-S3 PlatformIO build passed.

## Previous Telegram Alert Release

Version `1792568086560` switches autonomous air-alert polling to the official
Vinnytsia City Council public Telegram feed, `https://t.me/s/vmroficial`, for
the city rather than the former NEPTUN district source. No token, Telegram
login, running PC or phone is required. Certificate and fixed-host validation
remain enabled. Bounded HTML tokenization reads only original channel posts
and explicit standalone alert/all-clear headlines; red emoji alone do not
identify missile threats. Quoted/forwarded content, news and malformed data
cannot infer all-clear. A three-page total/eight-second job budget and 256 KiB
PSRAM response limit bound recovery work. Message-ID checkpoints reject replay
and survive reboot in separate checksummed NVS storage; active warnings remain
stale but visible when fetching fails. Brightness, schedule, visual indicators,
30 FPS, Wi-Fi and agents are unchanged. The Settings source attribution is updated.

Validation: 450 firmware tests passed (two existing skips), including 16 HTML
parser cases and a live public-page fixture; native ESP export, targeted Dart
analysis and ESP32-S3 PlatformIO build passed. HTML is an undocumented public
presentation feed and can be delayed or changed; this is supplementary
indication, not a replacement for official alerts or sirens. On-device Telegram
polling must be verified after the installed controller receives this OTA.

## Previous OTA Progress Release

Version `1792566856693` adds matrix OTA progress: a clockwise cyan perimeter
fills with successfully written bytes, a moving highlight remains active during
network reads, and the completed border turns green only after image/hash and
boot-partition validation. Each subsequent flash operation revokes animation
and waits for a sequence/epoch-matched synchronous LED completion ACK. Timeout
keeps maintenance sealed and defers cleanup; progress frames read no artwork
or PSRAM. Existing brightness and schedule/manual-off remain authoritative.
The normal animation retains its 30 FPS target. Validation: 419 firmware tests
(two existing skips), native export, targeted Dart analysis and PlatformIO build.
The progress indicator runs on updates performed by this version, not while
older firmware is installing it. Physical OTA animation is not yet observed.

## Previous Quota Recovery Release

Version `1792564692455` adds daytime quota-recovery motion. Fresh same-source
reports returning to 100 percent trigger one 2.6-second return to noon with a
small damped oscillation once the combined minimum reaches 100 percent.
Startup, expired/unknown telemetry and source disappearance never simulate a
reset. Already flying meteors finish first; off/memorial interruptions retain
the sampled sky and maintenance pauses existing motion. Physical output stays
at 30 FPS with unchanged colors and brightness. Validation: 412 firmware tests
(two existing skips), 60 final focused render/motion checks, native export,
targeted Dart analysis and the ESP32-S3 PlatformIO build. A real account-limit
reset has not been injected into the live device.

## Previous NEPTUN TLS Correction

Version `1792501600000` enables ESP-IDF's cross-signed certificate bundle
verification for NEPTUN's Google Trust Services chain. The controller reported
`MBEDTLS_ERR_X509_FATAL_ERROR` before receiving HTTP data with this SDK option
disabled. Trusted CA and hostname checks remain enabled. The PSRAM allocation
and bounded transport diagnostics are retained. PlatformIO build and 410
firmware tests passed (two existing skips). Installed over Wi-Fi on the S3:
NEPTUN returns HTTP 200 with fresh all-clear data and no TLS errors. A manual
yellow test produced RGB (18,13,0) at both drone glyph sample pixels in the
actual transferred frame at brightness 49; the test was stopped afterward.

## Previous TLS Diagnostic Release

Version `1792501365000` adds the ESP-TLS error code, underlying mbedTLS code
and certificate-verification flags to alert diagnostics. The PSRAM change
is installed on the controller, but its HTTPS connection still fails before
receiving an HTTP response; this release collects the precise cause without
weakening certificate verification. PlatformIO build and 91 targeted
state/transport/network tests passed. Further hardware diagnosis is in progress.

## Previous PSRAM Correction

Version `1792500934859` fixes the NEPTUN response buffer competing with TLS
for internal RAM on the real S3 configuration (`SPIRAM_USE_CAPS_ALLOC`, not
generic malloc). The bounded 64 KiB body now explicitly uses PSRAM, leaving
internal memory for certificate-verified HTTPS. TLS resources are released
before cJSON allocations; allocation failure never falls back to consuming
the internal heap. HTTP/parser/deadline limits and retained active warnings
are unchanged. The status API adds failure stage, HTTP status and poll time;
the portal distinguishes memory, DNS, TLS and timeout failures.
Validation: PlatformIO build, native export, 408 firmware tests (two existing
skips) and targeted Dart analysis passed. Native cases check PSRAM capability
flags, allocation failure/recovery, TLS destruction before JSON allocation,
JSON OOM cleanup and failure telemetry. Hardware verification follows OTA.

## Previous Tokenless NEPTUN Release

Version `1792499622473` receives Vinnytskyi district air-alert data directly
from NEPTUN, without a personal API token, running PC, phone or LAN relay.
Certificate-verified HTTPS polling runs on the network core every 15 seconds
after successful requests; errors back off and HTTP 429 respects Retry-After.
The physical matrix remains on GPIO18 at 30 FPS.

Only explicit drone/missile reasons select the existing weapon glyphs. A
verified active alert with an unspecified cause uses a small amber exclamation
mark; unavailable data alone remains silent. Only a complete validated snapshot
covering both district and whole-oblast alerts may clear a warning. Failed
Wi-Fi, DNS, TLS, HTTP, stale-cache and payload checks retain the last active
warning and mark the portal data stale. Schedule and manual-off still apply.

Settings now show the Vinnytskyi district scope, NEPTUN attribution and manual
previews without token fields. Existing enabled settings are preserved; retired
provider-token bytes are erased and persisted empty without resetting Wi-Fi,
agent identities, colors or weekly statistics. NEPTUN is a third-party aggregator,
not a replacement for official air-alert notifications or sirens.

Validation: PlatformIO ESP32-S3 build and native export passed; 402 firmware
tests passed with two existing skips, including the saved live NEPTUN payload.
The 32 parser/transport/state cases, 57 network contract checks, 20 renderer
checks, 57 browser-script checks and 34 filesystem-bundle checks passed.
Targeted Dart analysis is clean. Root/compatibility OTA copies have matching
version, size and SHA-256. Physical installation and soak testing remain
separate on-device checks.

## Previous Quiet Unknown-Data Release

Version `1792494797309` removes the grey/white unknown-data symbol from
the LED matrix. Only yellow/red alert levels and deliberately started
manual previews activate the matrix overlay. Enabling automatic alerts,
waiting for the first response, a missing token or unknown data does not
draw a question mark, corner fill or dark backdrop.

Unknown remains a distinct web/API state, not a fabricated all-clear.
Previously confirmed active warnings still remain active if updates fail;
only an explicit clear, disabling the feature or ending a manual-only test
returns the overlay to its normal 600 ms fade-out. No white transition is
introduced. Polling, schedule, brightness and 30 FPS output are unchanged.
Validation: PlatformIO build, 389 firmware tests (two existing skips),
targeted Dart analysis and native export passed. Inline state/renderer tests
cover silent startup for missing credentials/unknown data, confirmed clear,
retained stale active warnings, and manual test stop/expiry without white
glyphs or residual backdrops. On-device installation remains unverified.

## Previous Inward Rotation Release

Version `1792493328356` keeps alert glyphs in their existing upper-corner
locations and rotates their noses toward the pyramid at the bottom center.
The left glyph points down-right; the right glyph mirrors it and points
down-left. The physical 7x12 mm LED pitch is included in the pre-rasterized
143-degree turn, with 75% size so the silhouettes fit without clipping.
The drone uses 31 lit pixels and the rocket 24, down from 40 and 36.

The 13x8 corner canvases, original sky and pyramid, brightness controls,
halo/foreground rules, 600 ms fade, service-screen fallback and physical
30 FPS output are unchanged. Unknown-data question marks stay upright and
readable rather than being mirrored. No runtime rotation or new allocation
is added to the renderer.
Validation: PlatformIO build, 387 firmware tests (two existing skips),
targeted Dart analysis and native frame inspection passed. Orientation tests
confirm the left nose at (9,6), mirrored right nose at (40,6), unchanged corner
origins and an untouched pyramid. On-device installation remains unverified.

## Previous Enlarged Glyph Release

Version `1792492245939` enlarges alert glyphs to a 13x8 canvas in each
upper corner, including the adjacent dark sky area. The delta-wing drone
now uses 40 lit pixels; the rocket uses 36, with a nose, fuselage, window,
fins and exhaust. Their proportions account for the 7x12 mm LED pitch.

Only the glyph and a bounded one-pixel dark halo are composited, rather than
blanking a rectangular panel. Bright foreground outside the glyph ink is
preserved; ink remains complete when it crosses a cloud. All pixels outside
the upper 13x8 zones remain unchanged. IP/memorial screens retain compact
44-pixel corner status lights instead, protecting their text and artwork.

Global brightness, schedule, manual power, 600 ms return fade, alert-level
semantics and physical 30 FPS output remain unchanged. Validation: PlatformIO
build, 386 firmware tests (two existing skips), 56 browser-script checks,
targeted Dart analysis and native output inspection at 20%/100% brightness
passed. Physical readability and installation remain on-device checks.

## Previous Small Glyph Release

Version `1792491351127` replaces solid corner fill with compact mirrored
pixel-art glyphs: a yellow delta-wing drone for yellow level, a red rocket
for red level and a grey question mark for unknown data. These are symbolic
level labels, not independent confirmation of a weapon type; the web settings
state this explicitly. Provider polling and real-alert/demo priority are unchanged.

Glyphs and their dark backdrop remain strictly inside the existing 44 corner
pixels. The sky and all foreground artwork remain untouched. The last glyph
is retained during the 600 ms clear fade so its body cannot disappear before
the fade finishes. The original corner artwork returns after clear/disable.
Brightness, off/schedule gating and physical 30 FPS output are unchanged.
Validation: PlatformIO build, 384 firmware tests (two existing skips),
56 browser-script checks, targeted Dart analysis, allocation/mask/fade
regressions and native frame inspection passed. Physical appearance and
installation remain separate on-device checks.

## Previous Corner Indicator Release

Version `1792487114081` restores the original day/night scene and moves
air-alert indication entirely into both upper rounded corner regions.
Each corner follows the fixed hemisphere boundary (row widths 7, 5, 4, 3,
2, 1), for 44 indicator pixels total. Yellow/red identify the respective
alert level; grey identifies unknown data, never an all-clear.

The original sky, sun, moon, clouds, stars, pyramid, meteor rendering and
night-blue safeguard are restored without grading or edge recoloring.
Corners transition over 600 ms and return to their original artwork after
all-clear or disabling the feature. Brightness, schedule, manual-off and
maintenance gating remain authoritative. Physical output stays at 30 FPS.

Native full-pipeline comparisons at 20% and 100% brightness confirm that
every output byte outside these corners is identical with and without an
alert across sampled day/night frames. The overlay edits already scaled
GRB only in those corners, with no extra allocation or scene rescaling.
Validation: PlatformIO build, 383 firmware tests (two existing skips),
56 browser-script checks, targeted Dart analysis and native output inspection
passed. On-device installation and physical appearance are separate checks.

## Previous Sky Tint Release

Version `1792486005042` softens the air-alert sky treatment. A 35% color
grade replaces the former opaque tint and removes the absolute brightness
lift. Original sky gradients and darkness remain visible; black stays black.
Warm/bright unmasked artwork is protected in addition to the existing masks.

Each source frame is graded before temporal interpolation, avoiding a color
pop when cloud/object coverage changes. Pale cloud and moon edges adapt only
their estimated background contribution; white cores and foreground detail
remain intact. Background estimation uses a bounded, allocation-free search.
The normal brightness controls, 600 ms interruptible transition, memorial
exclusion and 30 FPS physical output are unchanged.
The legacy blue safeguard is bypassed while alert tinting is active so it
cannot recolor the graded night. A steady 2x2 corner indicator identifies the
alert level when very low brightness quantizes away the subtle sky tint.
Validation: PlatformIO build, 381 firmware tests (two existing skips), Dart
analysis, actual artwork/mask regressions and native render-pipeline snapshots
at 20% and 100% brightness passed. Physical appearance remains a hardware check.

## Previous Air Alert Release

Version `1792484044073` adds optional air-alert sky tinting for Vinnytsia
and its territorial community. Configure it under Settings > Air alert;
obtain a personal API token at https://alerts.in.ua/api-request and enter it
directly in the device's web page, on a trusted LAN only: the local web
interface uses plain HTTP, not HTTPS. The token is stored in a separate local
NVS record, never returned in web status or embedded in this repository.

The controller polls the authenticated alerts.in.ua v2 IoT endpoint every
30 seconds over certificate-verified HTTPS. It checks city UID 155, raion
UID 36 and oblast UID 4. Explicit whole-scope red/yellow warnings cover the
city; partial parent scope is not interpreted as a city warning. Colors
represent the provider's alert levels, not independently detected weapons.
Provider documentation: https://devs.alerts.in.ua/.

Only the moving sky changes color, with a 600 ms transition. Celestial
objects, stars, clouds, pyramid and meteors keep their colors. Physical
output remains at 30 FPS. Schedule and manual matrix-off remain authoritative.
Manual yellow/red previews last 60 seconds and cannot lower a real red alert.
Missing/stale data never fabricates an all-clear: a previous active warning
is retained, otherwise an unknown marker is shown. Freshness expires after
two minutes. During memorial/IP screens a small corner indicator is used.
This is supplementary indication, not a replacement for official warnings.

The bounded network worker runs separately from rendering and coordinates
with flash maintenance. Expiry is latched so old demos and stale clears
cannot revive after the 32-bit uptime wraps. Validation: PlatformIO build, 379 firmware tests
(two existing skips), 56 browser-script checks, targeted Dart analysis and
desktop/mobile UI inspection passed. Live authenticated provider responses
require the owner's token and were not tested as part of this release.

## Previous Night Palette Release

Version `1792419738139` restores the night background palette from before
the last darkening, while retaining the sixteen added stars, faster spin,
two smooth opening oscillations and one closing excursion.

The dark-blue safeguard no longer divides by configured brightness. Eligible
moving background pixels use a fixed raw blue floor of 5, then the normal LED
brightness scaling applies. Thus brightness 51/102/153/204/255 produces blue
PWM levels 1/2/3/4/5 rather than holding the night at a constant visible level.
At settings below 51/255, these very dark pixels can quantize to zero; brightness
zero remains fully off. Black masks, fixed artwork and bright objects are exempt.

Raw artwork caches remain unmodified, and memorial reference matching uses the
same fixed-floor transform. Physical output stays at 30 FPS, with no new heap
allocation or changes to saved settings. Validation covers the PlatformIO
build, Dart analysis, palette preservation and native brightness-response,
idempotency, shutdown-mask and memorial-reference tests.

## Previous Faster Starry Night Release

Version `1792418320059` speeds up the opening spin from 3000 to 2400 ms and
the closing spin from 3400 to 2800 ms. Pyramid movement and the smooth damped
settles retain their timing: two opening oscillations, one closing excursion.
The complete transition now lasts 4000 ms rather than 4600 ms. Renderer,
maintenance, memorial transitions and web status share the updated duration.

The night background uses a darker deep-blue palette. Sixteen new isolated
star positions join the existing artwork, with varied brightness and the
existing independent twinkle effect. The exported full-night frame has 25
star pixels. Exact background matching preserves the moon, sun, clouds,
existing stars, pyramid and full daylight palette.

The minimum visible blue PWM floor remains: at low configured brightness,
the darkest night pixels may already be at the lowest nonzero LED output.
No temporal dithering or new per-frame allocations are introduced.

Validation: ESP32-S3 PlatformIO build, 295 regression tests, targeted Dart
analysis and rendered artwork inspection passed; two existing tests remain
skipped. Physical output stays at 30 FPS and saved settings are unchanged.

## Previous Directional Settle Release

Version `1792417273550` separates opening and closing motion. Opening settles
through two damped oscillations with progressively smaller amplitudes; closing
uses just one excursion. Quintic settle segments match velocity and acceleration
at their joins, removing the hard reversals of the previous short swing.

Both paths retain the 4600 ms total duration, lower-left sky origin and final
quota-dependent position. Their precomputed phase tables are interpolated at
runtime without heap allocations or additional RAM. Settled endpoint switches
select the correct trajectory immediately; interrupted transitions reuse the
retargetable 160 ms direction blend instead of jumping between phase tables.

Validation includes the ESP32-S3 PlatformIO build, Dart analysis, regression
tests and native renderer captures. Tests cover decaying extrema, C2 settle
joins, both directional tables, endpoint switching and memorial interruption.
Physical output remains 30 FPS; colors, brightness and saved settings are intact.

## Previous Night Visibility Release

Version `1792414893985` prevents dark-blue night pixels from disappearing at
low configured brightness. At brightness 51/255, the former blue values 2-4
were truncated to zero by LED PWM scaling. Eligible moving night backgrounds
now retain one visible blue PWM count; black/off pixels, fixed artwork and
bright objects are excluded. Raw artwork and the brightness setting stay intact.
Memorial brightness matching uses the same current-brightness reference.

The single settling swing is shortened from 800 to 400 ms, doubling its peak
return speed while preserving continuous velocity at the joins. Total startup
duration remains 4600 ms; physical output remains 30 FPS. No heap is allocated.

Validation: ESP32-S3 PlatformIO build, 288 regression tests, targeted Dart
analysis and captured native renderer frames passed. Tests include actual LED
PWM output at 20% brightness, closing sky visibility, raw-reference preservation
and the sharper reversible curve. Two existing tests remain skipped.

## Previous Full-Sky Release

Version `1792413003306` preserves the entire authored sky during rotation.
The old lunar-entry black mask is removed: daylight now remains behind the
outgoing sun while night enters, rather than leaving an isolated sun on black.
The pyramid-origin mask is retained only for the initial sky reveal.

Shutdown no longer shrinks or fades the night using a separate radial mask.
A rotating bottom-edge clip lets the final night row leave the viewport before
blanking, while still suppressing the redundant closing sun. Resolution-scaled
edge antialiasing keeps boundary joins continuous on other matrix sizes too.
Configured colors, brightness, 30 FPS, quota mapping and saved settings remain.

Validation: ESP32-S3 PlatformIO build, 287 regression tests, targeted Dart
analysis and native captured frames passed. Tests verify background RGB, not
only celestial bodies, plus last-row exit and multi-size continuity. Two
existing tests remain skipped. Per-pixel work is reduced; no heap is allocated.

## Previous Celestial Departure Release

Version `1792406227615` removes the global sky fade-in/fade-out. After the
pyramid rises, the moving artwork uses its normal contrast; the geometric
origin mask still controls where it appears, rather than dimming the whole sky.

Outgoing sun and moon footprints are protected from the background wipe until
they leave the viewport. The opening sun is composed before direction blending,
so interrupted transitions stay continuous without restoring the redundant
closing sun. Configured brightness, colors, 30 FPS and saved settings are intact.

Validation: ESP32-S3 PlatformIO build, 285 regression tests, targeted Dart
analysis and native frame captures passed. Coverage includes actual-asset
antialiased horizon pixels, no global fade, direction interruptions and C1 mask
boundaries. Two existing tests remain skipped; no additional heap is allocated.

## Previous Pyramid-Origin Release

Version `1792404806928` anchors the first sky pixels beside the pyramid in
the lower-left sector, rather than revealing the whole left edge. A bounded
radial/sector mask follows the physical LED spacing and opens into the existing
day/night orbit without changing the settled animation.

Closing now contracts the lunar sky toward the same pyramid origin and hides
the redundant initial-day pass. A retargetable 160 ms mask blend prevents a
hard flash when an entrance, shutdown or memorial transition is interrupted.
Physical 30 FPS, colors, brightness and persistent settings remain unchanged.

Validation: ESP32-S3 PlatformIO build, 280 regression tests, targeted Dart
analysis and native captured frames passed; two existing tests remain skipped.
Mask geometry is cached per frame, uses no heap, and adds 16 bytes of static RAM.

## Previous Ordered Sky Release

Version `1792402513472` separates the startup sky into ordered day and night
passes. Unfilled areas are black: daylight is hidden during the lunar reveal
and returns only after the full-night position. The continuous trajectory has
no added night-zenith pause. Fixed space corners and the pyramid
remain intact; masking fades away before the unchanged quota-dependent frame.

The spin now flows into one short settling excursion with continuous velocity,
instead of a fast rotation followed by a slow swing. Reverse playback retraces
the same lower-left path, including interrupted memorial transitions.
Palette, brightness, persistent settings and physical 30 FPS remain unchanged.

Validation: ESP32-S3 PlatformIO build, 276 regression tests, targeted Dart
analysis and captured renderer frames passed. Two existing skipped tests remain
excluded, including the optional legacy ESP8266 build. Rendering uses bounded
per-pixel arithmetic and no new allocations.

## Previous Lower-Left Transition Release

Version `1792400561623` removes the memorial's blue background: only the
Ukraine outline, clock, candle and flame remain lit. The main sky transition
now uses a fixed lower-left entry/exit anchor independent of quota, with day
rising first and one settling excursion instead of repeated oscillations.
Reverse playback retraces the same path to the lower-left anchor. The final
sky position still represents the available quota, including night at low quota.
The pyramid-first reveal, subpixel sampling, shared brightness, 30 FPS,
maintenance handshakes and persistent settings remain intact.

Validation: ESP32-S3 PlatformIO build, 184 ESP32-S3 tests, seven curve tests,
exporter tests and targeted Dart analysis passed. Captured renderer frames
confirm lower-left appearance and reverse motion. The updated LUT and
standalone renderer use bounded signed arithmetic and positive cycle wrapping.

## Previous Brightness Matching Release

Version `1792398844425` matches the memorial panel's average weighted RGB
brightness to the current base animation. A uniform palette gain is captured
once from the settled sky, or a validated source-frame fallback, excluding
meteors and global brightness. Entry, exit and replay retain that gain so
twinkling and telemetry cannot cause brightness pumping. The existing global
brightness setting remains live and is applied exactly once by the LED driver.
A bounded low-brightness visibility floor keeps the text from quantizing away.
Normal animation colors, timing, 30 FPS and persistent settings are unchanged.

Validation: ESP32-S3 PlatformIO build, all 184 ESP32-S3 tests and targeted
analysis passed. Coverage includes day/night references, live
dimming, minimum brightness, invalid assets and frozen gain through replay.

## Previous Reverse Transition Release

Version `1792397625522` adds the reverse memorial transition on natural expiry
and early stop: the entire memorial panel slides upward, then the saved sky
reopens along the original entrance curve. Interruptions reverse from the last
displayed position; play during the return changes direction without recapturing
the partially opened sky. The old end fade no longer hides the moving panel.
Power-off takes precedence, persistence pauses the return clock, and automatic
OTA waits until the final restored frame has been transmitted successfully.
The portal reports the return instead of mistaking it for an IP-address screen.
Normal colors, brightness, persistent settings and 30 FPS remain unchanged.

Validation: ESP32-S3 PlatformIO build, 176 ESP32-S3 tests, 49 portal script tests
and targeted Dart analysis passed. Reverse pixels, cancellation, replay, power,
persistence, timer rollover, final-show retry and OTA handshakes are covered.

## Previous Entrance Transition Release

Version `1792396389304` adds the memorial entrance transition. The current sky
closes using the existing shutdown animation, then the entire Ukraine outline,
clock and candle slide down from above with subpixel vertical sampling and
gentle deceleration. The transition remains inside the existing 60-second window.
Cancellation, matrix power-off and maintenance preserve or restore scene state.
Normal animation colors, brightness, stored settings and 30 FPS are unchanged.

Validation: ESP32-S3 PlatformIO build, all 167 ESP32-S3 tests and targeted Dart
analysis passed. Coverage includes fractional quota, interrupted transitions,
short remaining duration, repeated requests and maintenance handshakes.

## Previous Ukraine Outline Release

Version `1792394198807` frames the minute-of-silence clock and candle inside
a blue-and-gold outline of Ukraine, including Crimea. The 50 x 20 composition
accounts for the physical LED spacing: the clock and border remain steady,
while only the small flame moves. Scheduling, persistence, manual controls,
normal-scene colors, brightness and 30 FPS output are unchanged.

Validation: ESP32-S3 PlatformIO build, native exact-pixel/containment and
full-minute continuity tests, scheduler/network tests and targeted analysis.

## Previous Candle Release

Version `1792392780201` adds an optional daily minute of silence at 09:00
Kyiv time. The matrix displays a steady warm `9:00` above a shaded candle
with a gently leaning flame, then returns to its previous scene after 60 seconds.
Meteors pause during the commemoration. Settings include enable/save, manual
preview and stop; the preference survives reboot in a separate NVS record.
The feature is initially disabled. Automatic playback requires synchronized time
and respects matrix power and schedule. Manual preview does not require NTP.

Validation: ESP32-S3 PlatformIO build, native scheduler/network/renderer tests,
portal script tests and web-bundle tests passed. The normal animation remains
30 FPS with unchanged colors, brightness, Wi-Fi, agent and ranking settings.

## Previous Online-First Release

Version `1792157021571` lists connected agents before disconnected agents in
both the management list and overview summary, including initial server-side
rendering. Status polls update ordering without reload. Stable partitioning keeps
relative order inside each group and moves existing DOM nodes only when needed;
unsaved forms, focus/selection, open controls and filters are preserved. Weekly
token ranking remains sorted by tokens, independently of connection state.

Validation: ESP32-S3 PlatformIO build, 32 native network tests, 42 portal script
tests and targeted Dart analysis passed. Browser verification confirmed online
agents first, with no console errors or overflow. Matrix output remains 30 FPS;
animation colors, brightness and persistent settings are unchanged.

## Previous Automatic Roster Release

Version `1792147117597` automatically inserts newly reported agents in the
overview summary and agent management list during the existing status poll.
The new-agent notice and manual list reload are removed. Inert server-rendered
templates reuse existing controls; client-side insertion uses DOM APIs, validates
IDs, preserves unsaved edits and focus, and retains bounded offline history.
Native forms, filters, capability gates and uninstall confirmation are preserved.
Status reports each agent's saved-color mode for newly inserted controls.

Validation: ESP32-S3 PlatformIO build, 31 native network tests, 33 portal script
tests and 34 web-bundle tests passed. Local browser checks confirmed new rows in
both destinations without page reload or console errors. Physical animation,
30 FPS, colors and persisted settings are unchanged. No password is included.

## Previous Overview Release

Version `1792146750418` removes the duplicate overview controls when interactive
device settings are available. Brightness, power and schedule use the same native
forms inside the device-image dialogs; unsupported browsers retain the fallback
controls. Agent activity remains visible below the image.

The shared header no longer repeats the matrix dimensions. Page headings have a
24 px gap below navigation, and the last-update timestamp now sits beside the
connection status instead of beside the page title. Matrix colors, brightness,
30 FPS target and persisted settings are unchanged. No password feature is added.

Validation: ESP32-S3 PlatformIO build, 31 network contract tests and 24 portal
JavaScript tests passed. The release retains the previous filesystem asset
validators, favicon and bounded initial preloader.

## Previous Portal Release

Version `1792141127529` updates the Codex web portal: explicit filesystem asset
validators and conditional responses, quieter background refresh, compact agent
management controls, corrected live counters and form state, and grouped weekly
token totals. A matrix/meteor favicon and a bounded, fail-open initial loader
prevent progressive page rendering without delaying live preview startup.
The loader watchdog is embedded in the first HTML chunk; the remaining assets
continue to be maintained in the filesystem web tree.

No web password feature is included. Physical matrix output remains 30 FPS on
GPIO18, with unchanged animation colors and brightness behavior. Existing NVS
settings, Wi-Fi configuration, agent colors and weekly statistics are preserved
by the normal OTA application update. The signed agent package remains version
`20261016094859`; no account credentials or local statistics are published.

Before publication: ESP32-S3 PlatformIO build and 32 network/asset contract tests
passed. Portal JavaScript: 23 tests passed. This same firmware version was
previously installed locally through USB. Publication does not assert that a
controller has already downloaded or installed the release over Wi-Fi.

## Previous Roster Release

Version `1792135037323` fixes agent roster slot allocation: unused slots are
preferred over offline identities; only a full live table reclaims the oldest
expired entry. The web snapshot also lists missing agents from the persisted
current-week ranking as offline, without creating telemetry or meteor activity.
Historical-only agents can retain and change their saved color. This is not a
permanent agent registry: weekly-only identities expire with the weekly history.

This release includes the locally verified interactive device settings, saved
weekly token ranking, signed keyless agent updates, and remote rename/uninstall
commands. Remote uninstall retains identity, configuration and statistics on the
PC. Management actions require an online compatible agent; legacy telemetry
remains accepted, but a legacy heartbeat does not imply management support.
The bundled signed agent package is version `20261016094859`; publisher private
keys, controller credentials and local user statistics are not distributed.

Validation: 73 native network/preview/stream tests passed, along with the export,
targeted Dart analysis and ESP32-S3 PlatformIO build. Physical output remains
30 FPS on GPIO18. USB installation and the live device version/roster are checked
separately; this release makes no new long-duration stability claim.

## Previous Stream Release

Version `1792049430436` replaces per-frame browser requests with a bounded raw
LFP1 HTTP stream on `/frames`, keeping `/frame` as a compatibility fallback.
One low-priority Core 0 worker owns one async request and a single copied frame;
HTTP page handling stays independent. Streams renew after 30 seconds, skip
duplicate frames, never queue historical frames, and use a one-second per-send
socket timeout (not a total per-frame deadline). Only one streaming viewer is
admitted; other viewers fall back to polling and may re-probe after 30 seconds.

Before persistence, OTA or restart, stream admission is sealed and the worker
must drain before flash work. Clean EOF half-closes only the write side, preserving
queued data; errors shut down both directions before async completion.
HTTPD retains descriptor ownership. Browser parsing accepts arbitrary fragments,
keeps bounded storage and draws only the newest complete frame per read. Pause,
hidden/offscreen pages, malformed packets and a two-second no-frame timeout
abort the stream. Colors, brightness, physical frame/effect data and 30 FPS
matrix output remain unchanged.

Validation: 67 export/network/native preview tests, 29 browser-preview tests,
9 portal tests, 34 web-bundle tests and targeted Dart analysis passed. Includes
23 native stream lifecycle/error cases. Device timing is verified after OTA;
no sustained frame-rate claim is made solely from unit tests.

The initial stream build `1792048698713` reached 13.21 distinct FPS over 45 seconds
but had two truncated connections and a 1.16 s maximum gap. The revised build
relaxes the overly short send timeout and distinguishes graceful renewal from
error shutdown; final device results are recorded after deployment.

Wi-Fi OTA verified on 2026-10-15: version `1792049430436`, web digest
`c11766433bb89e1ec2db90ccd0bfe4a9dc07f722995bab5dba50337efd9de3f5`,
and `Up to date`. A 45.05-second stream test delivered 541 unique frames
(12.01 FPS) over two connections, including normal renewal, with zero truncated
connections or parser errors. Median arrival gap was 63 ms; seven gaps exceeded
250 ms and the largest was 1.531 s. This is an improvement in connection
continuity, not proof of stutter-free playback on the current network.

The user explicitly chose minimum latency over a proposed two-second playback
buffer. No artificial delay or interpolation was added. Desktop and 390px mobile
browser checks confirmed `transport=stream`, changing frame sequences and no
canvas filter. Brightness remains 44/255. Physical renderer/frame/effect hashes
remain unchanged; no LED error or Wi-Fi disconnect was reported during the short
post-update check. The web page and fallback `/frame` stayed available while the
stream was active; a second stream was refused with 503 as designed.

## Lower-Latency Polling Release

Version `1792047118711` adds a soft external shadow to the static body image
only. Canvas and container filters remain absent. Web preview now targets a
66 ms cadence (~15 FPS), with matching demand-only capture throttling. Frame
responses enable TCP_NODELAY best-effort on valid sockets to reduce potential
header/body delayed-ACK stalls. Requests stay sequential, bounded and paused
when hidden. A gain-keyed 256-entry LUT replaces repeated sRGB calculations,
with exhaustive tests proving identical output across all brightness values.
Physical animation renderer, frame/effect data and 30 FPS target are unchanged.

Validation: PlatformIO, targeted Dart analysis, 44 export/network/native preview
tests, 26 browser-script tests and 34 web-bundle tests passed. Desktop/mobile
preview and image-only shadow scope were checked. Before deployment, eight
frame requests took 126-222 ms; actual post-update timing is checked separately.

Wi-Fi OTA verified on 2026-10-15: version `1792047118711`, web digest
`f6799bf956a88ddea3c66c8f11e908b7adede215b1acee661bc93eaa15ad026f`,
and `Up to date`. Brightness remained 44/255; live canvas filter is `none`,
while only the body image has the soft drop shadow. No LED error or Wi-Fi
disconnect was reported in the short post-update verification.

Timing caveat: seven of eight fresh-connection frame reads took 22-63 ms;
one took 228 ms. Two 30-request persistent-connection samples delivered 4.7-6.0
distinct frames/s, with isolated 1.2-1.4 s stalls. A connection-close diagnostic
still stalled. The 15 FPS value is a target, not a demonstrated sustained rate;
typical response latency improved, but network jitter remains unresolved.

## Matte Plastic Highlight Release

Version `1792046508883` adds restrained plastic highlights from a separate CAD
specular pass. Only the positive reflected-light difference is blended into the
body, capped at 12 gray levels before downsampling, with dark creases protected.
Existing soft shadows, fine outlines, geometry, mirroring and silhouette remain.
The 1536 x 1100 PNG is 162,352 bytes; all asset rendering happens offline.
Animation renderer, animation/effect data, preview color encoding and CSS remain
hash-identical. Brightness settings and the 30 FPS target are unchanged.

Validation: PlatformIO build, 20 export/network tests, 24 script tests and 34
web-bundle tests passed; desktop and 390px mobile live previews were checked.
The original private CAD file hash is unchanged.

Wi-Fi OTA verified on 2026-10-15: version `1792046508883`, web digest
`1b24843267a33afbffd7c86982c2b6172dcbbbd739249a55d439d685a803b51c`,
and `Up to date`. The served PNG matches the prepared asset byte-for-byte.
Live preview showed the restrained highlights without a canvas filter; brightness
remained 44/255 and two agents reconnected. No LED error or Wi-Fi disconnect was
reported in this short post-update check; it was not a long stability test.

## Soft Contact Shadow Release

Version `1792046130754` adds subtle, soft contact shadows to the gray device
body. Shadow coverage is derived from the CAD creases, blurred offline and
offset consistently with the light direction. Thin outlines and all silhouette
alpha remain intact; the 1536 x 1100 PNG is 162,865 bytes. No shadow processing
runs on the MCU. Animation renderer, frame/effect data, browser color encoding,
preview CSS and brightness settings are unchanged; target remains 30 FPS.

Validation: PlatformIO build, targeted Dart analysis, 20 export/network tests,
24 script tests and 34 bundle tests passed. Desktop and 390px mobile previews
were visually checked. Animation/preview source and frame hashes are unchanged,
as is the private original CAD file.

Wi-Fi OTA verified on 2026-10-15: version `1792046130754`, web digest
`333347b228b4dd150ccbc11847deb7b01f6f420f9f1dfd23761cad4db02accb4`,
and `Up to date`. The device-served PNG matches the prepared file byte-for-byte.
Its live page shows the new shadows with no canvas filter; brightness remains
44/255 and two agents reconnected. No LED error or Wi-Fi disconnect was reported
during this short post-update verification; this was not a long stability test.

## Soft Outline Release

Version `1792045618143` softens and thins only the gray device body's CAD outlines.
Matching shaded and edged rasters isolate the linework; subpixel thinning and
reduced contrast retain engraved controls without a drawing-like black stroke.
The 1536 x 1100 PNG is 115,906 bytes. Camera, mirroring, aperture alignment and
silhouette alpha are unchanged. Animation renderer, frame data, color encoding,
preview CSS and physical brightness settings are unchanged; target remains 30 FPS.

Validation: PlatformIO build, 20 export/network tests, 24 script tests and 34 web
bundle tests passed. Raster comparison confirmed identical alpha and over one
million unchanged shaded pixels; desktop and 390px mobile views were inspected.
The original CAD remains private and its SHA-256 is unchanged.

Wi-Fi OTA verified on 2026-10-15: version `1792045618143`, web digest
`d1ab24143a88d38d59d3c8b3cb3acda4a190a012aa82dede766bd6deeafa75ed`,
and `Up to date`. The served PNG matched the prepared asset byte-for-byte.
The live page displayed the softer body with an unfiltered, aligned animation;
brightness remained 44/255 and both agents reconnected. No LED error or Wi-Fi
disconnect was reported during this short post-update check, not a soak test.

## Lighter Outlined Body Release

Version `1792044933681` slightly lightens only the gray device render and restores
shaded-with-edges CAD outlines, making the mounting holes, seams and symbols more
readable. The mirrored 1536 x 1100 antialiased PNG is 133,863 bytes. Animation
renderer, animation/effect frame data, browser color encoding and preview CSS
were hash-checked unchanged; no brightness, normalization or palette adjustment
was made. Target frequency remains 30 FPS.

Validation: 344 Flutter tests passed (three optional tests skipped), analysis,
PlatformIO, 24 script tests and 34 bundle tests passed. Raster tests now check
body brightness and dark outline/detail pixels outside the live display area;
the old dark image and an in-memory outline-erased image fail these checks.
Desktop and 390px mobile previews were visually checked with live controller data.

Wi-Fi OTA completed on 2026-10-15. The S3 reported `1792044933681`, web digest
`69e9a3f2f747b971048597a1ad22e9824d5babb190c596702468c448b88aa398`, and `Up to date`.
The device served the matching 133,863-byte PNG with HTTP 200 in 0.62 seconds.
The live page showed lighter gray body details and restored outlines; the canvas
still had no filter. Both active agents reconnected and brightness stayed 44/255.
No LED error or Wi-Fi disconnect was reported in this short verification.

## Mirrored Preview Release

Version `1792043877479` mirrors the device body horizontally and improves its
render quality. Fine CAD tessellation, 4x supersampling and alpha-aware downsampling
produce a 1536 x 1100 grayscale PNG (72,314 bytes). Layout remains in the same
768 x 550 coordinate space. The live matrix follows the mirrored aperture with
a positive-determinant transform, preserving the original animation orientation.
The original CAD remains private and unchanged. MCU animation, GPIO18, agent
handling and the 30 FPS target are unchanged.

Validation: 344 Flutter tests passed (three optional tests skipped), analysis and
the PlatformIO build passed, plus 24 script tests, 34 bundle tests and a raster
check detecting 8,500 partially transparent antialiased edge pixels. Desktop and
390px mobile views were checked; no overflow or aperture mismatch was observed.

Wi-Fi OTA completed on 2026-10-15. The S3 reported version `1792043877479`, web
digest `36b1a66520f57ba5016a208aee98c7976e434a453ff6e37fd9638f8dda06ff92`, and
`Up to date` after boot. Its served PNG matched the prepared file byte-for-byte;
the live page loaded the 1536 x 1100 image and correctly aligned colored canvas.
Both active agents reconnected, brightness 44/255 and the schedule were preserved.
No LED error, Wi-Fi disconnect or additional reset was reported in this short
verification. This is not a long-duration hardware stability test.

## Angled Preview Release

Version `1791988635014` uses a matte-gray angled render of the actual device.
The live colored LED canvas is mapped into the CAD aperture with a measured
affine transform. Physical pixel spacing, centered letterboxing and color encoding
are unchanged. The transparent PNG is 768 x 550 pixels and 16,982 bytes; no 3D
engine, external asset service or original CAD file is included. The original CAD
file was opened read-only and its SHA-256 remained unchanged.

Validation: PlatformIO and analysis passed, 344 Flutter tests passed (three
optional tests skipped), 24 script tests and 34 bundle tests passed. The new
projection regression checks all four aperture corners at 320, 390, 768 and
956px widths. Desktop/mobile live preview was visually checked before publication.
Target output remains 30 FPS with the same renderer and GPIO18 RMT DMA driver.

Wi-Fi OTA completed on 2026-10-14: the device reported `1791988635014`, the
expected web digest `0a3d315109d813618751af36e0fbe43d0faef7dfdf9f133858305d80c4a11bd1`,
and `Up to date` after boot. Its PNG matched the published asset byte-for-byte.
The actual live page showed the aligned gray case and colored matrix. Two real
agents reconnected; brightness and schedule were preserved. No LED error or Wi-Fi
disconnect was reported in this short post-update check. This is not a soak test.

## Filesystem Portal Release

Version `1791985824771` serves the controller portal from LittleFS: actual HTML
templates, CSS, JavaScript and the rendered device PNG. The editable tree is
`esp32-s3/source/web/`. Its verified seed is included in the normal application
OTA image; boot installs it before starting matrix output, then remounts storage
read-only. The two app slots retain separate web directories for rollback.
Existing partition offsets and NVS settings are unchanged. Unknown nonblank
storage is never automatically formatted. No separate filesystem upload is needed.

Validation: PlatformIO build and static analysis passed; 344 Flutter tests passed
(three optional tests skipped), plus 23 browser-script and 34 web-bundle tests.
Native HTML tests include missing and malformed templates. Bundle tests cover
case-sensitive path order on Windows, SHA-256, traversal and size limits.
Power-loss and filesystem-corruption recovery have not been hardware fault-tested.

Installed successfully over Wi-Fi on 2026-10-14. The S3 reported version
`1791985824771`, `web_filesystem=littlefs`, and web digest
`d10c1fdeba993268392ed32dced7a84345604ffeeaa3a656ff66b26658a7d706`.
The post-boot check reported `Up to date`. All three pages, four CSS/JS resources
and the PNG returned HTTP 200; live preview returned changing LFP1 frames.
Brightness 30/255, automatic power, and the disabled weekday 08:30-17:30 schedule
survived. Real agents reconnected. Desktop and 390px mobile layouts were checked.
A short 12-request profile had no failures, 65-231ms status responses, at least
160,496 bytes free internal heap, and 29.18 measured FPS against the 30 FPS target.
No LED errors, Wi-Fi disconnects or extra restarts were observed. This is not
a long-duration or eight-agent hardware acceptance test.

## Previous Device Preview Release

Version `1791984176328` places the live screen inside an actual orthographic
render of `CodexLimiterNewFinal`, embedded as a 24,976-byte PNG in flash. Only
the rendered picture is included, not the original SolidWorks CAD file. No live
3D library or external asset server is needed. The square pixels and physical
vertical spacing retain their aspect ratio inside the case window.

Preview colors now convert linear LED PWM into browser sRGB after optional
global-brightness compensation. Previously those linear values were displayed
directly, making sky and midtones too dark. Paused frames also retain their
colors rather than being artificially dimmed. Physical LED colors, brightness,
frame rate, scene data and the binary snapshot protocol are unchanged.
Validation: 342 tests passed (three optional tests skipped), 14 preview-script
tests passed, existing portal-script tests and analyzer passed. Desktop and mobile
layout were checked with real recorded matrix bytes. PlatformIO build succeeded;
static RAM remains 66,256 bytes. Wi-Fi OTA completed and post-boot status reported
version `1791984176328` / Up to date with both agents reconnected. The PNG served
by the S3 has the same SHA-256 as the committed image; the live browser showed
the animation inside its window with the corrected encoding. Six short status
samples all succeeded, measuring 29.32 FPS at the unchanged 30 FPS target and
minimum sampled free heap of 158,936 bytes. No sampled LED errors, Wi-Fi
disconnects or resets were observed. This is not a long-duration soak test.

## Previous Preview Release

Version `1791981464774` adds an opt-in live matrix canvas on Overview. It reads
actual successful LED frames through the bounded `/frame` endpoint, including
meteors and transitions. Logical mapping, 5 mm square pixels and the 7 mm clear
vertical gap are preserved. Optional canvas brightness compensation does not
change the physical matrix. Preview requests target 10 FPS without overlap and
pause when closed, off-screen or hidden; maintenance/errors use bounded retries.
The renderer never waits on networking and keeps its 30 FPS target. Snapshot
storage is static; total static RAM is 66,256 bytes. Validation: 341 tests passed
(three optional tests skipped), 11 preview-script tests and eight portal-script
tests passed, analyzer clean, PlatformIO build successful.
Cold frame requests yield for at most 60 ms without holding a mutex, so retry
backoff cannot continually outlast the short capture lease. The preceding preview
build was checked on desktop and mobile, with actual changing meteor frames,
correct square-pixel spacing and no horizontal overflow. Forty consecutive binary
frame requests returned complete, advancing 3,024-byte snapshots.

The final version completed Wi-Fi OTA and its post-boot check reported Up to
date. A roughly 32-second streaming check received 109 frames with 107 distinct
images and one request timeout; subsequent requests recovered. The physical
matrix measured 29.23 FPS, with no LED errors, Wi-Fi disconnects or resets in
that check; free heap was 173,328 bytes afterward. Three cold requests separated
by three-second pauses all returned HTTP 200 / 3,024 bytes in 156-219 ms.
Preview cadence is a 10 FPS ceiling, not a guarantee over a variable LAN link.
This short check does not replace a long-duration powered-matrix soak test.

## Previous Portal Release

Version `1791971169630` introduces a Ukrainian controller portal with Overview,
Agents and Settings tabs. It adds visible-only live status with bounded polling,
agent filters, brightness/day presets and downloadable diagnostics. Existing
power, schedule, color, Wi-Fi, restart and GitHub OTA commands remain native POST
forms. Unsaved fields are not replaced by background updates. Rendering retains
the 30 FPS target and subpixel motion; static RAM remains 63,120 bytes.
Validation: 317 tests passed (three optional tests skipped), eight portal-script
tests passed, static analysis and the S3 PlatformIO build passed. Desktop/mobile
layout was checked, including escaped agent names and 12-agent HTML fixtures.
The initial portal version `1791970668113` completed Wi-Fi OTA with both agents
reconnected and settings preserved. Twelve status requests over about 35 seconds
had no failures (maximum latency 278 ms), with 29.37 measured FPS at a target of
30. Six page requests all returned HTTP 200 (60 ms to 1.60 s). No LED errors,
Wi-Fi disconnects or restarts were observed. The current follow-up removes an
irrelevant new-agent notice from Settings. It also completed Wi-Fi OTA: the S3
reported version `1791971169630`, both agents online, working matrix, 175,968
bytes free heap and `Up to date` after its post-boot check. The corrected Settings
page was checked at mobile width with no horizontal overflow or stray notice.
These are short observations, not a long-duration acceptance test.

## Previous Release

Version `1791967990771` adds subpixel meteor, spark and wake rendering and adjacent
sky-frame blending at the existing 30 FPS. It retains the agent-page improvements:
clear status, separate activity
and allowance readings, a compact native color swatch, live HEX readout and
responsive controls. It uses RMT DMA,
render ownership on core 1 and networking on core 0. The portal includes per-agent
activity and meteor colors, one schedule form, brightness, restart and three
Matrix power buttons. Capacity is 12 agent slots, including the requested eight.

The standalone source build uses ESP-IDF's minimal dependency graph with an
explicit LED-driver dependency, avoiding unused LCD components. A fresh build
passed. The previous release was installed over USB; local
rebuilds can differ in SDK linkage/build metadata and are not byte-identical.

The preceding version 1791961274325 was downloaded by S3 directly from GitHub over Wi-Fi, hash-verified,
installed into its OTA slot and booted successfully on 2026-10-14. HTTP returned
the new version; both real agents reconnected, Wi-Fi settings survived and the
post-boot check reported Up to date. No USB flashing was used for this update.
The current application suite passed 316 tests (three optional tests skipped),
including native subpixel math and actual renderer checks. This subpixel release
then completed Wi-Fi OTA on 2026-10-14 and reconnected both real agents. A short
31-second profile measured 29.28 actual FPS against the 30 FPS target, with a
maximum sampled frame time of 33379 us, no sampled LED errors, no restarts and
no Wi-Fi disconnects. Lowest sampled free heap was 131920 bytes during the
post-boot HTTPS manifest check; after it completed, heap returned to about 177 KB.
This short observation is not a long-duration or eight-agent acceptance test.
This is not a completed one-hour PSU/matrix or eight-agent load test, and the
rollback failure path has not been deliberately exercised. Publishing does not
force an update when the controller already has the same version.

No Codex login token, account password or Wi-Fi station credentials are shipped.
The account fingerprint is only a non-secret telemetry routing identifier.
LAN telemetry and the portal must stay on a trusted network.
