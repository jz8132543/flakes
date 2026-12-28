# shoes-rs executable residency and build-size analysis

## Scope and current decision

The proxy service selected by `core = "shoes"` uses the upstream `cfal/shoes`
v0.3.8 Linux x86_64 musl release executable. This document records its actual
uncompressed executable size, whether its functionality can be reduced at build
time, what the existing server configuration uses, and how NixOS pins only the
executable's file-backed pages in guest memory.

The implementation deliberately does **not** lock the process's heap, stack,
thread stacks, allocator arenas, socket buffers, kernel memory, or other runtime
allocations. Those remain reclaimable and are subject to the Shoes service's
systemd memory controls. It does not claim to prevent the hypervisor from
swapping guest RAM on the host.

## Measured executable

The size was measured from the Nix store output of the package used by the
evaluated tyo0 configuration, not from the compressed GitHub tarball or a Btrfs
`du` result:

```sh
stat -c 'size_bytes=%s blocks=%b block_bytes=%B' \
  /nix/store/p9rkjxax0wranhlqd0hs6x838f3pqjxi-shoes-0.3.8/bin/shoes
```

Observed result on 2026-12-02:

| Measurement                                                  |                                                     Value |
| ------------------------------------------------------------ | --------------------------------------------------------: |
| Logical executable length (`st_size`)                        |                                          32,697,824 bytes |
| Logical size in MiB (32-bit binary MiB, `bytes / 1,048,576`) |                                                 31.18 MiB |
| Allocated store blocks (`st_blocks * 512`)                   |                                          32,698,368 bytes |
| ELF                                                          | ELF64, x86_64, position-independent executable (`ET_DYN`) |
| Program interpreter (`PT_INTERP`)                            |                                absent in the measured ELF |

`st_size` is the authoritative number used for the lock budget. The archived
release's compressed transfer size and the Btrfs physical storage size are not
the size of the executable mapping. The packaged binary is copied byte-for-byte
from the release archive into the Nix output; no `strip`, compression, or
binary-rewriting phase is performed by this Nix derivation.

The limit is rounded as requested:

```text
ceil(32,697,824 / 1,048,576) + 1 MiB = 32 MiB + 1 MiB = 33 MiB
```

Systemd's `LimitMEMLOCK = "33M"` is the `mlock(2)` resource limit for the
dedicated helper. The separate helper cgroup limit is `MemoryMax = "40M"`; it
allows room for the helper process and bookkeeping in addition to the
file-backed pages charged to its cgroup. These values are derived from this
version/platform artifact and must be remeasured if the Shoes version, target
architecture, release asset, or package changes.

## Can the binary be feature-trimmed?

### Current package

`nixos/modules/services/proxy/vless.nix` defines `shoesPackage` as a `stdenvNoCC`
package that downloads the pinned v0.3.8 x86_64 musl tarball and installs its
`shoes` executable and notices. It does not compile Shoes from source. The
upstream release is already a release-profile binary; its v0.3.8 Cargo manifest
sets release optimization to `opt-level = 3`, fat LTO, and stripping.

### Cargo feature boundary

