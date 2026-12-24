SCROLL-RENDER-01: application-owned scrolling

References: https://github.com/gwitko/conduit_vt/blob/fc367a1d02405b635fb426ed619abeb2b3e6a3f3/lib/src/ui/scroll_handler.dart and https://github.com/zond/andssh/blob/main/lib/screens/terminal_page.dart. Independently implemented using existing xterm mouseInput API; no dependency or upstream source file copied. No arrow-key fallback to avoid changing shell input. Archive and selection remain local. PTY resize and actual tmux mouse configuration require device verification.
