using System.Diagnostics;

namespace NexusAscension.Launcher.Core;

public sealed record LaunchResult(bool Started, bool LoggedIn, string? Warning);

/// <summary>
/// Explicitly selected alternate clients start in their own folder with manual sign-in.
/// By default, starts the standard, unmodified client from the configured game folder (docs/client-launch.md). With a sign-in,
/// it first asks authd for a one-time game login and passes it as <c>/account</c> + <c>/password</c>, so the client's
/// login screen signs in by itself (Nexus Ascension design/LOGIN.md 5.3 B); without one, the player logs in at the
/// game's own form. Windows: the launcher starts the client itself (WindowsLaunch). Linux: umu runs Proton, which runs
/// the shim inside the prefix, which starts the client from launch.ini.
/// The command line is never logged; the launch.ini copy of the login is removed as soon as it has been used.
/// Also deploys the launcher's addons (AutoEnter, NexusBugReport) into the game's Addons folder.
/// </summary>
public sealed class GameLauncherService(LauncherConfig config, Func<string, string, IGameProcess?>? starter = null)
{
    public const string GamepadAddonName = "NexusGamepad";

    /// <summary>How long a one-time login may stay in launch.ini if the shim never removes it.</summary>
    public static readonly TimeSpan IniScrubDelay = TimeSpan.FromSeconds(90);

    // The client (Windows) or umu-run (Linux) this launcher started, so the updater can wait for the game to close.
    IGameProcess? _game;

    internal string? AddonSourceOverride { get; init; }
    internal IReadOnlyList<string>? UserAddonDirsOverride { get; init; }

    /// <summary>True while the game this launcher started is still running.</summary>
    public bool GameRunning => _game is { HasExited: false };

    /// <summary>Native PID when the launcher started the Windows client directly; null for Wine/umu-run or tests.</summary>
    public int? GameProcessId => GameRunning ? _game?.ProcessId : null;

    /// <summary>
    /// Reconnect's first half: asks the game this launcher started to close, then kills it after
    /// <see cref="GameStopper.Grace"/>. Windows: WM_CLOSE to the client's window. Linux: <c>taskkill</c> through the
    /// same umu/Proton prefix the client runs in (the umu-run process is not the client), then the same with /F.
    /// </summary>
    public Task<StopOutcome> StopGameAsync(CancellationToken ct = default, TimeSpan? grace = null) =>
        GameStopper.StopAsync(_game, grace ?? GameStopper.Grace, GameStopper.Poll, null, ct);

    string GameDir => config.GamePath;

    public string GameAddonsDir => Path.Combine(GameDir, "Addons");

    // Linux: the prefix that holds the game folder, else the configured one.
    string WinePrefix => GameSettings.ResolveWinePrefix(config.WinePrefix, GameDir);

    /// <summary>Null when the game folder can be launched; otherwise why not, for the player.</summary>
    public string? InstallProblem => GameInstall.Problem(GameDir, config.CustomClientExe);

