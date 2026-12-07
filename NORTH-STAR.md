# North star

**A small fleet (1–20 nodes, up to ~1 000 pods) runs on colony with lower
latency and less overhead than k3s, and an operator can understand the whole
system in an afternoon.**

The measurements that track it, always on the same 2 vCPU / 2 GB VM against a
default k3s install:

| metric | target | measured |
|---|---|---|
| 100 pods apply → Running | < 1 s | 0.44 s (k3s: fails at 2 GB) |
| node agent idle memory | < 5 MB | 0.9 MB |
| control plane idle memory | < 20 MB | 3.6 MB (M1) |
| pod rescheduled after node loss | < 15 s | ≈ timeout + 1 s (10 s default) |
| total binary size | < 1 MB | 0.27 MB (colony 117 KB + cell 155 KB) |
| source lines, everything | < 5 000 | ~650 |

A change that improves a feature but loses one of these must say so in its
commit and in the README.
