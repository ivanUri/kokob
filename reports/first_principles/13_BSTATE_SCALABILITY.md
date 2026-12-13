# BState scalability

The native BState adapter is correctly separated from Core. It observes/stages filesystem state, records revisions and publishes a snapshot pointer; it does not define Core semantics. The optimized writer reuses the WAL handle while preserving WAL commit and flush behavior.

| History | Result |
|---:|---|
| 1,000 checkpoints | 20.371 s, exact reconstruction, 10 rollback checks |
| 5,000 | 109.418 s, exact reconstruction |
| 10,000 | 245.972 s, exact reconstruction |
| 25,000 | blocked by `VersionJournalLimit` after about 11 minutes |

At 1,000 checkpoints p50 phase timing was about 0.76 ms write, 0.37 ms manifest load and 17.74 ms capture/publication. At 10,000, manifest load p50 rose to about 2.99 ms while capture/publication remained about 20.33 ms. The current Core envelope is 32 MiB / 65,536 version events; BState emits multiple events per checkpoint. Increasing a benchmark guard would not solve this format limit.

The next architecture experiment is application-integrated change recording versus full scan and USN candidate observation, with safe reconciliation and identical snapshot semantics.
