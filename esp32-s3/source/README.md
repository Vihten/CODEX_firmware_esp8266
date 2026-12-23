# LED Forge / ESP32-S3 N16R8

This is a separate ESP-IDF firmware target for ESP32-S3-WROOM-1-N16R8:
16 MiB quad flash and 8 MiB octal PSRAM. The firmware repository now publishes
S3 as its primary target; ESP8266 releases remain only in Git history.

## Claude sky correction (2026-11-17)

Claude sunrise and sunset retain the asterisk through the final LED row;
foreground masks protect the complete logo from cloud motion. Daylight coverage
limits the selected Claude tint to the day side. For both services, the night
background is black; stars, moon and foreground effects remain visible. The
post-brightness night-background lift has been removed.
Coverage coefficients are cached without per-frame allocation. Export checks
cover all 201 frames, including fractional horizon samples.

## Fault recovery and memory

The boot-only cJSON allocator uses PSRAM without falling back to the internal
radio/driver reserve. Allocation failure remains an explicit error. Outbound
alert and update TLS jobs are serialized; background handshakes wait while
internal free memory is below 32 KiB or its largest block is below 16 KiB.

Wi-Fi initialization retries failed stages at five-second intervals, reusing the
event loop, attached interfaces and initialized radio. The setup access point
closes after two minutes of stable LAN connectivity when it has no clients. It
reopens on loss of the station connection. Wi-Fi reconnects without erasing
credentials. After 90 seconds offline, station
recovery can restart STA up to three times, at least two minutes apart, while
retaining the setup AP. Ordinary missing-router/authentication/DHCP failures do
not authorize a full reset. Persistent driver faults can queue a controlled
restart after ten minutes. An independent monitor can restart a previously
healthy network owner stalled for five minutes, excluding protected operations.
RTC CRC-protected recovery credit permits at most two automatic restarts until
30 continuous healthy minutes rearm it. Recovery events and counters are exposed
in diagnostics. This cannot repair a power-on failure before firmware executes.

## Token Rankings

When no marketing quota has been verified, the matrix uses an animated black
hole rather than interpreting the default percentage as a full quota. A known
quota becoming stale retains its scene for 15 seconds before entering this state;
fresh data must remain available for two seconds before returning to the quota
scene. The crossfade takes 700 ms and can reverse without a brightness jump.
The shader is fixed-memory, accounts for the physical 7 mm by 12 mm LED pitch,
and uses the shared 27 FPS renderer and brightness. Meteors are suppressed while
the fallback is visible. Startup/IP diagnostics, power sequencing, maintenance,
memorial presentation and air-alert indicators retain their priority. Neither
the fallback nor its transition overwrites the last verified quota value.

Daily reports use `LFD1` for Codex and `LFD2` for Claude Code. Both use
`protocol,account,client,YYYYMMDD,tokens,revision,RGB6,UTF8_NAME_HEX` over UDP
or POST `/agent`. A successfully accepted report receives
`LFD1_RAM_ACK,controller,client,YYYYMMDD,revision` or the matching
`LFD2_RAM_ACK`. These acknowledge volatile RAM acceptance. Equal-revision,
equal-total retries are idempotent, and newer revisions can correct a day's
total to zero. Agents cyclically replay retained reports to repair any data
lost before a flash checkpoint. The controller batches writes at five-minute
intervals and flushes before a requested restart or OTA.

Codex keeps its existing 366-day ledger and NVS layout. Claude retains 28
dates for each of up to 12 agents in a separate PSRAM allocation (under 9 KB,
including its write buffer) and 16 KiB NVS partition in the existing gap
between PHY data and `ota_0`. App-only OTA can register the same range at
runtime on the original partition table. An overlap, unavailable partition,
or corrupt Claude blob leaves the Codex ledger usable.

The agents page shows a Kyiv Monday-to-today weekly ranking with five cells
per row: rank, agent, Codex tokens, Claude tokens, and Codex share. Codex
totals determine rank and share. Rows with only Claude data follow in
descending Claude order with blank rank and share shown as em dashes.
`/status` returns a row for every client with either provider's data. Its
`tokens` and `claude_tokens` fields use JSON null for missing values and
preserve recorded zero. The seven-day chart and the daily history endpoint
use only Codex data. Legacy cumulative reports remain in NVS and are exposed
as `reported_tokens` / `reported_protocol` for diagnostics.
The lifetime transport remains available for historical diagnostics; local logs
are not account billing or a guarantee of complete historical usage.

Agent 20261117160000 embeds its daily ledger in the existing V2 checkpoint, so
weekly totals and returned daily rows share one durable commit. Migration keeps
an exact .pre-dated-weekly.bak, lifetime counters, offsets and deduplication state.
An unknown first cumulative baseline is no longer assigned to its first observed
week. Invalid daily evidence blocks publication instead of emitting inconsistent
weekly/calendar snapshots. Existing lifetime values are not silently reset.

The portal keeps explicit matrix controls and quota cards, uses agent-colored
activity meters and explicit Codex labels, and separates alert tests from saves.
Build dates use PROJECT_BUILD_EPOCH, independently of the increasing OTA ID.

Updated agents send LFT2 snapshots with weekly/lifetime totals and a persistent
monotonic revision. A newer corrected snapshot may reduce an inflated historical
total. Duplicate snapshots do not add tokens or force NVS writes. Once an agent
has reported LFT2, its legacy LFT1 packets cannot restore old inflated values.
Both tables and revision authority share one CRC-protected NVS blob, written
behind the existing renderer/preview maintenance barrier. Existing weekly-only
history is retained on migration; it is never copied into lifetime rankings.

