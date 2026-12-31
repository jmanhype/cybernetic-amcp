// Command webhook runs the VAOS Fleet GitHub App webhook endpoint.
//
// Configuration is environment-only; the webhook secret is read from the
// environment (a platform secret store in deployment), never from a file
// in this repo and never logged:
//
//	VAOS_GITHUB_WEBHOOK_SECRET  required
//	VAOS_FLEET_OWNER            required, canonical GitHub login
//	VAOS_FLEET_REPOS            required, comma-separated owner/name
//	VAOS_ADDR                   default :8080
//	VAOS_DEDUPE_FILE            default ./vaos-dedupe.json
//	VAOS_OUTBOX_FILE            default ./vaos-outbox.jsonl
//	VAOS_STOP_FILE              optional stop mirror (see webhook.FileStop)
//	VAOS_TIMESTAMP_WINDOW       default 15m (Go duration)
package main

import (
	"log"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/vaos-fleet/webhook-endpoint/internal/webhook"
)

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func main() {
	store, err := webhook.OpenFileStore(env("VAOS_DEDUPE_FILE", "./vaos-dedupe.json"))
	if err != nil {
		log.Fatalf("dedupe store: %v", err)
	}
	window, err := time.ParseDuration(env("VAOS_TIMESTAMP_WINDOW", "15m"))
	if err != nil {
		log.Fatalf("VAOS_TIMESTAMP_WINDOW: %v", err)
	}
	var repos []string
	for _, r := range strings.Split(os.Getenv("VAOS_FLEET_REPOS"), ",") {
		if r = strings.TrimSpace(r); r != "" {
			repos = append(repos, r)
		}
	}
	var stop webhook.StopChecker
	if path := os.Getenv("VAOS_STOP_FILE"); path != "" {
		stop = webhook.FileStop{Path: path}
	} else {
		log.Print("warning: VAOS_STOP_FILE unset; no endpoint stop mirror " +
			"(the fleet still enforces its own global stop at intake)")
	}
	h, err := webhook.NewHandler(webhook.Config{
		Secret:          []byte(os.Getenv("VAOS_GITHUB_WEBHOOK_SECRET")),
		Owner:           os.Getenv("VAOS_FLEET_OWNER"),
		Repos:           repos,
		Store:           store,
		Sink:            webhook.NewFileSink(env("VAOS_OUTBOX_FILE", "./vaos-outbox.jsonl")),
		Stop:            stop,
		TimestampWindow: window,
		Audit:           os.Stdout,
	})
	if err != nil {
		log.Fatalf("config: %v", err)
	}
	addr := env("VAOS_ADDR", ":8080")
	log.Printf("vaos-fleet webhook listening on %s (observe; doorbell only, no admission)", addr)
	srv := &http.Server{Addr: addr, Handler: h.Routes(), ReadHeaderTimeout: 10 * time.Second}
	log.Fatal(srv.ListenAndServe())
}
