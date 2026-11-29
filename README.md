# Nexus Ascension Launcher

The desktop launcher for Nexus Ascension, a ground-up WildStar server: sign in, read the news, press Play, and the
standard WildStar client (build 16042, unmodified) starts already signed in. Avalonia 12 and .NET 10, published as a
self-contained single file for Windows (win-x64) and Linux (linux-x64, with Proton).

Nexus Ascension is a fan project. It is not affiliated with or endorsed by NCSOFT or Carbine Studios. WildStar is a
trademark of NCSOFT Corporation. This repository contains no NCSOFT or WildStar game files, art or fonts and does not
include the game: you need your own copy of the client. All artwork here is original ([ASSETS.md](ASSETS.md)).

**Download:** the [latest release](../../releases/latest). **Privacy:** [PRIVACY.md](PRIVACY.md).
**No launcher?** You can [play without it](docs/playing-without-the-launcher.md). **Problems or ideas:** open an
[issue](../../issues) ([CONTRIBUTING.md](CONTRIBUTING.md): no pull requests yet). **Security:** [SECURITY.md](SECURITY.md).

## How it signs in

- **Sign-in** sends the account name (or email) and password once, over authd's launcher API, and gets back a
  revocable device credential. The password is never stored. With "keep me signed in", the device secret goes to the
  OS credential store (Windows Credential Manager; on Linux the Secret Service through `secret-tool`, else a mode-600
  file in the launcher's folder); without it the credential lives in memory and is revoked when the launcher closes.
- **Sign in with Google** (shown when the server profile has a `GoogleClientId`) opens the system browser on Google's
  consent page (OAuth 2.0 authorization code with PKCE, S256) and listens on `http://127.0.0.1:<random port>/cb` for the
  redirect, checking a fresh `state` per attempt. The launcher never sees a Google password or ID token: it sends only
  the one-time code and the PKCE verifier to authd (`POST /v1/launcher/sign-in/google`), which redeems the code with
  Google, verifies the ID token and returns the same device credential as a password sign-in. The first sign-in creates
  the account (keyed on Google's `sub`); there is no game password for it, so Play always uses the one-time game login.
  Cancel or three minutes without an answer stops the wait and sends nothing.
- **Play** trades the device credential for a one-time game login (valid 60 s, single use) and starts the client
  with `/account <login> /password <one-time secret>`, so the game's own login screen signs in by itself. The command
  line is never logged; on Linux `launch.ini` holds it (mode 600) only until the client has started. Without a
  sign-in, Play opens the game's login screen.
- **Sign-out** (Settings) revokes the device on the server and forgets it here.

authd is the Nexus Ascension server's login service; this launcher talks to its launcher API.

## Servers

Each server profile names the launcher API, the STS host, the login host, the realm host and the news feed. Defaults
are in `src/NexusAscension.Launcher.Core/ServerProfiles.cs`, with the server's default ports:

| profile | launcher API | STS | login | realm |
|---|---|---|---|---|
| `public` (default) | `https://login.nexusascension.com:23180/` | login.nexusascension.com:6600 | login.nexusascension.com:23115 | login.nexusascension.com:24100 |
| `local` | `http://127.0.0.1:23180/` | 127.0.0.1:6600 | 127.0.0.1:23115 | 127.0.0.1:24100 |

New installs use `public` (the public test server; no Google sign-in there yet). An existing `config.json` keeps the
profile it saved. Pick one in Settings, or for one run with `NexusAscension.Launcher --profile local`. `config.json`
can add profiles or replace a built-in one under `Profiles` (same field names as `ServerProfile`). The launcher API
must be https, except on this machine or a private LAN address (10/8, 172.16/12, 192.168/16, fc00::/7).

## Files

The launcher's folder is `%APPDATA%\NexusAscension` on Windows and `~/.config/NexusAscension` on Linux
(`NEXUS_ASCENSION_HOME` overrides it): `config.json` (profile, game folder, Proton settings), `sign-ins.json`
(account names and device ids, no secrets) and, on Linux without a Secret Service, `secrets.json` (mode 600).

## News

The news column and the server notice come from a JSON feed the site serves; see [docs/launcher-feed.md](docs/launcher-feed.md).

## Building

You need the .NET 10 SDK.

```sh
dotnet build NexusAscension.Launcher.slnx
dotnet test tests/NexusAscension.Launcher.Tests
dotnet publish src/NexusAscension.Launcher -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -p:DebugType=none -o publish/win-x64
dotnet publish src/NexusAscension.Launcher -c Release -r linux-x64 --self-contained -p:PublishSingleFile=true -p:DebugType=none -o publish/linux-x64
dotnet publish src/NexusAscension.Shim -c Release -p:DebugType=none -o publish/linux-x64
```

Official builds come only from this repository's [release workflow](.github/workflows/release.yml), which runs on
every `v*` tag: tests, both publishes, a GitHub Release, and a build attestation for each file.

- Windows: unzip the win-x64 release and run `NexusAscension.Launcher.exe` with its `addons` folder beside it, then
  choose the WildStar folder in Settings.
- Linux: unzip the linux-x64 release and run `NexusAscension.Launcher` (make it executable if needed); the shim beside
  it is copied into the game folder on Play, and `launch.ini` is created there.
  `packaging/linux/install-desktop-entry.sh <path to NexusAscension.Launcher>` adds a menu entry.

`nexus-ascension-probe <login> - [api-url]` (password on stdin) checks a launcher API end to end: sign-in, a one-time
game login, sign-out, and a refused launch after it. `tools/NexusAscension.Launcher.Preview` renders the windows to
PNG headlessly for design review. How the client is started: [docs/client-launch.md](docs/client-launch.md).

## Verifying a release

Every file in a release (the two zips, `NexusAscensionShim.exe` and `SHA256SUMS.txt`) carries a signed build
attestation proving it was built from this repository by the release workflow, from the tagged commit. With the
[GitHub CLI](https://cli.github.com/):

```sh
gh attestation verify nexus-ascension-launcher-v0.6.1-win-x64.zip --repo LynxAU/nexus-ascension-launcher
```

The command fails if the file was changed after the build or came from anywhere else. `SHA256SUMS.txt` lists the
checksums of all files (`sha256sum -c SHA256SUMS.txt`). The `-v0.6.1-` part of the name is the release you downloaded.

## Addons

`addons/AutoEnter` is copied into the game's `Addons` folder: after login it enters the world with the most recently
played character (`/autoenter <name>` pins one).

## Licence

[MIT](LICENSE), code and artwork. See [ASSETS.md](ASSETS.md).
