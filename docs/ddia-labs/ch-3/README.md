# DDIA Labs

A hands-on companion to *Designing Data-Intensive Applications* (Kleppmann, 2017).
Each chapter becomes a small runnable Go program that proves that chapter's **one core mechanism**. The book supplies the theory; the code supplies the intuition.

Theory spine lives in [`THEORY/DDIA-chapter-guide.md`](./THEORY/DDIA-chapter-guide.md).

## The contract

This repo exists to build Go fluency, not to accumulate generated code. So:

1. **I read the theory first** (the chapter + the guide).
2. **A spec is written before code** — interface + acceptance criteria, no implementation. See each lab's `SPEC.md`.
3. **I author every line of implementation myself.** No code generation for backend work.
4. **Review happens after it runs** — architectural review, then peer review, then the lab is "done."

The point is productive struggle. Decomposition is the skill being trained, so each `SPEC.md` gives the *interface and the definition of done* but leaves the breakdown into functions, types, and tests to me.

## Lab pattern

```
chNN-topic/
  SPEC.md        # interface + acceptance criteria (the only thing given up front)
  *.go           # my implementation
  *_test.go      # my tests, encoding the acceptance criteria
  NOTES.md       # what broke, what I learned, review takeaways
```

A lab is done when: tests are green, `go vet` is clean, and the NOTES.md captures the review takeaways.

## Roadmap

Built one at a time. Later phases are placeholders until their turn.

| Phase | Chapter | What I build | Core mechanism it proves |
|------:|---------|--------------|--------------------------|
| **1** | 3 · Storage | Tiny LSM key-value store | Append-only writes, sorted merge, compaction, Bloom filters |
| 2 | 4 · Encoding | Protobuf compat test suite | Back/forward compatibility across schema changes |
| 3 | 5 · Replication | Leader log + tailing follower | Replication lag, read-your-own-writes |
| 4 | 7 · Transactions | Write-skew reproduction on Postgres | Isolation levels: Read Committed vs Serializable |
| 5 | 8 · Distributed trouble | Lease + fencing tokens | Rejecting stale tokens from a paused holder |
| 6 | 11 · Stream processing | Event-sourced wallet/ledger on NATS JetStream | Event sourcing, log-based brokers, folds |
| 7 | 6 · Partitioning | Consistent-hash partitioner | Even distribution, rebalancing without full reshuffle |
| 8 | 10 · Batch | MapReduce word-count with goroutines | Map / shuffle / reduce, sort-merge join |
| 9 | 9 · Consensus | Raft leader election (read + build on hashicorp/raft) | Agreement under failure |
| 10 | 12 · Derived data | CDC: Postgres log → derived view | The "database inside out" |

Phase 6 (event-sourced ledger) is the capstone — it lands on the wallet/ledger domain already in the self-study curriculum and mirrors the Offers domain at work.

## Start here

```bash
cd ch03-storage
cat SPEC.md
```
