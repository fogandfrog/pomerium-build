// Copyright 2026 Pomerium Build contributors. Licensed under Apache-2.0.
package jws

import (
	"encoding/base64"
	"strings"
	"testing"
)

// Session tokens are parsed before their signature is checked. A token whose
// header embeds a private key must be refused before the key is validated
// (CVE-2026-116587). This avoids importing go-jose so that it runs unchanged
// against whichever major version the selected Pomerium source uses.
func TestIndependentSessionDecoderRejectsEmbeddedPrivateKey(t *testing.T) {
	signer, err := NewHS256Signer(make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}

	valid, err := signer.Marshal(map[string]any{"sub": "user"})
	if err != nil {
		t.Fatal(err)
	}
	var claims map[string]any
	if err := signer.Unmarshal(valid, &claims); err != nil || claims["sub"] != "user" {
		t.Fatalf("valid session rejected: claims=%v err=%v", claims, err)
	}

	// Placeholder values: only the presence of private fields matters.
	encode := base64.RawURLEncoding.EncodeToString
	header := `{"alg":"HS256","jwk":{"kty":"RSA","n":"AQAB","e":"AQAB","d":"AQAB","p":"AQAB","q":"AQAB"}}`
	token := encode([]byte(header)) + "." + encode([]byte(`{}`)) + "." + encode([]byte("unsigned"))
	err = signer.Unmarshal([]byte(token), &claims)
	if err == nil || !strings.Contains(err.Error(), "JWK contains private parameters") {
		t.Fatalf("embedded private key was not refused before validation: %v", err)
	}
}
