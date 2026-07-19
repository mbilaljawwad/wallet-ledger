---
name: backend-architecture-go
description: Design and implement Go backend architecture for this project — monolithic service layout, event-driven communication, event sourcing, the repository pattern, and the transactor (unit-of-work) pattern. Use when scaffolding a new Go service/module, deciding how a package should be structured, adding a new domain/aggregate, wiring persistence, introducing events, or reviewing whether existing Go code follows these patterns. Triggers on "architecture", "repo pattern", "repository pattern", "transactor", "unit of work", "event-driven", "event sourcing", "domain layer", "package layout", "how should I structure this service".
---

# Go Backend Architecture

Opinionated guidance for structuring Go backend code in this project (wallet-ledger and similar
financial/transactional domains). Apply the pattern that fits the concern at hand — most services
end up combining several of these, not picking one exclusively.

## Decision guide

| Situation | Pattern |
|---|---|
| Single deployable, one team, early-stage or moderate scale | **Monolithic** (modular, not a ball of mud) |
| Need to react to state changes across modules/services without tight coupling | **Event-driven** |
| Need a full, replayable audit trail of every state change (ledger, balances, money movement) | **Event sourcing** |
| Any code that touches persistence | **Repository pattern** |
| Any use case that must atomically write to >1 repository (or repo + outbox) | **Transactor pattern** |

For a domain like a wallet/ledger, the common combination is: **modular monolith** + **repository
pattern** for reads/writes + **transactor** to guarantee atomicity + **event sourcing** for the
ledger/transaction aggregate specifically (balances, entries) + **event-driven** for downstream
effects (notifications, projections, reconciliation) via an outbox.

---

## 1. Modular monolith layout

Default to a single deployable binary organized as vertical, domain-oriented modules — not layered
by technical concern (`controllers/`, `services/`, `models/` at the root). Each module owns its
domain, API, and persistence; only exposes what other modules need through a narrow interface.

```
/cmd
  /api                 # main package, wiring only (DI, config, http server)
/internal
  /wallet               # domain module
    domain.go           # entities, value objects, domain errors
    service.go           # use cases / application service
    repository.go       # repository interface (defined here, by the consumer)
    postgres_repository.go  # implementation
    transactor.go        # unit-of-work interface + impl (or shared, see §5)
    events.go            # domain events emitted by this module
    http_handler.go      # transport adapter
  /ledger
    ...
  /notification
    ...
  /platform             # cross-cutting: db, pubsub, logging, config — no domain logic
    /postgres
    /pubsub
```

Rules:
- `internal/` prevents other repos from importing your domain packages — use it.
- A module's `domain.go` has **zero** imports from `database/sql`, an ORM, or an HTTP framework.
  Domain types are plain Go structs/methods.
- Interfaces are defined by the **consumer** (the service), not the implementer. `service.go`
  declares `type Repository interface { ... }`; `postgres_repository.go` implements it. This keeps
  the domain package free of infrastructure imports and makes mocking trivial for tests.
- Cross-module calls go through exported service methods or emitted events — never reach into
  another module's repository or database table directly.
- Only split into separate deployables/microservices when you have a concrete scaling or
  team-ownership reason. Don't do it preemptively — a modular monolith with clean internal
  boundaries can be split later with far less pain than an over-decomposed system can be merged.

---

## 2. Repository pattern

Purpose: isolate domain/service code from persistence mechanics (SQL, ORM, external store) so the
domain stays testable and storage is swappable.

```go
// internal/wallet/service.go — interface owned by the consumer
package wallet

type Repository interface {
    GetByID(ctx context.Context, id ID) (*Wallet, error)
    Save(ctx context.Context, w *Wallet) error
}

var ErrNotFound = errors.New("wallet: not found")
```

```go
// internal/wallet/postgres_repository.go — implementation
package wallet

type PostgresRepository struct {
    db Querier // interface satisfied by *sql.DB and *sql.Tx — see §5
}

func NewPostgresRepository(db Querier) *PostgresRepository {
    return &PostgresRepository{db: db}
}

func (r *PostgresRepository) GetByID(ctx context.Context, id ID) (*Wallet, error) {
    row := r.db.QueryRowContext(ctx, `SELECT id, balance, version FROM wallets WHERE id = $1`, id)
    var w Wallet
    if err := row.Scan(&w.ID, &w.Balance, &w.Version); err != nil {
        if errors.Is(err, sql.ErrNoRows) {
            return nil, ErrNotFound
        }
        return nil, fmt.Errorf("get wallet %s: %w", id, err)
    }
    return &w, nil
}
```

Rules:
- Return domain types and domain/sentinel errors (`ErrNotFound`), never `sql.ErrNoRows`,
  `*sql.Row`, or ORM-specific types, from a repository method.
