# Security policy

## Reporting a vulnerability

Please **do not open a public issue** for a security problem. Report it privately instead:

- use GitHub's private vulnerability reporting for this repository (Security tab, "Report a vulnerability"), or
- message a team member privately on our Discord, https://discord.gg/7rAE9BD7E (ask in the server who to contact; don't post
  the details in a public channel).

Include what you found, the launcher version (Settings or the file name of your download), your operating system and
steps to reproduce. We aim to acknowledge a report within a few days and will tell you when it is fixed. Please give us
a reasonable time to fix it before you publish details.

## Scope

In scope: this launcher (sign-in, the device credential and its storage, the one-time game login, the loopback
redirect of "Sign in with Google", the command line it builds, the release builds) and the Linux shim.

Out of scope: the game servers themselves, the WildStar client, and third-party software (Wine, Proton, Avalonia).

## Verifying a download

Every release file has a build attestation made by this repository's release workflow. See "Verifying a release" in the
[README](README.md).
