using System;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

public partial class MainWindow : Window
{
    // Key art from the game client (UI\Assets\Textures\Matchmaker_Background_*).
    static readonly string[] KeyArt =
        ["worldstory", "expeditions", "adventures", "dungeons", "warplots", "battlegrounds", "arenas"];

    readonly DispatcherTimer _statusTimer;
    readonly DispatcherTimer _feedTimer;
    readonly DispatcherTimer _artTimer;
    bool _closing;
    int _artIndex;
    bool _showingA = true;

    public MainWindow() : this(new MainViewModel()) { }

    public MainWindow(MainViewModel vm)
    {
        InitializeComponent();
        DataContext = vm;
        vm.RequestLoginDialog += ShowLoginDialog;
        vm.RequestSettingsDialog += ShowSettingsDialog;

        _statusTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(15) };
        _statusTimer.Tick += async (_, _) => await vm.RefreshStatus();
        _feedTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(10) };
        _feedTimer.Tick += async (_, _) => await vm.RefreshFeed();

        ArtA.Source = LoadArt(KeyArt[0]);
        _artTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(9) };
        _artTimer.Tick += (_, _) => ShowNextArt();
    }

    static Bitmap LoadArt(string name) =>
        new(AssetLoader.Open(new Uri($"avares://NexusAscension.Launcher/Assets/Art/{name}.webp")));

    void ShowNextArt()
    {
        _artIndex = (_artIndex + 1) % KeyArt.Length;
        Image incoming = _showingA ? ArtB : ArtA;
        Image outgoing = _showingA ? ArtA : ArtB;
        incoming.Source = LoadArt(KeyArt[_artIndex]);
        incoming.Opacity = 1;
        outgoing.Opacity = 0;
        _showingA = !_showingA;
    }

    void OnTitleBarPressed(object? sender, PointerPressedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
            BeginMoveDrag(e);
    }

    void OnMinimizeClick(object? sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;

    void OnCloseClick(object? sender, RoutedEventArgs e) => Close();

    async void ShowLoginDialog()
    {
        var vm = (MainViewModel)DataContext!;
        LoginDialog? dialog = null;
        var loginVm = new LoginViewModel(vm.Account, (name, notice) =>
        {
            vm.OnSignedIn(name, notice);
            dialog?.Close();
            return System.Threading.Tasks.Task.CompletedTask;
        });
        dialog = new LoginDialog { DataContext = loginVm };
        await dialog.ShowDialog(this);
    }

    async void ShowSettingsDialog()
    {
        var vm = (MainViewModel)DataContext!;
        SettingsDialog? dialog = null;
        var settingsVm = new SettingsViewModel(vm.Config, vm.ConfigStore, vm.Profile, vm.IsLoggedIn ? vm.AccountName : null,
            vm.Account.SecretStoreKind,
            profileChanged =>
            {
                vm.ApplySettings(profileChanged);
                dialog?.Close();
                return System.Threading.Tasks.Task.CompletedTask;
            },
            vm.IsLoggedIn ? vm.SignOutAsync : null);
        dialog = new SettingsDialog { DataContext = settingsVm };
        await dialog.ShowDialog(this);
    }

    void OnNewsTapped(object? sender, TappedEventArgs e)
    {
        if (sender is Control { DataContext: NewsItem item } && DataContext is MainViewModel vm)
            vm.OpenNewsCommand.Execute(item);
    }

    void OnPatchNoteTapped(object? sender, TappedEventArgs e)
    {
        if (sender is Control { DataContext: PatchNoteItem item } && DataContext is MainViewModel vm)
            vm.SelectPatchNoteCommand.Execute(item);
    }

    void OnPlayProgressTapped(object? sender, TappedEventArgs e)
    {
        if (DataContext is MainViewModel vm)
            vm.SelectTabCommand.Execute("progress");
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        if (((MainViewModel)DataContext!).IsPreview)
            return;

        _ = ((MainViewModel)DataContext!).RefreshStatus();
        _ = ((MainViewModel)DataContext!).RefreshFeed();
        _ = ((MainViewModel)DataContext!).CheckForUpdateAsync();
        _statusTimer.Start();
        _feedTimer.Start();
        _artTimer.Start();
    }

    // A sign-in that wasn't remembered is revoked on the server before the window goes (at most 3 s).
    protected override async void OnClosing(WindowClosingEventArgs e)
    {
        base.OnClosing(e);
        if (_closing || e.Cancel || DataContext is not MainViewModel { IsPreview: false } vm || !vm.Account.IsSignedIn)
            return;
        e.Cancel = true;
        _closing = true;
        await vm.ShutdownAsync();
        Close();
    }

    protected override void OnClosed(EventArgs e)
    {
        _statusTimer.Stop();
        _feedTimer.Stop();
        _artTimer.Stop();
        (DataContext as MainViewModel)?.StopUpdates();
        base.OnClosed(e);
    }
}
