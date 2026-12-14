package catalog

import (
	"sync"

	"github.com/pocketbase/pocketbase/core"
)

// Hub wakes long-polling clients when the change counter moves.
type Hub struct {
	mu   sync.Mutex
	cur  int64
	wake chan struct{}
}

func newHub() *Hub { return &Hub{wake: make(chan struct{})} }

// NewHub is exported for tests.
func NewHub() *Hub { return newHub() }

func (h *Hub) seq() int64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.cur
}

func (h *Hub) set(v int64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if v > h.cur {
		h.cur = v
		close(h.wake)
		h.wake = make(chan struct{})
	}
}

// bump reads the latest counter from the database and wakes waiters. Device
// heartbeats don't move the counter, so wake waiters regardless.
func (h *Hub) bump(app core.App) {
	v, err := currentSeq(app.DB())
	h.mu.Lock()
	defer h.mu.Unlock()
	if err == nil && v > h.cur {
		h.cur = v
	}
	close(h.wake)
	h.wake = make(chan struct{})
}

// changed returns a channel closed on the next change.
func (h *Hub) changed(since int64) <-chan struct{} {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.cur > since {
		c := make(chan struct{})
		close(c)
		return c
	}
	return h.wake
}
