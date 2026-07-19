---
name: grpc-go
description: Design and implement gRPC services in Go for this project — proto layout and conventions, server wiring, interceptors (auth, logging, recovery, validation), error mapping, streaming, timeouts/cancellation, and testing. Use when adding a new gRPC service/method, writing or reviewing .proto files, wiring a gRPC server or client, adding interceptors/middleware, mapping domain errors to gRPC status codes, or debugging gRPC deadlines/streaming issues. Triggers on "grpc", "protobuf", "proto file", "rpc", "grpc server", "grpc client", "interceptor", "grpc status", "streaming rpc", "grpc-gateway".
---

# gRPC in Go

Practical conventions for building gRPC services in Go on top of this project's
[[backend-architecture-go]] layout. gRPC is a **transport adapter** — it sits at the edge of a
module (`http_handler.go`'s sibling, `grpc_handler.go`) and translates between wire types and
domain types. It never contains business logic.

## Decision guide

| Situation | Guidance |
|---|---|
| New RPC on an existing service | Add to the existing `.proto`, regenerate, implement in the module's grpc handler |
| New bounded context / module needs its own service | New `.proto` file + new `*Server` implementation, one per module |
| Client needs a live/incremental feed (balance updates, order status) | Server-streaming RPC |
| Client uploads a bounded but large payload in chunks | Client-streaming RPC |
| Simple ask/answer, no partial results needed | Unary RPC (default choice — prefer this unless streaming is a real requirement) |

---

## 1. Proto layout and conventions

```
/proto
  /wallet/v1
    wallet.proto
  /ledger/v1
    ledger.proto
  /common/v1
    money.proto        # shared value types (Money, Pagination, etc.)
/internal
  /wallet
    grpc_handler.go     # implements the generated *Server interface
/gen                    # generated code, committed or generated in CI — pick one, be consistent
  /wallet/v1
    wallet.pb.go
    wallet_grpc.pb.go
```

Rules:
- Package every service by domain **and** version: `package wallet.v1;` in
  `proto/wallet/v1/wallet.proto`. The version segment is what lets you introduce
  `wallet.v2.WalletService` later without breaking v1 clients.
- One proto package per module, mirroring the `internal/<module>` boundary from
  [[backend-architecture-go]] — a proto service should not span two domain modules.
- Request/response messages are named `<Method>Request` / `<Method>Response`, even when a message
  would otherwise be identical to another — don't reuse message types across methods. This keeps
  every RPC independently evolvable.
- Never reuse a domain/DB entity message as a request or response type directly. Define API
  messages separately from internal domain types, even when they look identical today — they will
  diverge, and coupling them leaks storage schema into the public API.
- Use `google.protobuf.Timestamp`, not an `int64` unix field, for time. Use a shared `Money`
  message (`{ string currency = 1; int64 minor_units = 2; }`) — never a `double` for money.
- Mark fields `optional` explicitly when "unset" is meaningfully different from "zero value";
  otherwise proto3's implicit zero-value-means-absent will silently misbehave for numeric fields.
- Reserve field numbers of removed fields (`reserved 4;`) instead of letting them be reused.
- Run `buf lint` / `buf breaking` (or `protoc` + `protolock`) in CI to catch breaking wire changes
  before they merge — a manual proto review will eventually miss a renumbered field.

---

## 2. Server wiring

```go
// cmd/api/main.go — wiring only, per [[backend-architecture-go]] §1
func main() {
    ...
    grpcServer := grpc.NewServer(
        grpc.ChainUnaryInterceptor(
            recoveryUnaryInterceptor(),
            loggingUnaryInterceptor(logger),
            authUnaryInterceptor(authenticator),
            validationUnaryInterceptor(),
        ),
        grpc.ChainStreamInterceptor(
            recoveryStreamInterceptor(),
            loggingStreamInterceptor(logger),
            authStreamInterceptor(authenticator),
        ),
    )

    walletv1.RegisterWalletServiceServer(grpcServer, wallet.NewGRPCHandler(walletService))
    ledgerv1.RegisterLedgerServiceServer(grpcServer, ledger.NewGRPCHandler(ledgerService))

    reflection.Register(grpcServer) // dev/debugging only — gate behind env if exposed externally

    lis, err := net.Listen("tcp", cfg.GRPCAddr)
    if err != nil {
        log.Fatalf("listen: %v", err)
    }
    if err := grpcServer.Serve(lis); err != nil {
        log.Fatalf("serve: %v", err)
    }
}
```

```go
// internal/wallet/grpc_handler.go — thin adapter, no business logic
type GRPCHandler struct {
    walletv1.UnimplementedWalletServiceServer
    service *Service
}

func NewGRPCHandler(s *Service) *GRPCHandler { return &GRPCHandler{service: s} }

func (h *GRPCHandler) GetWallet(ctx context.Context, req *walletv1.GetWalletRequest) (*walletv1.GetWalletResponse, error) {
    id, err := ParseID(req.GetWalletId())
    if err != nil {
        return nil, status.Errorf(codes.InvalidArgument, "invalid wallet_id: %v", err)
    }

    w, err := h.service.GetByID(ctx, id)
    if err != nil {
        return nil, toGRPCStatus(err) // see §4
    }

    return &walletv1.GetWalletResponse{Wallet: toProto(w)}, nil
}
```

Rules:
- Always embed `Unimplemented<Service>Server` so adding new RPCs to the proto doesn't break the
  build for handlers that haven't implemented them yet.
- The handler's only jobs: parse/validate wire input into domain types, call exactly one service
  method, map the domain result/error back to a proto response/status. If a handler method is
  doing more than that, the logic belongs in the service layer instead.
- Keep proto↔domain conversion functions (`toProto`, `fromProto`) in the module's grpc file, not
  scattered inline — makes them easy to unit test independently of the RPC plumbing.

---

## 3. Interceptors

Order matters — interceptors run in the order listed in `ChainUnaryInterceptor`. Standard order:
**recovery → logging/tracing → auth → validation** → handler. Recovery must be outermost so a
panic anywhere downstream still returns a proper gRPC error instead of killing the connection.

```go
func recoveryUnaryInterceptor() grpc.UnaryServerInterceptor {
    return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (resp any, err error) {
        defer func() {
            if r := recover(); r != nil {
                err = status.Errorf(codes.Internal, "panic: %v", r)
            }
        }()
        return handler(ctx, req)
    }
}

func authUnaryInterceptor(a Authenticator) grpc.UnaryServerInterceptor {
    return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
        if isPublicMethod(info.FullMethod) {
            return handler(ctx, req)
        }
        md, ok := metadata.FromIncomingContext(ctx)
        if !ok {
            return nil, status.Error(codes.Unauthenticated, "missing metadata")
        }
        principal, err := a.Authenticate(ctx, md.Get("authorization"))
        if err != nil {
            return nil, status.Error(codes.Unauthenticated, "invalid credentials")
        }
        return handler(context.WithValue(ctx, principalKey{}, principal), req)
    }
}
```

Rules:
- Use `google.golang.org/grpc/reflection` and `grpc.ChainUnaryInterceptor` — don't hand-roll
  interceptor chaining.
- Validation belongs in an interceptor (e.g. via `protovalidate` / `buf.build/protovalidate` from
  proto field constraints) so every handler gets it uniformly, not copy-pasted per method.
- Don't put per-domain authorization (e.g. "does this user own this wallet") in a generic
  interceptor — that needs domain context and belongs in the service layer. Interceptors handle
  *authentication* and coarse-grained access (is there a valid principal at all); the service
  layer handles *authorization* against domain state.
- For streaming RPCs, wrap `grpc.ServerStream` to inject/extend context the same way, since stream
  interceptors receive the stream, not a plain `ctx`.

---

## 4. Error mapping

Domain and service layers must never import `google.golang.org/grpc/status` — that would leak a
transport concern into the domain, per [[backend-architecture-go]] §1's "no infra imports" rule.
Centralize the mapping in the grpc handler file instead:

```go
// internal/wallet/grpc_errors.go
func toGRPCStatus(err error) error {
    switch {
    case errors.Is(err, ErrNotFound):
        return status.Error(codes.NotFound, err.Error())
    case errors.Is(err, ErrInsufficientFunds):
        return status.Error(codes.FailedPrecondition, err.Error())
    case errors.Is(err, ErrInvalidAmount):
        return status.Error(codes.InvalidArgument, err.Error())
    default:
        return status.Error(codes.Internal, "internal error") // don't leak internal error text
    }
}
```

Rules:
- Map every known domain sentinel error explicitly; let anything unmapped fall through to
  `codes.Internal` with a generic message — never return a raw `err.Error()` for unmapped errors,
  since that risks leaking internal details (SQL text, file paths) to clients.
- Use `status.WithDetails` (via `google.rpc.ErrorInfo`/`BadRequest`) when a client needs
  structured error data beyond a message string, rather than encoding structure into the message
  text.
- Pick codes precisely: `InvalidArgument` (bad request shape) vs. `FailedPrecondition` (valid
  request, invalid current state — e.g. insufficient funds) vs. `NotFound` vs. `AlreadyExists` vs.
  `PermissionDenied` vs. `Aborted` (optimistic-concurrency conflict — pairs with the `version`
  check in [[backend-architecture-go]] §3/§5, tells the client "retry"). Defaulting everything to
  `Internal` or `Unknown` makes clients unable to distinguish retryable from non-retryable errors.

---

## 5. Streaming, deadlines, and cancellation

```go
func (h *GRPCHandler) StreamBalance(req *walletv1.StreamBalanceRequest, stream walletv1.WalletService_StreamBalanceServer) error {
    updates, unsubscribe := h.service.SubscribeBalance(stream.Context(), req.GetWalletId())
    defer unsubscribe()

    for {
        select {
        case <-stream.Context().Done():
            return stream.Context().Err()
        case u, ok := <-updates:
            if !ok {
                return nil
            }
            if err := stream.Send(&walletv1.StreamBalanceResponse{Balance: toProtoMoney(u)}); err != nil {
                return err
            }
        }
    }
}
```

Rules:
- Always propagate `ctx`/`stream.Context()` down into service and repository calls — a client
  that disconnects or hits its deadline must cancel in-flight DB queries, not leave them running.
- Server-side, set a sane default deadline for unary calls that don't specify one; don't let a
  client's omission mean "wait forever." Client-side, always call with a bounded
  `context.WithTimeout`, never a bare `context.Background()`.
- For server-streaming, `unsubscribe()`/cleanup on every exit path (including the client
  cancelling) — a `defer` right after subscribing, as above, is the safest place for it.
- Distinguish `context.Canceled` (client hung up — not an error worth alerting on) from
  `context.DeadlineExceeded` (worth surfacing) in logging/metrics.

---

## 6. Testing

- Test the handler with `bufconn` (in-memory gRPC connection) rather than binding a real port —
  faster and avoids port collisions in CI.
- Unit test `toProto`/`fromProto`/`toGRPCStatus` as plain functions — no gRPC machinery needed.
- Test the service layer against the fake `Repository` from [[backend-architecture-go]] §2; the
  grpc handler test only needs to prove request→domain→response wiring is correct, not re-verify
  business rules already covered by service-layer tests.

## Checklist for a new gRPC method

1. Add the RPC + request/response messages to the module's `.proto`, run `buf breaking` locally.
2. Regenerate (`buf generate`).
3. Implement/extend `internal/<module>/grpc_handler.go`: parse → call one service method → map.
4. Add/extend `toGRPCStatus` for any new domain error the service method can return.
5. Add a `bufconn`-based handler test plus a unit test for any new conversion function.
