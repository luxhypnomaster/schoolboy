#!/usr/bin/env python3
"""Reject incidental changes to the Scroll connection boundary."""
import argparse
import subprocess
import sys

# Keep the existing transport, key store, protocol and session code together
# until their interfaces have been separated. Mixed files require core review.
CORE = (
    "rust", "rust_builder", "lib/src/rust",
    "packages/openkeychain_ssh",
    "lib/models/connection_target.dart", "lib/models/connection_type.dart",
    "lib/models/ssh_session_info.dart", "lib/models/tab_kind.dart",
    "lib/services/connection_storage.dart",
    "lib/services/connection_profile_selection.dart",
    "lib/services/identity_selection.dart", "lib/services/key_storage.dart",
    "lib/services/known_hosts.dart", "lib/services/open_keychain.dart",
    "lib/services/open_keychain_storage.dart",
    "lib/services/ssh_authentication.dart", "lib/services/background_session.dart",
    "lib/services/session_service.dart", "lib/services/session_messages.dart",
    "lib/services/settings_storage.dart", "lib/scroll/pairing.dart",
    "lib/screens/connect_screen.dart",
    # These are shared connection/Activity/terminal attachment boundaries.
    # Until extracted, changes to them must pass through integration.
    "lib/main.dart", "lib/scroll/home.dart", "lib/scroll/android_bridge.dart",
    "lib/widgets/terminal_tab.dart",
    "android/app/src/main/AndroidManifest.xml",
    "android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/MainActivity.kt",
    "android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/FgtEngineListener.kt",
    "android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/ScrollLauncherActivity.kt",
    "pubspec.yaml", "pubspec.lock", "flutter_rust_bridge.yaml",
)
GUARD = ("scripts/check-scroll-core.py", ".github/workflows/scroll-core-guard.yml")


def changes(base, head):
    # Three-dot diff: compare the work introduced by the branch, not unrelated
    # changes that landed on its target meanwhile. Disable rename detection so
    # moving/deleting a protected file is also caught.
    raw = subprocess.check_output([
        "git", "diff", "--name-only", "--no-renames", "-z",
        f"{base}...{head}", "--",
    ])
    return [p.decode("utf-8", "surrogateescape") for p in raw.split(b"\0") if p]


def protected(path, rules):
    return any(path == rule or path.startswith(rule + "/") for rule in rules)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", help="trusted target ref or commit")
    parser.add_argument("head", help="candidate ref or commit")
    parser.add_argument("--allow-core", action="store_true",
                        help="explicitly authorized connection or integration work")
    parser.add_argument("--allow-guard", action="store_true",
                        help="explicitly authorized guard maintenance")
    args = parser.parse_args()
    # Resolve refs to commits before passing them to git diff.
    try:
        base, head = [
            subprocess.check_output(
                ["git", "rev-parse", "--verify", "--end-of-options", ref + "^{commit}"],
                text=True,
            ).strip()
            for ref in (args.base, args.head)
        ]
        paths = changes(base, head)
    except subprocess.CalledProcessError:
        print("BLOCKED: unable to inspect Git revisions", file=sys.stderr)
        return 2
    blocked = [p for p in paths if
               (protected(p, CORE) and not args.allow_core) or
               (protected(p, GUARD) and not args.allow_guard)]
    if blocked:
        print("FAIL: protected paths changed:", file=sys.stderr)
        for path in blocked:
            print("  " + path, file=sys.stderr)
        return 1
    print(f"PASS: inspected {len(paths)} changed paths")
    return 0


if __name__ == "__main__":
    sys.exit(main())
