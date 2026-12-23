# Scroll: connection boundary (stage 1)

The current core remains in its existing files. Do not move all code into
packages during recovery. The entry points and IPC are unchanged.
`scripts/check-scroll-core.py BASE HEAD` rejects changes to protected paths,
including deletion and rename. Other features must not change these paths
without the integrator's explicit decision; for authorized connection work
use `--allow-core`. Scope is conservative while UI and services are mixed. In particular home.dart,
terminal_tab.dart and the Android Activity bridge are temporarily shared
protected paths: history or overlay changes to those files must be brought
through integration until the responsibilities are extracted.

The pull-request check targets main and integration/scroll-next. It does not
build or publish APKs. Once installed on the target branch, it reads the
trusted target revision's guard script. For a reviewed connection change,
the maintainer may apply the label connection-core-approved to an internal
module/connection/* or integration/* PR. Guard maintenance requires a separate
connection-guard-approved label. Do not carry approval labels forward to
unreviewed revisions. Require the scope check, PR review and dismissal of
stale reviews in GitHub branch rules before treating this policy as enforced.
Direct writes are not prevented by this script alone.

Keep connection fixes in independently revertible commits. To undo a module
fix, revert the specific commit on a recovery/integration branch; rebuild
and test the combined candidate. Never restore all of main or overwrite
user profiles/keys. For later extraction of packages, record exact commits
for every module in the build manifest.

Functional gate for recovery: with VPN, connect from the manual menu using
a known working key, then scan fresh QR codes for Schoolboy and Student,
disconnect and reconnect with the saved identities. Existing profiles and
keys must survive. Verify usable PTY/tmux, no silent or indefinite wait,
and actionable failure if the intended identity is unavailable.
