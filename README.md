# Chaff

Chaff is an offline notebook for Android. Text notes, photos and audio go into
one encrypted file of a fixed size. The file can hold several independent
spaces, and the passphrase you type decides which one opens. Nothing in the
file says how many spaces there are.

> **Status: pre-release (0.1.x). No independent security audit has been done.**
> Read [what Chaff does not protect against](docs/threat-model.md#what-chaff-does-not-protect-against)
> before you trust it with anything that matters.

## What it does

- Keeps everything in a single container whose size is chosen once and never
  changes, and which looks like random data from the outside.
- Opens a space from its passphrase alone. There is no list of spaces and no
  counter, in the file or in the interface.
- Encrypts photos and audio in memory. They are never written to storage in
  the clear.
- Rounds each session's writes up to a few fixed sizes, so small sessions look
  alike. A session with a lot of media can reach a larger size.
- Blocks screenshots and the app-switcher preview.
- Has no accounts, no analytics and no crash reporting. The release build has
  no network permission; debug builds have one, because Flutter's tools need
  it. The app asks for the camera and the microphone, when you first use them.

There is **no recovery, no backup and no export**. If you forget a passphrase,
uninstall the app or lose the phone, the data is gone.

Changes are saved when you leave the space. If the app is killed before that,
everything from that session is lost, including photos and recordings.

## Documentation

- [Threat model and limits](docs/threat-model.md)
- [Design: container, cryptography, code layout](docs/design.md)
- [Reporting a vulnerability](SECURITY.md)

## Build

You need the Android SDK, JDK 17 or newer and NDK 28.2.13676358.

Requires Android 10 (API 29) or newer on the device. The toolchain is pinned in
[`tool/toolchain-versions.sh`](tool/toolchain-versions.sh): Flutter 3.44.0,
Gradle 9.1.0, AGP 9.0.1, Kotlin 2.3.20. libsodium 1.0.20 is built from source
and checked against a pinned SHA-256.

```sh
export ANDROID_NDK_HOME=<path to your NDK>
./tool/build_libsodium.sh
flutter pub get --enforce-lockfile
flutter build apk --debug
```

A release build needs your own signing key in `android/key.properties`.

## Test

```sh
./tool/build_libsodium_host.sh   # Linux: installs libsodium system-wide, uses sudo
flutter test
```

On macOS, `brew install libsodium` is enough. Tests in `integration_test/` need
a device, and some of them erase app data. Do not run them on a phone that
holds real notes.

## Contributing

Bug reports are welcome. Code contributions are not accepted at this stage; see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[GPL-3.0-only](LICENSE). The licence does not cover the name "Chaff" or its
logo. Third-party components are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
