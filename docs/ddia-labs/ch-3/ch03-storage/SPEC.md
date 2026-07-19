# Phase 1 — LSM Storage Engine

**Chapter 3 · Storage and Retrieval.** Build a persistent key-value store using the log-structured merge-tree design: writes go to an in-memory sorted table, get flushed to immutable sorted files on disk, and a background process compacts those files over time.

Read the chapter's "SSTables and LSM-Trees" section and the guide's Ch 3 entry before starting.

## Public interface

This is the contract. Signatures are given; everything behind them is yours to design.

```go
package lsm

// Store is a persistent, ordered key-value store.
type Store interface {
    Put(key, value []byte) error
    Get(key []byte) (value []byte, found bool, err error)
    Delete(key []byte) error
    Close() error
}

// Open loads any existing SSTables from dir and returns a ready Store.
func Open(dir string, opts Options) (Store, error)
```

`Options` is yours to define — at minimum it should expose the memtable size threshold (when to flush).

## Acceptance criteria

The lab is done when every one of these holds, proven by your own tests:

1. **Basic correctness** — `Put` then `Get` returns the value; `Get` of an absent key returns `found == false`; `Delete` then `Get` returns `found == false`.
2. **Last write wins** — `Put(k, v1)` then `Put(k, v2)`; `Get(k)` returns `v2`.
3. **Durability across restart** — write N keys, `Close`, `Open` the same dir, all N keys read back correctly (including deletes).
4. **Flush works** — after more than the threshold number of writes, at least one SSTable file exists on disk and the memtable is smaller than the threshold.
5. **Read precedence** — a key updated in the memtable after an older value was flushed returns the *newer* memtable value, not the stale on-disk one.
6. **Deletes survive flush** — a key deleted after being flushed stays deleted after restart (i.e., tombstones are persisted, not just dropped from memory).
7. **Compaction reclaims space** — after compaction, overwritten values and tombstones for keys with no live value are gone from disk; live data is unchanged.

## Suggested milestones

Decompose these yourself — this is the ordering, not the design.

- **M1 — Memtable.** In-memory ordered structure (map + sort, or a skiplist if you want the exercise). Put / Get / Delete with tombstone markers. Satisfies criteria 1–2, in memory only.
- **M2 — Flush + SSTable.** Serialize the memtable to an immutable sorted file when it crosses the threshold. `Get` checks the memtable, then SSTables newest→oldest. `Open` discovers existing files. Satisfies 3–6.
- **M3 — Sparse index.** Stop scanning whole files: write a sparse index (every Kth key → file offset) and binary-search within a block. No new criteria, but Get should stop being O(file size).
- **M4 — Bloom filter.** One filter per SSTable so `Get` skips files that definitely lack the key. Prove it with a benchmark: reads of absent keys should touch fewer files.
- **M5 — Compaction.** A background goroutine that merges SSTables, keeping only the newest value per key and dropping tombstones once no older value remains. Satisfies 7. Watch for the concurrency: reads must stay correct *during* a compaction.

## Non-goals for v1

Keep these out so the scope stays honest:

- No write-ahead log / crash recovery mid-write (a clean `Close` is assumed for durability). WAL is a natural v2.
- No range-scan / iterator API yet (add once M2 is solid).
- No compression.

## Bring-to-review checklist

Before calling it done, have answers ready:

- Why did you pick your memtable structure, and what does it cost on the write path?
- How does a `Get` decide it's safe to stop searching older SSTables?
- What exactly is the race during compaction, and how did you close it?
- Where would a WAL slot in, and what would it change about the durability story?
