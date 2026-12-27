# STUDENT-LIFECYCLE-02 / R7
Status: candidate; do not install before CI success. CI tests are fixtures,
not evidence of acceptance on the actual laptop and Android client.

## Update
Download the **student-lifecycle-02-x86_64** artifact from the successful
workflow of the exact approved commit. Extract into a directory; run
`sha256sum --strict -c SHA256SUMS`, then `sudo bash install-universal.sh`.
No model download, account recreation, SSH key rotation, or Android APK.
The package includes the independent Student pairing binary, not a replacement
for the existing Schoolboy pairing binary. The existing active permanent Iroh
service is not restarted by the installer. Existing agent and model data stay.

The installer prints a root-owned backup directory for previous binaries,
desktop entry and icon. For rollback, restore those files from the printed
backup with ownership and modes preserved; restore the corresponding existing
desktop shortcuts from the desktop user's
`~/.local/share/student/shortcut-backups`. Do not restore or delete authorized_keys,
Iroh identity, model files or PI session data. New helper files may remain unused.

## Acceptance matrix

| ID | Procedure | Evidence required |
| --- | --- | --- |
| SL-T01 | Start from launcher after update | PI responds to a command |
| SL-T02 | Start twice | same session and PID, preserved work |
| SL-T03 | Existing Iroh, no tmux | start succeeds; endpoint unchanged |
| SL-T04 | PI crashes | bounded recovery and exit code in diagnostic |
| SL-T05 | Kill Student tmux | watcher recreates one session |
| SL-T06 | Empty terminal history | interactive SSH works |
| SL-T07 | Large history | interactive SSH works; measure latency |
| SL-T08 | Connect and immediately send command | no history gate |
| SL-T09 | Disconnect/reconnect | same live session |
| SL-T10 | Explicit stop | no watchdog restart |
| SL-T11 | Full stop | Student alias absent from ollama ps; Schoolboy intact |
| SL-T12 | Start again | same profile, one session |
| SL-T13 | Initial QR | successful SSH authentication |
| SL-T14 | Same key | no duplicate |
| SL-T15 | Reinstalled Scroll | new key appended, first key retained |
| SL-T16 | Second phone | both authenticate independently |
| SL-T17 | Missing authorized_keys on test account | file recreated, mode 0600 |
| SL-T18 | Both agents | independent accounts, sessions and endpoints |
| SL-T19 | Wrong/expired token | no new key; no SSH access |
| SL-T20 | Prior fixes | sudo prompt, icon, identity and transport intact |
| SL-T21 | Repeat installation | no reset, no keys removed |
| SL-T22 | Measure old/new start and connect | actual timings on same hardware |
| SL-T23 | Large display | 120 x 60 requested |
| SL-T24 | Small display | maximized per-window |
| SL-T25 | Scan full QR | visible without scrolling |
| SL-T26 | Desktop/menu icons | both open same launcher |
| SL-T27 | Terminal preferences | unchanged |
| SL-T28 | Scan after 300 s but before 900 s | registration succeeds |
| SL-T29 | Scan after expiry | no registration |
| SL-T30 | Shared terminal wrapper | Schoolboy launch option works |
| SL-T31 | Repeat update | icon, window, keys and runtime retained |

Automated fixtures cover registration/idempotency/revocation, permissions,
symlink refusal, timeout configuration, window argument selection, lifecycle
and installer regression. Real Iroh test exercises unauthorized request
rejection and registration; elapsed 300/900-second device tests still required.
The launcher verifies the presence of the actual PI process in its tmux pane,
not that the PI UI has accepted a model prompt. No claim is made about
Android history latency or on-device readiness before physical acceptance.
The precise original PI failure remains unconfirmed without device logs.
