using Microsoft.Win32;

namespace NexusAscension.Launcher.Core;

/// <summary>Steam depot 376571 ships a bootstrap and CoreData.archive. Older, patched
/// Steam libraries can also contain the actual client and its indexed data.</summary>
public static class SteamInstall
{
    const string Bootstrap = "Steam_WildStar.exe";

    internal static bool IsBootstrap(string? path) =>
        string.Equals(Path.GetFileName(path), Bootstrap, StringComparison.OrdinalIgnoreCase)
        || (string.Equals(Path.GetFileName(path), "WildStar.exe", StringComparison.OrdinalIgnoreCase)
            && Path.GetDirectoryName(path) is { } folder && InLibrary(folder));

    internal static bool InLibrary(string folder) =>
        folder.Replace('\\', '/').TrimEnd('/').EndsWith("/steamapps/common/WildStar", StringComparison.OrdinalIgnoreCase);

    public static string? Problem(string folder)
    {
        if (string.IsNullOrWhiteSpace(folder))
            return null;
        string patch = Path.Combine(folder, "Patch");
        if (!Directory.Exists(folder) || (!InLibrary(folder) && !File.Exists(Path.Combine(folder, Bootstrap))
            && !File.Exists(Path.Combine(patch, "CoreData.archive"))))
            return null;

        if (!GameInstall.IsInstall(folder))
            return "Steam starter only. Scan for or select a full build 16042 folder with Client64/WildStar64.exe and Patch.";
        if (!File.Exists(Path.Combine(patch, "ClientData.archive")) || !File.Exists(Path.Combine(patch, "ClientData.index"))
            || GameLanguage.Installed(folder).Count == 0)
            return "Incomplete Steam copy. Choose a full build 16042 folder with Client64, Patch/ClientData and a language pack.";
        return ClientBuild.Problem(folder);
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    static string? RegistryPath(string key, string name)
    {
        try { return Registry.GetValue(key, name, null) as string; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { return null; }
    }

    internal static IEnumerable<string> Candidates()
    {
        if (OperatingSystem.IsWindows())
        {
            string?[] roots = [
                RegistryPath(@"HKEY_CURRENT_USER\Software\Valve\Steam", "SteamPath"),
                RegistryPath(@"HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Valve\Steam", "InstallPath"),
                RegistryPath(@"HKEY_LOCAL_MACHINE\SOFTWARE\Valve\Steam", "InstallPath"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Steam")
            ];
            foreach (string root in roots.OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase))
            foreach (string folder in Libraries(root))
                yield return folder;
        }
        else
        {
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            foreach (string root in new[] { ".local/share/Steam", ".steam/steam", ".var/app/com.valvesoftware.Steam/.local/share/Steam" })
            foreach (string folder in Libraries(Path.Combine(home, root)))
                yield return folder;
        }
    }

    static string FromLibrary(string root) => Path.Combine(root, "steamapps", "common", "WildStar");

    // Only consider local absolute library paths. Ignore app IDs, labels and other metadata.
    internal static IEnumerable<string> Libraries(string root)
    {
        if (!IsLocalPath(root))
            yield break;
        yield return FromLibrary(root);
        string[] lines;
        try
        {
            var vdf = new FileInfo(Path.Combine(root, "steamapps", "libraryfolders.vdf"));
            if (!vdf.Exists || vdf.Length > 4 * 1024 * 1024)
                yield break;
            lines = File.ReadAllLines(vdf.FullName);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { yield break; }

        foreach (string line in lines)
        {
            string[] fields = line.Split('"');
            if (fields.Length != 5 || fields[1] != "path")
                continue;
            string path = fields[3].Replace(@"\\", @"\");
            if (IsLocalPath(path))
                yield return FromLibrary(path);
        }
    }

    static bool IsLocalPath(string path) =>
        Path.IsPathFullyQualified(path) && !path.StartsWith('\\') && !path.StartsWith("//", StringComparison.Ordinal)
        && path.IndexOfAny(Path.GetInvalidPathChars()) < 0;
}
