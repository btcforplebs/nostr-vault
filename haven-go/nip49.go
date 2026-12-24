package main

import "github.com/barrydeen/haven/internal/nip49"

// cshared.go's names for the shared NIP-49 code (internal/nip49).
var (
	encryptNIP49Payload = nip49.Encrypt
	decryptNIP49Payload = nip49.Decrypt

	errNIP49Short   = nip49.ErrShort
	errNIP49Version = nip49.ErrVersion
)
