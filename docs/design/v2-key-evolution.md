# Note: Future Bitwarden V2 Key Evolution

Status: tracked for future work (no action required yet).

## What Triwarden supports today

- **User keys**: 64-byte legacy AES-256-CBC + HMAC-SHA256 keys and V2 69-byte XAES-256-GCM `COSE_Key` (`alg: -70010`), plus account-key signature verification (`ML-DSA-44`).
- **Sealed cipher blobs (`SealedCipherBlob` v1 / `DataEnvelope`)**:
  - Unsealing `AES-256-GCM` (`alg: 3`), `XAES-256-GCM` (`alg: -70010`), and legacy `XChaCha20-Poly1305` (`alg: -70000`) content-encryption keys.
  - Sealing new personal V2 items and edits with fresh single-use `AES-256-GCM` CEKs wrapped under the per-item cipher key (`EncString.wrapCoseKey`).
  - Account-encrypted Bitwarden JSON import, vault export, org sharing, and Item Sends (`SendType = 2`).

## Deferred V2 evolution items

1. **Non-XAES-256-GCM `COSE_Key` in `SymmetricKeyPair`**
   - Today `SymmetricKeyPair(combined:)` accepts 64-byte legacy CBC-HMAC keys and 69-byte XAES-256-GCM `COSE_Key`s (via `VaultV2.parseKey`).
   - If Bitwarden later emits `AES-256-GCM` (`alg: 3`, 65-byte padded `COSE_Key`) or `XChaCha20-Poly1305` (`alg: -70000`) for long-lived `cipher.key`, `attachment.key`, or `userKey`, extend `SymmetricKeyPair` and `VaultV2` to parse the general `COSE_Key` algorithm and dispatch AEAD accordingly.
   - Invariant: preserve strict algorithm-to-key binding so a key typed for one COSE algorithm cannot open a message declaring another.

2. **Post-Quantum composite KEM organization keys (`v2-argon2id-pq`)**
   - Bitwarden's PQ test vectors (`test-vectors/users/v2-argon2id-pq.json`) wrap organization keys with `id-MLKEM1024-ECDH-P384-SHA3-256` (`alg: -72000`) instead of RSA-OAEP (`4.…`).
   - Implement when Bitwarden Cloud / Vaultwarden enables PQ organization key exchange in production; until then, RSA-OAEP remains active and `Keyring` safely marks unreadable orgs in `failedOrgs` without crashing.

3. **Organization-vault blob encryption (Bitwarden PM-32430)**
   - Upstream Bitwarden currently restricts `EncryptMode::Blob` to personal items (`organization_id == nil`); organization ciphers remain field-level encrypted (`orgKey.isV2 == false`).
   - When upstream enables blob encryption for organizations, `CipherEditor.newCipher` and `sharedCipher` can opt into blob mode based on organization security state.
