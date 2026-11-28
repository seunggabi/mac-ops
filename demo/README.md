# Demo Recording

`demo/demo.gif` is rendered by [vhs](https://github.com/charmbracelet/vhs) from `demo/demo.tape`.
The tape types `bin/mac-ops version`, `analyze`, `run --dry-run --module=cache`, `status` and
`list-trash` and writes the GIF to `demo/demo.gif`.

## Record
From the repository root:
```bash
vhs demo/demo.tape
```

## The checked-in GIF is out of date
The current `demo/demo.gif` was recorded in February 2026 with 1.1.7. It predates 1.5: the
commands and their output have changed since (for example `status`, and which modules a run
enables by default).

Re-record it only on a clean user account or a virtual machine. `analyze`, `run --dry-run` and
`list-trash` print real paths and app names from the account they run in, and the GIF shows
them as they are.

## demo.sh
`demo/demo.sh` runs `version`, `help`, `analyze`, `run --dry-run --module=cache` and `status`
with a typing effect, for recording with
[asciinema](https://asciinema.org/) (`asciinema rec demo.cast -c "bash demo/demo.sh"`) and
converting with [agg](https://github.com/asciinema/agg) (`agg demo.cast demo.gif --cols 80 --rows 24`).
The same clean-account rule applies.
