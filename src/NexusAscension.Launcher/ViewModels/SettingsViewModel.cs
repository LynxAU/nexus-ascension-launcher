using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Gamepad;

namespace NexusAscension.Launcher.ViewModels;

public sealed record OptionItem(string Value, string Label)
{
    public override string ToString() => Label;
}

public partial class SettingsViewModel : ObservableObject
{
    readonly LauncherConfig _config;
    readonly ConfigStore? _store;
    readonly Func<bool, Task> _onSaved;
    Func<Task>? _signOut;
    readonly GamepadBridgeService? _gamepad;
    readonly string _activeId;

    [ObservableProperty] bool autoEnter;
    [ObservableProperty] bool nexusBugReport;
    [ObservableProperty] bool nexusGuide;
    [ObservableProperty] bool nexusHousing;
    [ObservableProperty] bool nexusUIFixes;

    [ObservableProperty] bool showAddons;
    [ObservableProperty] string section = "game";
    public bool IsGame => Section == "game";
    public bool IsServer => Section == "server";
    public bool IsControls => Section == "controls";
    public bool IsReports => Section == "reports";
    public string Heading => Section switch
    {
        "server" => "Server & account", "controls" => "Controller",
        "reports" => "Bug reports", _ => "Game installation"
    };

    [RelayCommand]
    void ChooseSection(string key) => Section = key;

    partial void OnSectionChanged(string value)
    {
        OnPropertyChanged(nameof(IsGame));
        OnPropertyChanged(nameof(IsServer));
        OnPropertyChanged(nameof(IsControls));
        OnPropertyChanged(nameof(IsReports));
        OnPropertyChanged(nameof(Heading));
    }

