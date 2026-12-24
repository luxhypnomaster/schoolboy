# SCROLL-RENDER-02 R2

Wheel ownership: local scrollback while away from live bottom; remote mouse wheel in live mouse-reporting mode; alternate buffer without mouse reporting requests tmux history once per downward gesture, only for a tmux profile. No arrow-key emulation.

tmux capture-pane can recover retained pane history, not text already overwritten inside an application's own alternate screen. The audit's tmux 3.4 experiment confirmed this. Adding -a cannot restore overwritten rows. Full TUI transcript requires the remote application's own scrolling (mouse reporting), its native transcript/export, or a separately designed capture starting before output. Recording raw PTY bytes alone does not reconstruct semantic history reliably. No Linux or transport changes here.

Device acceptance: check mouse on/off, split panes, held pinch then drag, explicit history-to-live, and numeric SKL-DIAG scroll events. A genuinely missing pointer event is indistinguishable from a held pointer in general: first pinch release or cancel clears both IDs; a third/duplicate or stale (>2 s) new touch resets tracking. No global mouse configuration changes.
