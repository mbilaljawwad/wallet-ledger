# syntax=docker/dockerfile:1.7

## ---- builder ---------------------------------------------------------------
FROM golang:1.26-alpine AS builder

# Certs + git needed for module downloads over https; tzdata copied into the
# final image below since distroless/static has no timezone database.
RUN apk add --no-cache ca-certificates git tzdata

WORKDIR /src

# Copy module files first so `go mod download` is cached independently of
# source changes — this layer only invalidates when go.mod/go.sum change.
COPY go.mod go.sum* ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .

# Build with the module + build caches mounted (persist across builds instead
# of living inside the image), fully static (CGO disabled), stripped symbols,
# and trimmed paths for reproducible, minimal binaries.
ARG TARGETOS=linux
ARG TARGETARCH=amd64
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} \
    go build -trimpath -ldflags="-s -w" -o /out/api ./cmd/api

## ---- dev (hot reload) ---------------------------------------------------
# Reuses the builder stage's downloaded modules; source is bind-mounted over
# this at runtime by docker-compose.override.yml, so COPY . . above is only a
# fallback for running this stage standalone. Sits before `final` so a plain
# `docker build .` (no --target) still produces the production image.
FROM builder AS dev

ENV CGO_ENABLED=0

RUN --mount=type=cache,target=/go/pkg/mod \
    go install github.com/air-verse/air@latest

EXPOSE 50051

ENTRYPOINT ["air", "-c", ".air.toml"]

## ---- final -------------------------------------------------------------
FROM gcr.io/distroless/static-debian12:nonroot AS final

WORKDIR /app

COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder /out/api /app/api

# distroless/static:nonroot already runs as uid 65532; set explicitly for clarity.
USER 65532:65532

EXPOSE 50051

ENTRYPOINT ["/app/api"]
