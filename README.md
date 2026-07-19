# wallet-ledger

A Go gRPC service for managing wallet balances and ledger transactions, backed by PostgreSQL.

> **Status:** early scaffolding — config, Docker/Compose stack, and Postgres wiring are in place; the gRPC service and domain logic are still being built out.

## Stack

- **Go** 1.26
- **gRPC** (proto definitions under `proto/`, generated code under `gen/`)
- **PostgreSQL 17** (via `pgxpool`)
- **Docker Compose** for local dev, with [air](https://github.com/air-verse/air) for hot reload
- **Distroless** production image

## Project layout

```
cmd/api/              entrypoint (main.go)
internal/
  platform/
    config/            env-based configuration loading
    grpcserver/         gRPC server wiring
    postgres/           database connection/pool setup
  wallet/               wallet domain logic
proto/                  protobuf service/message definitions
gen/                    generated protobuf/gRPC code
db/
  init/                 scripts run on first Postgres container start
  migrations/           schema migrations
docs/                   design notes and reading material
```

## Prerequisites

- Go 1.26+
- Docker and Docker Compose (for the full local stack)
- `protoc` / `buf` if you need to regenerate code from `proto/`

## Getting started

Copy the example environment file and adjust as needed:

```bash
cp .env.example .env
```

### Run with Docker Compose (recommended)

Starts Postgres and the API with hot reload:

```bash
make dev
```

Other useful targets:

```bash
make dev-detach   # same, but in the background
make logs         # follow the api container's logs
make ps           # show stack status
make restart      # restart the api container
make down         # stop the stack (keeps data)
make clean        # stop the stack and wipe volumes + local build artifacts
```

### Run locally (no Docker)

Requires a reachable Postgres instance matching your `DB_*` env vars:

```bash
make run
```

### Build a production image

```bash
make docker-build   # builds the distroless image
make prod-up        # runs the stack with only the production image (no hot reload)
```

## Configuration

Configuration is loaded from environment variables (see `internal/platform/config/config.go`). Defaults are provided for local development; `DB_PASSWORD` must be set explicitly.

| Variable                | Default         | Description                          |
|-------------------------|-----------------|---------------------------------------|
| `GRPC_ADDR`             | `:50051`        | gRPC listen address                   |
| `DB_HOST`               | `localhost`     | Postgres host                         |
| `DB_PORT`               | `5432`          | Postgres port                         |
| `DB_USER`               | `postgres`      | Postgres user                         |
| `DB_PASSWORD`           | *(required)*    | Postgres password                     |
| `DB_NAME`               | `wallet_ledger` | Postgres database name                |
| `DB_SSLMODE`            | `disable`       | Postgres SSL mode                     |
| `DB_MAX_CONNS`          | `20`            | Max connections in the pool           |
| `DB_MIN_CONNS`          | `2`             | Min connections in the pool           |
| `DB_CONN_MAX_LIFETIME`  | `30m`           | Max connection lifetime               |
| `DB_CONN_MAX_IDLE_TIME` | `5m`            | Max connection idle time              |
| `SHUTDOWN_TIMEOUT`      | `15s`           | Grace period for shutdown             |

## Development

```bash
make fmt    # gofmt
make vet    # go vet
make test   # go test ./...
make tidy   # go mod tidy
```

Run `make help` to list all available targets.
