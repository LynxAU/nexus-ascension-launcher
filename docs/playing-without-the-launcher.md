# Playing without the launcher

You don't need the launcher to play on Nexus Ascension. The game client is the standard, unmodified WildStar client
(build 16042): nothing in it is patched or replaced. All you change is **where it connects**, which the client takes
from its command line.

> **You need a game password for this.** Without the launcher you sign in on the game's own login screen, with your
> account name and password. Accounts made with **Sign in with Google** have no game password (the launcher signs them
> in with a one-time login instead), so they need the launcher.

## Why a normal shortcut doesn't work

The WildStar client only reads its connection settings when its command line starts with the first option
(`/auth ...`) instead of the program's own path. A Windows shortcut, `cmd` or PowerShell's `Start-Process` always put the
program path first, and the client then tries to hand over to the old retail launcher and stops. So you need a tiny
starter that calls Windows' `CreateProcess` the right way. We publish one: **NexusAscensionShim.exe** (its source is in
this repository under [`src/NexusAscension.Shim`](../src/NexusAscension.Shim), about 100 lines; it only reads `launch.ini` and starts the client).

## Windows

1. Download `NexusAscensionShim.exe` from the [latest release](https://github.com/LynxAU/nexus-ascension-launcher/releases/latest) and put it in your WildStar
   folder (the one that contains `Client64`), e.g. `C:\Program Files (x86)\NCSOFT\WildStar`.
2. In the same folder, create a text file named `launch.ini` with exactly:

   ```ini
   [launch]
   exe=C:\Program Files (x86)\NCSOFT\WildStar\Client64\WildStar64.exe
   args=/auth login.nexusascension.com /authNc login.nexusascension.com /lang en /patcher login.nexusascension.com /SettingsKey WildStar /realmDataCenterId 9
   ```

   Change the `exe=` line if your WildStar folder is somewhere else.
3. Double-click `NexusAscensionShim.exe` (make a desktop shortcut to it if you like). The game's login screen opens:
   sign in with your Nexus Ascension account name and password.

## Linux (Proton)

The same two files go in the game folder inside your Wine/Proton prefix
(`<prefix>/drive_c/Program Files (x86)/NCSOFT/WildStar`), with `exe=` written as a Windows path as above. Start the shim
through Proton, e.g. with umu: `WINEPREFIX=<prefix> PROTONPATH=<proton> umu-run "<game folder>/NexusAscensionShim.exe"`.
Proton is required (plain Wine crashes the 64-bit client at startup); see [client-launch.md](client-launch.md) for tested versions
and GPU notes.

## What connects where

| what | host | port (TCP) |
|---|---|---|
| game sign-in (STS) | login.nexusascension.com | 6600 |
| login server | login.nexusascension.com | 23115 |
| realm | sent to the client by the login server | 24100 |

The launcher additionally uses `https://login.nexusascension.com:23180` to sign in. Nothing here needs a hosts-file
edit, a patched executable or a modified game file.
