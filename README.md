# Eject USB

Safely eject, unmount and mount external drives from a small menu, on Windows and Mac.
Handy when the eject option in Windows is greyed out or says the drive is in use.

It only lists external drives, never the one your computer started from, and it never
forces a drive that is in use.

## Windows

Download `Eject USB.exe` and `eject.ps1` into the same folder, then double-click
`Eject USB.exe`. The app is not signed, so Windows may show a warning the first time.

It also works from a terminal. `eject.cmd` takes the same commands:

| Command | What it does |
|---|---|
| `eject` | Opens the menu |
| `eject list` | Shows external drives and their status |
| `eject E` | Safely ejects `E:` so it can be unplugged |
| `eject unmount E` | Hides `E:` but keeps the drive connected |
| `eject mount` or `eject mount F` | Brings it back with the next free letter, or as `F:` |
| `eject reconnect` | Undoes an eject without replugging, where Windows allows it |

- Only USB drives are listed.
- Mount, unmount and reconnect ask for administrator approval. A normal eject does not.
- An unmounted drive stays hidden on that PC, even after replugging, until you mount it.
- If Windows refuses to eject, the app shows what may be using the drive. It can also stop
  the Virtual Disk service, a common cause, and try again.

## Mac

Double-click `Eject USB.command`. It needs no other files.

- If macOS blocks it, allow it in **System Settings > Privacy & Security**.
- If it is not allowed to run, use `chmod +x "Eject USB.command"` in Terminal.
- In Terminal it accepts `list`, `eject NAME`, `unmount NAME` and `mount NAME`.
- There is no reconnect on Mac: replug the drive to use it again after an eject.

## Status

- **Windows:** eject, unmount, mount and reconnect were tested on one real USB SSD.
- **Mac:** tested only against a simulated `diskutil`, not yet on a real Mac.

## Building the Windows app

`Eject USB.exe` is a small launcher for `eject.ps1`. To rebuild it, run this in `source`:

```
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /target:exe /win32icon:eject.ico "/out:..\Eject USB.exe" launcher.cs
```

## License

[MIT](LICENSE)
