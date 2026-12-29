package nostr

import (
	"context"
	"time"
)

// WithResumeWindow makes a pool subscription ask for the last d again when a
// dropped relay comes back, instead of only what is dated after the drop. For
// events whose created_at says little about when they were sent (gift wraps
// are backdated by up to two days).
type WithResumeWindow time.Duration

func (WithResumeWindow) IsSubscriptionOption() {}

// resumeSince is where a dropped relay's subscription picks up again.
func resumeSince(opts []SubscriptionOption) Timestamp {
	for _, opt := range opts {
		if w, ok := opt.(WithResumeWindow); ok {
			return Timestamp(time.Now().Add(-time.Duration(w)).Unix())
		}
	}
	return Now()
}

// SubManyNotifyEOSE is SubscribeManyNotifyEOSE for several filters in one REQ.
func (pool *SimplePool) SubManyNotifyEOSE(ctx context.Context, urls []string, filters Filters, eoseChan chan struct{}, opts ...SubscriptionOption) chan RelayEvent {
	return pool.subMany(ctx, urls, filters, eoseChan, opts...)
}
