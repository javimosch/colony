# Vision

Running a handful of services across a few machines should not require a
platform team. Kubernetes answered "how do we run anything, anywhere, at any
scale"; most people's question is smaller: *keep these processes running on
these boxes, restart them when they die, move them when a box dies, let them
find each other.*

colony answers the smaller question, with parts small enough to read:

- **A pod is a jail, not a container image stack.** [cell](https://github.com/javimosch/cell)
  isolates a process with raw kernel namespaces in ~4 ms. When a workload needs
  its own kernel, [spore](https://github.com/javimosch/spore) boots it as a VM
  behind the same spec.
- **One binary, measured in kilobytes.** Server, node agent and CLI are one
  static [machin](https://github.com/javimosch/machin) binary. No etcd, no
  containerd, no CNI plugins to install.
- **Agent-first.** Every command speaks JSON with semantic exit codes, so the
  operator can just as well be a program or an AI agent as a human.
- **Honest.** Every claim in the README is measured, with the conditions written
  next to it. What colony does not do is listed as plainly as what it does.

colony is not Kubernetes and does not try to be compatible with it.
