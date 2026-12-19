# Local Nook installation

After committing and verifying a change, run `scripts/install-local.sh` or
quit or restart `/Applications/Nook.app` only if the user explicitly requests
that action. Restarting the installed app interrupts their active browser
session.

To run a staged copy alongside the installed app, replace `<dir>` with the
path to a separate tab-state directory and launch from the repository root:

```sh
build/staged/Nook.app/Contents/MacOS/Nook -NookStateDir <dir> -NookDevMCPPort 47900 -ApplePersistenceIgnoreState YES
```
