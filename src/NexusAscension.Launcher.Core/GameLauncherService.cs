using System.Diagnostics;

namespace NexusAscension.Launcher.Core;

public sealed record LaunchResult(bool Started, bool LoggedIn, string? Warning);

/// <summary>
/// Starts the standard, unmodified client from the configured game folder (docs/client-launch.md). With a sign-in,
/// it first asks authd for a one-time game login and passes it as <c>/account</c> + <c>/password</c>, so the client's
/// login screen signs in by itself; without one, the player logs in at the
/// game's own form. Windows: the launcher starts the client itself (WindowsLaunch). Linux: umu runs Proton, which runs
/// the shim inside the prefix, which starts the client from launch.ini.
/// The command line is never logged; the launch.ini copy of the login is removed as soon as it has been used.
/// Also deploys the launcher's addons (AutoEnter, NexusBugReport) into the game's Addons folder.
/// </summary>
public sealed class GameLauncherService(LauncherConfig config)
{
    /// <summary>How long a one-time login may stay in launch.ini if the shim never removes it.</summary>
    public static readonly TimeSpan IniScrubDelay = TimeSpan.FromSeconds(90);

    // The client (Windows) or umu-run (Linux) this launcher started, so the updater can wait for the game to close.
    Process? _game;

    /// <summary>True while the game this launcher started is still running.</summary>
    public bool GameRunning
    {
        get
        {
            try { return _game is { HasExited: false }; }
            catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception) { return false; }
        }
    }

    string GameDir => config.GamePath;

    public string GameAddonsDir => Path.Combine(GameDir, "Addons");

    // Linux: the prefix that holds the game folder, else the configured one.
    string WinePrefix
    {
        get
        {
            int driveC = GameDir.IndexOf("/drive_c/", StringComparison.Ordinal);
            return driveC > 0 ? GameDir[..driveC] : config.WinePrefix;
        }
    }

    /// <summary>Null when the game folder can be launched; otherwise why not, for the player.</summary>
    public string? InstallProblem => GameInstall.Problem(GameDir);

    public async Task<LaunchResult> LaunchAsync(AccountService account, CancellationToken ct = default)
    {
        if (InstallProblem is { } problem)
            return new(false, false, problem);
        // the client exits within seconds, without a window, when its language files are missing (rig38)
        if (InstalledLanguages.Count == 0)
            return new(false, false, "No game language files found: Patch\\ClientDataEN, ClientDataDE or ClientDataFR (.index and .archive) must be in the game folder. Check the install.");
        string? warning = RepairClientTimestamps().Warning ?? DeployAddons().Warning;
        string lang = ResolveLanguage(out string? langNote).Code;
        warning ??= langNote;

        GameLogin login = await account.RequestGameLoginAsync(ct);
        warning ??= login.Warning;

        // Without a game login the player logs in at the game's own form: pre-fill the account name
        // (the client rewrites User.ini and has been observed resetting it).
        if (!login.Ok && account.AccountName is { } name && ClientCommandLine.IsArgSafe(name))
            GameSettings.SeedRememberedAccount(WinePrefix, name);

        ServerProfile profile = account.Profile;
        if (OperatingSystem.IsWindows())
        {
            _game = WindowsLaunch.Start(Path.Combine(GameDir, GameInstall.ClientDir, GameInstall.ClientExe),
                ClientCommandLine.Build(profile, login, null, lang));
            return new(true, login.Ok, warning);
        }

        if (DeployShim() is { } shimProblem)
            return new(false, false, shimProblem);
        if (LaunchIni.Write(GameDir, GameInstall.ClientExe, existing => ClientCommandLine.Build(profile, login, existing, lang)) is { } iniProblem)
            return new(false, false, iniProblem);

        var startInfo = new ProcessStartInfo { FileName = "python3", UseShellExecute = false };
        startInfo.ArgumentList.Add(config.UmuRunPath);
        startInfo.ArgumentList.Add(Path.Combine(GameDir, GameInstall.ShimExe));
        startInfo.Environment["PROTONPATH"] = config.ProtonPath;
        startInfo.Environment["WINEPREFIX"] = WinePrefix;
        foreach (var (key, value) in config.ProtonEnvironment)
            startInfo.Environment[key] = value;
        try
        {
            _game = Process.Start(startInfo);
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            LaunchIni.Scrub(GameDir);
            return new(false, false, $"Couldn't start umu-run ({ex.Message}).");
        }
        if (login.Ok)
        {
            string dir = GameDir;
            _ = Task.Delay(IniScrubDelay, CancellationToken.None).ContinueWith(_ => LaunchIni.Scrub(dir), TaskScheduler.Default);
        }
        return new(true, login.Ok, warning);
    }

    /// <summary>The languages the game folder holds (Patch/ClientData{EN,DE,FR}).</summary>
    public IReadOnlyList<GameLanguage> InstalledLanguages => GameLanguage.Installed(GameDir);

    /// <summary>The language this launch uses; <paramref name="note"/> explains a fallback from a language that is gone.</summary>
    public GameLanguage ResolveLanguage(out string? note) =>
        GameLanguage.Resolve(config.GameLanguage, InstalledLanguages, out note);

    public readonly record struct AddonDeploy(int Files, string[] Addons, string? Warning);

    /// <summary>Repairs drifted UTC timestamps in the client folder from its own .index manifests (e.g. Archive.org ZIP extracts).</summary>
    public TimestampRepairResult RepairClientTimestamps() =>
        GameInstall.IsInstall(GameDir) ? PatchIndexTimestamps.Repair(GameDir) : new(0, 0, null);

    /// <summary>Copies the shim shipped beside the launcher into the game folder when it is missing or older.</summary>
    string? DeployShim()
    {
        string target = Path.Combine(GameDir, GameInstall.ShimExe);
        if (GameInstall.BundledShim() is not { } source)
            return File.Exists(target) ? null : $"{GameInstall.ShimExe} is missing: put it in {GameDir} or beside the launcher.";
        try
        {
            if (!File.Exists(target) || File.GetLastWriteTimeUtc(target) < File.GetLastWriteTimeUtc(source))
                File.Copy(source, target, overwrite: true);
            return null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return File.Exists(target) ? null : $"Couldn't copy {GameInstall.ShimExe} into {GameDir}: {ex.Message}";
        }
    }

    /// <summary>Idempotently copies launcher addons into the game's Addons dir (creating it: new installs have none).</summary>
    public AddonDeploy DeployAddons()
    {
        // no game folder yet: nothing to deploy into (Play explains what's missing)
        if (!GameInstall.IsInstall(GameDir))
            return new(0, [], null);

        try
        {
            string? source = FindAddonSource();
            if (source is null || !Directory.EnumerateDirectories(source).Any())
                return new(0, [], "No addons found beside the launcher, so character select won't enter the world by itself.");

            int copied = 0;
            var names = new List<string>();
            foreach (string addon in Directory.EnumerateDirectories(source))
            {
                string name = Path.GetFileName(addon);
                string dest = Path.Combine(GameAddonsDir, name);
                Directory.CreateDirectory(dest);
                foreach (string file in Directory.EnumerateFiles(addon, "*", SearchOption.AllDirectories))
                {
                    string target = Path.Combine(dest, Path.GetRelativePath(addon, file));
                    Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                    File.Copy(file, target, overwrite: true);
                    copied++;
                }
                names.Add(name);
            }
            return copied > 0 ? new(copied, [.. names], null) : new(0, [], "The addon folder is empty; nothing deployed.");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return new(0, [], $"Addon install failed: {ex.Message}");
        }
    }

    // Published builds keep addons/ beside the single-file exe; a repo run finds the checkout's copy through it too.
    static string? FindAddonSource()
    {
        string[] candidates =
        [
            Path.Combine(AppContext.BaseDirectory, "addons"),
            LauncherHome.Default().AddonsDir,
        ];
        return candidates.FirstOrDefault(Directory.Exists);
    }
}
