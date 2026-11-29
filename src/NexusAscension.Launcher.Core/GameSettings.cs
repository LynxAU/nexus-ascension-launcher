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
        string users = Path.Combine(winePrefix, "drive_c", "users");
        if (!Directory.Exists(users)) yield break;
        foreach (string user in Directory.EnumerateDirectories(users))
        {
            string ini = Path.Combine(user, "AppData", "Roaming", "NCSOFT", "WildStar", "User.ini");
            if (File.Exists(ini)) yield return ini;
        }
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