Agent V2 checkpoints rebuild from local logs and preserve the old checkpoint as
`weekly-token-state.json.pre-v2.bak`. Forked sessions seed inherited counters
using lineage/predecessor evidence instead of counting their full first snapshot.
Names, colors, controller discovery settings and account binding are preserved.
The current signing key differs from the historical agent release. Existing
agents must run the new bootstrap archive's update command once to enroll the
current public key; trust is never replaced by an unauthenticated network reply.
After that, the existing signed web-update workflow remains available.

Telegram publication timestamps are distinguished from video-duration `time`
elements. Video posts no longer invalidate an otherwise valid official feed;
forwarded/quoted messages, invalid dates and stale data remain filtered.

## External Illumination

TLS dynamic allocations use the mandatory external PSRAM rather than the
fragmented internal heap. Certificate-chain and hostname checks remain enabled.
A municipal level-change headline with an explicit target updates the active
warning without waiting for an all-clear. A verified edit to the same ID and
publication time may switch yellow/red. It cannot start or clear an alert.
New posts apply on the first successful poll. A same-ID red-to-yellow edit
requires two consecutive readings. Level changes are checkpointed even when
the message ID is unchanged.

Overview provides two independent 0-100 percent PWM channels: GPIO4 for the
first LED pair and GPIO5 for the second. GPIO18 remains the matrix data output.
Hardware LEDC runs at 1 kHz / 10-bit resolution without a PWM task or ISR.
Zero disables a channel; the separate OFF button disables both. Follow-matrix
mode respects the matrix's schedule and manual power state. Disable this option
for independent lighting. OTA and requested restart force both channels off.
In follow-matrix mode, a nonblocking 700 ms PWM fade completes before the matrix
opens. During shutdown the light holds until the closing animation's final black
frame has been transmitted, then fades out over 700 ms. Rapid reversals resume
from the current light level; flash persistence pauses the fade clock. Core 1
owns all PWM writes, with settings delivered through the existing control queue.
Independent mode and the saved channel brightness values are unchanged.

Both GPIOs are driven LOW before boot-time storage/assets/network work. A new
installation starts with both levels zero. Previously saved levels are restored
after boot initialization, subject to follow-matrix state. Initialization or
write failure latches the outputs OFF until reboot; status reports unavailable.
The separate checksummed `exterior` NVS blob is persisted only behind the existing
renderer/preview flash-maintenance acknowledgement. Wi-Fi, passwords, agents and
weekly statistics retain their existing storage layouts.

### Wiring and Gate Drive

Disconnect all power before wiring. For each channel, connect two separate
parallel LED branches, each with its OWN current-limiting resistor:

```text
+5 V ---- LED1 anode -> cathode ---- 37 ohm ----+---- Drain (D)
+5 V ---- LED2 anode -> cathode ---- 37 ohm ----+
                                                   MOSFET
Common DC ground -------------------------------- Source (S)
```

Repeat for LED3/LED4 and the second transistor. The resistor's switched end goes
to Drain, not directly to ground. Join PSU negative, both Sources and ESP32 GND.
Do not run LED load current through a GPIO or the controller's 3.3 V pin. Two
3.2-3.4 V LEDs cannot be connected in series from this 5 V supply. With 37 ohm
per LED and an ideal switch, estimated peak current is 43-49 mA per branch;
0.25 W resistors provide margin. PWM reduces average current, not pulse current.
Do not remove the resistors. The supplied 300 mA rating at 3.3 V is about 1 W,
not 3 W; confirm actual LED ratings before attempting higher current.

IRF520 is NOT specified for full enhancement at ESP32's 3.3 V gate output.
Vishay specifies RDS(on) at VGS=10 V; its 2-4 V threshold is measured at only
250 microamps. A tested LED brightness through a resistor does not establish
reliable 3.3 V gate switching. Prefer a logic-level MOSFET whose RDS(on) is
specified at 2.5/3.3 V, or keep IRF520 with a non-inverting gate driver accepting
3.3 V logic and supplying approximately 10 V gate drive. Never connect that
gate-drive voltage to an ESP32 pin. A separate compatible gate supply is needed
for a 10 V driver; the 5 V LED rail alone does not provide it.

For the driver arrangement: GPIO4/5 -> driver input; driver output -> 100 ohm ->
Gate. Choose a driver that defaults LOW with undervoltage protection, and add a
10 kilohm driver-input-to-ground pulldown. Add 47-100 kilohm Gate-to-Source pulldown on each transistor, even though
firmware initializes LOW: software cannot control pins before reset completes.
For Vishay TO-220 IRF520, viewed from the marked face with legs downward, the
pins are Gate, Drain, Source left-to-right; the metal tab is Drain. Verify the
actual manufacturer's pinout before soldering and do not short both tabs to a
conductive enclosure. Account for the matrix in the shared 5 V / 8 A PSU budget.