    public async Task<LaunchResult> LaunchAsync(AccountService account, CancellationToken ct = default, string? detectedGlyphs = null)
    {
        string gameDir = GameDir;
        string? custom = config.CustomClientExe;
        if (GameInstall.Problem(gameDir, custom) is { } problem)
            return new(false, false, problem);
        // A standalone client owns its config and login. Never request or forward a
        // one-time login, seed User.ini, or pass the stock client's shifted argv.
        if (custom is not null)
        {
            if (starter is not null)
                _game = starter(custom, "");
            else
            {
                var info = CustomStartInfo(custom, OperatingSystem.IsWindows());
                if (OperatingSystem.IsWindows())
                    _game = Process.Start(info) is { } process ? new ProcessGame(process) : null;
                else
                    _game = StartProton(info, Path.GetFileName(custom));
                if (_game is null)
                    return new(false, false, "Couldn't start the selected client.");
            }
            return new(true, false, "Custom client selected. Sign in manually in the game.");
        }

        // the client exits within seconds, without a window, when its language files are missing (rig38)
        if (InstalledLanguages.Count == 0)
            return new(false, false, "No game language files found: Patch\\ClientDataEN, ClientDataDE or ClientDataFR (.index and .archive) must be in the game folder. Check the install.");
        string? warning = RepairClientTimestamps().Warning ?? DeployAddons(detectedGlyphs).Warning;
        string lang = ResolveLanguage(out string? langNote).Code;
        warning ??= langNote;

        GameLogin login = await account.RequestGameLoginAsync(ct);
        if (gameDir != GameDir || config.CustomClientExe is not null)
            return new(false, false, "Game selection changed. Press Play again.");
        warning ??= login.Warning;

        // Without a game login the player logs in at the game's own form: pre-fill the account name
        // (the client rewrites User.ini and has been observed resetting it).
        if (!login.Ok && account.AccountName is { } name && ClientCommandLine.IsArgSafe(name))
            GameSettings.SeedRememberedAccount(WinePrefix, name);

        ServerProfile profile = account.Profile;
        if (starter is not null)
        {
            // tests: the command line goes to the fake instead of a process
            _game = starter(Path.Combine(GameDir, GameInstall.ClientDir, GameInstall.ClientExe), ClientCommandLine.Build(profile, login, null, lang));
            return new(true, login.Ok, warning);
        }
        if (OperatingSystem.IsWindows())
        {
            var started = WindowsLaunch.Start(Path.Combine(GameDir, GameInstall.ClientDir, GameInstall.ClientExe),
                ClientCommandLine.Build(profile, login, null, lang));
            _game = started is null ? null : new ProcessGame(started);
            return new(true, login.Ok, warning);
        }

        if (DeployShim() is { } shimProblem)
            return new(false, false, shimProblem);
        if (LaunchIni.Write(GameDir, GameInstall.ClientExe, existing => ClientCommandLine.Build(profile, login, existing, lang)) is { } iniProblem)
            return new(false, false, iniProblem);

        try
        {
            _game = StartProton(UmuRun(WinePrefix, Path.Combine(gameDir, GameInstall.ShimExe)), GameInstall.ClientExe);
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

    // Openstar, for example, resolves config/client.toml relative to its working directory.
    internal ProcessStartInfo CustomStartInfo(string exe, bool windows)
    {
        var info = windows
            ? new ProcessStartInfo(exe) { UseShellExecute = false }
            : UmuRun(GameSettings.ResolveWinePrefix(WinePrefix, exe), exe);
        info.WorkingDirectory = Path.GetDirectoryName(exe)!;
        return info;
    }

    ProcessStartInfo UmuRun(string prefix, params string[] programAndArgs)
    {
        var info = new ProcessStartInfo { FileName = "python3", UseShellExecute = false };
        info.ArgumentList.Add(config.UmuRunPath);
        foreach (string a in programAndArgs)
            info.ArgumentList.Add(a);
        info.Environment["PROTONPATH"] = config.ProtonPath;
        info.Environment["WINEPREFIX"] = prefix;
        foreach (var (key, value) in config.ProtonEnvironment)
            info.Environment[key] = value;
        return info;
    }

    IGameProcess? StartProton(ProcessStartInfo info, string imageName)
    {
        // Reconnect must address the client in its original prefix even if Settings changed.
        string prefix = info.Environment["WINEPREFIX"]!;
        Process? umu = Process.Start(info);
        return umu is null ? null : new ProcessGame(umu,
            close: () => Process.Start(UmuRun(prefix, "taskkill", "/IM", imageName))?.Dispose(),
            kill: () => Process.Start(UmuRun(prefix, "taskkill", "/F", "/IM", imageName))?.Dispose());
    }

    /// <summary>The languages the game folder holds (Patch/ClientData{EN,DE,FR}).</summary>
    public IReadOnlyList<GameLanguage> InstalledLanguages => GameLanguage.Installed(GameDir);

    /// <summary>The language this launch uses; <paramref name="note"/> explains a fallback from a language that is gone.</summary>
    public GameLanguage ResolveLanguage(out string? note) =>
        GameLanguage.Resolve(config.GameLanguage, InstalledLanguages, out note);

    public readonly record struct AddonDeploy(int Files, string[] Addons, string? Warning);

    /// <summary>Repairs drifted UTC timestamps in the client folder from its own .index manifests (e.g. Archive.org ZIP extracts).</summary>
    public TimestampRepairResult RepairClientTimestamps() =>
        config.CustomClientExe is null && GameInstall.IsInstall(GameDir) ? PatchIndexTimestamps.Repair(GameDir) : new(0, 0, null);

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

    /// <summary>
    /// Idempotently copies launcher addons into the game's Addons dir (creating it: new installs have none),
    /// and deploys or removes the opt-in NexusGamepad addon based on <see cref="GamepadConfig.Enabled"/>.
    /// </summary>
    public AddonDeploy DeployAddons(string? detectedGlyphs = null)
    {
        // no game folder yet: nothing to deploy into (Play explains what's missing)
        if (config.CustomClientExe is not null || !GameInstall.IsInstall(GameDir))
            return new(0, [], null);

        try
        {
            string? source = AddonSourceOverride ?? FindAddonSource();
            var destinations = new HashSet<string>(OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal)
            {
                Path.GetFullPath(GameAddonsDir),
            };
            foreach (string dir in UserAddonDirsOverride ?? GameSettings.WildStarAddonDirs(WinePrefix))
                destinations.Add(Path.GetFullPath(dir));

            // Old bundles can survive an in-place update. Do not deploy them again,
            // even if the source folder still contains their manifests.
            string? retirementWarning = null;
            foreach (string root in destinations)
                foreach (string name in RetiredAddons)
                {
                    try { ParkRetiredManifest(Path.Combine(root, name), name); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                    {
                        // A locked legacy copy must not prevent installation of the other addons.
                        retirementWarning ??= $"Could not disable the old {name} addon. Close WildStar and try again.";
                    }
                }

            var disabled = new HashSet<string>(RetiredAddons, StringComparer.OrdinalIgnoreCase);
            foreach (string name in SwitchableAddons)
            {
                if (config.DisabledAddons.Contains(name, StringComparer.OrdinalIgnoreCase))
                    disabled.Add(name);
                foreach (string root in destinations)
                    SyncManifest(Path.Combine(root, name), !disabled.Contains(name));
            }

            // A zip extracted one level too deep can contain addons/addons/AutoEnter. The
            // wrapper is never an addon. Prefer the normal layout when both copies exist.
            if (source is null)
            {
                if (!config.Gamepad.Enabled)
                    SyncGamepadFolders(destinations, enabled: false);
                return new(0, [], "No addons found beside the launcher, so character select won't enter the world by itself.");
            }
            source = Path.TrimEndingDirectorySeparator(Path.GetFullPath(source));
            string wrapper = Path.Combine(source, "addons");
            static bool HasAutoEnter(string root) =>
                File.Exists(Path.Combine(root, "AutoEnter", "toc.xml")) ||
                File.Exists(Path.Combine(root, "AutoEnter", SuspendedManifest));
            bool sourceHasAutoEnter = HasAutoEnter(source);
            bool wrapperHasAutoEnter = HasAutoEnter(wrapper);
            if (!sourceHasAutoEnter && wrapperHasAutoEnter)
                source = wrapper;
            else if (sourceHasAutoEnter && wrapperHasAutoEnter && !File.Exists(Path.Combine(wrapper, "toc.xml")))
            {
                // Self-heal duplicate addons/addons bundles left behind by v0.9.0 packages or manual installs.
                try
                {
                    var wrapperInfo = new DirectoryInfo(wrapper);
                    if (wrapperInfo.LinkTarget is null && (wrapperInfo.Attributes & FileAttributes.ReparsePoint) == 0)
                        Directory.Delete(wrapper, recursive: true);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                {
                    // Best-effort cleanup; proceed with deploying the real addons at the top level.
                }
            }

            bool gamepadEnabled = config.Gamepad.Enabled;
            // On Windows the launcher's addons and WildStar's Addons can be the same
            // directory. Never remove the shipped controller addon in that layout.
            SyncGamepadFolders(destinations.Where(d => !destinations.Comparer.Equals(d, source)), gamepadEnabled);

            bool foundBundle = false;
            int copied = 0;
            var names = new List<string>();
            foreach (string addon in Directory.EnumerateDirectories(source))
            {
                string name = Path.GetFileName(addon);
                if (disabled.Contains(name))
                {
                    foundBundle = true;
                    continue;
                }
                if (!File.Exists(Path.Combine(addon, "toc.xml")))
                    continue;
                foundBundle = true;
                bool isGamepad = string.Equals(name, GamepadAddonName, StringComparison.OrdinalIgnoreCase);
                if (!isGamepad || gamepadEnabled)
                    names.Add(name);

                foreach (string destRoot in destinations)
                {
                    string dest = Path.Combine(destRoot, name);
                    bool inPlace = destinations.Comparer.Equals(destRoot, source);
                    if (isGamepad && !gamepadEnabled && !inPlace)
                        continue;

                    const string settings = "NexusGamepadSettings.lua";
                    if (!inPlace)
                    {
                        foreach (string file in Directory.EnumerateFiles(addon, "*", SearchOption.AllDirectories))
                        {
                            string relative = Path.GetRelativePath(addon, file);
                            if (relative.Equals(SuspendedManifest, StringComparison.OrdinalIgnoreCase))
                                continue;
                            // Write the rendered settings once, never the template first.
                            if (isGamepad && relative.Equals(settings, StringComparison.OrdinalIgnoreCase))
                                continue;
                            copied += InstallFile(Path.Combine(dest, relative), File.ReadAllBytes(file));
                        }
                    }
                    if (isGamepad)
                    {
                        var lua = GamepadSettingsLua.Render(config.Gamepad, detectedGlyphs);
                        copied += InstallFile(Path.Combine(dest, settings), System.Text.Encoding.UTF8.GetBytes(lua));
                    }
                }
            }
            return foundBundle ? new(copied, [.. names], retirementWarning) : new(0, [], "The addon folder is empty; nothing deployed.");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return new(0, [], $"Addon install failed: {ex.Message}");
        }
    }

    // Only known bundle names are ever turned into paths. Preserve the addon's files
    // and user changes. WildStar discovers an addon by its toc.xml manifest.
    public static IReadOnlyList<string> SwitchableAddons { get; } =
        ["AutoEnter", "NexusBugReport", "NexusGuide"];
    const string SuspendedManifest = "toc.xml.nexus-disabled";

    static readonly string[] RetiredAddons = ["NexusHousing", "NexusUIFixes"];

    // Keep scripts, settings and existing backups. A folder name alone does not identify our addon.
    static void ParkRetiredManifest(string folder, string name)
    {
        var manifest = new FileInfo(Path.Combine(folder, "toc.xml"));
        if (!manifest.Exists || manifest.Length > 4096 || manifest.LinkTarget is not null ||
            manifest.Directory!.LinkTarget is not null)
            return;
        try
        {
            var root = System.Xml.Linq.XDocument.Load(manifest.FullName).Root;
            if (root?.Name != "Addon" || (string?)root.Attribute("Author") != "Nexus Ascension" ||
                (string?)root.Attribute("Name") != name ||
                (string?)root.Element("Script")?.Attribute("Name") != name + ".lua")
                return;
            string parked = Path.Combine(folder, SuspendedManifest);
            if (File.Exists(parked))
                parked = Path.Combine(folder, "toc.xml.nexus-retired");
            if (File.Exists(parked))
                parked += "." + Guid.NewGuid().ToString("N");
            manifest.MoveTo(parked);
        }
        catch (System.Xml.XmlException) { } // leave unrecognised files alone
    }

    static void SyncManifest(string folder, bool enabled)
    {
        string manifest = Path.Combine(folder, "toc.xml");
        string parked = Path.Combine(folder, SuspendedManifest);
        if (enabled && !File.Exists(manifest) && File.Exists(parked))
            File.Move(parked, manifest);
        else if (!enabled && File.Exists(manifest))
            File.Move(manifest, parked, overwrite: true);
    }

    // Reconnect also deploys while WildStar may still hold the previous copy.
    // Never open an identical file for writing. An exclusive lock prevents even
    // comparison, so defer just that existing file and retry on the next deploy.
    static int InstallFile(string target, byte[] contents)
    {
        bool installed = File.Exists(target);
        try
        {
            if (installed)
            {
                using var input = File.Open(target, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                if (input.Length == contents.Length)
                {
                    var current = new byte[contents.Length];
                    input.ReadExactly(current);
                    if (contents.AsSpan().SequenceEqual(current))
                        return 0;
                }
            }
            else
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);

            File.WriteAllBytes(target, contents);
            return 1;
        }
        catch (IOException ex) when (installed && IsFileLock(ex))
        {
            return 0;
        }
    }

    // Windows sharing / lock violation, or EAGAIN from a Linux FileShare.None lock.
    static bool IsFileLock(IOException ex) => OperatingSystem.IsWindows()
        ? (ex.HResult & 0xffff) is 32 or 33
        : ex.HResult == 11;

    // A separate gamepad deployment can be taken out of the load path without
    // recursively deleting user files. The in-place bundle instead uses its Lua flag.
    static void SyncGamepadFolders(IEnumerable<string> destinations, bool enabled)
    {
        foreach (string root in destinations)
        {
            string folder = Path.Combine(root, GamepadAddonName);
            string parked = Path.Combine(root, ".NexusGamepad.nexus-disabled");
            if (enabled)
            {
                if (!Directory.Exists(folder) && Directory.Exists(parked))
                    Directory.Move(parked, folder);
                SyncManifest(folder, true);
            }
            else if (Directory.Exists(folder))
            {
                SyncManifest(folder, false);
                if (!Directory.Exists(parked))
                    Directory.Move(folder, parked);
            }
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
