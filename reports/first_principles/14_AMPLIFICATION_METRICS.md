# Amplification metrics

Definitions used for future comparable runs:

- write amplification = engine-issued persistent bytes / newly introduced unique content bytes;
- read amplification = bytes read / logically required bytes;
- storage amplification = allocated filesystem bytes / declared reference representation;
- metadata amplification = metadata bytes created or rewritten / changed object;
- computational amplification = measured work / reference algorithm work;
- memory amplification = peak live footprint / required live information;
- synchronization amplification = synchronization operations / logical transaction;
- persistence amplification = durability barriers / committed transaction.

The current reports provide logical payload, manifest/pack accounting and exact reconstruction, but not a complete OS/device I/O trace. Therefore no NAND write amplification or universal entropy ratio is claimed. For duplicate-only workloads the denominator is zero; report absolute bytes, barriers and time instead.
