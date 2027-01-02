using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Gamepad;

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
    readonly GamepadBridgeService? _gamepad;
    readonly BugScreenshotService? _bugScreenshots;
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

    [ObservableProperty]
    bool attachingScreenshot;

    public string AttachScreenshotLabel => AttachingScreenshot ? "ATTACHING…" : "ATTACH SCREENSHOTS";

    partial void OnAttachingScreenshotChanged(bool value) => OnPropertyChanged(nameof(AttachScreenshotLabel));

    /// <summary>True while the game this launcher started is running: Play then reads Reconnect.</summary>
    [ObservableProperty]
    bool gameRunning;

    [ObservableProperty]
    string playLabel = "PLAY";

    [ObservableProperty]
    double playLabelSize = 26;

    /// <summary>Asks the player a yes/no question (the window shows a dialog); null answers yes, as in tests.</summary>
    public Func<string, Task<bool>>? Confirm { get; set; }

    /// <summary>
    /// Called on a timer and after Play or Reconnect: Play becomes Reconnect while the game runs and is Play
    /// again once it has exited, whatever the reason.
    /// </summary>
    public void RefreshGameState()
    {
        bool running = _launcher.GameRunning;
        if (running == GameRunning)
            return;
        bool closed = GameRunning && !running;
        GameRunning = running;
        PlayLabel = running ? "RECONNECT" : "PLAY";
        PlayLabelSize = running ? 21 : 26;
        SyncGamepadBridge();
        SyncBugScreenshotWatcher();
        if (closed && !Busy)
            PlayStatus = "The game closed. Play starts it again.";
    }

    public event Action? RequestLoginDialog;

    public LauncherConfig Config => _config;
    public ConfigStore ConfigStore => _configStore;
    public AccountService Account => _account;
    public ServerProfile Profile => _profile;
    public GamepadBridgeService? Gamepad => _gamepad;

    public string GameTitle => _config.GameTitle;
    public string GameBuild => $"Build {_config.GameBuild}";
    public string ProfileName => _profile.Name;

    public static string Version =>
        typeof(MainViewModel).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0] ?? "0";

    public string LauncherVersion => $"Launcher v{Version}";

    /// <summary>True for the headless design preview: no timers, probes, feed or sign-in.</summary>
    public bool IsPreview { get; private set; }

    public MainViewModel() : this(LauncherHome.Default(), StartupOptions.Profile, startServices: true) { }

    public MainViewModel(LauncherHome home, string? profileOverride, bool startServices, GameLauncherService? launcher = null)
    {
        _home = home;
        _configStore = new ConfigStore(home, LauncherHome.PreviousConfigPath());
        _config = startServices ? _configStore.Load() : new LauncherConfig();
        _signIns = new SignInStore(home, startServices ? SecretStores.ForPlatform(home) : new FileSecretStore(home.SecretsFallbackPath));
        _profileOverride = profileOverride;
        _profile = _config.ActiveProfile(profileOverride);
        _account = new AccountService(_profile, _signIns);
        _status = new ServerStatusService(_profile);
        _launcher = launcher ?? new GameLauncherService(_config);
        _gamepad = startServices ? GamepadBridgeService.CreateForPlatform(_config, () => _launcher.GameProcessId) : null;
        if (startServices)
        {
            _bugScreenshots = new BugScreenshotService(_config, new AccountBugScreenshotApi(() => _account));
            _bugScreenshots.StatusChanged += OnBugScreenshotStatus;
        }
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
        var addons = _launcher.DeployAddons(DetectGlyphs());
        PlayStatus = notice ?? _launcher.InstallProblem ?? repair.Warning ?? addons.Warning
            ?? (repair.Repaired > 0 ? $"Repaired {repair.Repaired} client file timestamps. Ready." : "Ready.");
        RestoreSignIn();
    }

    string? DetectGlyphs() => _gamepad?.ProbeController()?.DetectedGlyphs;

    void SyncGamepadBridge()
    {
        if (_gamepad is null)
            return;
        if (_config.Gamepad.Enabled && _launcher.GameRunning)
            _gamepad.Start();
        else
            _gamepad.Stop();
    }

    void SyncBugScreenshotWatcher()
    {
        if (_bugScreenshots is null)
            return;
        if (_config.AutoAttachBugScreenshots && IsLoggedIn && _launcher.GameRunning)
            _bugScreenshots.StartWatching();
        else
            _bugScreenshots.StopWatching();
    }

    void OnBugScreenshotStatus(string message)
    {
        if (Avalonia.Application.Current is not null && !Avalonia.Threading.Dispatcher.UIThread.CheckAccess())
            Avalonia.Threading.Dispatcher.UIThread.Post(() => PlayStatus = message);
        else
            PlayStatus = message;
    }

    void RestoreSignIn()
    {
        if (_account.Restore() is { } name)
        {
            OnSignedIn(name, null);
            _ = RefreshAccountNameAsync(_account);
        }
        else
        {
            AccountName = null;
            IsLoggedIn = false;
        }
    }

    async Task RefreshAccountNameAsync(AccountService account)
    {
        string? name = await account.RefreshAccountNameAsync();
        if (name is null || !ReferenceEquals(account, _account) || !IsLoggedIn || name != account.AccountName) return;
        AccountName = name;
        Preferences?.UpdateAccount(Profile, name, account.SecretStoreKind, IsPreview ? null : SignOutAsync);
    }

    /// <summary>After the sign-in dialog (or a restored sign-in) succeeded.</summary>
    public void OnSignedIn(string name, string? notice)
    {
        AccountName = name;
        IsLoggedIn = true;
        _ = LoadTemplatesAsync();
        SyncBugScreenshotWatcher();
        if (notice is not null)
            PlayStatus = notice;
        else if (_launcher.InstallProblem is null)
            PlayStatus = "Signed in and ready to play.";
    }

    [RelayCommand]
    public void SignIn()
    {
        if (!IsLoggedIn)
            RequestLoginDialog?.Invoke();
    }

    [RelayCommand]
    public void OpenSettings() => SelectTab("settings");

    /// <summary>Settings' sign-out: revokes this computer's device on the server and forgets it here.</summary>
    public async Task SignOutAsync()
    {
        ClearTemplates();
        await _account.SignOutAsync();
        AccountName = null;
        IsLoggedIn = false;
        SyncBugScreenshotWatcher();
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
        var addons = _launcher.DeployAddons(DetectGlyphs());
        SyncGamepadBridge();
        SyncBugScreenshotWatcher();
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
        if (Preferences is { Modified: true } draft && Confirm != null)
        {
            if (!await Confirm("Save your Addons and Settings changes before starting the game? Choose No to go back and review them."))
            {
                if (!IsPreferencesTab) SelectTab(draft.ShowAddons ? "addons" : "settings");
                return;
            }
            await draft.SaveCommand.ExecuteAsync(null);
            if (draft.SaveError != null || draft.Modified)
            {
                SelectTab("settings");
                return;
            }
        }
        RefreshGameState();
        Busy = true;
        try
        {
            if (_launcher.GameRunning)
            {
                // Reconnect: the one-time game login of the running game was spent at its login screen
                if (Confirm is not null && !await Confirm("Close the game and reconnect?"))
                    return;
                _gamepad?.Stop();
                PlayStatus = "Closing the game…";
                StopOutcome stopped = await _launcher.StopGameAsync();
                if (stopped == StopOutcome.Stuck)
                {
                    PlayStatus = "The game wouldn't close. Close it from the taskbar, then press Play.";
                    return;
                }
            }
            PlayStatus = IsLoggedIn && _config.CustomClientExe is null ? "Getting a game login…" : "Launching…";
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            LaunchResult r = await _launcher.LaunchAsync(_account, cts.Token, DetectGlyphs());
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
            RefreshGameState();
            SyncGamepadBridge();
            SyncBugScreenshotWatcher();
        }
    }

    /// <summary>Asks the window to show the multi-screenshot picker for this service.</summary>
    public event Action<ScreenshotPickerViewModel>? RequestScreenshotPicker;

    /// <summary>
    /// ATTACH SCREENSHOTS: opens the picker (the newest screenshot starts ticked, so one click still attaches it), where
    /// the player chooses a ticket and any number of screenshots up to that ticket's free slots.
    /// </summary>
    [RelayCommand]
    public void OpenScreenshotPicker()
    {
        if (AttachingScreenshot)
            return;
        if (!IsLoggedIn)
        {
            PlayStatus = "Sign in to attach screenshots to your bug reports.";
            return;
        }
        BugScreenshotService svc = _bugScreenshots ?? new BugScreenshotService(_config, new AccountBugScreenshotApi(() => _account));
        var picker = new ScreenshotPickerViewModel(svc);
        picker.Completed += message => PlayStatus = message;
        RequestScreenshotPicker?.Invoke(picker);
    }

    /// <summary>The window calls this while the picker is open (true) and once it has closed (false).</summary>
    public void SetScreenshotPickerOpen(bool open)
    {
        AttachingScreenshot = open;
        if (!open && !_account.IsSignedIn && IsLoggedIn)
        {
            AccountName = null;
            IsLoggedIn = false;
            SyncBugScreenshotWatcher();
        }
    }

    /// <summary>Stops background helper services on window close.</summary>
    public void StopBackgroundServices()
    {
        _bugScreenshots?.Dispose();
        _gamepad?.Dispose();
    }

    /// <summary>At window close: stops the gamepad bridge, screenshot watcher, and revokes an unremembered sign-in on the server.</summary>
    public async Task ShutdownAsync()
    {
        StopBackgroundServices();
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