Sources: [Vishay IRF520 datasheet](https://www.vishay.com/docs/91017/irf520.pdf),
[Espressif GPIO reference](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-reference/peripherals/gpio.html).

## Quota Recovery Motion

A fresh report from an already live source changing its remaining quota from
below 100 percent to 100 percent triggers recovery once the combined minimum
also reaches 100 percent. First reports, expired sources, unknown quota and
source disappearance do not count as resets. The visible sky returns to noon
with a small damped overshoot over 1.733 seconds, using the existing fractional
frame sampling; the pyramid and brightness remain unchanged. Both Codex and Claude can trigger this dawn. Meteor flights remain independent. Startup, off, memorial and maintenance suppress
new recovery events; an in-progress recovery pauses during maintenance.

## Scheduled memorial

With the matrix on and Kyiv time synchronized, the renderer prepares from
08:59:53. It closes the sky and slides the memorial down from the top over
900 ms, settling at 08:59:58. It reverses the transition before 09:01 so the
previous scene is back at the end of the minute. A late start uses the time
still available. Manual playback uses its own 60-second timer.

## OTA Matrix Progress

During firmware installation the renderer replaces the scene with a clockwise
perimeter indicator: cyan fill tracks successfully written bytes (capped at
99 percent), a short brighter ribbon moves around the otherwise unlit border, and the full
border turns green only after SHA-256, SDK image and boot-partition checks.
New fill LEDs rise linearly over 180 ms, including fractional edge coverage.
Animation advances only in approved network-read windows; a flash-write pause
holds the last frame rather than skipping the fade when rendering resumes.
Verified green completion remains immediate for the final one-frame barrier.
The existing brightness and manual/scheduled off state remain authoritative.

OTA stages up to 128 KiB in PSRAM (falling back to 8 KiB) while the renderer
can animate progress. Each change of displayed progress requires a one-shot
sequence and maintenance epoch ACK after synchronous RMT completion. The
renderer remains parked while the updater writes the staged window to flash
in 4 KiB blocks via internal RAM. Erase and verification may hold the last frame.
After a missing ACK, the updater releases its in-memory handle and keeps
maintenance sealed. A late ACK permits release. If the renderer still cannot
stop after two seconds, the controller restarts without further OTA flash writes.
The OTA cycle has a 300-second budget from the manifest request. Transient
HTTPS connection and header failures get one retry. A broken firmware body
read can trigger up to four reconnects per cycle, waiting up to 30 seconds
for Wi-Fi each time within the original budget. Resume includes staged bytes
and requires HTTP 206 with the exact remaining Content-Range. Power loss or
reset discards progress. Only a complete image with valid framing, SHA-256,
descriptor and SDK checks can be activated. The diagnostic log reports the
last transfer timings and resume count from RTC memory after a warm reboot.
The HTTP server pauses for firmware installation and restarts after renderer release.
A trial image restarts for rollback if a required boot check fails before the
network owner starts. Once the owner starts, its 60-second confirmation window
includes storage and network initialization. It confirms the image after service
health checks and successful persistence.
The new indicator is available for updates performed by this firmware, not
while an older installed version is still downloading it.

## Wiring

- Matrix data: GPIO18, not the NodeMCU label D4.
- Matrix: existing 50 x 20 WS2812 GRB, existing mirrored/serpentine mapping.
- Controller and matrix must share signal ground.
- Power the matrix from its rated external supply, never from a PC USB port.
- Do not connect USB power and the existing common external supply together
  unless the board's power isolation has been verified. Disconnect one first.
- An ESP32-S3 output is still 3.3 V. For the existing 5.1 V matrix and long
  data wire, use a suitable 3.3 V to 5 V logic buffer (for example 74AHCT125),
  short data wiring and appropriate signal conditioning. RMT DMA solves CPU
  timing contention, not marginal electrical signal levels.

GPIO18 avoids bootstrap pins, native USB GPIO19/20, PSRAM-related GPIO35/36/37,
and the usual UART0 GPIO43/44. Verify the particular carrier board exposes it
and has no peripheral attached before connecting.

## Runtime

### Telegram Reliability Diagnostics

The preview worker reads only its required flags under the view mutex; it no
longer copies the full controller/agent/weekly snapshot onto its small stack.
The bounded 16 KiB `/status` response buffer lives in PSRAM, not the internal
heap used by TLS. TLS validation and the TLS allocation policy remain unchanged.

Authenticated `/status` includes `air_alert.last_failure` (or null before the
first failed poll), retained through subsequent successful polls until reboot.
It records failure type, TLS codes/flags, HTTP status, elapsed time, and the
internal free/largest-block and UTC samples taken immediately before TLS setup.
`air_alert.worker_stack_free` reports the polling worker's stack high-water
margin after its first poll. History is fixed-size RAM only and never changes
the real alert state or simulates an all-clear. These measurements diagnose
transient failures; they do not establish the cause of an earlier lost failure.

### Web Password

All browser pages, diagnostics, preview frames and management actions require
a browser session. On the first visit, `/login` asks the owner to set a password
and confirm it. The interface remains locked until the credential has been
committed to NVS. The footer's password/access link opens password change and
sign-out. A reboot invalidates sessions, not the saved password.

Credentials use a random salt and PBKDF2-HMAC-SHA256, not a plaintext password.
The 100,000-round derivation reuses SHA-256 HMAC pad states through a local
software SHA-256 adapter, avoiding per-block access to the shared SHA/AES engine.
The adapter uses the builtin private SHA API in the pinned ESP-IDF 6 / Mbed TLS 4
toolchain; do not update that dependency without rebuilding and verifying vectors.
One dedicated Core 0 worker handles password operations with an 8 KiB static
stack. The HTTP handler hands off an asynchronous request after validation and
returns to serve other requests. One operation can be in flight at a time.
During derivation only, the worker shares priority with Core 0's idle task.
The worker restores its normal priority before taking locks or sending a response.
New background TLS work is deferred while a password operation is admitted.
The output
and credential layout remain compatible with previously saved passwords;
iteration count, session expiry and failed-attempt limits are unchanged.
Login errors leave the form available. JavaScript shows inline errors and the
actual retry countdown; a plain POST receives the same form with an error notice.
Form media-type parsing accepts the browser's URLSearchParams UTF-8 header with
or without a space after the semicolon; the login client explicitly sends the
bare URL-encoded media type for compatibility. Incorrect/ambiguous media types
and unsupported charsets are rejected before password verification.
Password checks and persistence admission exclude each other atomically. The
protected `/health` endpoint includes `auth_check_ms` and `auth_http_stack_free`
to measure real-device latency and HTTP-task stack headroom without credentials.
Checks taking at least three seconds add warning 0x0304 with elapsed milliseconds
and stack headroom only. The request-body deadline is checked after each receive,
including a final chunk arriving late; late bodies never start the KDF.
These changes do not establish the cause of any prior hardware reset; capture
the reset reason and UART panic log if resets recur.
The separate credential record is saved by the network task only after the
existing renderer/preview maintenance acknowledgement. Failed or corrupt reads
do not silently unlock the interface. Password changes preserve Wi-Fi, agent
names/colors and weekly statistics. There is no default or universal password;
a forgotten password requires local USB servicing, not merely RESET.

This is a trusted-LAN HTTP interface, not HTTPS: network observers can still
intercept traffic. Do not expose its port to the Internet, and do not reuse an
account password. First-time setup should be performed on a trusted network.
LAN telemetry, UDP discovery and the signed agent-update transport retain their
existing machine protocol; browser upgrade/rename/uninstall actions are locked.
This password is not authentication for the telemetry protocol itself.

### Filesystem Web Project

The portal is served from a real LittleFS directory tree, not inline C++ HTML,
CSS or JavaScript strings. Editable source lives in `web/`:

```
web/
  assets/css/portal.css
  assets/css/preview.css
  assets/js/portal.js
  assets/js/preview.js
  images/device.webp
  templates/                 HTML layout and reusable server-rendered fragments
    shell/
    overview/
    agent/
    agents/
    schedule/
    settings/
    stats/
    summary/
```

The existing `storage` partition at `0xC30000` is mounted at `/www`.
The active application's files are `/www/ota_0/...` or `/www/ota_1/...`;
the other directory is retained for application rollback. Partition offsets,
Wi-Fi credentials, configuration and agent colors in NVS do not change.

CMake builds `main/web_bundle.bin` from `web/` using `build_web_bundle.py`.
This SHA-256-checked seed travels inside the application OTA image. Before
the renderer receives its first control snapshot, boot verifies the on-disk
files and installs the matching tree if needed. After installation the filesystem
remains writable for `/www/diagnostics`, a rotating CRC-protected diagnostic
archive capped at four 64 KiB segments. Its latest 256 unique records are cached
for bounded HTTP exports. Warning/error batches are written only after the
renderer and preview acknowledge flash maintenance, normally every 30 seconds.
Recorded history survives restarts and power loss. Pending batches can be lost.
Boot markers preserve firmware and reset reason. The archive is outside both
OTA web trees. HTTP streams portal files through bounded buffers;
templates insert escaped controller data and preserve native HTML forms.

Only completely erased storage may be initially formatted. Unknown/corrupt
nonblank storage is not automatically erased; an OTA image unable to prepare
its web tree is rejected in favor of the previous application. An interrupted
initial format can require explicit recovery. Ordinary partial file installation
is retried on the next boot. The tree has no account tokens or Wi-Fi passwords.
No public filesystem editor, upload route or arbitrary path endpoint is exposed.
`/status` reports `web_filesystem` and the verified `web_version` digest.

Edit the source files, rebuild and publish the usual firmware OTA image; no
separate filesystem flashing step or USB connection is needed. Never run a
separate filesystem upload against the live controller while its renderer runs.

Moving meteor bodies, tails, sparks and dissipating wakes use fractional coordinates
and a four-LED coverage filter. Premultiplied color is accumulated in a bounded
renderer-owned 8 KiB layer and composed once against the original stored GRB bytes.
Per-destination sun/moon/cloud contrast, agent colors and brightness limits remain.
Off-screen samples are clipped, not wrapped. Three or more active users can trigger a two-second shower at most once per
45 seconds, within the existing per-user and global caps. The clock compresses
long effect steps without shifting scheduled time or the service handoff.
The handoff uses the same 2.9 s phase and palette curve for a partial eclipse.

While a viewer is connected, preview polling adapts between 36, 72 and 144 ms
according to send time. Only the latest frame is sent. Status and the journal
include render_missed (deadline count) and render_worst_interval_us (maximum
completed-frame spacing over the current second and previous nine seconds).

The S3 exporter retains fractional sky phase during startup/reverse playback and
blends adjacent baked frames before output. Remaining-limit changes settle gradually
between those same frames; stars, moon and cloud brightness use fractional time.
This smooths existing animation, not a new free-drifting cloud simulation. Pyramid
geometry and the original physical row spacing remain unchanged. Output is still
27 FPS output with a 30 Hz authored effect clock. No per-frame heap allocation or networking is added to rendering.

- Core 1: sole owner of scene state and LED output, 27 FPS, priority 4.
- Core 0: sole owner of agents/configuration, Wi-Fi, UDP telemetry, HTTP and OTA,
  priority 3. SDK HTTP task is also pinned to core 0.
- A separate priority-2 task on core 0 fetches the HTTPS manifest and returns a
  copied result through a bounded queue. Slow GitHub requests do not block agent
  heartbeats. This worker does not mutate configuration or write flash.
- RMT DMA transmits LED frames without software masking interrupts for the
  approximately 30 ms required by 1000 serial WS2812 pixels. DMA completion
  yields the scene task; the wire rate itself cannot be made faster in software.
- Animation and effect masks are copied once into PSRAM. LED output and IPC
  buffers remain in internal RAM.
- Latest-state queues replace unsafe cross-core sharing. Commands are bounded.
- NVS writes and OTA require a matching renderer maintenance acknowledgement.
  Already launched meteors finish first; OTA blanks and drains the LED output.
  A matching release acknowledgement is required before requesting a new epoch.
- Capacity is 12 agents, including the requested eight. The existing multi-agent
  meteor limits and pair spacing are retained.
- Both idle tasks remain watchdog monitored. `/health` exposes runtime counters;
  a successful build is not a substitute for a powered-matrix soak test.
- The renderer also subscribes to the task watchdog before starting RMT and
  feeds it from its own loop. A lost DMA completion cannot leave it blocked
  indefinitely without triggering watchdog recovery. Flash core dumps are
  disabled; large flash erases yield so normal parked rendering can feed.

## Controller Portal

### Autonomous Air-Alert Indication

The controller reads `https://t.me/s/vmroficial`, the public feed of Vinnytsia
City Council, directly over certificate-verified HTTPS for the city itself.
No Telegram login, bot token, personal API token,
LAN agent, running PC, phone or user-operated relay is required. Successful
polls are spaced 15 seconds apart; failures back off and HTTP 429 respects
Retry-After. Networking runs on core 0, separate from the 27 FPS renderer.
ESP-IDF cross-signed certificate bundle verification remains enabled.
The full trusted CA bundle and fixed `t.me`
hostname validation remain required; certificate verification is not bypassed.

The bounded 256 KiB response buffer is allocated explicitly in PSRAM, not
internal RAM needed by mbedTLS. TLS resources are released before bounded HTML
tokenization. Municipal jobs have a ten-second budget, city-threat jobs eight seconds and scans at most three
pages, walking backward only when it needs to recover a previous explicit state.
No internal-RAM fallback is attempted if PSRAM allocation fails. The status
object exposes `failure`, `http_status` and `poll_ms` for transport diagnosis.

The Settings page enables the feature and offers bounded manual previews.
Only complete official alert headlines and explicit drone/missile labels select
the existing yellow drone/red rocket;
a verified active alert with an unspecified cause has a separate generic
indicator. A color level alone is not treated as proof of a weapon type.
Only an explicit newer all-clear post may clear a warning. News, quoted or
forwarded messages and red emoji alone are not alert-state evidence. Original
message IDs, not edit times, determine order. A persisted checksummed checkpoint
rejects older pages/events and restores an active warning as stale after reboot.
New event checkpoints use the existing safe maintenance/NVS gate; news-only
head changes are checkpointed at most every five minutes. Wi-Fi, DNS,
TLS, HTTP, payload and rate-limit failures retain the last active warning;
the portal reports missing/stale data separately. Missing alert posts
are never used to infer an all-clear. Schedule and manual matrix-off remain
authoritative, and disabling the feature is an explicit user override.

The old provider's saved enabled preference is retained. Its retired API-token
bytes are cleared in RAM and rewritten empty in the existing NVS record;
Wi-Fi credentials, agent metadata, colors and weekly statistics are unchanged.
City Council/Telegram attribution remains visible beside the controls. The
public HTML feed has no documented delivery/schema guarantee and can be delayed,
unavailable or changed. This supplementary display does not replace official
air-alert notifications or sirens. The former NEPTUN district source is no
longer polled; its JSON decoder remains only as a legacy pure test helper.

The Ukrainian portal has Overview (`/`), Agents (`/agents`) and Settings
(`/settings`) views. Power, brightness and the single weekly schedule stay on
Overview. Agents retain native color controls and add connected/active filters.
Settings contains Wi-Fi, GitHub OTA, diagnostics and confirmed restart.

Inline assets require no CDN or external service. Native POST forms work without
JavaScript. Optional `/status` polling runs every five seconds while visible,
with a six-second deadline, one in-flight request and bounded error backoff.
Polling never overwrites unsaved form inputs. Brightness and day presets only
edit the form until its save button is pressed. FPS is measured from consecutive
frame/uptime counters, not copied from the configured target. Diagnostics can be
downloaded from `/health`; credentials are not included in `/status`.

Overview also contains an opt-in live matrix canvas. `/frame` sends a bounded
24-byte `LFP1` header followed by row-major RGB bytes from successfully transmitted
LED frames. It uses the renderer's actual physical mapping and brightness, not
a separate browser scene. The optional visibility boost only affects the canvas.
The square 5 mm pixels use 7 mm horizontal pitch and 12 mm vertical pitch.
The screen sits inside a static, front-facing PNG rendered read-only from the
user's `CodexLimiterNewFinal.SLDPRT`, not an invented case or a browser 3D viewer.
The 25 KB image is embedded in flash and served by `/device.png`; no SD card,
external image service or original CAD file is needed on the controller.

Preview colors convert linear LED PWM back to sRGB before drawing. The optional
visibility boost first reverses global strip brightness; both modes perform
display encoding. This preserves RGB ordering and does not change physical LED
output, scene grading or per-agent colors. Low-brightness quantization remains
irreversible. Pausing retains the last frame without artificially dimming it.

The renderer captures at most 10 frames/second into a static 3,024-byte buffer
while a browser lease is active, skipping immediately if its mutex is busy.
HTTP copies a complete snapshot, releases the mutex, then sends it. No network
operation blocks the renderer. The client has one in-flight request, pauses when
collapsed, hidden or off-screen, and backs off on maintenance/errors. Capture
leases expire after 1.5 seconds without requests; stale frames are not served.
Cold HTTP requests yield for up to 60 ms for a new frame without holding any
mutex. This prevents retry backoff from continually outlasting a capture lease.
The physical matrix uses a 27 FPS transport target. The preview is not a camera and
cannot report failed LEDs or electrical signal corruption after transmission.

## Build and Export

From the LED Forge repository root:

```powershell
C:\src\flutter\bin\flutter.bat test tool/prepare_esp32s3.dart
C:\Users\Vlad\.platformio\penv\Scripts\platformio.exe run -d build/clock-esp32s3 -e esp32s3
C:\src\flutter\bin\dart.bat run tool/package_esp32s3.dart build/clock-esp32s3 build/clock-esp32s3/release
```

The exporter uses the current clock project and keeps the ESP8266 source assets
unchanged. Each export receives a fresh timestamp version; set `CLOCK_OTA_VERSION`
explicitly only when a reproducible release version is needed. OTA requires that
version to increase. The output contains the complete PlatformIO project, embedded scene
assets and the built app image. Initial installation requires the ESP32-S3
bootloader, partition table and app; use PlatformIO upload with the actual board
port, not a standalone ESP8266 OTA binary.

The new chip cannot inherit the old chip's NVS by itself. Configure Wi-Fi on its
setup portal. Existing agents pin the old controller's identity, not just its
IP. Extract the updated agent archive and run `rebind_to_s3.cmd` on each agent
PC as the Windows user who originally installed it. This explicitly verifies
device EB2198 at 10.0.80.162, preserves local metadata and collector/port settings,
backs up the old endpoint cache, and updates autostart. Do not uninstall first.
Use `rebind_to_s3.cmd -DirectHost CURRENT_IP` if its address has already changed.
Subsequent IP changes keep the new identity and use normal bounded DHCP recovery.
Ethernet and Wi-Fi must be mutually reachable; broadcasts do not cross routers by
default. Colors stored only on the old controller must be selected again on S3.
No account
password or bearer token is embedded in the firmware. Telemetry identity is not
an account login and the LAN telemetry protocol must remain on a trusted network.

The exporter uses committed inputs in `firmware/clock-source/`, so a fresh
application checkout can export the same artwork without ignored local build
files. `CLOCK_PROJECT_PATH` and `CLOCK_RENDERER_SOURCE` can select another matching
pair. For a standalone build of the published clock, use `esp32-s3/source` in the
firmware repository instead:
it includes the rendered C++ scene, artwork, project configuration and dependency
lock. Run `pio run -e esp32s3` there. It does not require Flutter or a saved account.

## OTA Separation

The S3 manifest and uncompressed app image are published in the firmware repository
root and mirrored at `esp32-s3/` for the already installed S3 OTA URL. Keep both
copies identical when publishing. The former ESP8266 artifacts are no longer
active. Never flash the current S3 image onto ESP8266. The packager rejects foreign
chip IDs, descriptors and board manifests. Uploading to GitHub and flashing a
connected device remain separate operations, not part of export.

Each OTA slot is 6 MiB. The app contains its artwork; there is no per-frame file
I/O or separate filesystem update needed. Settings remain in the dedicated NVS
partition when updating the app without erasing flash.

## Local Agent Updates

Windows agents and ESP32-S3 firmware have independent release channels in the
same GitHub repository. The controller follows the ESP32-S3 OTA manifest.
Beginning with Windows agent 20261201130000, controller-managed PCs check
`windows/agent/manifest.json` themselves and verify the publisher signature
and package digest before installation. A Windows-only release can update
`windows/agent/` without rebuilding the ESP32-S3 image. The portal button
requests an immediate agent-side check on the next authenticated poll.

Older PCs can migrate using the embedded signed bootstrap package. To include
that package when exporting firmware, set `CLOCK_AGENT_RELEASE_DIR` to the
signed release directory. Alternatively, extract the Windows bootstrap ZIP
on the PC and run `update_codex_lan_agent.cmd` as its existing Windows user.

Each controller keeps an internal 128-bit channel seed in NVS, generated before
rendering or Wi-Fi starts using an explicitly enabled hardware entropy source.
It is no longer an operator password and is not printed or requested in the UI.
Existing NVS seeds are preserved for compatibility with already enrolled agents.
An NVS read/commit failure disables updates instead of guessing a seed.

First install or update the bootstrap agent archive once on each PC. The agent
automatically enrolls its update channel using its normally discovered, pinned
controller identity and matching account. No setup helper or operator key is
needed. Its per-agent credential is cached privately. The agent needs no inbound
listening port. Request an update with the visible button under that agent's
portal section. Only known online agents with a recent authenticated poll are
eligible. Requests are held in controller memory. An acknowledged check request
means the PC received the instruction. The reported agent version is the
indicator of a completed installation.

Browser requests for a signed agent update require the portal's password session.
Automatic machine enrollment has no operator authentication. HTTP does not encrypt
the channel secret.
Operate only on a trusted, isolated LAN; never expose these routes to the Internet.
Polls and responses use HMAC-SHA256 with a fresh controller boot/window challenge,
fresh agent random suffix and consumed monotonic counter. This is not a defense
against a hostile LAN client obtaining an enrollment secret. Captured polls cannot renew capability after
the challenge window or after reboot. Signed RSA-SHA256 packages, pinned publisher
keys, strict file allowlists and version checks are additionally enforced by the
Windows updater. The publisher private key stays on the publishing PC, outside
the workspace, firmware and archives. Never lose it without planning a manual
trust-key replacement on every enrolled agent.

For the embedded migration path, the controller serves the appropriate signed
manifest and ZIP at the installed updater's original `/agent-update/` URLs.
Eight-file updaters install the migration release first. That release then
requests the ten-file package at `/agent-update-final/`. One operator request
stays active across both stages until the final version is reported or the
request expires. Management endpoints are explicit POST routes.
Capability polling does not change meteor activity, weekly counters or agent
metadata. Update job state is owned by the network task, not the HTTP task.
The Windows updater owns staging, code-only replacement, health confirmation
and rollback; user metadata, endpoint, configuration and weekly ledger are not
package targets.

## Agent Management

The Agents page can rename an agent on its PC or uninstall its executable code
and Startup shortcut. Uninstall always requires explicit confirmation in the UI;
metadata, configuration, endpoint, enrollment and weekly statistics remain for
reinstallation. It does not erase the controller's historical weekly ranking.
Both commands require an online agent advertising fresh management support.
Older agents can still update normally before advertising that capability.

Management uses the existing bounded polling connection, not an inbound PC port
or arbitrary shell command. A poll opts in with `manage=1`, appending exactly
`MANAGE\n1\n` after the existing optional FAILED block in its request MAC text.
An acknowledgment adds `ack=<id>&result=ok|failed` and appends exactly
`ACK\n<id>\n<result>\n`. Unknown acknowledgments after a controller restart are
authenticated no-ops, allowing the agent to clear its old acknowledgment record.

Only pending actions add `action_id`, `action` (`rename` or `uninstall`) and
`name_hex` to the response. The response MAC appends exactly
`ACTION\n<id>\n<action>\n<lowercase UTF-8 name hex>\n`; uninstall has an empty
name. Names are bounded to 48 UTF-8 bytes. Action IDs are boot-randomized safe
integers, not a global monotonic sequence across controller restarts. Queues
expire after ten minutes and never overlap firmware-package updates for that
agent. The PC stores an idempotent command record and also expires pending work.
The UI distinguishes queued, confirmed, failed and expired commands.

After stopping its telemetry worker, an uninstall may acknowledge within its
bounded retry budget even though the agent is no longer considered online.
The controller accepts only the authenticated poll; enrollment and new command
requests still require an online agent. Reinstalling explicitly resets the local
uninstall command record without deleting user data.

Browser rename/uninstall and signed-update requests require the portal password
session. Machine telemetry and enrollment remain separate LAN protocols.
Do not expose the controller HTTP server to the Internet.

## Weekly Agent Tokens

The Agents page ranks up to 12 agent IDs by reported input plus output tokens
for the current Monday-Sunday week in Kyiv time. Cached input is a subset of
input, not added a second time. These are local Codex session counters, not an
account billing report. Agents without the updated reporter do not contribute.

Updated agents send an additional bounded datagram over the existing transport:
`LFT1,ACCOUNT_HEX,CLIENT_HEX,YYYYMMDD,TOKENS,RGB6,UTF8_NAME_HEX`.
The date is the Monday of the week. The controller requires its NTP-synchronized
current week and matching account fingerprint. It acknowledges with
`LFT1_ACK,CONTROLLER_HEX,CLIENT_HEX`. This report never refreshes meteor activity.
Repeated or lower cumulative totals cannot inflate or reduce an agent's total.
Old-week and future-week reports are rejected. Full tables never evict another
agent's weekly contribution. The LAN protocol is unauthenticated; use a trusted
network and do not expose it to the Internet.

A separate checksummed NVS blob (`weekly_tokens`) preserves the leaderboard
without altering the Wi-Fi/settings schema. Checkpoints occur every five minutes
and before a requested restart or OTA, behind the existing renderer/preview
maintenance gate. Abrupt power loss can lose the most recent checkpoint interval;
the next cumulative report from each updated agent restores its current total.
Without those agents reconnecting, only the last committed totals are available.
Rollover waits for valid controller time. A backward clock correction does not
roll the stored week backward. The portal distinguishes pending data from a
failed persistence attempt; failed commits are retried, not marked saved.

## Passive Buzzer

An AZ-14M40 piezo transducer connects from GPIO6 through a 330 ohm series
resistor to its positive terminal; its negative terminal connects to GND.
Do not connect this GPIO circuit to 5 V or substitute a low-resistance magnetic
buzzer. Settings provides an authenticated, CSRF-protected POST `/buzzer-test`
action: one 4 kHz, 250 ms test tone. No automatic alert sounds are enabled.
Settings also provides relative volume 0-100% (0 is silent), saved separately
in the NVS `buzzer_volume` key after a short debounce and the existing flash
maintenance barrier. Failed saves are reported and retried before OTA/restart.
PWM duty varies from 0 to 50%; loudness is nonlinear and is not calibrated in dB.
The network owner services its deadline without sleeping or creating a task.
LEDC timer 1/channel 2 are separate from external-light timer 0/channels 0 and 1.
The output starts LOW, rejects overlapping tones, and stops during maintenance
or restart. Changing volume does not start a sound or modify other settings.

## In-place Web Commands

With JavaScript enabled, control forms submit same-origin URL-encoded POSTs
with `__async=1`. An authenticated accepted request returns HTTP 202 and
`{"accepted":true}` without navigating or replacing the page. This confirms
queue submission, not successful flash persistence or an agent acknowledgment.
Status polling supplies the applied settings and persistence/action state.
Identical in-flight submissions are suppressed. Each form retains at most one
latest distinct user-submitted action and sends it after the current request;
authentication failures discard that queued action rather than replaying it.
Plain control forms keep HTTP 303 as a fallback. Login has its own retryable
JSON/form flow; authentication and same-origin protections remain enforced.

## Hardware Acceptance

After initial USB installation, switch safely to the normal external supply.
Check that startup stays dark until the requested IP or scene entrance, then verify colors and
mapping, agent discovery and all eight-agent load levels. Run at least a one-hour
30 FPS test while refreshing the web portal and sending telemetry. Check uptime,
free internal heap, largest block, frame deadline misses and LED errors. Test
schedule transitions and a subsequent S3 OTA with automatic rollback available.
Do not claim hardware stability until these checks pass on the actual S3 board.


## Output power and portal hardening (2026-11-17)

Every final output frame, including OTA and IP screens, is subject to an integer
current estimate. The 8,000 mA supply budget reserves 800 mA headroom, 500 mA
for the controller, 250 mA for four external 37-ohm LED branches, and 1 mA idle
per matrix pixel. Dynamic RGB uses a conservative 20 mA per full-scale channel.
For 1,000 pixels the dynamic matrix allowance is 5,450 mA. Current limiting
scales only the driver copy, never compounds on staged pixels, and overrides
visibility floors. This is a model; verify actual consumption with an ammeter.
Gamma 2.0 for every visible frame is normalized to the configured brightness and stays continuous
through black-hole/memorial blends. Night background is black for both services;
no post-brightness background lift is applied.

Exhausted-provider lower-edge marks have been removed. When one fresh known
quota is zero and the other is positive, rotation repeatedly shows the zero
provider as night for 60 seconds and the positive provider for the configured
interval. Two positive providers use the configured interval each; two zero
providers keep night without unnecessary identity switching. Unknown/stale zero
is never treated as fresh exhaustion. Provider tint and quota position continue
to share the existing interruptible transition. Rotation uses fixed memory and
bounded elapsed-time catch-up, including millis wrap.

Overview exposes each provider's reset timestamp, data age, and stale state.
Supplemental `LFR1,account,client,provider,quotaAccount,resetEpoch,ageSeconds`
metadata never refreshes a quota sample or changes its eligibility. The Claude
weekly balance uses LFC2 and its reset metadata uses the claude-weekly provider
tag. Both the controller and at least one quota-reporting agent must be upgraded
before Claude weekly data is shown. Codex keeps its existing wire format. Metadata
must match the filtered balance's source; it cannot borrow a newer candidate's
reset time while an upward adjustment is still being confirmed.

Public assets are gzip-compressed when useful and use representation-specific
ETags. Exact content revisions in URLs enable immutable caching; private pages
and APIs remain uncached. Main pages apply CSP with a hash for the inline boot
script and deny framing. Session expiry stops polling/preview/queued actions;
failed saves release form synchronization unless the user has made a newer edit.
The loader reveals at DOM-ready rather than waiting for the device image.

See `main/network/README.md` and `portal/README.md` for private network modules
and deterministic JavaScript assembly. Shared UI strings live in
`portal/messages.uk.json`; the generator emits both JS and C++ constants.


## Quota-first portal layout (2026-11-17)

Overview presents separate Codex and Claude quota cards with remaining percentage,
provider-colored bars, reset countdown/data age, and the active-service marker.
Unknown balances retain an em dash and one shared actionable agent notice; stale
known balances remain visible with their age and stale label.

Power and brightness forms are visible above the preview. Explicit Schedule and
Lighting links open the original forms in a dialog when supported; native anchors
and inline forms remain usable without JavaScript. Casing hotspots are additional
shortcuts. Phones start with the preview collapsed and lazily load the housing
image; desktop preview is limited to 680 CSS pixels. Overview lists three agents.

The compact header uses a connection indicator, with automatic polling retained.
Session expiry closes an open settings dialog, restores the moved form, focuses
one shared login banner, and prevents reopening settings until login. Polling,
preview streams and queued commands stop on expiry.

Settings groups open independently. Appearance submits both sky colors and the
rotation interval through one validated `/sky-colors` command, with atomic owner-
task application and the existing NVS persistence group. Color-only legacy POSTs
and `/quota-rotation` remain compatible. Test actions use secondary styling.

The Agents page puts connections first and provides native anchors to connections,
ranking, and token history. No extra HTTP routes, sockets or per-frame allocations
are introduced by this layout.
