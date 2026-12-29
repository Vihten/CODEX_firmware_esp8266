# Windows chat mailbox v2

The tray and background worker share the signed-in user's mailbox at
`%LOCALAPPDATA%\CodexLanAgent\chat`. The tray accepts `-MailboxRoot` for an
isolated session. Publish complete UTF-8 JSON using an atomic move or
replacement in the destination directory. Readers ignore temporary files.

| Path | Writer | Contract |
| --- | --- | --- |
| `roster.json` | Worker | Local `self_id`, public `self_fingerprint`, verified `agents`, and discovered `candidates`. A verified PC row carries its ID, trusted name, fingerprint, and online state. |
| `trusted/<ID>.json` | Tray | Immutable, user-approved `id`, `name`, and SHA-256 `fingerprint`. Each side verifies the other independently. |
| `outbox/<uuid>.json` | Tray | Original `id`, `recipient_ids`, and `text`. The UI normalizes newlines to LF and enforces the 512-byte UTF-8 limit. |
| `deliveries/<uuid>.json` | Worker | Draft digest, queue time, and per-recipient `targets` with `id` and `state`. States are `pending`, `delivered`, `failed`, and `uncertain`. |
| `board-attempts/<uuid>.json` | Board worker | Independent progress for an explicitly selected board. The peer worker merges the board result into the delivery journal. |
| `inbox/<uuid>.json` | Peer receiver | Durable message containing its UUID, sender ID, trusted sender name, sender fingerprint, and text. Receipt follows durable storage. |
| `seen/<uuid>.json` | Tray | Original inbox record moved after display. The receiver consults both directories when handling a retry. |
| `failed/<uuid>.json` | Worker | Original draft retained when one or more deliveries failed or became uncertain. The delivery journal identifies recipients that already received it. |

New file drafts refer to sender-local source paths. The worker records the tree,
sizes and modification times in a local manifest and reads the originals during
transfer. Only relative names, file metadata, captions and content cross the
authenticated connection. A FILE2 or FILE3 receiver keeps partial data for reconnects,
checks available disk space and verifies SHA-256 before publishing the received
item(s) below Windows Downloads/Офісний чат. A receipt lists its local paths in
`attachments` and exposes its first root as `attachment`.

FILE1 sends one file and its precomputed SHA-256 over the mutually authenticated
connection. Updated peers stream a nonnegative 64-bit byte count in 64 KiB
chunks. FILE1, FILE2 and FILE3 accept files without a configured size cap. Before
FILE1_READY the receiver checks free space in the destination and reserves the
remaining bytes alongside active batch receives. Insufficient space returns
`remote-space`. A stalled FILE1 connection closes after 30 seconds without
progress. A partial upload is removed and a retry streams it from the beginning.

Older FILE1 receivers accept up to and including 100 MiB. For a larger valid
single-file offer, their authenticated pre-READY `FILE1_ERROR` with reason
`remote-rejected` maps to the sender status `peer-update-required`. The sender
also recognizes the earliest receivers when an authenticated peer with no known
capabilities closes both INFO2 and INFO1 probes without replying. Only for
those peers does an empty reply to a large offer indicate an update is required.
An unexpected EOF from a modern receiver remains retryable as `connection-lost`.
The sender writes payload bytes only after READY. An updated receiver recovering a renamed
file larger than 100 MiB may send `FILE1_VERIFYING` with the same peer IDs and
UUID while checking the saved digest before its final receipt. Folders and
multiple items still require FILE2 or FILE3 and report `legacy-unsupported` on fallback.

FILE3 uses the same authenticated peer channel and durable chat message as FILE2.
A pinned signed DROP3 capability expires in 45 seconds. For oversized legacy
manifests, a direct INFO3 exchange checks support before rejecting the offer.
After PAGES, send up to 512 entries per page, at most 32,768 entries and
16 MiB of metadata in total. Paths remain local to the sender. After READY or
RESUME, transfer up to 128 small files together in a 1 MiB window. Only use
DEFLATE for recognized text payloads saving at least one eighth. Limit inflation
to the declared plaintext byte count. Check saved packs before retransmitting.
Large files use 4 MiB blocks with SHA-256, individual repairs and a final
whole-file digest. A bounded sender cache keeps up to eight interrupted hash
states in memory. Restarting discards the cache and rechecks retained bytes.
The recipient reserves outstanding bytes plus 64 MiB of headroom. ACK follows
the atomic move and durable inbox record. Media caching is best effort after ACK.

A pause marker is scoped to the outgoing message UUID and recipient. Pausing
closes that stream but leaves the queue, destination pin and receiver stage
intact. A valid late receipt takes precedence. Chat bubbles own transfer status
and controls. Explorer and screen edges only select attachments for the same
chat flow. No additional server, board dependency or transfer window is used.

Peer IDs are eight uppercase hexadecimal characters. Message IDs are lowercase
hyphenated UUIDs. A worker rejects self-delivery and duplicate recipients.
Discovery supplies candidates. Only pinned recipients can receive data.
The optional known-only marker disables new automatic bindings. A verified
key rotation can update an established pin. See [Office chat](OFFICE_CHAT.md) for the reimage procedure.

The messenger identifies conversations by peer ID, `all` for office broadcasts,
and `board` for display-only messages. A direct conversation can also include
the board as a delivery target. Explicit broadcasts use fresh random UUIDs
with the application UUIDv8 field `8a11`. Older peers carry these IDs unchanged.
An incoming legacy message with no group marker appears under its sender.
Opening a notification and reading a message have separate receipts. The
unread badge and conversation counts use the local read markers.

The board recipient has ID `board`. Board pairing uses the confirmed telemetry
endpoint and a separate per-user key. The tray displays the PC ID and key on
request and opens the controller approval page with only the client ID in its
URL. Board HTTP runs independently of direct peer delivery. Legacy
`attempts/<uuid>.json` records yield uncertain results so an upgrade does not
silently replay previously attempted messages.

The signed web package carries peer code inside `agent_chat_ipc.ps1`. The
editable source loads the adjacent `agent_chat_peer.ps1`. The user-facing tray
remains `agent_chat_ui.ps1` in both layouts.
