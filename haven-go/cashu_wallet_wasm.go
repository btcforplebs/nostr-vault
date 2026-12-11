//go:build js && wasm

package main

// The built-in Cashu wallet in the browser (W3): the same engine and JSON
// bridge the apps call through cashu_wallet_cshared.go, with the state kept
// by the page (web-vault/src/net/cashu/store.js, AES-GCM in IndexedDB).
//
//	havenCashuOpen(id, store) -> Promise<string>   {"ok":true,"result":{"handle":n}}
//	  id     one per account, e.g. the account's hex pubkey.
//	  store  { load() -> Promise<string|null>, save(json) -> Promise<void> }
//	         save must settle only once the write is durable: the engine
//	         calls a mint only after it does.
//	havenCashuCall(handle, method, argsJSON) -> Promise<string>
//	  wallet.BridgeCall's reply; calls that reach a mint can take up to 2 min.
//	havenCashuClose(handle)

import (
	"context"
	"errors"
	"syscall/js"

	"github.com/barrydeen/haven/wallet"
)

func init() {
	js.Global().Set("havenCashuOpen", js.FuncOf(jsCashuOpen))
	js.Global().Set("havenCashuCall", js.FuncOf(jsCashuCall))
	js.Global().Set("havenCashuClose", js.FuncOf(func(_ js.Value, args []js.Value) any {
		if len(args) > 0 {
			wallet.BridgeClose(args[0].Int())
		}
		return nil
	}))
}

// stringPromise runs fn on a goroutine (it may block on the store's
// Promises) and resolves a JS Promise with its string.
func stringPromise(fn func() string) js.Value {
	executor := js.FuncOf(func(_ js.Value, args []js.Value) any {
		resolve := args[0]
		go func() { resolve.Invoke(fn()) }()
		return nil
	})
	defer executor.Release()
	return js.Global().Get("Promise").New(executor)
}

// jsAwait blocks this goroutine (never the event loop's) until p settles.
func jsAwait(p js.Value) (js.Value, error) {
	if p.Type() != js.TypeObject || p.Get("then").Type() != js.TypeFunction {
		return p, nil
	}
	type settled struct {
		v   js.Value
		err error
	}
	ch := make(chan settled, 1)
	var ok, fail js.Func
	ok = js.FuncOf(func(_ js.Value, a []js.Value) any {
		v := js.Undefined()
		if len(a) > 0 {
			v = a[0]
		}
		ch <- settled{v: v}
		return nil
	})
	fail = js.FuncOf(func(_ js.Value, a []js.Value) any {
		msg := "store failed"
		if len(a) > 0 && a[0].Truthy() {
			if m := a[0].Get("message"); m.Type() == js.TypeString {
				msg = m.String()
			} else {
				msg = a[0].Call("toString").String()
			}
		}
		ch <- settled{err: errors.New(msg)}
		return nil
	})
	p.Call("then", ok, fail)
	r := <-ch
	ok.Release()
	fail.Release()
	return r.v, r.err
}

func jsCashuStore(store js.Value) wallet.Store {
	return wallet.BytesStore{
		LoadBytes: func() ([]byte, error) {
			v, err := jsAwait(store.Call("load"))
			if err != nil || v.Type() != js.TypeString {
				return nil, err
			}
			return []byte(v.String()), nil
		},
		SaveBytes: func(b []byte) error {
			_, err := jsAwait(store.Call("save", string(b)))
			return err
		},
	}
}

func jsCashuOpen(_ js.Value, args []js.Value) any {
	if len(args) < 2 || args[0].Type() != js.TypeString || args[1].Type() != js.TypeObject {
		return stringPromise(func() string { return `{"ok":false,"error":"havenCashuOpen(id, store)","code":"bad_args"}` })
	}
	id, store := args[0].String(), args[1]
	return stringPromise(func() string { return string(wallet.BridgeOpenStore(id, jsCashuStore(store))) })
}

func jsCashuCall(_ js.Value, args []js.Value) any {
	if len(args) < 2 || args[0].Type() != js.TypeNumber || args[1].Type() != js.TypeString {
		return stringPromise(func() string { return `{"ok":false,"error":"havenCashuCall(handle, method, args)","code":"bad_args"}` })
	}
	handle, method := args[0].Int(), args[1].String()
	var raw []byte
	if len(args) > 2 && args[2].Type() == js.TypeString {
		raw = []byte(args[2].String())
	}
	return stringPromise(func() string { return string(wallet.BridgeCall(context.Background(), handle, method, raw)) })
}
