# Durability model

The commit linearization point is the successful durable WAL transaction commit followed by publication of the corresponding in-memory state. Content and manifest publication precede a WAL reference; WAL remains the authority. On writable open, supported incomplete final transactions are recovered; read-only verification does not mutate the store.

The contract distinguishes:

1. process interruption during writes;
2. OS/filesystem crash;
3. physical power loss and device-cache behavior.

The current evidence covers unit/fault simulations, process interruption and Windows process-level recovery. It does not cover OS crash or physical power loss. `FlushFileBuffers`/`Flush(true)` timing is not proof that a particular device has persisted data through power removal.

Group commit or fewer barriers could improve throughput, but only if the durable acknowledgment boundary remains explicit and replay-equivalent. Segmented version journals and derived checkpoints are promising for recovery, but must never replace WAL authority until fault injection proves the ordering.