- One repository per aggregate root, not per table. If `Wallet` owns `Entries`, `WalletRepository`
  loads/saves the whole aggregate; don't expose an `EntryRepository` that lets callers mutate
  entries independently of their wallet's invariants.
- No business logic in the repository — no balance checks, no validation. That belongs in the
  domain/service layer. The repository's job is purely translation between domain objects and
  storage rows.
- Keep query methods intention-revealing (`GetActiveByUserID`, not a generic `Find(filter)` that
  leaks a query-builder abstraction into the domain).
- In tests, hand-write or generate a small in-memory fake implementing the interface rather than
  mocking framework calls — repositories have few enough methods that fakes are cheap and clearer.

---

## 3. Transactor (unit-of-work) pattern

Purpose: let a use case that spans multiple repository calls (or a repo write + outbox write)
commit atomically, without repositories knowing about each other or about transaction boundaries.

```go
// internal/platform/postgres/transactor.go — shared across modules
package postgres

type Querier interface {
    ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
    QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
    QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

type txKey struct{}

type Transactor struct {
    db *sql.DB
}

func NewTransactor(db *sql.DB) *Transactor { return &Transactor{db: db} }

// WithinTransaction runs fn inside a DB transaction, injecting it into ctx.
// Repositories pull it back out via Querier(ctx) — see below.
func (t *Transactor) WithinTransaction(ctx context.Context, fn func(ctx context.Context) error) (err error) {
    tx, err := t.db.BeginTx(ctx, nil)
    if err != nil {
        return fmt.Errorf("begin tx: %w", err)
    }
    defer func() {
        if p := recover(); p != nil {
            _ = tx.Rollback()
            panic(p)
        }
        if err != nil {
            _ = tx.Rollback()
            return
        }
        err = tx.Commit()
    }()

    return fn(context.WithValue(ctx, txKey{}, tx))
}

// Querier resolves the active transaction from ctx, falling back to the raw db
// (no transaction in progress). Repositories call this instead of holding a *sql.DB directly.
func (t *Transactor) Querier(ctx context.Context) Querier {
    if tx, ok := ctx.Value(txKey{}).(*sql.Tx); ok {
        return tx
    }
    return t.db
}
```

```go
// internal/wallet/postgres_repository.go — repository asks the transactor for its Querier
type PostgresRepository struct {
    transactor *postgres.Transactor
}

func (r *PostgresRepository) Save(ctx context.Context, w *Wallet) error {
    q := r.transactor.Querier(ctx)
    _, err := q.ExecContext(ctx, `UPDATE wallets SET balance=$1, version=version+1 WHERE id=$2 AND version=$3`,
        w.Balance, w.ID, w.Version)
    return err
}
```

```go
// internal/wallet/service.go — the use case controls the transaction boundary
func (s *Service) Transfer(ctx context.Context, from, to ID, amount Money) error {
    return s.transactor.WithinTransaction(ctx, func(ctx context.Context) error {
        if err := s.wallets.Debit(ctx, from, amount); err != nil {
            return err
        }
        if err := s.wallets.Credit(ctx, to, amount); err != nil {
            return err
        }
        return s.outbox.Enqueue(ctx, NewFundsTransferredEvent(from, to, amount))
    })
}
```

Rules:
- The transaction boundary is decided by the **service/use-case layer**, never inside a
  repository. A repository method must work correctly whether or not it's called inside an
  active transaction.
- Repositories never call `Begin`/`Commit`/`Rollback` themselves — only the transactor does.
- Always write the outbox row (see §4) in the *same* transaction as the domain state change. That
  is the entire reason to reach for a transactor: atomic domain-write + event-publish-intent.
- Use optimistic concurrency (a `version` column, as above) for aggregates under contention rather
  than long-held locks.
- If a use case needs no cross-repository atomicity, don't wrap it in `WithinTransaction` — a
  single repository call is already atomic at the DB level.

---

## 4. Event-driven architecture

Purpose: let modules/services react to what happened elsewhere without the producer knowing who
consumes it.

**Transactional outbox** is the default way to publish events reliably from a service that also
writes to Postgres — never publish to a broker directly inside the same code path as the DB write,
since that risks the classic "DB committed, publish failed" (or vice versa) inconsistency.

```go
// internal/wallet/events.go
type FundsTransferredEvent struct {
    From, To ID
    Amount   Money
    OccurredAt time.Time
}

func (e FundsTransferredEvent) EventName() string { return "wallet.funds_transferred" }
```

```go
// outbox row written in the same DB transaction as the domain change (§3)
type OutboxRepository interface {
    Enqueue(ctx context.Context, event Event) error
}
```

