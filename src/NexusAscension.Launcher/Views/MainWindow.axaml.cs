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
    readonly DispatcherTimer _gameTimer;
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
        vm.RequestScreenshotPicker += ShowScreenshotPicker;
        vm.Confirm = ConfirmAsync;
        _gameTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _gameTimer.Tick += (_, _) => vm.RefreshGameState();
        _gameTimer.Start();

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

    /// <summary>A small yes/no dialog in the launcher's style.</summary>
    async System.Threading.Tasks.Task<bool> ConfirmAsync(string question)
    {
        bool answer = false;
        var dialog = new Window
        {
            Title = "Nexus Ascension", Width = 380, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = Avalonia.Media.Brush.Parse("#070D15"),
        };
        var yes = new Button { Content = "Yes", Width = 90, Margin = new Avalonia.Thickness(0, 0, 8, 0) };
        var no = new Button { Content = "No", Width = 90 };
        yes.Click += (_, _) => { answer = true; dialog.Close(); };
        no.Click += (_, _) => dialog.Close();
        dialog.Content = new StackPanel
        {
            Margin = new Avalonia.Thickness(24), Spacing = 18,
            Children =
            {
                new TextBlock { Text = question, FontSize = 15, Foreground = Avalonia.Media.Brushes.White, TextWrapping = Avalonia.Media.TextWrapping.Wrap },
                new StackPanel { Orientation = Avalonia.Layout.Orientation.Horizontal, HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Right, Children = { yes, no } },
            },
        };
        await dialog.ShowDialog(this);
        return answer;
    }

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

    async void ShowScreenshotPicker(ScreenshotPickerViewModel picker)
    {
        var vm = (MainViewModel)DataContext!;
        vm.SetScreenshotPickerOpen(true);
        try
        {
            await new ScreenshotPickerDialog { DataContext = picker }.ShowDialog(this);
        }
        finally
        {
            vm.SetScreenshotPickerOpen(false);
        }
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
            vm.IsLoggedIn ? vm.SignOutAsync : null,
            vm.Gamepad);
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
        _gameTimer.Stop();
        if (DataContext is MainViewModel vm)
        {
            vm.StopUpdates();
            vm.StopBackgroundServices();
        }
        base.OnClosed(e);
    }
}
