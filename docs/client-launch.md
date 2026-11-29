# Starting the WildStar client

How the launcher starts the standard, unmodified client (WildStar64.exe, build 16042), from our own observation of
the client on Windows and under Proton (September 2026: a `WINEDEBUG=+process` trace of the retail launcher, and
runs of the client on our test machines).

## The command line

- The retail launcher starts the game with
  `/auth <login host> /authNc <STS host> /lang en /patcher <patcher host> /SettingsKey WildStar /realmDataCenterId 9`.
- The client parses its command line only in the **argv[0]-shifted** form: the first token is the first flag
  (`/auth …`), not the exe path. Started with the exe path first (what `Process.Start` and Wine's own command line
  do), it hands over to the retail launcher instead of starting the game.
- So the launcher calls `CreateProcess` itself with `lpApplicationName` = the exe and `lpCommandLine` = exactly the
  flags: on Windows directly (`WindowsLaunch`), under Proton through `NexusAscensionShim.exe`, which reads the line
  from `launch.ini` beside it (`LaunchIni`).
- Each flag may start with `/` or `-`; its value is the next whitespace-separated token. With
  `/account <login> /password <password>` the client's login screen signs in by itself. The launcher passes a one-time game login there, never the account password; it is single-use and valid
  for 60 s, and the shim removes it from `launch.ini` as soon as the client has started.
- The game's STS sign-in goes to the `/authNc` host; the login connection (TCP 23115) to the `/auth` host. The realm
  connection's address comes from the login server.

## Linux (Proton)

- Proton is required; `proton-cachyos` through umu (Lutris) works. Plain wine-staging crashes the 64-bit client
  at startup (in wintrust/crypt32 initialisation).
- The game folder is inside the prefix: `<prefix>/drive_c/Program Files (x86)/NCSOFT/WildStar`. The launcher runs
  `umu-run <game>/NexusAscensionShim.exe` with `WINEPREFIX` and `PROTONPATH` set; `ProtonEnvironment` in config.json
  adds variables per machine.
- `HKCU\Software\Wine\WineDbg ShowCrashDialog=0` in the prefix silences a harmless crash dialog of a side thread.
- Crash dumps: `<install>/Errors/WildStar64.16042.*`. Per-user settings: `drive_c/users/<user>/AppData/Roaming/NCSOFT/WildStar/User.ini`;
  `login.account` there pre-fills the login form, and the launcher sets it to the account name before a launch that
  shows the form.

### GPU notes (2026-09-29)

- NVIDIA Pascal (GTX 1060 Mobile, driver 580xx) renders correctly only with DXVK 2.6.2 (a Proton copy whose
  `files/lib/wine/dxvk/` holds DXVK 2.6.2). With DXVK 3.0.2 world lighting renders black; DXVK-Sarek 1.12
  (`PROTON_DXVK_SAREK=1`) stretches some meshes; WineD3D renders the 3D scene black.
- AMD RX 7900 XTX is fine on Proton-CachyOS's default DXVK.
