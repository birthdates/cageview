# cageview

> Zero-dependency container/process sandbox runner and visual cgroup/namespace explorer written in Swift.

[![CI](https://github.com/birthdates/cageview/actions/workflows/ci.yml/badge.svg)](https://github.com/birthdates/cageview/actions/workflows/ci.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange.svg)](https://swift.org)

```text
╭────────────────────────────────────────────────────────────────────────────╮
│ CAGEVIEW  node-prod-01.cageview.local • demo-topology • 8 CPU • 32.0 GB    │
╰────────────────────────────────────────────────────────────────────────────╯
  [CGROUPS]   NAMESPACES   PROFILES   HISTORY

  CGROUP                           MEMORY             CPU        PIDS       CONTROLLERS
  ──────────────────────────────────────────────────────────────────────────────
  ◆ root (/)                       █░░░░░░░ 2.9 GB    379.9%     7/32768    cpu,memory,io,pids
    ├─ system.slice                ░░░░░░░░ 130.0 MB  8.0%       2/1024     cpu,memory,io,pids
    ├─ kubepods.slice              ██░░░░░░ 2.8 GB    360.5%     4/2048     cpu,memory,io,pids
      ├─ api-gw.scope              █████░░░ 560.0 MB  82.9%      2/128      cpu,memory,io,pids
      ├─ worker-pool.scope         █████░░░ 2.2 GB    277.6%     2/256      cpu,memory,io,pids
    ├─ cageview.slice              ░░░░░░░░ 42.0 MB   11.4%      1/128      cpu,memory,io,pids
      ├─ strict-eval.scope         ███░░░░░ 42.0 MB   11.4%      1/16       cpu,memory,io,pids
```

## Why I built this

Most container inspectors pull in heavy runtime daemons or large dependency trees just to visualize a cgroup hierarchy or run a quick resource-limited process. **cageview** explores how far a pure, zero-dependency Swift core (`Foundation` + platform libc only) can go:

- Inspects real Linux `/sys/fs/cgroup` hierarchies on Linux, and real live host processes organized into logical slices on macOS.
- Launches sandboxed subprocesses with POSIX `rlimit` caps, environment isolation, timeout enforcement, and optional macOS `sandbox-exec` (SBPL) policy generation.
- Ships with a preloaded demo Linux cgroup v2 & namespace topology so it feels alive on first launch.

## Features

| Feature | Description |
| --- | --- |
| **Zero-dependency core** | `CageViewCore` uses only the Swift standard library and `Foundation` |
| **Cgroup v2 & namespace explorer** | Visual tree with memory bars, CPU%, PID caps, and namespace grouping (`pid`, `net`, `mnt`, `ipc`, `uts`, `user`, `cgroup`, `time`) |
| **Interactive TUI** | ANSI/Unicode dashboard with keyboard shortcuts (`?` help overlay, `Tab` / `1-4` views, `/` filter, `d` live/demo toggle, `t` themes, `u`/`y` undo/redo) |
| **Sandbox runner** | Execute commands under `strict`, `worker`, `net-isolated`, or `dev-shell` profiles with env isolation, `ulimit` caps, and timeout kill |
| **Local persistence** | Saves active config, run history, custom JSON profiles, and themes in `~/.config/cageview/` |
| **Extensibility** | Drop custom `.json` sandbox profiles or color themes into `~/.config/cageview/profiles/` and `themes/` |
| **Built-in benchmarks** | Reproducible timing for cgroup flattening, namespace grouping, JSON encoding, and sandbox spawn overhead |

## Quick Start

```bash
git clone https://github.com/birthdates/cageview.git
cd cageview
make build
make demo          # Inspect preloaded Linux cgroup v2 topology
make inspect       # Inspect live host processes
make bench         # Run built-in benchmarks
```

Launch the interactive TUI:

```bash
swift run cageview
```

Run a command inside a sandbox profile:

```bash
swift run cageview run --profile strict -- /bin/sh -c 'echo hello from $CAGEVIEW_SANDBOX'
```

## Benchmarks

Run `make bench` (release mode) to reproduce:

| Benchmark | Iterations | Total (ms) | Avg (ms) | Ops/sec |
| --- | ---: | ---: | ---: | ---: |
| `cgroup.tree.flatten` | 20,000 | 60.17 | 0.0030 | 332,414 |
| `namespace.graph.group` | 5,000 | 65.79 | 0.0132 | 76,005 |
| `profile.json.encode` | 10,000 | 99.15 | 0.0099 | 100,853 |
| `sandbox.spawn.true` | 20 | 114.94 | 5.7469 | 174 |

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
