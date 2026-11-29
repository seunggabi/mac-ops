# Demo Recording

`demo/demo.gif` is rendered by [vhs](https://github.com/charmbracelet/vhs) from `demo/demo.tape`.
It was recorded with mac-ops 1.5.4 in a synthetic HOME. The tape types `mac-ops version`,
`analyze`, `run --dry-run`, `status` and `list-trash`.

## Record
From the repository root:
```bash
brew install vhs     # also installs ttyd and ffmpeg
vhs demo/demo.tape
```

## The synthetic HOME (demo/demo-env.zsh)
The tape sources `demo/demo-env.zsh` while the recording is hidden. The script:

- creates `/tmp/demo.XXXXXX` and points `HOME`, `MAC_OPS_HOME`, `MAC_OPS_TMP_DIR`,
  `MAC_OPS_VAR_FOLDERS_DIR` and `HOMEBREW_CACHE` into it;
- fills it with fixture caches, logs and temp files named `com.example.*`, some dated 2020-01-01
  so that the dry run finds them;
- moves two `com.example.legacy` items to the demo trash with `mac_ops_trash_move`, so that
  `list-trash` and `status` have something to show (it does not run a cleanup);
- turns off `orphan-app` for the session, because it reads `/Applications` and the apps'
  Launch Services records;
- points `DOCKER_HOST` at a socket that does not exist, so `analyze` prints Docker as not running;
- sets `TZ=UTC`, `HOST=demo` and the prompt `demo$`;
- defines a `mac-ops` function that runs `bin/mac-ops` of this checkout with `launchctl` stubbed,
  so `status` reports the agents as not installed instead of the recording Mac's launchd state.

The recording account's username, home path, apps and files never reach the screen. Some
figures still come from the recording Mac: the disk usage and free space in `status`, and the
disk and memory lines of the run report. The run also reads the real process list, `lsof` and
`lsappinfo` to protect open or running items, but it prints only fixture paths.

Each `source` leaves a new `/tmp/demo.*` directory of about 220 MB. Move it to the trash when
you are done; macOS also clears `/tmp` at restart.

## Before committing a new GIF
Check the frames and a text copy of the session:
```bash
mkdir -p /tmp/demo-frames && ffmpeg -i demo/demo.gif -vf fps=1 /tmp/demo-frames/f%03d.png
sed 's#^Output demo/demo.gif#Output "/tmp/demo.txt"#' demo/demo.tape > /tmp/text.tape
vhs /tmp/text.tape
grep -c -F -e "$USER" -e "$HOME" -e "$(hostname -s)" /tmp/demo.txt   # expect 0
```

## demo.sh
`demo/demo.sh` runs `version`, `help`, `analyze`, `run --dry-run --module=cache` and `status`
with a typing effect, for recording with
[asciinema](https://asciinema.org/) (`asciinema rec demo.cast -c "bash demo/demo.sh"`) and
converting with [agg](https://github.com/asciinema/agg) (`agg demo.cast demo.gif --cols 80 --rows 24`).
It does not use the synthetic HOME: it runs against the real account and prints its paths and
app names. Record it only on a clean user account or a virtual machine.
