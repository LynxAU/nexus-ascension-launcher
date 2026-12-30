using System.Runtime.Versioning;
using Microsoft.Win32;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// Finds and checks the WildStar install folder: the one holding Client64\WildStar64.exe.
/// On Linux this is the folder inside the Wine/Proton prefix
/// (…/drive_c/Program Files (x86)/NCSOFT/WildStar); the launcher puts the shim and launch.ini beside it.
/// </summary>
public static class GameInstall
{
    public const string ShimExe = "NexusAscensionShim.exe";
    public const string ClientDir = "Client64";
    public const string ClientExe = "WildStar64.exe";

    /// <summary>Turns a picked folder or exe (WildStar64.exe, the shim) into the install folder.</summary>
    public static string Normalize(string? path)
    {
        string p = (path ?? "").Trim().Trim('"');
        if (p.Length == 0)
            return "";
        if (p.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            p = Path.GetDirectoryName(p) ?? p;
        p = Path.TrimEndingDirectorySeparator(p);
        if (string.Equals(Path.GetFileName(p), ClientDir, StringComparison.OrdinalIgnoreCase))
            p = Path.GetDirectoryName(p) ?? p;
        return p;
    }

    /// <summary>Keep the data folder separate from an explicit executable, including a standalone build.</summary>
    public static (string Folder, string? CustomExe) Selection(string? input, string currentFolder)
    {
        string path = (input ?? "").Trim().Trim('"');
        string folder = Normalize(path);
        if (!path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            || string.Equals(path, Path.Combine(folder, ClientDir, ClientExe),
                OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal))
            return (folder, null);

        if (!Directory.Exists(Path.Combine(folder, "Patch")) && !string.IsNullOrEmpty(currentFolder))
            folder = currentFolder;
        return (folder, path);
    }

    public static bool IsInstall(string? dir) =>
        !string.IsNullOrWhiteSpace(dir) && File.Exists(Path.Combine(dir, ClientDir, ClientExe));

    static bool ValidCustomExe(string path) =>
        Path.IsPathFullyQualified(path) && path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
        && path.IndexOfAny(['\r', '\n', '"', '*', '?']) < 0
        && !string.Equals(Path.GetFileName(path), ShimExe, StringComparison.OrdinalIgnoreCase)
        && !string.Equals(Path.GetFileName(path), "NexusAscension.Launcher.exe", StringComparison.OrdinalIgnoreCase)
        && File.Exists(path);

    /// <summary>Null when the folder can be launched. Otherwise a message for the player.</summary>
    public static string? Problem(string? gamePath, string? customExe = null)
    {
        if (customExe is not null)
            return ValidCustomExe(customExe) ? null
                : $"Choose an existing client executable with a full path. Invalid selection: {customExe}";
        if (string.IsNullOrWhiteSpace(gamePath))
            return "No game folder set. Choose your WildStar folder in Settings.";
        if (!Directory.Exists(gamePath))
            return $"The game folder doesn't exist: {gamePath}";
        if (!IsInstall(gamePath))
            return $"WildStar64.exe isn't in {Path.Combine(gamePath, ClientDir)}. Choose the folder that holds Client64.";
        // Windows starts the client itself; under Wine the shim does it (see GameLauncherService), and the launcher
        // copies the shim into the game folder from beside itself
        if (!OperatingSystem.IsWindows() && !File.Exists(Path.Combine(gamePath, ShimExe)) && BundledShim() is null)
            return $"{ShimExe} is missing: put it in {gamePath} or beside the launcher.";
        return null;
    }

    /// <summary>The shim shipped beside the launcher (publish/linux-x64), or null.</summary>
    public static string? BundledShim()
    {
        string p = Path.Combine(AppContext.BaseDirectory, ShimExe);
        return File.Exists(p) ? p : null;
    }

    /// <summary>Looks for WildStar in the usual places; null when nothing is found.</summary>
    public static string? Scan(string? winePrefix = null) =>
        Candidates(winePrefix).Select(Normalize).FirstOrDefault(IsInstall);

    static IEnumerable<string> Candidates(string? winePrefix)
    {
        // A launcher dropped into (or next to) the game folder.
        string self = Path.TrimEndingDirectorySeparator(AppContext.BaseDirectory);
        yield return self;
        if (Path.GetDirectoryName(self) is { } parent)
            yield return parent;

        if (OperatingSystem.IsWindows())
        {
            foreach (string dir in UninstallLocations())
                yield return dir;

            string[] relative =
            [
                @"Program Files (x86)\NCSOFT\WildStar", @"Program Files\NCSOFT\WildStar",
                @"NCSOFT\WildStar", @"Games\NCSOFT\WildStar", @"Games\WildStar", "WildStar",
            ];
            foreach (DriveInfo drive in DriveInfo.GetDrives().Where(d => d.DriveType == DriveType.Fixed && d.IsReady))
                foreach (string rel in relative)
                    yield return Path.Combine(drive.RootDirectory.FullName, rel);
        }
        else
        {
            // Wine/Proton prefixes: the configured one, Lutris-style ~/Games/<name>, and ~/.wine.
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            var prefixes = new List<string>();
            if (!string.IsNullOrWhiteSpace(winePrefix))
                prefixes.Add(winePrefix);
            string games = Path.Combine(home, "Games");
            if (Directory.Exists(games))
                prefixes.AddRange(Directory.EnumerateDirectories(games));
            prefixes.Add(Path.Combine(home, ".wine"));

            foreach (string prefix in prefixes)
            {
                yield return Path.Combine(prefix, "drive_c", "Program Files (x86)", "NCSOFT", "WildStar");
                yield return Path.Combine(prefix, "drive_c", "Program Files", "NCSOFT", "WildStar");
            }
        }
    }

    /// <summary>Install folders from the Windows uninstall entries whose name mentions WildStar.</summary>
    [SupportedOSPlatform("windows")]
    static IEnumerable<string> UninstallLocations()
    {
        const string uninstall = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";
        var found = new List<string>();
        foreach (RegistryHive hive in new[] { RegistryHive.LocalMachine, RegistryHive.CurrentUser })
        foreach (RegistryView view in new[] { RegistryView.Registry32, RegistryView.Registry64 })
        {
            try
            {
                using RegistryKey root = RegistryKey.OpenBaseKey(hive, view);
                using RegistryKey? apps = root.OpenSubKey(uninstall);
                if (apps is null)
                    continue;
                foreach (string name in apps.GetSubKeyNames())
                {
                    using RegistryKey? app = apps.OpenSubKey(name);
                    if (app?.GetValue("DisplayName") is string display
                        && display.Contains("WildStar", StringComparison.OrdinalIgnoreCase)
                        && app.GetValue("InstallLocation") is string location
                        && !string.IsNullOrWhiteSpace(location))
                        found.Add(location);
                }
            }
            catch
            {
                // an unreadable registry view just means one fewer place to look
            }
        }
        return found;
    }
}
