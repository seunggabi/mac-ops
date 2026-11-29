# mac-ops demo tape
# Record with: cd mac-ops && vhs demo/demo.tape
# Runs in a synthetic HOME built by demo/demo-env.zsh (see demo/README.md)

Output demo/demo.gif

Set Shell "zsh"
Set FontSize 13
Set Width 1400
Set Height 860
Set Theme "Catppuccin Mocha"
Set Padding 20
Set TypingSpeed 50ms
Set WaitPattern /demo\$/
Set WaitTimeout 60s

# --- Build the synthetic world (not recorded) ---
Hide
Type "source demo/demo-env.zsh && clear"
Enter
Wait
Show

Type "mac-ops version"
Enter
Wait
Sleep 1s

# --- Disk space analysis ---
Type "mac-ops analyze"
Enter
Wait
Sleep 3s

# --- Preview a default run (nothing is moved) ---
Type "clear && mac-ops run --dry-run"
Enter
Wait
Sleep 4s

# --- Health, trash and disk ---
Type "clear && mac-ops status"
Enter
Wait
Sleep 3s

# --- What is in the mac-ops trash ---
Type "mac-ops list-trash"
Enter
Wait
Sleep 3s
