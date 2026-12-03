using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

public partial class SettingsViewModel : ObservableObject
{
    readonly LauncherConfig _config;
    readonly ConfigStore? _store;
    readonly Func<bool, Task> _onSaved;
    readonly Func<Task>? _signOut;
    readonly string _activeId;

    [ObservableProperty]
    string gamePath;

    /// <summary>What the game path check found, shown under the path box.</summary>
    [ObservableProperty]
    string pathStatus = "";

    [ObservableProperty]
    bool pathOk;

    [ObservableProperty]
    bool pathBad;

    [ObservableProperty]
    bool scanning;

    [ObservableProperty]
    bool repairing;

    public IReadOnlyList<ServerProfile> Profiles { get; }

    [ObservableProperty]
    ServerProfile selectedProfile;

    [ObservableProperty]
    string profileStatus = "";

    [ObservableProperty]
    bool profileBad;

    [ObservableProperty]
    string accountStatus;

    [ObservableProperty]
    bool canSignOut;

    [ObservableProperty]
    bool signingOut;

    [ObservableProperty]
    string? saveError;

    /// <param name="store">Null in the design preview: Save then saves nothing.</param>
    /// <param name="activeProfile">The profile in use (it may come from --profile).</param>
    /// <param name="signedInAs">The account signed in to the active profile, or null.</param>
    /// <param name="secretStore">Where device secrets are kept.</param>
    /// <param name="onSaved">Called with "the profile changed".</param>
    /// <param name="signOut">Signs the active profile out; null when signed out.</param>
    public SettingsViewModel(LauncherConfig config, ConfigStore? store, ServerProfile activeProfile, string? signedInAs,
        string secretStore, Func<bool, Task> onSaved, Func<Task>? signOut)
    {
        _config = config;
        _store = store;
        _onSaved = onSaved;
        _signOut = signOut;
        _activeId = activeProfile.Id;
        gamePath = config.GamePath;
        Profiles = config.AllProfiles;
        selectedProfile = ServerProfiles.Find(Profiles, activeProfile.Id) ?? Profiles[0];
        canSignOut = signedInAs is not null && signOut is not null;
        accountStatus = signedInAs is not null
            ? $"Signed in as {signedInAs} on {activeProfile.Name}. The device credential is kept in {secretStore}; no password is stored."
            : $"Not signed in on {activeProfile.Name}.";
        CheckPath();
        CheckProfile();
    }

    public static string VersionLine => $"Nexus Ascension Launcher {MainViewModel.Version}";

    public string PathPlaceholder => OperatingSystem.IsWindows()
        ? @"C:\Program Files (x86)\NCSOFT\WildStar"
        : "~/Games/wildstar/drive_c/Program Files (x86)/NCSOFT/WildStar";

    partial void OnGamePathChanged(string value) => CheckPath();

    partial void OnSelectedProfileChanged(ServerProfile value) => CheckProfile();

    void CheckPath()
    {
        string path = GameInstall.Normalize(GamePath);
        string? problem = path.Length == 0 ? null : GameInstall.Problem(path);
        PathOk = path.Length > 0 && problem is null;
        PathBad = problem is not null;
        PathStatus = path.Length == 0 ? "Choose your WildStar folder, or press Scan to find it."
            : problem ?? "WildStar installation found (Client64\\WildStar64.exe).";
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
        string path = GameInstall.Normalize(GamePath);
        if (!GameInstall.IsInstall(path))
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
        string path = GameInstall.Normalize(GamePath);
        bool profileChanged = !string.Equals(_activeId, SelectedProfile.Id, StringComparison.OrdinalIgnoreCase);
        string oldPath = _config.GamePath, oldProfile = _config.Profile;
        _config.GamePath = path;
        _config.Profile = SelectedProfile.Id;
        try
        {
            _store?.Save(_config);
        }
        catch (Exception ex) when (ex is System.IO.IOException or UnauthorizedAccessException)
        {
            _config.GamePath = oldPath;
            _config.Profile = oldProfile;
            SaveError = $"Couldn't save settings: {ex.Message}";
            return;
        }
        await _onSaved(profileChanged);
    }
}
