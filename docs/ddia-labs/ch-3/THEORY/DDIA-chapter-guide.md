# Designing Data-Intensive Applications — Chapter Guide

*Martin Kleppmann (O'Reilly, 2017). Theory + concrete examples for every chapter.*

---

## Part I — Foundations of Data Systems

Single-node concerns. Everything here applies before you distribute anything, and most distributed-systems pain is just these problems multiplied.

### Chapter 1 — Reliable, Scalable, and Maintainable Applications

**Theory.** The book frames all data systems around three properties:

- **Reliability** — the system keeps working correctly even when things go wrong (hardware faults, software bugs, human error). A *fault* is one component deviating from spec; a *failure* is the system as a whole stopping. The goal is fault-tolerance, not fault-avoidance. You deliberately *induce* faults (Netflix's Chaos Monkey) to prove the system survives them.
- **Scalability** — the ability to cope with growing load. You first describe load with the right **load parameters**, then measure performance as those parameters grow.
- **Maintainability** — operability, simplicity, and evolvability. Most of the cost of software is in maintenance, not initial build.

**Key example — Twitter timelines.** Kleppmann's signature example. Two approaches to "post a tweet / load a home timeline":

1. **Fan-out on read** — store tweets in a global collection; when a user loads their timeline, join across everyone they follow. Cheap writes, expensive reads.
2. **Fan-out on write** — maintain a per-user timeline cache; when you tweet, push it into all your followers' caches. Cheap reads, expensive writes.

The relevant load parameter is *fan-out* (followers per user). Twitter moved to approach 2, but celebrities with millions of followers make writes explode, so they use a **hybrid**: normal users get fan-out on write, celebrities get fan-out on read merged in at read time.

**Latency vs. percentiles.** Don't report *mean* response time — report **percentiles** (p50, p95, p99, p999). Tail latencies matter because the slowest requests often belong to your most valuable, data-heavy customers. Amazon targets p999 because a single slow backend call can dominate a request that fans out to many services (*tail latency amplification*).

---

### Chapter 2 — Data Models and Query Languages

**Theory.** The data model shapes how you think about the problem. Three families:

- **Relational** — data in tables/rows; good for many-to-many relationships and joins.
- **Document** (MongoDB, etc.) — self-contained JSON-like trees; good for one-to-many, locality, schema flexibility ("schema-on-read").
- **Graph** (Neo4j, Datomic) — vertices and edges; good when *everything* is many-to-many.

**The object-relational mismatch.** ORMs exist because objects (nested, tree-shaped) don't map cleanly to flat tables. A résumé is the running example: one person → many jobs, many education entries, many contacts. In a document model this is one self-contained document (great locality). In relational, it's normalized into separate tables joined by foreign keys.

**Normalization vs. denormalization.** Store a `region_id` referencing a regions table (normalized, no duplication, easy to rename "Greater Seattle Area" everywhere) versus embedding the string everywhere (denormalized, faster reads, update anomalies). Documents favor denormalization; relational favors normalization.

**When each wins.** Document DBs struggle with many-to-many (you end up doing joins in application code). The book's punchline: *the relational model fought and won this exact battle against the network/hierarchical models of the 1970s*, and document databases are partly re-treading that ground.

**Query languages.** Declarative (SQL, "what I want") vs. imperative (loop over records, "how to get it"). Declarative lets the engine optimize and parallelize. **MapReduce** sits in between. The chapter also covers graph queries: Cypher, SPARQL, and Datalog for "find all people who emigrated from the US to Europe."

---

### Chapter 3 — Storage and Retrieval

**Theory.** How databases actually store bytes and find them again. Two storage-engine philosophies:

**1. Log-Structured (LSM-Trees).** Append-only. Writes go to an in-memory sorted structure (*memtable*); when full, flush to disk as an immutable **SSTable** (Sorted String Table). Background *compaction* merges SSTables and drops overwritten/deleted keys. Reads check the memtable, then SSTables newest-to-oldest, using **Bloom filters** to skip files that definitely don't contain a key.
- Used by: LevelDB, RocksDB, Cassandra, HBase.
- Strength: high write throughput (sequential writes).
- Weakness: read/compaction amplification.

**2. B-Trees.** The default for most relational DBs (Postgres, MySQL/InnoDB, SQLite). Fixed-size pages (typically 4 KB) in a balanced tree; updates overwrite pages in place. Requires a **write-ahead log (WAL)** for crash recovery, because a split touching multiple pages isn't atomic on disk.
- Strength: predictable reads, mature, good for transactional workloads.
- Weakness: writes must go to the WAL *and* the tree (write amplification), and in-place updates.

**Rule of thumb from the book:** LSM-trees are generally faster for writes, B-trees faster and more predictable for reads.

**OLTP vs. OLAP.** Transaction processing (small, key-indexed reads/writes, user-facing) vs. analytics (scan millions of rows, aggregate a few columns). This split motivates **data warehouses** and **column-oriented storage**: store all values of one column together so an analytics query touching 3 of 100 columns only reads those 3. Column compression (bitmap encoding) and materialized views / **data cubes** follow.

---

### Chapter 4 — Encoding and Evolution

**Theory.** Data outlives code. You need **backward compatibility** (new code reads old data) and **forward compatibility** (old code reads new data) so you can do rolling upgrades without downtime.

**Encoding formats:**
- **Language-specific** (Java Serializable, Python pickle) — convenient but tie you to one language, versioning is bad. Avoid.
- **JSON/XML/CSV** — textual, ubiquitous, but ambiguous (numbers, no binary, no enforced schema).
- **Binary schema-driven** — **Thrift**, **Protocol Buffers**, **Avro**. Compact, fast, and schema-enforced.

**How schema evolution works (Protobuf example).** Each field has a *tag number*. To stay compatible:
- You can add a field, but it **must be optional or have a default** (old readers ignore unknown tags; new readers tolerate its absence).
- You can never reuse or change a tag number.
- You can't make a field required after the fact.

**Avro's twist.** No tag numbers — it relies on a **writer's schema** and a **reader's schema** that are reconciled by field name at read time. This is ideal for large files (Hadoop) and dynamically generated schemas.

**Dataflow modes** where encoding matters: through **databases** (a field written by new code must survive a read-modify-write by old code), through **services** (REST/RPC — the chapter dissects why RPC over the network is fundamentally not like a local function call: it can time out, retry, be non-idempotent), and through **asynchronous message brokers** (Kafka, RabbitMQ, and, relevant to you, NATS JetStream) which decouple sender and receiver in time.

---

## Part II — Distributed Data

Why go distributed: scalability, fault tolerance/availability, and latency (put data near users). This is the heart of the book.

### Chapter 5 — Replication

**Theory.** Keep copies of the same data on multiple nodes. The hard part isn't storing copies — it's handling *changes*. Three algorithms:

**1. Single-leader (master-slave).** All writes go to the leader, which streams a **replication log** to followers. Reads can hit any replica.
- **Sync vs. async replication:** synchronous guarantees the follower has the write but blocks if the follower is down; asynchronous is fast but you can lose writes on leader failure. Most systems are async (or *semi-synchronous* — one sync follower).
- **Failover** is where things break: the promoted follower may be missing the failed leader's last writes (data loss), and **split brain** (two nodes both think they're leader) is a classic disaster.

**Replication lag** creates read-after-write problems. Three guarantees the book defines:
- **Read-your-own-writes** — after you post a comment, *you* must see it (read from leader for your own recent writes).
- **Monotonic reads** — you never see time "go backwards" (a refreshed page showing an older state). Pin a user to one replica.
- **Consistent prefix reads** — you never see an answer before its question. Matters in partitioned systems.

**2. Multi-leader.** Multiple leaders accept writes (e.g., one per datacenter, or offline clients like a calendar app). Enables local low-latency writes but creates **write conflicts**: two people edit the same wiki page on different leaders. Resolution strategies: last-write-wins (loses data), merge, or application-defined handlers. Google Docs is effectively multi-leader.

**3. Leaderless (Dynamo-style).** Cassandra, Riak, Voldemort. Clients write to *several* replicas directly. Uses **quorums**: with N replicas, W writers and R readers, if **W + R > N** you're guaranteed to read at least one up-to-date copy. Stragglers are repaired via **read repair** and **anti-entropy** background sync. Introduces the need for **version vectors** to detect concurrent writes.

---

### Chapter 6 — Partitioning (Sharding)

**Theory.** When one node can't hold all the data, split it. Each **partition** is a subset of the data; each record belongs to exactly one partition. Goal: spread data *and query load* evenly. The enemy is **skew** and **hot spots**.

**Partitioning by key range.** Assign contiguous ranges (like a physical encyclopedia: A–B, C–D). Range scans are efficient, but if the key is a timestamp, *all of today's writes hit one partition* — a hot spot. Fix: prefix the key with something (e.g., sensor name) to spread the load.

**Partitioning by hash of key.** Hash the key and assign hash ranges to partitions. Distributes evenly and kills hot spots, but destroys efficient range scans (adjacent keys land on different partitions). Cassandra's compromise: a compound key that hashes the first column and range-sorts the rest.

**Secondary indexes** don't map to partitions cleanly:
- **Document-partitioned (local index):** each partition indexes only its own docs. Writes are cheap; reads must **scatter/gather** across all partitions. (Elasticsearch, MongoDB.)
- **Term-partitioned (global index):** the index itself is partitioned by term. Reads are efficient; writes must touch multiple partitions.

**Rebalancing.** When you add nodes, move partitions without moving *everything*. The book warns against `hash mod N` (changing N reshuffles almost all keys). Better: a **fixed number of partitions** (create 1,000 up front, move whole partitions between nodes) or **dynamic partitioning** (split when a partition gets too big, like a B-tree). **Request routing** (how a client finds the right partition) is handled by a routing tier, a gossip protocol, or a coordination service like ZooKeeper.

---

### Chapter 7 — Transactions

**Theory.** A transaction groups several reads/writes into one unit that either fully succeeds (commit) or fully fails (abort/rollback) — the "all or nothing" abstraction that saves you from reasoning about every partial-failure case.

**ACID, precisely defined** (the book insists the term is marketing-fuzzy):
- **Atomicity** — abortability; on failure, all writes are discarded.
- **Consistency** — an *application*-level invariant (credits = debits). Actually the app's responsibility, not the DB's — the odd one out in the acronym.
- **Isolation** — concurrent transactions don't step on each other; the results are as if they ran serially.
- **Durability** — committed data survives crashes.

**Isolation is the meat of the chapter.** Serializability is expensive, so weaker levels exist, each defined by the *anomaly* it prevents:

- **Read Committed** — no dirty reads, no dirty writes. The default in many DBs.
- **Snapshot Isolation (Repeatable Read)** — each transaction reads from a consistent snapshot (via **MVCC**, multi-version concurrency control). Prevents *read skew*. Example: you check your bank balance mid-transfer and see \$100 missing from one account but not yet added to the other — snapshot isolation fixes this.
- **Lost update** — two read-modify-write cycles clobber each other (incrementing a counter). Fixed with atomic ops, explicit locks (`SELECT FOR UPDATE`), or compare-and-set.
- **Write skew** — the generalized case. The doctor on-call example: two doctors each check "at least one other doctor is on call," both see it's true, both take themselves off call simultaneously → *zero* doctors on call. Neither wrote to the same object, so snapshot isolation misses it. Needs a *materializing conflict* or serializability.
- **Phantoms** — a write in one transaction changes the result of a search query in another.

**Serializability — three ways to actually get it:**
1. **Actual serial execution** — one thread, no concurrency (VoltDB, Redis). Works if transactions are short and the dataset fits in memory.
2. **Two-Phase Locking (2PL)** — readers block writers and vice versa. Correct but slow (lots of contention, deadlocks).
3. **Serializable Snapshot Isolation (SSI)** — optimistic: let transactions run, detect conflicts at commit time, abort losers. Postgres uses this. Good when contention is low.

---

### Chapter 8 — The Trouble with Distributed Systems

**Theory.** A catalog of everything that goes wrong once you span multiple machines and a network. The core message: in a distributed system, **you can never be sure whether something failed or is just slow.**

**Unreliable networks.** Asynchronous packet networks give *no guarantee* about delivery or timing. When you send a request and get no reply, you can't distinguish: request lost, node crashed, node slow, reply lost, reply delayed. The only tool is **timeouts** — and there's no correct timeout value (too short → false positives and unnecessary failover; too long → users wait). Network congestion and queueing make delays unbounded.

**Unreliable clocks.** Two kinds:
- **Time-of-day clocks** (wall clock) — can jump backward via NTP sync; useless for measuring durations.
- **Monotonic clocks** — only move forward; good for elapsed time, meaningless across machines.

The danger: using timestamps for **last-write-wins** across nodes with skewed clocks silently drops writes. **Google Spanner's TrueTime** confronts this by giving a *confidence interval* ([earliest, latest]) and deliberately waiting out the uncertainty before committing.

**Process pauses.** Your code can freeze at any instant — a **GC stop-the-world pause** (seconds!), VM suspension/live migration, laptop lid closing. A node holding a lease can pause past its expiry, wake up believing it still holds the lock, and corrupt data. Fix: **fencing tokens** — the lock service hands out a monotonically increasing number with each grant, and the storage layer rejects any write carrying a token older than one it's already seen.

**Truth is defined by the majority.** A node cannot trust its own judgment of its status; the system relies on a **quorum** of nodes agreeing. This chapter also distinguishes system models (synchronous / partially synchronous / asynchronous) and fault types (crash-stop, crash-recovery, **Byzantine**), setting up Chapter 9.

---

### Chapter 9 — Consistency and Consensus

**Theory.** Given all the failures of Chapter 8, what guarantees *can* we build? This chapter builds up to consensus.

**Linearizability** (strong consistency). The system behaves as if there's a *single copy* of the data and every operation is atomic and takes effect at some instant between its start and end. Once one client reads a new value, all subsequent reads return it — no going back. It's a *recency guarantee*. Cost: it's slow and, under a network partition, incompatible with availability. Used for uniqueness constraints, leader election (locks), and cross-channel timing dependencies.

**The CAP theorem** — the book explicitly says CAP is often misunderstood and *should* be read as: *when a network is **P**artitioned, choose either **C**onsistency (linearizability) or **A**vailability.* When there's no partition, you can have both. CAP considers only one fault (partitions) and one consistency model, so don't over-rely on it.

**Ordering and causality.** Causality imposes a *partial* order (concurrent events are unordered). **Lamport timestamps** give a *total* order consistent with causality. But total order alone isn't enough for things like enforcing a unique-username constraint, because you need to know the ordering is *final* — which is **total order broadcast** (deliver messages to all nodes in the same order, reliably). Total order broadcast is equivalent to consensus.

**Consensus.** Getting several nodes to *agree* on something, such that the decision is irrevocable, even with failures. Formalized as agreement, integrity, validity, and termination. Solved by algorithms like **Paxos, Raft, Zab, and Viewstamped Replication**.

**Distributed transactions and 2PC.** **Two-Phase Commit** achieves atomic commit across multiple nodes using a coordinator: phase 1 asks everyone "can you commit?" (prepare), phase 2 tells everyone the outcome. Its fatal flaw: if the coordinator crashes after prepare but before deciding, participants are stuck holding locks (*in-doubt*), unable to proceed — the "blocking" problem. XA transactions are the practical (troubled) implementation.

**Membership & coordination services** like **ZooKeeper** and **etcd** package consensus into a usable service: leader election, failure detection, and configuration/lock management with fencing tokens. Most apps use them indirectly (through Kafka, HBase, etc.) rather than implementing consensus themselves.

---

## Part III — Derived Data

Systems of record vs. derived data. Nobody uses just one database anymore — you integrate several via batch and stream pipelines.

### Chapter 10 — Batch Processing

**Theory.** Process a large, *bounded* dataset all at once; input is unchanging, output is derived. Contrasts with online services (respond to requests, latency matters) and stream processing (unbounded input).

**Unix philosophy as the model.** `awk`, `sort`, `uniq`, pipes. `cat log | awk '{print $7}' | sort | uniq -c | sort -rn | head` finds the most-requested URLs. The principles — each tool does one thing, uniform interface (text streams), composability, immutable inputs — are exactly what MapReduce scales to a cluster.

**MapReduce.** The distributed version of the same pattern:
- **Map** — read records, emit key-value pairs.
- **Shuffle** — the framework groups all values by key and routes them (sorting is the core magic).
- **Reduce** — process all values for a key.

Example: counting URL hits across terabytes of logs — mappers emit `(url, 1)`, reducers sum per URL. **Joins** are done by having mappers emit records from both datasets keyed on the join column so they arrive at the same reducer (*sort-merge join*); a small table can instead be loaded into memory everywhere (*broadcast hash join*). The book stresses handling **skew** (a celebrity's hot key overwhelming one reducer).

**Beyond MapReduce.** MapReduce writes intermediate state to disk between every step (slow). **Dataflow engines** (Spark, Flink, Tez) model the whole job as a graph of operators, keep intermediate data in memory, and recover via lineage/recomputation. The chapter closes on the design principle that makes batch so robust: **immutable inputs and deterministic functions** — you can rerun a failed job with no side effects, which is why batch pipelines are so operable.

---

### Chapter 11 — Stream Processing

**Theory.** Batch's assumption of bounded input is artificial — data arrives *continuously*. Stream processing handles **unbounded** input, processing events as they occur to reduce the lag between an event happening and it being reflected.

**Events and message brokers.** An **event** is a small, immutable, timestamped record of something that happened. Transport options:
- **Direct messaging / traditional brokers** (RabbitMQ, JMS) — the broker deletes a message once acknowledged; consumers form a load-balanced group. Good for task queues.
- **Log-based brokers** (**Kafka**, and **NATS JetStream** in your stack) — messages are appended to a partitioned, *durable* log and *retained*. Consumers track an offset and can replay from any point. This combines the durability of a database with the low latency of messaging.

**Change Data Capture (CDC).** Treat your database's replication log as a stream — every insert/update/delete becomes an event other systems consume (to keep a search index, cache, or warehouse in sync). This makes one database the system of record and everything else a derived consumer.

**Event sourcing** (directly relevant to your work). Instead of storing current *state*, store the full *log of events* that produced it (`OfferPublished`, `OfferAmended`, `OfferWithdrawn`). Current state is a **left-fold** over the event log. Events are immutable facts; you never delete them. You derive as many read-optimized views (materialized views) as you need, and can build *new* views retroactively by replaying history. Commands (which may be rejected) are distinct from events (facts that already happened).

**Time is hard in streams.** *Event time* (when it happened) vs. *processing time* (when you handled it) diverge under delays. **Windowing** (tumbling, hopping, sliding, session) groups events, but you never know if *all* events for a window have arrived — hence **watermarks** and strategies for late-arriving stragglers.

**Stream joins** (stream-stream, stream-table, table-table) all wrestle with time-dependent state. **Fault tolerance** uses **microbatching** (Spark Streaming), checkpointing (Flink), and the pursuit of **exactly-once** semantics via idempotence and atomic commit.

---

### Chapter 12 — The Future of Data Systems

**Theory.** Kleppmann's synthesis and opinions. The central proposal: stop treating your database as a single monolith and instead think in terms of **dataflow** and **unbundling**.

**Data integration.** No single tool does everything, so you wire several together. The recommended backbone: treat an **ordered event log as the system of record**, and derive every other representation (search indexes, caches, warehouses, aggregates) as a downstream consumer via CDC/event sourcing. Because derived data is a *deterministic function* of the log, you can rebuild it, and adding a new derived view is safe — you just replay. This is essentially the **lambda architecture** critiqued and refined (batch layer for reprocessing + speed layer for recent data, ideally unified).

**Unbundling the database.** The components inside a database (storage engine, secondary indexes, materialized views, replication) get pulled apart and reassembled from separate tools connected by streams — treating the whole system as one loosely-coupled "database turned inside out."

**Correctness without distributed transactions.** Since 2PC is fragile, the book argues for **end-to-end idempotence** and **asynchronous, log-based** integrity. A unique operation ID threaded through the whole pipeline lets you deduplicate and achieve exactly-once effects without holding distributed locks. Correctness is an end-to-end property, not something any single layer provides (the "end-to-end argument").

**Doing the right thing.** The book closes with ethics: the responsibility that comes with data. **Surveillance**, consent and the illusion of choice, **algorithmic bias** and feedback loops, data as an asset vs. a liability, and the case for **privacy** and data minimization. A rare and deliberate turn from the purely technical to the human consequences of building these systems.

---

## How this maps to what you're building

- **Ch. 4** (Protobuf/Avro schema evolution) is your gRPC + Protocol Buffers contract discipline in book form.
- **Ch. 5, 6, 7** are the direct theory behind your PostgreSQL + microservices layer — replication lag, sharding, and the isolation levels behind your Transactor pattern.
- **Ch. 8 & 9** justify why you reach for consensus services and fencing tokens rather than trusting timestamps in a distributed saga.
- **Ch. 11's event sourcing + log-based brokers** section is almost a spec for your NATS JetStream + event-sourcing Offers domain — worth reading closely alongside your CQRS/saga work.
- **Ch. 12** is the architectural north star (the "database inside out") that ties the platform-migration effort together.
