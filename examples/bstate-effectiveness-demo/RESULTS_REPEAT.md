# Repeatability check

Two independent runs of the same 1,000-file workload were executed in fresh
run directories on the same Windows host. This is a warm/repeatability check,
not a physical cold-cache benchmark; user-mode code does not flush the OS file
cache safely.

| Run | Wall time | Checkpoints | Restore |
|---|---:|---|---|
| repeat-1 | 25.095 s | 3.598 / 1.229 / 1.265 / 1.432 s | PASS |
| repeat-2 | 24.809 s | 3.874 / 1.255 / 1.271 / 1.277 s | PASS |

The wall-time difference was about 1.1%, and every restore matched its source
tree. The first checkpoint is the expensive full capture; later checkpoints
benefit from verified revision reuse. A true cold-cache result still requires
an OS-level controlled benchmark or a separate machine/reboot protocol.
