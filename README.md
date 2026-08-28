# sdv-sync

Sync Stardew Valley saves between Android phone and Linux PC over `adb`.

Picks the newest save on each side (by mtime) and transfers the winner. Always
backs up both sides before any transfer, so the latest version is never lost.

## Requirements

- `adb` installed (`apt install adb` on Debian/Ubuntu)
- Android phone with USB debugging enabled, authorized, and connected
- PC saves in `~/.config/StardewValley/Saves` (default; override with `PC_SAVES`)

## Setup

1. Phone: **Settings → Developer options → USB debugging** ON. Connect USB,
   pick "File transfer" mode, accept the authorize dialog.
2. Check connection:

   ```sh
   adb devices        # must list "device", not "unauthorized"
   ```

3. Android saves live at
   `Android/data/com.chucklefish.stardewvalley/files/Saves` (base dir
   `storage/emulated/0`). The script detects this path automatically.
4. Some Android builds save with a `.bin` extension, others with plain names
   matching PC. The script **auto-detects per slot** and strips/adds `.bin`
   only when needed. No manual config.

## Usage

```sh
./sdv-sync.sh sync      # compare mtimes; pull newer from Android, push newer from PC
./sdv-sync.sh pull      # force: copy all Android saves -> PC (backup PC first)
./sdv-sync.sh push      # force: copy all PC saves -> Android (backup Android first)
./sdv-sync.sh backup    # back up every save on both sides
./sdv-sync.sh help      # show help
```

`sync` is the default: `./sdv-sync.sh`

## Backups

Before anything is overwritten, the losing side is copied to:

```
~/.config/StardewValley/SyncBackups/<timestamp>/pc/<farm>/
~/.config/StardewValley/SyncBackups/<timestamp>/android/<farm>/
```

Backups older than `KEEP_BACKUP_DAYS` (default 30) are pruned.

## Config

| Env var | Default | Meaning |
| --- | --- | --- |
| `PC_SAVES` | `~/.config/StardewValley/Saves` | PC save directory |
| `ANDROID_ROOT` | `storage/emulated/0` | device base path |
| `BACKUP_DIR` | `~/.config/StardewValley/SyncBackups` | where backups go |
| `KEEP_BACKUP_DAYS` | `30` | backup retention |
| `MEM_LIMIT_PCT` | `90` | kill an adb transfer if PC memory used >= this |
| `TIME_LIMIT_SEC` | `600` | kill an adb transfer hung longer than this |

## Workflow

Play on either device, then run `./sdv-sync.sh sync` before switching. The
script only transfers the newest save per farm; identical saves are skipped.

## Notes

- Farm names containing spaces are not supported (slots are split on
  whitespace). Simple names like `nyc_445063914` work fine.
- Android 11+ restricts `Android/data` access; with USB debugging enabled adb
  can still read/write it. If a push fails, try `--update-app-links`-style
  re-auth or check USB mode.
- Mods: remove custom content before transferring to Android.
- `.bin` handling is automatic: script checks if `<slot>.bin` exists on the
  device per slot.
