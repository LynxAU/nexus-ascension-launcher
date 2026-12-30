using System.Text.Json.Serialization;

namespace NexusAscension.Launcher.Core;

/// <summary>Launcher configuration, persisted as config.json in the launcher's folder (see ConfigStore).</summary>
public class LauncherConfig
{
    /// <summary>The server profile in use (ServerProfiles); <c>--profile</c> overrides it for one run.</summary>
    public string Profile { get; set; } = ServerProfiles.DefaultId;

    /// <summary>Extra server profiles, or replacements for a built-in one with the same Id.</summary>
    public List<ServerProfile> Profiles { get; set; } = [];

    /// <summary>Public builds check for a signed launcher update at start (Updater/). False turns that off; so does <c>--no-update</c>.</summary>
    public bool AutoUpdate { get; set; } = true;

    /// <summary>Bundled addon manifests to suspend. NexusGamepad uses Gamepad.Enabled.</summary>
    public List<string> DisabledAddons { get; set; } = [];

    public string GameTitle { get; set; } = "WildStar";
    public string GameBuild { get; set; } = "16042";

    /// <summary>The game's language, a <see cref="GameLanguage"/> code (en, de, fr). Falls back to what the install holds (GameLanguage.Resolve).</summary>
    public string GameLanguage { get; set; } = "en";

    /// <summary>The WildStar install folder (holds Client64, and on Linux the shim and launch.ini). See GameInstall.</summary>
    public string GamePath { get; set; } = "";

    /// <summary>Explicit selection only. Null uses Client64/WildStar64.exe and normal sign-in.</summary>
    public string? CustomClientExe { get; set; }

    // Linux only: the shim runs inside a Wine/Proton prefix through umu (docs/client-launch.md).
    public string UmuRunPath { get; set; } = Home(".local/share/lutris/runtime/umu/umu-run");
    public string ProtonPath { get; set; } = Home(".local/share/lutris/runners/wine/proton-cachyos-x86_64");
    public string WinePrefix { get; set; } = Home("Games/wildstar");

    /// <summary>Extra environment for this machine's Proton launch, e.g. PROTON_DXVK_SAREK=1.</summary>
    public Dictionary<string, string> ProtonEnvironment { get; set; } = new();

    /// <summary>Opt-in controller / gamepad mode configuration.</summary>
    public GamepadConfig Gamepad { get; set; } = new();

    /// <summary>Automatically attach newly captured WildStar screenshots to recent in-game /bugreport tickets while playing.</summary>
    public bool AutoAttachBugScreenshots { get; set; } = true;

    /// <summary>Optional override folder for WildStar screenshots. Empty uses the standard Documents/AppData/Wine paths.</summary>
    public string ScreenshotsPath { get; set; } = "";

    [JsonIgnore]
    public IReadOnlyList<ServerProfile> AllProfiles => ServerProfiles.All(Profiles);

    /// <summary>The profile named by <paramref name="overrideId"/> (the command line) or by <see cref="Profile"/>,
    /// else the default one.</summary>
    public ServerProfile ActiveProfile(string? overrideId = null) =>
        ServerProfiles.Find(AllProfiles, overrideId)
        ?? ServerProfiles.Find(AllProfiles, Profile)
        ?? ServerProfiles.Find(AllProfiles, ServerProfiles.DefaultId)!;

    static string Home(string relative) =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), relative);
}
