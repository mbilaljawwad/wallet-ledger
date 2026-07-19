package main

import (
	"context"
	"log"
	"os/signal"
	"syscall"

	"github.com/mbilaljawwad/wallet-ledger/internal/platform/config"
)

func main() {
	cfg, err := config.Load()
	if err != nil {
		log.Fatalf("load config: %v", err)
	}

	log.Printf("wallet-ledger api starting, grpc addr=%s db=%s:%s/%s", cfg.GRPCAddr, cfg.DBHost, cfg.DBPort, cfg.DBName)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	<-ctx.Done()
	log.Println("shutdown signal received, exiting")
}
