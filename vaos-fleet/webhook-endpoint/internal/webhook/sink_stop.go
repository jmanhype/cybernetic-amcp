package webhook

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
)

func bytesReader(b []byte) io.Reader { return bytes.NewReader(b) }

// MemorySink collects handoffs in process (tests).
type MemorySink struct {
	mu       sync.Mutex
	Handoffs []Handoff
	Err      error // if set, Deliver fails with it
}

func (s *MemorySink) Deliver(h Handoff) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.Err != nil {
		return s.Err
	}
	s.Handoffs = append(s.Handoffs, h)
	return nil
}

// FileSink appends one JSON handoff per line to an outbox file.
// Append-only: records are never rewritten or deleted here.
type FileSink struct {
	mu   sync.Mutex
	path string
}

// NewFileSink returns a JSONL outbox sink at path.
func NewFileSink(path string) *FileSink { return &FileSink{path: path} }

func (s *FileSink) Deliver(h Handoff) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := os.MkdirAll(filepath.Dir(s.path), 0o750); err != nil {
		return err
	}
	f, err := os.OpenFile(s.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	return json.NewEncoder(f).Encode(h)
}

// StaticStop is a fixed StopChecker (tests; and the explicit
// "no stop mirror configured" value in main, which logs a warning).
type StaticStop struct {
	IsStopped bool
	Err       error
}

func (s StaticStop) Stopped() (bool, error) { return s.IsStopped, s.Err }

// FileStop mirrors the fleet's global stop from a JSON file of the form
// {"stopped": true, "reason": "..."} written by whatever process syncs
// the fleet audit record (see StopChecker for the authority note).
// A missing file means no stop has been mirrored; a malformed file is
// an error, and the handler fails closed on it.
type FileStop struct{ Path string }

func (s FileStop) Stopped() (bool, error) {
	data, err := os.ReadFile(s.Path)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	var state struct {
		Stopped *bool  `json:"stopped"`
		Reason  string `json:"reason"`
	}
	if err := json.Unmarshal(data, &state); err != nil || state.Stopped == nil {
		return false, fmt.Errorf("stop mirror %s malformed", s.Path)
	}
	return *state.Stopped, nil
}