A separate relay process/goroutine polls the outbox table (or uses Postgres logical replication /
CDC) and publishes to the broker (Kafka, NATS, SQS, Postgres `LISTEN/NOTIFY` for lower-scale
needs), marking rows as sent. Consumers must be idempotent — at-least-once delivery is the
realistic guarantee, so dedupe on event ID.

Rules:
- Events are facts about the past (`FundsTransferred`, not `TransferFunds`) — name and design them
  that way. A command is a request; an event is something that already happened and cannot be
  rejected by the consumer.
- Keep event payloads intentionally minimal and stable (IDs + the delta), not a dump of the whole
  aggregate — that couples every consumer to your internal shape and makes versioning painful.
- Version events from day one (`wallet.funds_transferred.v1`) so payload evolution doesn't break
  existing consumers.
- Consumers own their own read models / side effects; a producer must never block on a consumer's
  success. If the producer needs an answer, that's a synchronous call/query, not an event.

---

## 5. Event sourcing

Purpose: for aggregates where the *history* of changes is the primary asset (a ledger is the
textbook example), persist the sequence of domain events as the source of truth and derive current
state by replaying them, rather than persisting only the current row.

```go
// internal/ledger/domain.go
type EntryRecorded struct {
    LedgerID   ID
    Amount     Money
    Direction  Direction // Debit | Credit
    Sequence   int
    OccurredAt time.Time
}

type Ledger struct {
    ID      ID
    Balance Money
    Version int
    changes []Event // uncommitted events from this operation
}

func (l *Ledger) Record(amount Money, dir Direction) error {
    if dir == Debit && l.Balance.LessThan(amount) {
        return ErrInsufficientFunds
    }
    evt := EntryRecorded{LedgerID: l.ID, Amount: amount, Direction: dir, Sequence: l.Version + 1}
    l.apply(evt)
    l.changes = append(l.changes, evt)
    return nil
}

// apply mutates state from a single event — used both for new events and for replay.
func (l *Ledger) apply(evt EntryRecorded) {
    switch evt.Direction {
    case Debit:
        l.Balance = l.Balance.Sub(evt.Amount)
    case Credit:
        l.Balance = l.Balance.Add(evt.Amount)
    }
    l.Version = evt.Sequence
}
```

```go
// internal/ledger/event_store_repository.go
type EventStore interface {
    Append(ctx context.Context, streamID ID, expectedVersion int, events []Event) error
    Load(ctx context.Context, streamID ID) ([]Event, error)
}

func (r *EventSourcedRepository) GetByID(ctx context.Context, id ID) (*Ledger, error) {
    events, err := r.store.Load(ctx, id)
    if err != nil {
        return nil, err
    }
    l := &Ledger{ID: id}
    for _, e := range events {
        l.apply(e.(EntryRecorded))
    }
    return l, nil
}

func (r *EventSourcedRepository) Save(ctx context.Context, l *Ledger) error {
    return r.store.Append(ctx, l.ID, l.Version-len(l.changes), l.changes)
}
```

Rules:
- Still goes through the **repository interface** from §2 (`GetByID`/`Save`) — event sourcing is
  an implementation detail of the repository, not a different shape exposed to the service layer.
  The service layer should not know whether it's talking to a row-store or an event-store repo.
- `Append` must be optimistic-concurrency-checked (`expectedVersion`) so two concurrent writers to
  the same stream can't silently interleave — this is the event-sourced analogue of the `version`
  column in §3.
- Snapshot aggregates that accumulate long histories (e.g. every N events, persist current state)
  to avoid replaying thousands of events on every load. Snapshotting is a read-path optimization
  only — the event stream remains the source of truth.
- Only apply event sourcing to the aggregate(s) where the audit trail/history is itself a
  requirement (ledgers, balances, order state machines). Don't event-source every entity in the
  system — CRUD-shaped entities (user profile, settings) gain nothing and pay real complexity cost.
- The events appended to the store (§5) and the events published for other modules (§4) are
  related but not required to be identical wire formats — it's fine for the store to persist a
  richer internal event and the outbox to publish a smaller public-facing projection of it.

---

## Putting it together — checklist for a new domain module

1. Write `domain.go`: entities, value objects, invariants, domain errors. No infra imports.
2. Write the `Repository` interface in the service file, shaped by what the use cases need.
3. Decide row-store vs. event-sourced repository per aggregate, per the event sourcing rule above.
4. Implement the repository against `platform/postgres.Querier`, using `Transactor.Querier(ctx)`.
5. Wrap any multi-repository use case in `Transactor.WithinTransaction`, writing the outbox row in
   the same transaction if the use case must notify other modules.
6. Wire the module into `cmd/api` — dependency construction only lives there.
7. Write tests against an in-memory fake of the `Repository` interface; save integration tests
   against a real Postgres (testcontainers or similar) for the repository implementation itself.
