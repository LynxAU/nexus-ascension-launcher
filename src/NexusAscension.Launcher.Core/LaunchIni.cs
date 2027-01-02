namespace NexusAscension.Launcher.Core;

/// <summary>
/// launch.ini beside the shim (Linux): <c>exe=</c> the client inside the prefix as a Windows path, <c>args=</c> its
/// command line. A launch with a game login writes a one-time secret here, so the file is made private (mode 600),
/// the shim removes the login as soon as the client has started, and the launcher removes it again a little later in
/// case the shim never ran.
/// </summary>
public static class LaunchIni
{
    public const string FileName = "launch.ini";

    /// <summary>
    /// Writes exe= and args= (args built from the file's current line, see ClientCommandLine.Build). Creates the file
    /// when the game folder is inside a Wine prefix and it doesn't exist yet. Returns a problem for the player or null.
    /// </summary>
    public static string? Write(string gameDir, string clientExe, Func<string?, string> buildArgs)
    {
        string path = Path.Combine(gameDir, FileName);
        try
        {
            List<string> lines = File.Exists(path) ? [.. File.ReadAllLines(path)] : [];
            if (lines.Count == 0)
            {
                if (WindowsPath(gameDir) is not { } winDir)
                    return $"{FileName} is missing from {gameDir}, and the folder isn't inside a Wine prefix (drive_c).";
                lines = ["[launch]", $@"exe={winDir}\Client64\{clientExe}", "args="];
            }

            bool hasExe = false, hasArgs = false;
            for (int i = 0; i < lines.Count; i++)
            {
                string trimmed = lines[i].TrimStart();
                if (trimmed.StartsWith("exe=", StringComparison.OrdinalIgnoreCase))
                {
                    // keep the folder, pick the file
                    string exe = trimmed[4..];
                    lines[i] = $"exe={exe[..(exe.LastIndexOf('\\') + 1)]}{clientExe}";
                    hasExe = true;
                }
                else if (trimmed.StartsWith("args=", StringComparison.OrdinalIgnoreCase))
                {
                    string current = trimmed[5..];
                    lines[i] = $"args={buildArgs(current.Length == 0 ? null : current)}";
                    hasArgs = true;
                }
            }
            if (!hasExe && WindowsPath(gameDir) is { } dir)
                lines.Add($@"exe={dir}\Client64\{clientExe}");
            if (!hasArgs)
                lines.Add($"args={buildArgs(null)}");
            WritePrivate(path, lines);
            return null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return $"Couldn't update {FileName}: {ex.Message}";
        }
    }

    /// <summary>Removes any game login from args= (what the shim does after starting the client).</summary>
    public static void Scrub(string gameDir)
    {
        string path = Path.Combine(gameDir, FileName);
        try
        {
            if (!File.Exists(path))
                return;
            string[] lines = File.ReadAllLines(path);
            bool changed = false;
            for (int i = 0; i < lines.Length; i++)
            {
                string trimmed = lines[i].TrimStart();
                if (!trimmed.StartsWith("args=", StringComparison.OrdinalIgnoreCase))
                    continue;
                string clean = "args=" + ClientCommandLine.StripLogin(trimmed[5..]);
                changed |= clean != lines[i];
                lines[i] = clean;
            }
            if (changed)
                WritePrivate(path, lines);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary><c>…/drive_c/Program Files (x86)/NCSOFT/WildStar</c> → <c>C:\Program Files (x86)\NCSOFT\WildStar</c>.</summary>
    public static string? WindowsPath(string unixPath)
    {
        string p = unixPath.Replace('\\', '/');
        int i = p.IndexOf("/drive_c/", StringComparison.Ordinal);
        // Proton maps the host filesystem to Z: for libraries outside drive_c.
        if (i < 0 && unixPath.StartsWith('/') && SteamInstall.InLibrary(unixPath)
            && unixPath.IndexOfAny(['\r', '\n', '\\', ':']) < 0)
            return "Z:" + unixPath.TrimEnd('/').Replace('/', '\\');
        if (i < 0)
            return null;
        return @"C:\" + p[(i + "/drive_c/".Length)..].TrimEnd('/').Replace('/', '\\');
    }

    static void WritePrivate(string path, IEnumerable<string> lines)
    {
        string tmp = path + ".tmp";
        var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows())
            options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        using (var w = new StreamWriter(new FileStream(tmp, options)))
            foreach (string line in lines)
                w.WriteLine(line);
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(tmp, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        File.Move(tmp, path, overwrite: true);
    }
}
