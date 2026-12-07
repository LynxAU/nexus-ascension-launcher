namespace NexusAscension.Launcher.Core;

/// <summary>
/// Maintains the game client's per-user settings in the Proton prefix (User.ini).
///
/// The login form pre-fills its username from `login.account` (with `login.saveAccount=true`),
/// in drive_c/users/&lt;user&gt;/AppData/Roaming/NCSOFT/WildStar/User.ini — discovered 2026-09-29
/// when a client run reset both keys ("my username deleted"). The client rewrites this file
/// freely, so the launcher re-seeds it before every launch: whatever the game wrote last,
/// the form always comes up with the launcher's account pre-filled.
/// </summary>
public static class GameSettings
{
    public static IEnumerable<string> UserIniPaths(string winePrefix)
    {
        if (OperatingSystem.IsWindows())
        {
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            if (!string.IsNullOrWhiteSpace(appData))
            {
                string winIni = Path.Combine(appData, "NCSOFT", "WildStar", "User.ini");
                if (File.Exists(winIni))
                    yield return winIni;
            }
        }
        if (string.IsNullOrWhiteSpace(winePrefix)) yield break;
        string users = Path.Combine(winePrefix, "drive_c", "users");
        if (!Directory.Exists(users)) yield break;
        foreach (string user in Directory.EnumerateDirectories(users))
        {
            string ini = Path.Combine(user, "AppData", "Roaming", "NCSOFT", "WildStar", "User.ini");
            if (File.Exists(ini)) yield return ini;
        }
    }

    /// <summary>
    /// Returns the client's per-user AppData Addons directories where WildStar actually loads third-party addons.
    /// </summary>
    public static IReadOnlyList<string> WildStarAddonDirs(string winePrefix) =>
        WildStarAddonDirs(winePrefix, OperatingSystem.IsWindows(), Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData));

    public static IReadOnlyList<string> WildStarAddonDirs(string winePrefix, bool isWindows, string? appDataDir)
    {
        var dirs = new List<string>();
        if (isWindows)
        {
            if (!string.IsNullOrWhiteSpace(appDataDir))
                dirs.Add(Path.Combine(appDataDir, "NCSOFT", "WildStar", "Addons"));
            return dirs;
        }

        if (string.IsNullOrWhiteSpace(winePrefix))
            return dirs;

        string users = Path.Combine(winePrefix, "drive_c", "users");
        if (!Directory.Exists(users))
            return dirs;

        foreach (string user in Directory.EnumerateDirectories(users))
        {
            if (string.Equals(Path.GetFileName(user), "Public", StringComparison.OrdinalIgnoreCase))
                continue;
            string roaming = Path.Combine(user, "AppData", "Roaming");
            if (Directory.Exists(roaming))
                dirs.Add(Path.Combine(roaming, "NCSOFT", "WildStar", "Addons"));
        }
        return dirs;
    }

    /// <summary>Points the game's remembered-username at the launcher's account.
    /// Returns the paths that were touched.</summary>
    public static List<string> SeedRememberedAccount(string winePrefix, string accountName)
    {
        var touched = new List<string>();
        foreach (string ini in UserIniPaths(winePrefix))
        {
            try
            {
                var lines = new List<string>(File.ReadAllLines(ini));
                SetKey(lines, "login.account", accountName);
                SetKey(lines, "login.saveAccount", "true");
                File.WriteAllLines(ini, lines);
                touched.Add(ini);
            }
            catch
            {
                // a read-only or locked User.ini must never block the launch
            }
        }
        return touched;
    }

    /// <summary>
    /// Restores WildStar's keyboard-and-mouse mouselook CVars to false when Controller Mode is disabled.
    /// Only call this when removing a previously deployed NexusGamepad addon.
    /// </summary>
    public static List<string> RestoreKeyboardMouseLook(string winePrefix, IEnumerable<string>? overridePaths = null)
    {
        var touched = new List<string>();
        foreach (string ini in overridePaths ?? UserIniPaths(winePrefix))
        {
            try
            {
                if (!File.Exists(ini))
                    continue;
                var lines = new List<string>(File.ReadAllLines(ini));
                SetKey(lines, "player.mouseLookWhileIdle", "false");
                SetKey(lines, "player.mouseLookWhileMoving", "false");
                SetKey(lines, "player.mouseLookWhileCombat", "false");
                SetKey(lines, "player.mouseLookWhilePositionalAOESpell", "false");
                File.WriteAllLines(ini, lines);
                touched.Add(ini);
            }
            catch
            {
                // a read-only or locked User.ini must never block launch or Settings save
            }
        }
        return touched;
    }

    static void SetKey(List<string> lines, string key, string value)
    {
        for (int i = 0; i < lines.Count; i++)
        {
            if (lines[i].StartsWith(key + "=", StringComparison.OrdinalIgnoreCase))
            {
                lines[i] = $"{key}={value}";
                return;
            }
        }
        lines.Add($"{key}={value}");
    }
}
