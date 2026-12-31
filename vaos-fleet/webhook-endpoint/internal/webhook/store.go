package webhook

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// MemoryStore is an in-process DedupeStore (tests, single-instance dev).
type MemoryStore struct {
	mu         sync.Mutex
	deliveries map[string]time.Time
	triggers   map[string]time.Time
}

// NewMemoryStore returns an empty MemoryStore.
func NewMemoryStore() *MemoryStore {
	return &MemoryStore{deliveries: map[string]time.Time{}, triggers: map[string]time.Time{}}
}

func (s *MemoryStore) SeenDelivery(id string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.deliveries[id]
	return ok, nil
}

func (s *MemoryStore) SeenTrigger(id string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.triggers[id]
	return ok, nil
}

func (s *MemoryStore) Record(deliveryID, triggerID string, at time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if deliveryID != "" {
		s.deliveries[deliveryID] = at
	}
	if triggerID != "" {
		s.triggers[triggerID] = at
	}
	return nil
}

type fileState struct {
	Deliveries map[string]time.Time `json:"deliveries"`
	Triggers   map[string]time.Time `json:"triggers"`
}

// FileStore persists transport dedupe as one JSON document, written
// atomically (temp file + rename). Restore is exact-or-refused, in the
// fleet's discipline: a corrupt or wrong-shaped file is an error, never
// a silently emptied store — the handler fails closed on it.
//
// Serverless note: a local file is not shared across instances and may
// not survive them. A hosted deployment implements DedupeStore over the
// platform's KV/table store with conditional writes; this implementation
// is for self-hosted single-instance use.
type FileStore struct {
	mu    sync.Mutex
	path  string
	state fileState
}

// OpenFileStore loads (or initialises) the store at path.
func OpenFileStore(path string) (*FileStore, error) {
	s := &FileStore{path: path, state: fileState{
		Deliveries: map[string]time.Time{}, Triggers: map[string]time.Time{},
	}}
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	var state fileState
	dec := json.NewDecoder(bytesReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&state); err != nil {
		return nil, fmt.Errorf("dedupe store %s refused (exact-or-refused): %w", path, err)
	}
	if state.Deliveries == nil || state.Triggers == nil {
		return nil, fmt.Errorf("dedupe store %s refused (exact-or-refused): missing maps", path)
	}
	s.state = state
	return s, nil
}

func (s *FileStore) SeenDelivery(id string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.state.Deliveries[id]
	return ok, nil
}

func (s *FileStore) SeenTrigger(id string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.state.Triggers[id]
	return ok, nil
}

func (s *FileStore) Record(deliveryID, triggerID string, at time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if deliveryID != "" {
		s.state.Deliveries[deliveryID] = at
	}
	if triggerID != "" {
		s.state.Triggers[triggerID] = at
	}
	data, err := json.MarshalIndent(s.state, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(s.path), 0o750); err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, append(data, '\n'), 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}