The pinned [v0.3.8 `Cargo.toml`](https://github.com/cfal/shoes/blob/v0.3.8/Cargo.toml)
has `default = []`. The declared top-level features are
`ffi`, test/integration selectors, and stress/privileged test selectors. It
does not expose protocol-level features such as `xhttp-only`, `vless-only`, or
`disable-wireguard`. The runtime protocol implementations and their production
dependencies are ordinary unconditional dependencies in the manifest. As a
result, compiling with `--no-default-features` is already the upstream default
and does not remove the unused proxy protocols from this CLI binary.

**Conclusion:** There is no supported Cargo feature switch equivalent to the
sing-box build tags used previously. Replacing the prebuilt binary with a
source-built binary using `--no-default-features` would not meaningfully trim
protocols. Removing server features would require upstream conditional
compilation changes across implementation modules and dependencies, plus
protocol and interoperability regression coverage. No such source patch is
introduced here. This keeps the pinned, upstream release behavior and avoids
maintaining a private protocol fork just to reduce a roughly 31 MiB executable.

Possible generic linker/build changes are not treated as protocol pruning. The
official binary already uses LTO, optimization, and stripping. Further size
changes would need a controlled source build and measurements proving both a
smaller output and unchanged VLESS + XHTTP + REALITY behavior before being
considered.

### Reference: previous sing-box build trimming

The previous `sing-box-extended` setup is a useful contrast and a practical
reference if a future deployment switches back. Unlike Shoes v0.3.8, the Go
project has build-tag-selected source files and the NUR derivation exposes the
`tags` build parameter. The repository overrode that list with:

```nix
singBoxBuildTags = [
  "with_utls"
  "badlinkname"
  "tfogo_checklinkname0"
];
singBoxGoAMD64 = "v2";
```

In the earlier comparison, the untrimmed binary was about **120.9 MB**, while
the feature-trimmed executable was about **54.9 MB**. These are historical
package measurements, not a promise for later sing-box versions or a directly
comparable measurement to the Shoes release: package revision, target,
toolchain, labels and whether a report used bytes or MiB must be recorded when
remeasuring. The reduction removed build-tag-selectable implementations that
the configured service did not need; it did not make the process's runtime
memory smaller by the same ratio.

The retained tags have specific compatibility reasons and should not be
removed merely because their names look like linker workarounds:

- `with_utls` includes the uTLS client implementation. The configured proxy
  outbound uses a Chrome TLS fingerprint, so omitting it would remove a used
  feature. In the pinned sing-box-extended source, this tag also guards REALITY
  server-side support; retaining it is required for the server configuration
  as well as the client fingerprint behavior.
- `badlinkname` selects code that accesses selected unexported Go TLS symbols
  through `//go:linkname`; in the pinned source this includes the Linux kTLS
  implementation and related TLS compatibility code. It makes those code
  paths available at build time; it does not mean every connection uses kTLS.
  The NUR builder separately supplies `-checklinkname=0`, which permits those
  internal linkname references under the Go linker.
- `tfogo_checklinkname0` is a tag consumed by the pinned `tfo-go` dependency,
  not a generic sing-box linker setting. Its relevant source selection is
  Windows-specific; it does not select that implementation in the Linux
  builds used by these hosts. It was retained in the common tag list used for
  the package rather than being mistaken for an additional Linux protocol
  removal switch.

The configured tag list **replaces** the NUR package's original tag list via
`overrideAttrs`; it is not appended. Consequently every retained tag must be
chosen from the actual host configuration and pinned source requirements. A
small-looking replacement list can otherwise silently remove required
protocols, transports, or platform support. `GOAMD64=v2` sets the generated
binary's minimum x86_64 instruction-set baseline; it is a compatibility
baseline, not a feature-pruning tag. The four intended hosts shared one v2
derivation so they did not each compile a separate variant.

For a future return to sing-box, use this sequence rather than copying the old
size or tag list blindly:

1. Confirm the active core, exact sing-box-extended version, NUR revision,
   Go version, target architecture, and host CPU baseline from the current
   flake lock and derivation.
2. Inspect the pinned upstream/fork build tags and each configured inbound,
   outbound, transport, TLS fingerprint, REALITY role (client and server),
   kTLS setting, and optional feature. Resolve tag semantics against the pinned
   source and dependencies, not names or current upstream documentation.
3. Set a minimal explicit tag list only when the package supports it, noting
   whether the overlay replaces or appends the upstream list. Preserve all
   tags needed by the configuration and any shared target/platform contract.
4. Keep or change `GOAMD64` only after checking every target CPU. Do not use an
   architecture level as a proxy for feature selection.
5. Build the final executable and measure its logical file length with
   `stat(2)`/`stat -c %s` on the uncompressed Nix store executable. Record
   `st_size`, target, package revision and tags; do not infer binary size from
   compressed archives, Btrfs allocated blocks, or runtime RSS.
6. Calculate the file-lock allowance from that exact artifact, then run the
   proxy configuration and protocol interoperability regressions. A successful
   build or smaller binary alone does not establish feature compatibility.

The shoes result reinforces the general lesson: inspect the package's actual
feature mechanism first. Apply build tags to sing-box because its pinned source
supports them and this deployment benefited from that path; do not assume every
proxy has an equivalent Cargo feature mechanism or introduce a source patch
without separately justifying and testing that maintenance cost.

## What the current configuration needs

`shoesConfig` in `nixos/modules/services/proxy/vless.nix` configures:

- a TLS REALITY target for the configured `serverName`;
- XHTTP using the configured path, mode, and padding;
- VLESS authentication with UDP enabled;
- an optional SOCKS listener;
- inline special/private/reserved IP CIDRs blocked on the public VLESS listener;
- a final allow rule for the remaining inbound traffic.

It does not configure `geoip`, `geosite`, DAT files, rule-set files, external
IP/domain list paths, or a Shoes resource directory. The packaged derivation
does not install GeoIP data. Therefore there is no GeoIP executable-adjacent
file to pin, and adding one would neither match the active rules nor be
necessary for this service.

The current [VLESS proxy module](../nixos/modules/services/proxy/vless.nix) SOPS template
for `shoes-config-current.yaml` is rendered under `/run/secrets`, not
persisted as a plaintext Nix-store file. systemd's `LoadCredential` gives Shoes
a service-scoped copy at `${CREDENTIALS_DIRECTORY}/config.yaml`, which is also
under `/run`. This is volatile, memory-backed credential/configuration
handling, not an `mlock` residency guarantee. The configuration is small and
needed to initialize the service; explicit pinning would add a second secret
file mapping and lifecycle without material memory savings. Secret values
remain SOPS-managed and are not embedded in this document.

## Binary lock implementation

When `core = "shoes"`, `shoesLockExecutable` defaults to `true`. The shared
binary-lock implementation selects the Shoes Nix-store executable and creates
`shoes-binary-lock.service`, which runs the equivalent of:

```sh
vmtouch -d -l -q -w -P /run/shoes-binary-lock/vmtouch.pid \
  /nix/store/<shoes-output>/bin/shoes
```

The exact target is `lib.getExe shoesPackage`: the immutable executable file,
not the service process or a wildcard over the package. `vmtouch -l` locks the
file's mapped resident pages with `mlock`; daemon mode retains the mapping for
the helper lifetime. Since the whole file is only about 31.18 MiB, 33 MiB is a
rounded-up `RLIMIT_MEMLOCK` allowance with the requested extra MiB. The helper
has only `CAP_IPC_LOCK`, drops other capabilities, and has a 40 MiB cgroup cap.

`shoes.service` has `Requires=` and `After=` dependencies on the lock service.
It therefore starts only after the executable has been mapped and locked; if
the helper cannot start or lock the file, systemd does not start Shoes as if
the requested guarantee had succeeded. Stopping/restarting the helper releases
its file mapping and locks. The main service remains an independent DynamicUser
service and does not receive `CAP_IPC_LOCK`.

The same shared implementation preserves sing-box behavior: extended
sing-box continues to use `sing-box-binary-lock.service`, a 64 MiB memlock
limit, and a 72 MiB helper cgroup limit. Shoes uses its own 33/40 MiB budget.
The legacy Xray and upstream sing-box modes do not acquire a binary lock unless
their existing selection rules request the extended sing-box package.

## Verification

The [`proxy-xhttp-test`](../tests/xray-config-test.nix) regression test checks that:

- Shoes gets the `shoes-binary-lock.service`, while sing-box retains its own
  lock service;
- `ExecStart` for the helper names the packaged Shoes executable;
- service ordering requires the helper to start first;
- `LimitMEMLOCK` is 33 MiB and helper `MemoryMax` is 40 MiB;
- the built executable's actual `stat(2)` length is 32,697,824 bytes and the
  configured allowance equals `ceil(actual_bytes / 1 MiB) + 1 MiB`;
- the Shoes config still validates and contains the existing listener,
  REALITY, XHTTP, VLESS, SOCKS, and access-control settings.

The check is build/configuration validation; it is not production deployment or
runtime proof that host-side hypervisor memory will remain resident. After an
authorized deployment, residency can be checked with:

```sh
systemctl show shoes-binary-lock.service -p ActiveState -p SubState -p MainPID
sudo cat /proc/$(systemctl show shoes-binary-lock.service -p MainPID --value)/status \
  | grep -E '^(VmLck|VmRSS):'
sudo vmtouch -v /nix/store/<shoes-output>/bin/shoes
```

`VmLck` should be close to the executable's rounded resident mapping (about 32
MiB; the `LimitMEMLOCK` allowance is 33 MiB). `VmRSS` for the helper is not the
proxy's total process memory. Inspect `shoes.service` cgroup memory separately
for heap, stacks, socket and other runtime memory; those are intentionally not
locked by this design.
