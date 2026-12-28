# Contributing

This repository builds and packages the wireless CarPlay and Android Auto stack for Linux-based Hyundai and Kia Gen5W_L head units (`260128` and `260820`).

## Host build tools

Host builds require:

- `zig` (0.14.0) for cross-compiling glibc 2.25 shared libraries
- Homebrew `llvm` (`clang`, `lld`, `llvm-objdump`)
- `rustup` with the `x86_64-unknown-linux-musl` target
- `python3` and standard POSIX tools (`sh`, `awk`, `sed`, `sha256sum` or `shasum`, `cmp`)

## Target constraints

Code running on Gen5W_L head units must follow these constraints:

- **glibc 2.25 C shims (`vendor/cpaac.c`, `vendor/aawireless.c`, `hudshim.c`):** Do not call `fstat()` directly; glibc 2.25 does not export a direct `fstat` symbol. Use `lseek(fd, 0, SEEK_END)` for file size checks, or explicit kernel syscalls where metadata is required. Avoid thread-local storage that emits `__tls_get_addr`.
- **Intel Atom E3940 (Silvermont/Goldmont) ABI:** Target x86-64 without `avx`, `avx2`, `bmi`, `bmi2`, or `lzcnt` (`-mno-avx -mno-avx2 -mno-bmi -mno-bmi2 -mno-lzcnt`). Compiled car binaries and shared objects must not contain unsupported instructions on the hot path.
- **BusyBox 1.23.2 shell scripts (`templates/iap2_bridge.sh.in`, `usb-control/payload.sh`, `scripts/*.sh`):** Write strict POSIX `/bin/sh`. Do not use `awk -v var=val` (BusyBox 1.23.2 `awk` aborts with `free(): invalid pointer` on the head unit; pass values via `ENVIRON["VAR"]`). Do not rely on `grep -a` on binary files or GNU-only `sed`/`grep` flags.
- **Flash wear and Smack labels:** Keep runtime state, logs, and FIFOs in tmpfs (`/run/iap2bt` or `/tmp`) rather than `/rw_data`. Set Smack labels (`_` or `*` as appropriate) on files shared across system services.

## Licensing and privacy

- Never commit proprietary Hyundai, Kia, or LG firmware files (`vbtd-51`, `vbtd-63`, `libCarPlayAppFramework.so`, glibc system libraries, or decrypted firmware images). Collect unit inputs locally with `build/iap2-bridge/collect_from_unit.sh`.
- Never commit `AP.txt`, Wi-Fi passphrases, personal car diagnostic archives, or local scratch probe scripts.
- `third_party/ioniq5-mods/` is licensed under GPL-3.0-or-later (see `third_party/ioniq5-mods/SHARE-NOTES.md`). Keep attribution intact in `NOTICE.md`.

## Testing before opening a pull request

Run the local test suites from the repository root:

```sh
cargo test --locked --bins --manifest-path third_party/ioniq5-mods/iap2-bridge/Cargo.toml
bash build/iap2-bridge/gen_vspi.sh /tmp/test-vspi.bplist
cargo test --manifest-path build/iap2-bridge/out/vspi-gen/Cargo.toml
rm -f /tmp/test-vspi.bplist
```

Run the shell and C unit tests for any area you touch (`tests/*.sh`, `third_party/ioniq5-mods/iap2-bridge/hudshim/test/run.sh`, and `scripts/test-busybox.sh` when BusyBox 1.23.2 is available). Verify generated scripts pass `sh -n` and `bash -n`.

## Car testing

Do not bypass `scripts/preflight.sh` or `SHA256SUMS` verification on a vehicle. Keep a rollback USB stick (`addioCable-USB-Uninstall.zip` or `disable-ap` marker) on hand during hardware tests.
