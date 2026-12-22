# STUDENT-LAUNCHER-01 — architecture R1

Base: 91e4ffed0ddc45109c5e559276ac4ec02a7a432f.
Android reference: f8dd0d10b2d81afa12199408e1931ec0fef74423.

The existing QR parser requires type=schoolboy, name=Школьник, username=schoolboy; tmux is variable. SavedConnection storage replaces by target, and pairing keys are named by endpoint. Therefore a distinct persistent endpoint is required, with tmux=student and the legacy QR envelope unchanged. This is profile separation, not OS security isolation. Reuse existing SSH service and atomic authorized_keys registration. Do not copy the Schoolboy Iroh identity.

Use a separate Pi agent directory, explicit model and context configuration, separate history and exact tmux target. Existing Student profile discovery and migration must precede activation. No changes to existing Schoolboy configuration. Shared Ollama must not be stopped; unload only gpt-oss:20b and disclose impact on other consumers of that model.

Field checks: endpoint persistence, distinct target/key/profile, actual Pi context, history preservation, SSH host pin, VPN, resource measurements, concurrent generation. All NOT_RUN.

R1 implementation begins with the isolated lifecycle script; installer, pairing, transport service and integration remain pending.
