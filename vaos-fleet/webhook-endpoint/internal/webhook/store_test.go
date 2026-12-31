package webhook

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestFileStorePersistsAcrossReopen(t *testing.T) {
	path := filepath.Join(t.TempDir(), "dedupe.json")
	s, err := OpenFileStore(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Record("d-1", "fleet:v1:o/r:issues:1:2026-12-09T21:29:00Z", time.Now().UTC()); err != nil {
		t.Fatal(err)
	}
	reopened, err := OpenFileStore(path)
	if err != nil {
		t.Fatal(err)
	}
	if ok, _ := reopened.SeenDelivery("d-1"); !ok {
		t.Fatal("delivery not persisted")
	}
	if ok, _ := reopened.SeenTrigger("fleet:v1:o/r:issues:1:2026-12-09T21:29:00Z"); !ok {
		t.Fatal("trigger not persisted")
	}
	if ok, _ := reopened.SeenDelivery("d-2"); ok {
		t.Fatal("unknown delivery reported seen")
	}
}

func TestFileStoreExactOrRefused(t *testing.T) {
	for name, content := range map[string]string{
		"corrupt":     "{nope",
		"wrong shape": `{"deliveries":{}}`,
		"extra field": `{"deliveries":{},"triggers":{},"surprise":1}`,
	} {
		path := filepath.Join(t.TempDir(), "dedupe.json")
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := OpenFileStore(path); err == nil {
			t.Fatalf("%s store was not refused", name)
		}
	}
}

func TestFileSinkAndFileStop(t *testing.T) {
	dir := t.TempDir()
	sink := NewFileSink(filepath.Join(dir, "outbox.jsonl"))
	if err := sink.Deliver(Handoff{Schema: Schema, DeliveryID: "d-1"}); err != nil {
		t.Fatal(err)
	}
	if err := sink.Deliver(Handoff{Schema: Schema, DeliveryID: "d-2"}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dir, "outbox.jsonl"))
	if err != nil || len(data) == 0 {
		t.Fatalf("outbox: %v", err)
	}

	stop := FileStop{Path: filepath.Join(dir, "stop.json")}
	if stopped, err := stop.Stopped(); err != nil || stopped {
		t.Fatalf("missing stop mirror: %v %v", stopped, err)
	}
	_ = os.WriteFile(stop.Path, []byte(`{"stopped":true,"reason":"owner stop"}`), 0o600)
	if stopped, err := stop.Stopped(); err != nil || !stopped {
		t.Fatalf("stop mirror: %v %v", stopped, err)
	}
	_ = os.WriteFile(stop.Path, []byte(`{}`), 0o600)
	if _, err := stop.Stopped(); err == nil {
		t.Fatal("malformed stop mirror must error (handler fails closed)")
	}
}
