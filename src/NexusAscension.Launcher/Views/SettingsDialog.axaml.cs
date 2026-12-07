using System;
using System.Threading.Tasks;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

public partial class SettingsDialog : Window
{
    DispatcherTimer? _controllerTimer;

    public SettingsDialog()
    {
        InitializeComponent();
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        if (DataContext is SettingsViewModel vm)
            vm.RefreshControllerStatus();
        _controllerTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _controllerTimer.Tick += (_, _) => (DataContext as SettingsViewModel)?.RefreshControllerStatus();
        _controllerTimer.Start();
    }

    protected override void OnClosed(EventArgs e)
    {
        _controllerTimer?.Stop();
        _controllerTimer = null;
        base.OnClosed(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            Close();
            e.Handled = true;
            return;
        }
        base.OnKeyDown(e);
    }

    void OnDragPressed(object? sender, PointerPressedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
            BeginMoveDrag(e);
    }

    void OnCloseClick(object? sender, RoutedEventArgs e) => Close();

    async void OnBrowseFolderClick(object? sender, RoutedEventArgs e)
    {
        var folders = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions
        {
            Title = "Choose your WildStar folder",
            SuggestedStartLocation = await StartLocation(),
        });
        if (folders.Count > 0 && folders[0].TryGetLocalPath() is { } path)
            SetPath(path);
    }

    async void OnBrowseExeClick(object? sender, RoutedEventArgs e)
    {
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose WildStar64.exe",
            SuggestedStartLocation = await StartLocation(),
            FileTypeFilter = [new FilePickerFileType("Programs") { Patterns = ["*.exe"] }],
        });
        if (files.Count > 0 && files[0].TryGetLocalPath() is { } path)
            SetPath(path);
    }

    void SetPath(string path)
    {
        if (DataContext is SettingsViewModel vm)
            vm.GamePath = GameInstall.Normalize(path);
    }

    // Opens the picker where the current path points, when that folder exists.
    async Task<IStorageFolder?> StartLocation()
    {
        string current = GameInstall.Normalize((DataContext as SettingsViewModel)?.GamePath);
        if (current.Length == 0 || !System.IO.Directory.Exists(current))
            return null;
        try
        {
            return await StorageProvider.TryGetFolderFromPathAsync(new Uri(current));
        }
        catch (Exception)
        {
            return null;
        }
    }
}
