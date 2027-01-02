using System;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Threading;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

public partial class MainWindow : Window
{
    readonly DispatcherTimer _statusTimer;
    readonly DispatcherTimer _feedTimer;
    readonly DispatcherTimer _gameTimer;
    bool _closing;

    public MainWindow() : this(new MainViewModel()) { }

    public MainWindow(MainViewModel vm)
    {
        InitializeComponent();
        DataContext = vm;
        vm.RequestLoginDialog += ShowLoginDialog;
        vm.RequestScreenshotPicker += ShowScreenshotPicker;
        vm.Confirm = ConfirmAsync;
        _gameTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _gameTimer.Tick += (_, _) => vm.RefreshGameState();
        if (!vm.IsPreview) _gameTimer.Start();

        _statusTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(15) };
        _statusTimer.Tick += async (_, _) => await vm.RefreshStatus();
        _feedTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(10) };
        _feedTimer.Tick += async (_, _) => await vm.RefreshFeed();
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

    void OnAccountTapped(object? sender, TappedEventArgs e)
    {
        if (DataContext is not MainViewModel vm) return;
        vm.OpenSettings();
        vm.Preferences!.Section = "server";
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
            vm.OpenExternalUrlCommand.Execute(vm.Phase1Url);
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
        _gameTimer.Stop();
        if (DataContext is MainViewModel vm)
        {
            vm.StopUpdates();
            vm.StopBackgroundServices();
        }
        base.OnClosed(e);
    }
}
