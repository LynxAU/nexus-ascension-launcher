using System;
using System.Linq;
using System.Threading.Tasks;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

/// <summary>Multi-screenshot picker: tick screenshots from the WildStar folder (or browse to any) and attach them to a bug report.</summary>
public partial class ScreenshotPickerDialog : Window
{
    public ScreenshotPickerDialog()
    {
        InitializeComponent();
    }

    protected override async void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        if (DataContext is ScreenshotPickerViewModel vm)
        {
            vm.Completed += _ => Close();
            await vm.LoadAsync();
        }
    }

    protected override void OnClosed(EventArgs e)
    {
        if (DataContext is ScreenshotPickerViewModel vm)
        {
            vm.CancelWork();
            vm.ReleaseThumbnails();
        }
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

    async void OnBrowseClick(object? sender, RoutedEventArgs e)
    {
        if (DataContext is not ScreenshotPickerViewModel vm)
            return;
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "Choose screenshots to attach",
            AllowMultiple = true,
            SuggestedStartLocation = await StartLocation(vm.ScreenshotFolder),
            FileTypeFilter = [new FilePickerFileType("Screenshots") { Patterns = ["*.png", "*.jpg", "*.jpeg", "*.bmp"] }],
        });
        vm.AddFiles(files.Select(f => f.TryGetLocalPath()).OfType<string>());
    }

    async Task<IStorageFolder?> StartLocation(string? folder)
    {
        if (string.IsNullOrEmpty(folder))
            return null;
        try
        {
            return await StorageProvider.TryGetFolderFromPathAsync(new Uri(folder));
        }
        catch (Exception)
        {
            return null;
        }
    }
}
