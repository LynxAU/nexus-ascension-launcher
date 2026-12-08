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

    /// <summary>
    /// Returns candidate directories where the WildStar client writes screenshots on Windows or inside a Linux Wine/Proton prefix.
    /// </summary>
    public static IReadOnlyList<string> WildStarScreenshotDirs(string winePrefix, string? gamePath = null, string? customDir = null) =>
        WildStarScreenshotDirs(
            winePrefix,
            gamePath,
            OperatingSystem.IsWindows(),
            Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            customDir);

    public static IReadOnlyList<string> WildStarScreenshotDirs(
        string winePrefix,
        string? gamePath,
        bool isWindows,
        string? myDocumentsDir,
        string? appDataDir,
        string? customDir = null)
    {
        var seen = new HashSet<string>(isWindows ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        var dirs = new List<string>();

        void Add(string? candidate)
        {
            if (string.IsNullOrWhiteSpace(candidate))
                return;
            string normalized;
            try { normalized = Path.GetFullPath(candidate.Trim()); }
            catch { return; }
            if (seen.Add(normalized))
                dirs.Add(normalized);
        }

        if (!string.IsNullOrWhiteSpace(customDir))
            Add(customDir);

        if (isWindows)
        {
            if (!string.IsNullOrWhiteSpace(myDocumentsDir))
                Add(Path.Combine(myDocumentsDir, "NCSOFT", "WildStar", "Screenshots"));
            if (!string.IsNullOrWhiteSpace(appDataDir))
                Add(Path.Combine(appDataDir, "NCSOFT", "WildStar", "Screenshots"));
        }
        else
        {
            string effectivePrefix = ResolveWinePrefix(winePrefix, gamePath);
            if (!string.IsNullOrWhiteSpace(effectivePrefix))
            {
                string users = Path.Combine(effectivePrefix, "drive_c", "users");
                if (Directory.Exists(users))
                {
                    foreach (string user in Directory.EnumerateDirectories(users))
                    {
                        if (string.Equals(Path.GetFileName(user), "Public", StringComparison.OrdinalIgnoreCase))
                            continue;
                        string docs = Path.Combine(user, "Documents");
                        string myDocs = Path.Combine(user, "My Documents");
                        string roaming = Path.Combine(user, "AppData", "Roaming");
                        if (Directory.Exists(docs))
                            Add(Path.Combine(docs, "NCSOFT", "WildStar", "Screenshots"));
                        if (Directory.Exists(myDocs))
                            Add(Path.Combine(myDocs, "NCSOFT", "WildStar", "Screenshots"));
                        if (Directory.Exists(roaming))
                            Add(Path.Combine(roaming, "NCSOFT", "WildStar", "Screenshots"));
                    }
                }
            }
        }

        if (!string.IsNullOrWhiteSpace(gamePath))
        {
            string gameShots = Path.Combine(gamePath, "Screenshots");
            if (Directory.Exists(gameShots))
                Add(gameShots);
        }

        return dirs;
    }

    internal static string ResolveWinePrefix(string winePrefix, string? gamePath)
    {
        if (!string.IsNullOrWhiteSpace(gamePath))
        {
            int driveC = gamePath.IndexOf("/drive_c/", StringComparison.Ordinal);
            if (driveC > 0)
                return gamePath[..driveC];
        }
        return winePrefix;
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
