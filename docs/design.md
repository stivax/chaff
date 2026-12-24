# Design

A short description of how Chaff stores data. The code is the reference.

## Container

One file in the app's private storage, 1, 2, 4 or 8 GiB, chosen at setup and
filled completely. It is divided into 64 KiB blocks.

| Blocks | Content |
|---|---|
| 0 | Random bytes. The first 16 are the Argon2id salt |
| 1 up to 16 384, or up to the bitmap in the smallest container | Base region: root blocks, and also index and media blocks |
| the rest | General region: index and media blocks |
| last 2 | Occupancy bitmap, two alternating generations |

Every block except block 0 is `nonce (24) ‖ ciphertext (65 496) ‖ tag (16)`.
Type, length, version and padding are inside the ciphertext. Unused blocks are
produced by the same cipher under a throw-away key, so they have the same form
as used ones.

## Cryptography

All primitives except the Keystore HMAC come from libsodium, called through
`dart:ffi`.

| Purpose | Primitive |
|---|---|
| Passphrase to key | Argon2id, 256 MB, 3 iterations, parallelism 1 |
| Key derivation | HKDF-SHA-512 |
| Block encryption | XChaCha20-Poly1305, random nonce |
| Device and burn keys | HMAC in the Android Keystore, in StrongBox where available |

A third Keystore key can bind a space to the device. Every search tries it, but
no current version creates such a space. The wipe after ten failed attempts replaces all three.

```
passphrase ── Argon2id ──► KEK ──► root block position and key
                                        │
                                   root block holds a random DEK
                                        │
                                   HKDF(DEK, block index) ──► block key
```

**Finding a space.** The position of a root block is computed from the key.
Opening tries a fixed set of positions and either one decrypts or none does.
A wrong passphrase and a space that does not exist give the same result, and
opening is padded to a constant duration of about five seconds. On the slowest
devices the work itself can take longer than that, and a duress opening
slightly longer still.

**Each space has its own random data key**, and there is no master key. Spaces
created to burn also depend on one shared Keystore key.

**Duress.** Spaces created to burn mix a separate Keystore key into their KEK.
Entering a duress passphrase makes the app try to delete and recreate that key.
Once the old key is gone, no such space can be opened, even if creating the new
key or opening the ordinary space then fails. No list of them exists.

## Writing

Changes collect in memory and are saved once, when the space closes. Writes are
copy-on-write with two alternating root generations, so an interrupted save
leaves the previous state readable. Each save is rounded up to 512 blocks
(32 MB), or to 4, 16, 64… times that for larger sessions. The difference is
filled with noise and re-encrypted existing blocks taken from the whole
container. A space that has run out of room can write fewer.

## Code layout

| Path | Content |
|---|---|
| `lib/core/container` | Block grid, allocation, copy-on-write. The only code that touches the file |
| `lib/core/crypto`, `lib/core/keys` | libsodium bindings, key memory, Keystore |
| `lib/core/session`, `lib/core/space` | Opening, creating, saving and destroying spaces |
| `lib/core/platform`, `android/` | Camera, audio and system bridges in Kotlin |
| `lib/features` | One folder per screen, state in Cubits |
| `test`, `integration_test` | Host tests, and tests that need a device |
