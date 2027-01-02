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

## Choosing a client

In **Settings → Game installation**, open the folder menu and pick **Choose .exe…**. Select a trusted
executable and save. Play starts it in its own folder, without WildStar command-line switches or a
launcher login. Configure the server in the client and sign in there. To restore automatic sign-in,
choose your WildStar folder or its `Client64/WildStar64.exe` and save.

For [Openstar](https://github.com/TheResinger/openstar), put `openstar.exe` beside `Patch` or set
`OPENSTAR_DATA_PATH` as described in its documentation. In [`config/client.toml`](https://github.com/TheResinger/openstar/blob/main/config/client.toml)
under the executable's folder, set the server host and ports shown in Settings. The launcher leaves
that file alone. Starting the program does not verify server compatibility.

### Steam installations

Use **Settings → Game installation → Scan** to look in your Steam libraries. You can also choose the
WildStar folder directly. If you select `Steam_WildStar.exe`, the launcher checks that folder for the
actual game and uses `Client64/WildStar64.exe` when available. If you previously saved the Steam
starter as a custom client, select the complete game folder and save again. Use **Play** in Nexus
Ascension. On Linux, Steam libraries outside the prefix require Proton’s standard Z: drive mapping.

The [Steam download](https://steamdb.info/depot/376571/) contains a starter and `Patch/CoreData.archive`.
It lacks the playable client. Restore a complete build 16042 from your own backup, including both
`Client64` and `Patch` with its language files, then select that folder. Renaming the starter or copying
just the executable won't supply the missing game data.

## How the standard client signs in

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

## Test characters

Sign in and open **Templates** if your account has tester access on that server. Enter a name, choose your
faction, race, class, sex, path and starting zone, then review the starting level and gear. Confirming uses one
character slot. Choose **Play** and select the new character at character select. Existing characters are unchanged.
If the launcher loses the reply, check character select before trying again.

The tab uses the authenticated `GET` and `POST /v1/launcher/template-characters` endpoints. The server controls
access, available zones, character limits and gear. The launcher omits the entitlement-only Chua Warrior and Aurin
Engineer combinations because the catalog does not report account unlocks.

## Servers

The launcher connects to the Nexus Ascension public test server, `login.nexusascension.com` (sign-in over https on
port 23180; the game client's own sign-in, login and realm connections on 6600, 23115 and 24100). New installs use it,
with Sign in with Google available. `config.json` can add a server under `Profiles` (same field names as
`ServerProfile` in `src/NexusAscension.Launcher.Core/ServerProfiles.cs`); a server's sign-in address must be https.

## Updates

From 0.8.1 the launcher checks for a newer version at start, in the background. The latest release of
`LynxAU/nexus-ascension-launcher` must carry `release.json` and `release.json.sig` (ECDSA P-256 / SHA-256, DER, made
with the maintainers' private key; the public key is `UpdateTrust.PublicKeyPem`). The signature is checked before the
manifest is read; a release without those two files is not an update. A newer version's zip for this platform is
downloaded from GitHub only (https, redirects only to github.com / githubusercontent.com), checked against the manifest's
size and SHA-256, unpacked into `.update-<version>/` beside the exe (no path may leave that folder; 1 GB cap) and swapped in:
Windows renames the running exe to `<exe>.old`; Linux renames the new launcher and shim over the old ones; `addons/` is
replaced (old one to `addons.old`). Leftovers are deleted at the next start. The swap waits until the game this launcher
started has closed and no Play is in progress. Any failure shows a short note and leaves the launcher as it was.
Turn it off with `--no-update` or `"AutoUpdate": false` in `config.json`. `tools/release.sh <tag> <key.pem>` signs a
release that CI has built and prints the upload command.

## Files

The launcher's folder is `%APPDATA%\NexusAscension` on Windows and `~/.config/NexusAscension` on Linux
(`NEXUS_ASCENSION_HOME` overrides it): `config.json` (profile, game folder, Proton settings), `sign-ins.json`
(account names and device ids, no secrets) and, on Linux without a Secret Service, `secrets.json` (mode 600).

## News

The news carousel and the server notice come from the Nexus Ascension website.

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

How the client is started: [docs/client-launch.md](docs/client-launch.md).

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

Choose which bundled addons load on Play under the **Addons** tab (Addons and inline **Settings** share one draft with Save Changes / Discard Changes). Disabled addons are stored under `DisabledAddons` in `config.json` (except `NexusGamepad`, which follows `Gamepad.Enabled`).

`addons/NexusGuide` is copied into the game's `Addons` folder: it stays hidden until you open **Nexus Guide** from
the Interface menu or type `/guide` (or `/ng`). It follows your active quest log through leveling chapters up to level
20, shows a persistent orange compass arrow, distance and current step for mapped destinations (with `/guide arrow` to
toggle the compass, `/guide move` to unlock and reposition it, and `/guide reset` to restore default positions), keeps
the built-in hint arrow, and lets you switch chapters, take side-quest detours, or skip/undo steps without altering your
quests.

`addons/AutoEnter` is copied into the game's `Addons` folder: after login it enters the world with the most recently
played character (`/autoenter <name>` pins one).

`addons/NexusBugReport` is copied there too: `/bug` (or `/bugreport`, or Report a Bug in the Interface menu) opens a window
with a category (quest, combat, instance, ui, other), an "Include my target" toggle, and a description of up to 2000
characters. Send packs the full description and flat client telemetry (`addon`, `version`, `fps`, `latency_ms`, `resolution`,
`ui_scale`, `language`, recent `lua_errors`) into JSON and sends it to the server through chat as `!bugp <key> i/n <chunk>`
lines (440 characters at most, one every 100 ms) followed by `!bug [-notarget] #<key>`; the server's answer is shown in the
window. Within 5 minutes of sending, `!bug+ <more text>` in chat extends your latest report, and you can attach PNG or JPEG
screenshots on `nexusascension.com/account`. No names of other players, no credentials.

## Game language

The client takes its language only from `/lang en|de|fr`. Settings lists the languages the game folder holds
(`Patch/ClientDataEN`, `DE`, `FR`: both the `.index` and the `.archive` must be there), English first, and Play passes
the choice as `/lang` on Windows and Linux (replacing the flag in `launch.ini`'s own line). If the saved language is no
longer installed the launcher starts in English, or the first installed language, and says so.

## Licence

[MIT](LICENSE), code and artwork. See [ASSETS.md](ASSETS.md).