    public int EnabledCount => new[] { AutoEnter, NexusBugReport, GamepadEnabled, NexusGuide, NexusHousing, NexusUIFixes }.Count(x => x);
    [ObservableProperty] bool modified;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CustomClient), nameof(CustomHint), nameof(CanRepair))]
    string gamePath;

    /// <summary>What the game path check found, shown under the path box.</summary>
    [ObservableProperty]
    string pathStatus = "";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanRepair))]
    bool pathOk;

    [ObservableProperty]
    bool pathBad;

    [ObservableProperty]
    bool scanning;

    [ObservableProperty]
    bool repairing;

    /// <summary>The languages the chosen game folder holds (Patch/ClientData{EN,DE,FR}); empty until a folder is chosen.</summary>
    [ObservableProperty]
    IReadOnlyList<GameLanguage> languages = [];

    [ObservableProperty]
    GameLanguage? selectedLanguage;

    /// <summary>What the language list shows or why the saved one changed, under the language box.</summary>
    [ObservableProperty]
    string languageStatus = "";

    [ObservableProperty]
    bool hasLanguages;

    public IReadOnlyList<ServerProfile> Profiles { get; }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CustomHint))]
    ServerProfile selectedProfile;

    [ObservableProperty]
    string profileStatus = "";

    [ObservableProperty]
    bool profileBad;

    [ObservableProperty]
    string accountStatus = "";

    [ObservableProperty]
    bool canSignOut;

    [ObservableProperty]
    bool signingOut;

    [ObservableProperty]
    string? saveError;

    [ObservableProperty]
    bool gamepadEnabled;

    [ObservableProperty]
    bool autoAttachBugScreenshots = true;

    public IReadOnlyList<OptionItem> GlyphStyles { get; } =
        GamepadGlyphs.All.Select(id => new OptionItem(id, GamepadGlyphs.DisplayName(id))).ToList();

    [ObservableProperty]
    OptionItem selectedGlyphStyle;

    public IReadOnlyList<OptionItem> Presets { get; } =
        GamepadPresets.All.Select(id => new OptionItem(id, GamepadPresets.DisplayName(id))).ToList();

    [ObservableProperty]
    OptionItem selectedPreset;

    [ObservableProperty]
    double cameraSensitivity = 1.0;

    public string CameraSensitivityText => $"{CameraSensitivity:0.0}x";

    [ObservableProperty]
    bool invertCameraY;

    [ObservableProperty]
    bool outerRingSprint = true;

    [ObservableProperty]
    string controllerStatus = "No controller detected — plug in Xbox, PlayStation, or Switch Pro.";

    [ObservableProperty]
    bool controllerConnected;

    /// <param name="store">Null in the design preview: Save then saves nothing.</param>
    /// <param name="activeProfile">The profile in use (it may come from --profile).</param>
    /// <param name="signedInAs">The account signed in to the active profile, or null.</param>
    /// <param name="secretStore">Where device secrets are kept.</param>
    /// <param name="onSaved">Called with "the profile changed".</param>
    /// <param name="signOut">Signs the active profile out; null when signed out.</param>
    /// <param name="gamepad">Optional live controller bridge service for hardware status probing.</param>
    public SettingsViewModel(LauncherConfig config, ConfigStore? store, ServerProfile activeProfile, string? signedInAs,
        string secretStore, Func<bool, Task> onSaved, Func<Task>? signOut, GamepadBridgeService? gamepad = null)
    {
        _config = config;
        _store = store;
        _onSaved = onSaved;
        _gamepad = gamepad;
        _activeId = activeProfile.Id;
        autoEnter = !config.DisabledAddons.Contains("AutoEnter", StringComparer.OrdinalIgnoreCase);
        nexusBugReport = !config.DisabledAddons.Contains("NexusBugReport", StringComparer.OrdinalIgnoreCase);
        nexusGuide = !config.DisabledAddons.Contains("NexusGuide", StringComparer.OrdinalIgnoreCase);
        nexusHousing = !config.DisabledAddons.Contains("NexusHousing", StringComparer.OrdinalIgnoreCase);
        nexusUIFixes = !config.DisabledAddons.Contains("NexusUIFixes", StringComparer.OrdinalIgnoreCase);
        gamePath = config.CustomClientExe ?? config.GamePath;
        Profiles = config.AllProfiles;
        selectedProfile = ServerProfiles.Find(Profiles, activeProfile.Id) ?? Profiles[0];
        UpdateAccount(activeProfile, signedInAs, secretStore, signOut);

        GamepadConfig gp = config.Gamepad ?? new GamepadConfig();
        gamepadEnabled = gp.Enabled;
        autoAttachBugScreenshots = config.AutoAttachBugScreenshots;
        selectedGlyphStyle = GlyphStyles.FirstOrDefault(g => g.Value == GamepadGlyphs.Normalize(gp.GlyphStyle)) ?? GlyphStyles[0];
        selectedPreset = Presets.FirstOrDefault(p => p.Value == GamepadPresets.Normalize(gp.Preset)) ?? Presets[0];
        cameraSensitivity = Math.Clamp(gp.CameraSensitivityX, 0.4, 2.5);
        invertCameraY = gp.InvertCameraY;
        outerRingSprint = gp.OuterRingSprint;

        CheckPath();
        CheckProfile();
        RefreshLanguages(config.GameLanguage);
        RefreshControllerStatus();
        PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(AutoEnter) or nameof(NexusBugReport) or nameof(GamepadEnabled)
                or nameof(NexusGuide) or nameof(NexusHousing) or nameof(NexusUIFixes))
                OnPropertyChanged(nameof(EnabledCount));
            if (e.PropertyName is nameof(EnabledCount) or nameof(GamePath) or nameof(SelectedLanguage)
                or nameof(SelectedProfile) or nameof(AutoAttachBugScreenshots) or nameof(SelectedGlyphStyle)
                or nameof(SelectedPreset) or nameof(CameraSensitivity) or nameof(InvertCameraY) or nameof(OuterRingSprint))
            {
                Modified = true;
                SaveError = null;
            }
        };
    }

    public void UpdateAccount(ServerProfile profile, string? signedInAs, string secretStore, Func<Task>? signOut)
    {
        _signOut = signOut;
        CanSignOut = signedInAs != null && signOut != null;
        AccountStatus = signedInAs != null
            ? $"Signed in as {signedInAs} on {profile.Name}. Your device credential is kept in {secretStore}. No password is stored."
            : $"Not signed in on {profile.Name}.";
    }

    partial void OnCameraSensitivityChanged(double value) => OnPropertyChanged(nameof(CameraSensitivityText));

    public void RefreshControllerStatus()
    {
        if (_gamepad is null)
            return;
        ControllerInfo? info = _gamepad.ProbeController();
        ControllerConnected = info is not null;
        ControllerStatus = info is { } c
            ? $"Connected: {c.Name} ({c.Backend} · {GamepadGlyphs.DisplayName(c.DetectedGlyphs).Split(' ')[0]})"
            : "No controller detected — plug in Xbox, PlayStation, or Switch Pro.";
    }

    public static string VersionLine => $"Nexus Ascension Launcher {MainViewModel.Version}";

    public string PathPlaceholder => OperatingSystem.IsWindows()
        ? @"C:\Program Files (x86)\NCSOFT\WildStar"
        : "~/Games/wildstar/drive_c/Program Files (x86)/NCSOFT/WildStar";

    partial void OnGamePathChanged(string value)
    {
        CheckPath();
        RefreshLanguages(SelectedLanguage?.Code ?? _config.GameLanguage);
    }

    partial void OnSelectedProfileChanged(ServerProfile value) => CheckProfile();

    (string Folder, string? CustomExe) Selection => GameInstall.Selection(GamePath, _config.GamePath);

    public bool CustomClient => Selection.CustomExe is not null;
    public bool CanRepair => PathOk && !CustomClient;

    public string CustomHint
    {
        get
        {
            string? file = System.IO.Path.GetFileName(Selection.CustomExe);
            if (!string.Equals(file, "openstar.exe", StringComparison.OrdinalIgnoreCase)
                && !string.Equals(file, "openstar-client.exe", StringComparison.OrdinalIgnoreCase))
                return "Custom clients start in their own folder. Configure the server and sign in inside the client.";
            if (SelectedProfile is not { } server || server.Problem() is not null)
                return "Choose a valid server profile to see the Openstar settings.";
            if (!string.Equals(server.LoginHost, server.StsHost, StringComparison.OrdinalIgnoreCase))
                return "Openstar uses one host in config/client.toml. This profile has separate login and STS hosts.";
            return "Update these lines in Openstar’s config/client.toml and sign in inside Openstar.\n\n"
                + $"host = \"{server.LoginHost}\"\nport = {server.LoginPort}\nsts_port = {server.StsPort}\n\n"
                + "Keep Patch beside the executable or set data_path in the same file. The launcher leaves this file unchanged.";
        }
    }

    void CheckPath()
    {
        var (path, customExe) = Selection;
        string? problem = path.Length == 0 ? null : GameInstall.Problem(path, customExe);
        PathOk = path.Length > 0 && problem is null;
        PathBad = problem is not null;
        PathStatus = path.Length == 0 ? "Choose your WildStar folder, or press Scan to find it."
            : problem ?? (customExe is null
                ? "WildStar installation found (Client64\\WildStar64.exe)."
                : $"{System.IO.Path.GetFileName(customExe)} · Manual sign-in");
    }

    /// <summary>Lists the installed languages for the chosen folder and picks <paramref name="wanted"/>, or the fallback with a note.</summary>
    void RefreshLanguages(string? wanted)
    {
        var (path, customExe) = Selection;
        IReadOnlyList<GameLanguage> installed = customExe is null && GameInstall.IsInstall(path) ? GameLanguage.Installed(path) : [];
        Languages = installed;
        HasLanguages = installed.Count > 0;
        if (installed.Count == 0)
        {
            SelectedLanguage = null;
            LanguageStatus = path.Length == 0 ? "Choose the game folder to see its languages."
                : "No game language files (Patch/ClientDataEN) found in this folder.";
            return;
        }
        GameLanguage pick = GameLanguage.Resolve(wanted, installed, out string? note);
        SelectedLanguage = pick;
        LanguageStatus = note ?? (installed.Count == 1 ? $"Only {pick.Name} is installed." : "The language the game starts in.");
    }

    void CheckProfile()
    {
        string? problem = SelectedProfile?.Problem();
        ProfileBad = problem is not null;
        ProfileStatus = problem ?? SelectedProfile?.Summary ?? "";
    }

    [RelayCommand]
    async Task Scan()
    {
        if (Scanning)
            return;

        Scanning = true;
        PathOk = PathBad = false;
        PathStatus = "Looking for WildStar…";
        string? found;
        try
        {
            found = await Task.Run(() => GameInstall.Scan(_config.WinePrefix));
        }
        catch (Exception ex) when (ex is System.IO.IOException or UnauthorizedAccessException)
        {
            found = null;
        }
        finally
        {
            Scanning = false;
        }

        if (found is null)
        {
            PathOk = false;
            PathBad = true;
            PathStatus = "Couldn't find WildStar automatically. Browse to its folder instead.";
            return;
        }
        GamePath = found;
        CheckPath();
    }

    [RelayCommand]
    async Task RepairTimestamps()
    {
        if (Repairing)
            return;
        var (path, customExe) = Selection;
        if (customExe is not null || !GameInstall.IsInstall(path))
            return;

        Repairing = true;
        PathStatus = "Checking client index timestamps…";
        try
        {
            TimestampRepairResult r = await Task.Run(() => PatchIndexTimestamps.Repair(path));
            if (r.Warning is { } w)
            {
                PathOk = false;
                PathBad = true;
                PathStatus = w;
            }
            else if (r.Repaired > 0)
            {
                PathOk = true;
                PathBad = false;
                PathStatus = $"Repaired {r.Repaired} of {r.Checked} client file timestamps — ready for Archive.org / ZIP installs.";
            }
            else if (r.Checked > 0)
            {
                PathOk = true;
                PathBad = false;
                PathStatus = $"Checked {r.Checked} client files — all timestamps are valid.";
            }
            else
            {
                PathOk = true;
                PathBad = false;
                PathStatus = "No patch index manifests found to check.";
            }
        }
        finally
        {
            Repairing = false;
        }
    }

    [RelayCommand]
    async Task SignOut()
    {
        if (_signOut is null || SigningOut)
            return;
        SigningOut = true;
        try
        {
            await _signOut();
            CanSignOut = false;
            AccountStatus = "Signed out. This computer's sign-in was revoked on the server and forgotten here.";
        }
        finally
        {
            SigningOut = false;
        }
    }

    [RelayCommand]
    async Task Save()
    {
        SaveError = null;
        if (SelectedProfile.Problem() is { } problem)
        {
            SaveError = problem;
            return;
        }
        var (path, customExe) = Selection;
        if (customExe is not null && GameInstall.Problem(path, customExe) is { } clientProblem)
        {
            SaveError = clientProblem;
            return;
        }
        string? oldExe = _config.CustomClientExe;
        bool profileChanged = !string.Equals(_activeId, SelectedProfile.Id, StringComparison.OrdinalIgnoreCase);
        string oldPath = _config.GamePath, oldProfile = _config.Profile, oldLanguage = _config.GameLanguage;
        bool oldAutoAttach = _config.AutoAttachBugScreenshots;
        GamepadConfig oldGamepad = (_config.Gamepad ?? new GamepadConfig()).Clone();
        var previousDisabled = _config.DisabledAddons;
        _config.DisabledAddons = previousDisabled.Except(GameLauncherService.SwitchableAddons, StringComparer.OrdinalIgnoreCase).ToList();
        if (!AutoEnter) _config.DisabledAddons.Add("AutoEnter");
        if (!NexusBugReport) _config.DisabledAddons.Add("NexusBugReport");
        if (!NexusGuide) _config.DisabledAddons.Add("NexusGuide");
        if (!NexusHousing) _config.DisabledAddons.Add("NexusHousing");
        if (!NexusUIFixes) _config.DisabledAddons.Add("NexusUIFixes");
        _config.GamePath = path;
        _config.CustomClientExe = customExe;
        _config.Profile = SelectedProfile.Id;
        _config.AutoAttachBugScreenshots = AutoAttachBugScreenshots;
        if (SelectedLanguage is not null)
            _config.GameLanguage = SelectedLanguage.Code;

        _config.Gamepad ??= new GamepadConfig();
        _config.Gamepad.Enabled = GamepadEnabled;
        _config.Gamepad.GlyphStyle = SelectedGlyphStyle.Value;
        _config.Gamepad.Preset = SelectedPreset.Value;
        _config.Gamepad.CameraSensitivityX = CameraSensitivity;
        _config.Gamepad.CameraSensitivityY = CameraSensitivity;
        _config.Gamepad.InvertCameraY = InvertCameraY;
        _config.Gamepad.OuterRingSprint = OuterRingSprint;
        _config.Gamepad.Normalize();

        try
        {
            _store?.Save(_config);
        }
        catch (Exception ex) when (ex is System.IO.IOException or UnauthorizedAccessException)
        {
            _config.GamePath = oldPath;
            _config.CustomClientExe = oldExe;
            _config.Profile = oldProfile;
            _config.GameLanguage = oldLanguage;
            _config.AutoAttachBugScreenshots = oldAutoAttach;
            _config.DisabledAddons = previousDisabled;
            _config.Gamepad = oldGamepad;
            SaveError = $"Couldn't save settings: {ex.Message}";
            return;
        }
        Modified = false;
        await _onSaved(profileChanged);
    }
}
