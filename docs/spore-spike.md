# Spike: pods as spore KVM guests (M19, sub-roadmap S0)

Date: 2026-12-07. spore at commit 039fad3 (v0.1.0), colony v0.17.0.

## What was tried

`runtime: "spore"` runs a pod in its own KVM guest instead of a cell jail.
colony starts `spore KERNEL --initrd INITRD --cmdline ...`. The guest's `/init`
(guest/init) reads the pod command, base64-encoded, from `colony.cmd=` on the
kernel command line, runs it, prints `COLONY-EXIT <code>` and reboots. spore
reports success only if that line says 0 (`--expect-file`).

- Kernel: Ubuntu `linux-image-6.8.0-151-generic` (the one spore's tests pin),
  SHA-256 checked. Initrd: a static busybox plus guest/init, built by
  `guest/mkguest.sh`.
- `tests/spore.sh` runs on this laptop: a job prints a line with its env var
  and the guest kernel version and ends `Succeeded`; a job exiting 4 ends
  `Failed`.

## Measured (one laptop, one run each, not a benchmark)

- One VM job, boot to reboot: about **5 s** wall clock with the generic Ubuntu
  kernel (`quiet`, one vCPU, 256 MiB). The ~100 ms "Firecracker class" figure
  guessed earlier needs a minimal kernel; the distro kernel spends seconds
  probing hardware. A cell jail starts in about 4 ms.

## What spore cannot do yet, and what it means for colony

| needed for Docker-style pods | spore today | consequence |
|---|---|---|
| incoming connections (`expose`) | none: guest-initiated TCP only | services cannot run as VM pods; S4 needs spore work |
| a long-running guest | yes (`--timeout-ms none`) | workers without ports are possible |
| exit status | only "expected lines seen or not" | colony maps it to 0 or 1; the real code is in the log |
| secrets | the kernel command line is visible in the host's `ps` | refused for `runtime: spore` until values go through a disk or the console |
| an OCI image as root filesystem | one virtio disk, read-write or read-only | S1 (pull + flatten into a disk) is feasible on this |
| volumes | one disk only | S5 needs multi-disk in spore |
| a small kernel | none shipped | S3: build or pin a minimal bzImage to get boot time down |

## Verdict

**Go, for jobs and port-less workers;** **no-go for services** until spore
accepts incoming connections. Next in order: S3 (a minimal kernel, to cut the 5
s boot), S1 (OCI image as the root disk), then ask spore for inbound
forwarding (S4) and a second disk (S5) before `colony convert` (S6) is worth
building. spore has no security review and was not tested against a hostile
guest: a VM pod is not a stronger boundary than a cell jail until it has been.

## Update (unreleased): nginx as a VM service

The services no-go is lifted with a workaround inside colony, without changing
spore. The guest init keeps connections open out to the node through
`--tcp-allow`, each piped to the server inside the guest. `colony vmrelay`
pairs incoming clients with them. Two nginx 1.18 guests answer through a colony
service port, about 4 s after `apply` (`tests/spore-nginx.sh`).

- spore's devices are virtio-mmio. The guest kernel needs
  `virtio_mmio.device=4K@0xd0001000:6` (network card) and `acpi=off pci=off`.
  Without them there is no eth0. With them, a job VM boots in under 4 s instead
  of about 5 s.
- `--tcp-allow` requires `--isolate off`, so a VM service runs spore unconfined.
  Native inbound in spore (S4) would remove both that and the relay.
- the build/spore binary on this laptop predated `--isolate` and had to be
  rebuilt from source.
