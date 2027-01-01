# CONNECTION-AUDIT-01 — connection and archive recovery

Scope: candidate based on integration/scroll-cumulative-030
(c6b4a098cd136bf6fd12ab0e09432716c69ca8ea). Compare with early Scroll
5ab2522c33c7, 0.1.13 (443d37b19ecd) and 0.1.29
(798cadb7ffa4f0bcf1bea45dae0338ac956c54e3). The early commits are
comparison points, not proof of field stability. No APK, no pairing changes.

## Reproducible source findings

| Finding | Evidence | Candidate |
|---|---|---|
| False Live in 0.1.29 | session_service scroll_health ACK used only local SessionState. | CONNECTION-STATE-01 already merged in 0.1.30: SSHClient.ping with 5 s limit; retain and test. |
| Retry hangs with a reused session | home._accept kept the old TerminalTab key when the service returned the same ID; it reset _ready, but the existing tab never sent a new Attach. An asynchronous profile save could also reassert readiness after closure. | Remount on acceptance, require fresh remote check on Scroll reattach and current tab ownership + shell readiness after async save, retry ownership timeout, don't reopen after explicit off. |
| Dead session reused | session_service._handleConnect returned ConnectedEvent for any existing logical ID, even disconnected; disconnect returned early for disconnected state without releasing resources. | Complete old cleanup before allocating a replacement; share cleanup future and pending-connect dedup. |
| Readiness vs sending | terminal_tab.submitScrollDraft gates on ownership + local flags; final service ACK meant only that write was queued. Even between periodic checks a dead SSH could be accepted. | Verify remote health before final write, coalesce concurrent checks, recheck owner/session/draft after await, don't replay automatically. ACK continues to mean local SSH enqueue, not Pi acceptance. |
| Repeated archive status, introduced by 0.1.30 archive | ScrollSessionArchive.flush compared whole xterm frames; tmux clock/status changes appended rows (or changed prefixes) to history.txt. | Query tmux status geometry separately, omit confirmed status rows in alternate-buffer readable projection only. Retain all output.pty bytes, existing files and intentional agent text. Existing duplicated lines are not rewritten. |
| History timeout / stale chunks | sendHistory client.execute timeout did not close a channel opened after the deadline; a new TerminalTab restarted history request IDs from zero. | Close a late channel and use per-mount request sequence; ignore stale SSH stdout/stderr generation. |

## Transport and lifecycle

Rust/Cargo.toml and Cargo.lock have identical blob SHAs in the compared
early, 0.1.13, 0.1.29 and 0.1.30 revisions. Lock contains iroh 1.3.0
and iroh-ssh 0.2.12 at f7e04ea411b198a334d118675de5e015ae527dae.
Dart SSH is dartssh2 4.1.0 at candidate base. The Android service opens an
Iroh bridge to localhost, authenticates SSH, and requests a PTY attached
to existing tmux with ignore-size. Interactive PTY stays distinct from
capture-pane and readable archive. No protocol/dependency changes made.

Timeouts as observed: service startup/ConnectEvent 45 s each; pending
unattached keys-only sessions 60 s; SSH socket connect 15 s (for Iroh
this is loopback, not proof of remote connection); SSH health every 10 s,
5 s remote wait; UI ownership retry 2 s / error 8 s; missed two health
ACKs report disconnected; draft IPC 10 s per part in candidate (final
part includes remote probe). Three background retry delays 2/5/12 s.
History refresh 2 s while following, history channel open 5 s, stream
idle 8 s, done 5 s, UI wait 20 s, cap 4 MiB. PTY replay 256 KiB,
tmux recent 2000 retained rows. No new retry of commands. Authentication
waiting for user is not treated as an SSH failure solely due to inactivity.

VPN: app uses normal Android networking and default/custom Iroh relays.
No explicit network binding or VPN bypass was found in the inspected
bridge/settings. A loopback SSH socket or relay info is not proof of
working remote transport. No observed transport dependency upgrade
explains the regression; actual direct/relay path, VPN policy, keepalive
behavior in mobile sleep and packet loss are not measured here.
Do not declare a VPN regression or tune global network timers without
device evidence. Rust bridge connect has no additional application
deadline beyond UI wait; verify long pending operation and late attach
cleanup under network loss before changing transport cancellation.

Archive: raw PTY recording remains lossless at the file-write level
(subject to storage errors); readable frames are a sampled projection,
not guaranteed complete Pi history. Source status metadata is best effort
and per attachment; if unavailable all rows are kept; dynamic tmux
status changes require reconnect to refresh metadata. The first frame
before metadata can include the status line. The archive writes batches
every 200 ms to disk and pages scan the text file; no performance regression
is asserted without measurement. No transcript deletion or migration.

## Candidate gates

- CI workflow connection-state-regression: Flutter analyze, full Flutter
  tests; existing real SSH/tmux fixtures, plus coalesced remote ping,
  cleanup from disconnected state, raw-vs-readable status projection,
  actual tmux status metadata top/bottom/off.
- Device acceptance (not covered by unit tests): on the same saved profile
  and keys, test without VPN and with the owner's usual VPN; Wi-Fi to mobile
  and back, screen lock 15 min, overlay fold/unfold, host network loss and
  restoration. Observe time-to-ready, selected relay/direct path if available,
  one SSH session, healthy interactive PTY, and reconnection without pairing.
- Send one unique harmless prompt after a link loss, during reconnect, and
  immediately after ready. Record exact acknowledgement and Pi output; if
  receipt lost after write, inspect output rather than automatically retry.
- Capture archive during successive tmux clock ticks and agent output;
  verify new readable data excludes status while output.pty remains intact.
  Existing archive is unchanged. Check no new SSH channels accumulate after
  history timeout. Compare 0.1.13 / 0.1.30 / candidate on identical conditions.

Field PASS requires actual Android + Xubuntu + VPN evidence, not merely CI.
