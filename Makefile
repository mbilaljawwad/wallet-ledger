IMAGE       := wallet-ledger-api
DEV_TAG     := $(IMAGE):dev
PROD_TAG    := $(IMAGE):latest

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z0-9_-]+:.*##' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*##"}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

## --- local (no docker) ------------------------------------------------------

.PHONY: run
run: ## Run the API locally with `go run` (needs Postgres reachable at DB_* env vars)
	go run ./cmd/api

.PHONY: build
build: ## Compile the API binary locally into ./bin/api
	CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ./bin/api ./cmd/api

.PHONY: test
test: ## Run the Go test suite
	go test ./...

.PHONY: fmt
fmt: ## Format all Go source
	gofmt -l -w .

.PHONY: vet
vet: ## Run go vet
	go vet ./...

.PHONY: tidy
tidy: ## Tidy go.mod/go.sum
	go mod tidy

## --- docker compose (dev, hot reload via air) -------------------------------

.PHONY: dev
dev: ## Start the full stack with hot reload (air) in the foreground
	docker compose up --build

.PHONY: dev-detach
dev-detach: ## Start the full stack with hot reload in the background
	docker compose up --build -d

.PHONY: logs
logs: ## Follow the api container's logs
	docker compose logs -f api

.PHONY: ps
ps: ## Show status of the compose stack
	docker compose ps

.PHONY: down
down: ## Stop the compose stack (keeps volumes/data)
	docker compose down

.PHONY: restart
restart: ## Restart the api container (useful if air gets stuck)
	docker compose restart api

.PHONY: clean
clean: ## Stop the stack and remove volumes (drops the Postgres data!) and local build artifacts
	docker compose down -v
	rm -rf ./bin ./tmp

## --- docker (production image) ----------------------------------------------

.PHONY: docker-build
docker-build: ## Build the production (distroless) image, ignoring the dev override
	docker build -t $(PROD_TAG) --target final .

.PHONY: docker-run
docker-run: ## Run the production image standalone (requires a reachable Postgres)
	docker run --rm -p 50051:50051 --env-file .env $(PROD_TAG)

.PHONY: prod-up
prod-up: ## Start the compose stack using only the production image (no hot reload override)
	docker compose -f docker-compose.yml up --build -d

.PHONY: prod-down
prod-down: ## Stop the production-only compose stack
	docker compose -f docker-compose.yml down
