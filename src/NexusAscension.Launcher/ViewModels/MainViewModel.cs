using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

/// <summary>The launcher's state: one server profile, its sign-in, its status probes and its news feed.</summary>
public partial class MainViewModel : ObservableObject
{
    readonly LauncherHome _home;
    readonly ConfigStore _configStore;
    readonly LauncherConfig _config;
    readonly SignInStore _signIns;
    string? _profileOverride;
    ServerProfile _profile;
    AccountService _account;
    ServerStatusService _status;
    readonly GameLauncherService _launcher;
    readonly CancellationTokenSource _updateCts = new();

    public ObservableCollection<ServiceStatusRow> Services { get; } = [];

    [ObservableProperty]
    string playStatus = "Ready.";

    [ObservableProperty]
    string? accountName;

    [ObservableProperty]
    bool isLoggedIn;

    [ObservableProperty]
    bool busy;

    public event Action? RequestLoginDialog;
    public event Action? RequestSettingsDialog;

    public LauncherConfig Config => _config;
    public ConfigStore ConfigStore => _configStore;
    public AccountService Account => _account;
    public ServerProfile Profile => _profile;

    public string GameTitle => _config.GameTitle;
    public string GameBuild => $"Build {_config.GameBuild}";
    public string ProfileName => _profile.Name;

    public static string Version =>
        typeof(MainViewModel).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0] ?? "0";

    public string LauncherVersion => $"Nexus Ascension Launcher {Version}";

    /// <summary>True for the headless design preview: no timers, probes, feed or sign-in.</summary>
    public bool IsPreview { get; private set; }

    public MainViewModel() : this(LauncherHome.Default(), StartupOptions.Profile, startServices: true) { }

    public MainViewModel(LauncherHome home, string? profileOverride, bool startServices)
    {
        _home = home;
        _configStore = new ConfigStore(home, LauncherHome.PreviousConfigPath());
        _config = startServices ? _configStore.Load() : new LauncherConfig();
        _signIns = new SignInStore(home, startServices ? SecretStores.ForPlatform(home) : new FileSecretStore(home.SecretsFallbackPath));
        _profileOverride = profileOverride;
        _profile = _config.ActiveProfile(profileOverride);
        _account = new AccountService(_profile, _signIns);
        _status = new ServerStatusService(_profile);
        _launcher = new GameLauncherService(_config);
        InitPresentation();
        if (!startServices)
            return;

        string? notice = _configStore.Notice;
        if (profileOverride is not null && ServerProfiles.Find(_config.AllProfiles, profileOverride) is null)
            notice = $"There is no server profile '{profileOverride}'; using {_profile.Name}.";
        else if (_profile.Problem() is { } problem)
            notice = problem;

        // New machines (or fresh game installs) get repaired timestamps + addons without waiting for Play.
        var repair = _launcher.RepairClientTimestamps();
        var addons = _launcher.DeployAddons();
        PlayStatus = notice ?? _launcher.InstallProblem ?? repair.Warning ?? addons.Warning
            ?? (repair.Repaired > 0 ? $"Repaired {repair.Repaired} client file timestamps. Ready." : "Ready.");
        RestoreSignIn();
    }

    void RestoreSignIn()
    {
        if (_account.Restore() is { } name)
            OnSignedIn(name, null);
        else
        {
            AccountName = null;
            IsLoggedIn = false;
        }
    }

    /// <summary>After the sign-in dialog (or a restored sign-in) succeeded.</summary>
    public void OnSignedIn(string name, string? notice)
    {
        AccountName = name;
        IsLoggedIn = true;
        if (notice is not null)
            PlayStatus = notice;
        else if (_launcher.InstallProblem is null)
            PlayStatus = "Signed in. Play starts the game signed in.";
    }

    [RelayCommand]
    public void SignIn()
    {
        if (!IsLoggedIn)
            RequestLoginDialog?.Invoke();
    }

    [RelayCommand]
    public void OpenSettings() => RequestSettingsDialog?.Invoke();

    /// <summary>Settings' sign-out: revokes this computer's device on the server and forgets it here.</summary>
    public async Task SignOutAsync()
    {
        await _account.SignOutAsync();
        AccountName = null;
        IsLoggedIn = false;
        PlayStatus = "Signed out.";
    }

    /// <summary>After Settings saved: a new profile means a new login server, sign-in, status and feed.</summary>
    public void ApplySettings(bool profileChanged)
    {
        if (profileChanged)
        {
            _profileOverride = null;
            _profile = _config.ActiveProfile();
            _account = new AccountService(_profile, _signIns);
            _status = new ServerStatusService(_profile);
            OnPropertyChanged(nameof(ProfileName));
            OnPropertyChanged(nameof(Account));
            OnPropertyChanged(nameof(Profile));
            RestoreSignIn();
            if (!IsPreview)
            {
                _ = RefreshStatus();
                _ = RefreshFeed();
            }
        }
        var repair = _launcher.RepairClientTimestamps();
        var addons = _launcher.DeployAddons();
        PlayStatus = _profile.Problem() ?? _launcher.InstallProblem ?? repair.Warning ?? addons.Warning
            ?? (repair.Repaired > 0 ? $"Settings saved — repaired {repair.Repaired} client timestamps." : "Settings saved. Ready to play.");
    }

    [RelayCommand]
    public async Task RefreshStatus()
    {
        var results = await _status.ProbeAllAsync();
        Services.Clear();
        foreach (var r in results)
            Services.Add(new ServiceStatusRow(r));
    }

    [RelayCommand]
    public async Task Play()
    {
        if (Busy)
            return;
        Busy = true;
        try
        {
            PlayStatus = IsLoggedIn ? "Getting a game login…" : "Launching…";
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            LaunchResult r = await _launcher.LaunchAsync(_account, cts.Token);
            if (!_account.IsSignedIn && IsLoggedIn)
            {
                AccountName = null;
                IsLoggedIn = false;
            }
            PlayStatus = !r.Started
                ? r.Warning ?? "The game didn't start."
                : r.Warning is { } w
                    ? $"Game launched. {w}"
                    : r.LoggedIn
                        ? "Game launched, signed in."
                        : "Game launched. Log in at the game's login screen.";
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or System.IO.IOException or OperationCanceledException)
        {
            // the message never contains the command line
            PlayStatus = $"Launch failed: {ex.Message}";
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>At window close: a sign-in that wasn't remembered is revoked on the server.</summary>
    public async Task ShutdownAsync()
    {
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        await _account.EndSessionAsync(cts.Token);
    }
}

public partial class ServiceStatusRow(ServiceStatus status) : ObservableObject
{
    [ObservableProperty]
    ServiceStatus status = status;

    public string DotColor => Status.Online ? "#3FB950" : "#F85149";
    public string Label => Status.Name.ToUpperInvariant();
    public string LatencyText => Status.Online ? $"{Status.LatencyMs} ms" : "offline";
    public string Tip => $"{Status.Name}: {Status.Host}:{Status.Port}";
}
