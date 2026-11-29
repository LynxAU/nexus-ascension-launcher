namespace NexusAscension.Launcher.Core;

/// <summary>
/// The launcher's own folder: <c>%APPDATA%\NexusAscension</c> on Windows, <c>$XDG_CONFIG_HOME/NexusAscension</c>
/// (else <c>~/.config/NexusAscension</c>) on Linux, or <c>NEXUS_ASCENSION_HOME</c> when set. It holds config.json and
/// sign-ins.json (account names and device ids, no secrets); device secrets go to the OS credential store
/// (SecretStores), or on Linux without one to secrets.json (mode 600) here.
/// </summary>
public sealed class LauncherHome(string dir)
{
    public const string FolderName = "NexusAscension";
    public const string HomeVariable = "NEXUS_ASCENSION_HOME";

    public string Dir { get; } = dir;
    public string ConfigPath => Path.Combine(Dir, "config.json");
    public string SignInsPath => Path.Combine(Dir, "sign-ins.json");
    public string SecretsFallbackPath => Path.Combine(Dir, "secrets.json");
    public string AddonsDir => Path.Combine(Dir, "addons");

    public static LauncherHome Default()
    {
        string? overridden = Environment.GetEnvironmentVariable(HomeVariable);
        if (!string.IsNullOrWhiteSpace(overridden))
            return new LauncherHome(overridden);
        // ApplicationData is %APPDATA% on Windows and $XDG_CONFIG_HOME or ~/.config elsewhere.
        return new LauncherHome(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), FolderName));
    }

    /// <summary>
    /// The config file of the launcher this one replaces (it used <c>~/.config/NexusLauncher</c> on every OS). Only a
    /// config written for the Nexus Ascension backend is imported from it (ConfigStore), never its credentials.
    /// </summary>
    public static string PreviousConfigPath() =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config", "NexusLauncher", "config.json");

    /// <summary>Creates the folder, private to this user on Linux.</summary>
    public void Ensure()
    {
        Directory.CreateDirectory(Dir);
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(Dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
    }
}
