# HISTORY-01 / SCROLL-LIVE-01

Base: integration/scroll-cumulative-028 (43a986bb5b4454b6f8b91906cc0ebcd88e088f65).

The live PTY replay is a 256 KiB raw ANSI ring, not an ordered transcript;
an alternate buffer may have only the visible page. The cumulative base
displays the raw PTY on return from history and does not request current
tmux contents. The earlier watchdog also used a 200-line capture and
dropped its mirror on the next PTY event. Neither is equivalent to history.

For tmux connections, the arrow selects current output (read-only
projection, refreshed every two seconds while expanded and following);
the clock freezes a paginated tmux history snapshot. The terminal icon
selects the original interactive PTY, retaining R2 mouse routing.
Draft/input always uses the original session. Late results, overlapping
requests, active touches/selection and manual scroll away from the bottom
must not replace the displayed history. Returning to the bottom resumes
refresh. A failed refresh retains the last projection. Snapshot resize
reflows locally, independently of PTY dimensions. The interactive PTY view
reconciles its cell geometry once pinch ends, retaining remote redraw and
mouse coordinate semantics. xterm caches viewport size when autoResize is
off, so merely turning it back on does not resize the underlying terminal.

Recent capture requests 2000 retained pane rows plus the visible pane
rather than 200. This is a bounded snapshot, not an append to PTY replay;
overlapping reads cannot duplicate lines. Existing frozen history pages
remain independent and can access older retained output. The 4 MiB capture
limit and raw 256 KiB replay are unchanged. tmux cannot recover rows
already discarded by PI/alternate-screen repaint or its history limit;
R2 interactive mode remains available for application-owned history.
Do not claim 2000 lines if the source does not retain them.

Device acceptance: compare the arrow's latest line with the current
tmux pane during ongoing output; inspect 2000 unique lines when retained,
scroll away and back, select text, resize the overlay, switch profiles
during capture, fold/unfold, and verify the terminal icon still allows
remote wheel input. No QR, Iroh, SSH authentication/key or pairing changes.
The shared home/background files require integrator review.
