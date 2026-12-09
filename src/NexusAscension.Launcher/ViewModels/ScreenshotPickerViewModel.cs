using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

/// <summary>One of the account's recent bug reports in the picker's ticket list.</summary>
public sealed class BugTicketOption(LauncherBugReport report, int remaining)
{
    public LauncherBugReport Report { get; } = report;
    public string Ref => Report.Ref;
    public int Remaining { get; } = remaining;
    public bool CanAttach => Remaining > 0;

    public string Label
    {
        get
        {
            string summary = string.IsNullOrWhiteSpace(Report.Summary) ? Report.Category : Report.Summary.Trim();
            if (summary.Length > 64)
                summary = summary[..61] + "…";
            string room = CanAttach
                ? $"{Remaining} slot{(Remaining == 1 ? "" : "s")} left"
                : Report.CanAttach ? "full" : "closed";
            return $"#{Report.Ref} · {summary} ({room})";
        }
    }
}

/// <summary>One screenshot file in the picker: thumbnail (decoded lazily, off the UI thread), name, time and selection.</summary>
public sealed partial class ScreenshotPickerItem(ScreenshotFileInfo file) : ObservableObject
{
    public ScreenshotFileInfo File { get; } = file;
    public string FileName => File.FileName;
    public string TakenText => File.TakenUtc.ToLocalTime().ToString("d MMM yyyy · HH:mm:ss");
    public string SizeText => File.Size >= 1024 * 1024 ? $"{File.Size / (1024.0 * 1024.0):0.0} MB" : $"{Math.Max(1, File.Size / 1024)} KB";

    [ObservableProperty]
    bool isSelected;

    [ObservableProperty]
    Bitmap? thumbnail;

    [ObservableProperty]
    bool thumbnailFailed;
}

/// <summary>
/// The launcher's screenshot picker: lists the newest WildStar screenshots (plus any the player browses to), lets the
/// player tick several and sends them to one of their recent bug reports in one go, never past the report's free slots.
/// </summary>
public sealed partial class ScreenshotPickerViewModel : ObservableObject
{
    /// <summary>Thumbnail width the picker decodes at (pixels).</summary>
    public const int ThumbWidth = 176;

    readonly BugScreenshotService _service;
    CancellationTokenSource? _uploadCts;
    CancellationTokenSource? _thumbCts;

    public ScreenshotPickerViewModel(BugScreenshotService service)
    {
        _service = service;
    }

    public ObservableCollection<BugTicketOption> Tickets { get; } = [];
    public ObservableCollection<ScreenshotPickerItem> Screenshots { get; } = [];

    /// <summary>Raised with the final status line once an upload has finished (the dialog closes and the main window shows it).</summary>
    public event Action<string>? Completed;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(SelectionText), nameof(CanAttachSelection), nameof(OverLimit))]
    BugTicketOption? selectedTicket;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanAttachSelection), nameof(CanEdit))]
    bool loading;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CanAttachSelection), nameof(CanEdit), nameof(AttachLabel))]
    bool uploading;

    [ObservableProperty]
    string statusText = "";

    [ObservableProperty]
    bool statusIsError;

    [ObservableProperty]
    string uploadProgressText = "";

    [ObservableProperty]
    double uploadProgress;

    public int SelectedCount => Screenshots.Count(s => s.IsSelected);
    public bool OverLimit => SelectedTicket is { } t && SelectedCount > t.Remaining;
    public bool CanEdit => !Loading && !Uploading;
    public bool CanAttachSelection => CanEdit && SelectedTicket is { CanAttach: true } && SelectedCount > 0 && !OverLimit;
    public string AttachLabel => Uploading ? "ATTACHING…" : SelectedCount > 1 ? $"ATTACH {SelectedCount}" : "ATTACH";
    public bool HasScreenshots => Screenshots.Count > 0;

    public string SelectionText
    {
        get
        {
            int n = SelectedCount;
            string picked = n == 0 ? "No screenshots selected" : n == 1 ? "1 screenshot selected" : $"{n} screenshots selected";
            if (SelectedTicket is not { } t)
                return picked;
            if (!t.CanAttach)
                return $"{picked} · bug #{t.Ref} can't take more screenshots";
            if (n > t.Remaining)
                return $"{picked} · bug #{t.Ref} has room for {t.Remaining}; untick {n - t.Remaining}";
            return $"{picked} · {t.Remaining} slot{(t.Remaining == 1 ? "" : "s")} left on bug #{t.Ref}";
        }
    }

    /// <summary>Loads the tickets and the newest screenshots; the newest screenshot starts ticked.</summary>
    public async Task LoadAsync()
    {
        Loading = true;
        SetStatus("Checking your bug reports…");
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            AscensionResult<LauncherBugList> reports = await _service.GetRecentReportsAsync(cts.Token);
            Tickets.Clear();
            if (reports.Value is not { } list)
            {
                SetStatus(reports.Error ?? "Couldn't check your bug reports.", error: true);
            }
            else if (list.AttachmentMaxBytes is null || list.AttachmentMaxPerReport is null)
            {
                SetStatus("Screenshot attachments aren't enabled on this server yet.", error: true);
            }
            else
            {
                foreach (LauncherBugReport r in list.Reports)
                    Tickets.Add(new BugTicketOption(r, BugScreenshotService.RemainingSlots(r, list)));
                SelectedTicket = Tickets.FirstOrDefault(t => t.CanAttach) ?? Tickets.FirstOrDefault();
                SetStatus(Tickets.Count == 0
                    ? "No bug reports found for this account. Submit a /bugreport in-game first."
                    : SelectedTicket is { CanAttach: true } ? "" : "None of your recent bug reports can take more screenshots.",
                    error: Tickets.Count == 0 || SelectedTicket is not { CanAttach: true });
            }

            IReadOnlyList<ScreenshotFileInfo> files = await Task.Run(() => _service.ListRecentScreenshots());
            ReplaceScreenshots(files);
            if (Screenshots.Count > 0)
                Screenshots[0].IsSelected = true;
            else if (!StatusIsError)
                SetStatus("No WildStar screenshots found yet. Take one in-game (PrintScreen) or use Browse…");
        }
        catch (OperationCanceledException)
        {
            SetStatus("Checking your bug reports timed out. Try again shortly.", error: true);
        }
        finally
        {
            Loading = false;
            RefreshSelection();
        }
    }

    /// <summary>Adds files the player browsed to (any folder) at the top of the list, ticked.</summary>
    public void AddFiles(IEnumerable<string> paths)
    {
        var added = new List<ScreenshotPickerItem>();
        foreach (string path in paths)
        {
            if (BugScreenshotService.DescribeFile(path) is not { } info)
                continue;
            ScreenshotPickerItem? existing = Screenshots.FirstOrDefault(s => string.Equals(s.File.Path, info.Path,
                OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal));
            if (existing is not null)
            {
                existing.IsSelected = true;
                continue;
            }
            var item = Track(new ScreenshotPickerItem(info) { IsSelected = true });
            added.Add(item);
        }
        for (int i = added.Count - 1; i >= 0; i--)
            Screenshots.Insert(0, added[i]);
        if (added.Count > 0)
            LoadThumbnails(added);
        RefreshSelection();
    }

    [RelayCommand]
    void SelectNone()
    {
        foreach (ScreenshotPickerItem s in Screenshots)
            s.IsSelected = false;
    }

    [RelayCommand]
    void Toggle(ScreenshotPickerItem? item)
    {
        if (item is not null && CanEdit)
            item.IsSelected = !item.IsSelected;
    }

    [RelayCommand]
    async Task Refresh() => await LoadAsync();

    [RelayCommand]
    async Task Attach()
    {
        if (!CanAttachSelection || SelectedTicket is not { } ticket)
            return;
        List<string> files = Screenshots.Where(s => s.IsSelected).Select(s => s.File.Path).ToList();
        Uploading = true;
        UploadProgress = 0;
        UploadProgressText = $"Preparing {files.Count} screenshot{(files.Count == 1 ? "" : "s")}…";
        SetStatus("");
        _uploadCts = new CancellationTokenSource(TimeSpan.FromSeconds(30 + 30 * files.Count));
        var progress = new Progress<BugScreenshotBatchProgress>(p =>
        {
            UploadProgress = (p.Index - 1) * 100.0 / Math.Max(1, p.Total);
            UploadProgressText = $"Uploading {p.Index} of {p.Total}: {p.FileName}";
        });
        try
        {
            BugScreenshotBatchResult result = await _service.AttachScreenshotsAsync(ticket.Ref, files, progress, _uploadCts.Token);
            UploadProgress = 100;
            if (result.AnyAttached)
            {
                Completed?.Invoke(result.Message);
                return;
            }
            SetStatus(result.Message, error: result.Failed > 0 || result.OverLimit > 0);
        }
        catch (OperationCanceledException)
        {
            SetStatus("Screenshot upload timed out. Try again shortly.", error: true);
        }
        finally
        {
            _uploadCts?.Dispose();
            _uploadCts = null;
            Uploading = false;
            UploadProgressText = "";
        }
    }

    /// <summary>The first existing WildStar screenshot folder (Browse… opens there), or null.</summary>
    public string? ScreenshotFolder => _service.FindScreenshotDirectories().FirstOrDefault(Directory.Exists);

    /// <summary>Cancels an upload in progress (the dialog's Cancel / close) and stops thumbnail decoding.</summary>
    public void CancelWork()
    {
        try { _uploadCts?.Cancel(); } catch (ObjectDisposedException) { }
        _thumbCts?.Cancel();
    }

    /// <summary>Frees the decoded thumbnails (the dialog has closed).</summary>
    public void ReleaseThumbnails()
    {
        foreach (ScreenshotPickerItem s in Screenshots)
        {
            Bitmap? b = s.Thumbnail;
            s.Thumbnail = null;
            b?.Dispose();
        }
    }

    void ReplaceScreenshots(IReadOnlyList<ScreenshotFileInfo> files)
    {
        _thumbCts?.Cancel();
        foreach (ScreenshotPickerItem old in Screenshots)
            old.PropertyChanged -= OnItemChanged;
        Screenshots.Clear();
        var items = files.Select(f => Track(new ScreenshotPickerItem(f))).ToList();
        foreach (ScreenshotPickerItem item in items)
            Screenshots.Add(item);
        LoadThumbnails(items);
        OnPropertyChanged(nameof(HasScreenshots));
    }

    ScreenshotPickerItem Track(ScreenshotPickerItem item)
    {
        item.PropertyChanged += OnItemChanged;
        return item;
    }

    void OnItemChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(ScreenshotPickerItem.IsSelected))
            RefreshSelection();
    }

    void RefreshSelection()
    {
        OnPropertyChanged(nameof(SelectedCount));
        OnPropertyChanged(nameof(SelectionText));
        OnPropertyChanged(nameof(OverLimit));
        OnPropertyChanged(nameof(CanAttachSelection));
        OnPropertyChanged(nameof(AttachLabel));
        OnPropertyChanged(nameof(HasScreenshots));
    }

    void SetStatus(string text, bool error = false)
    {
        StatusText = text;
        StatusIsError = error && text.Length > 0;
    }

    /// <summary>Decodes thumbnails one at a time on a worker thread (a 1080p BMP is ~6 MB), newest first.</summary>
    void LoadThumbnails(IReadOnlyList<ScreenshotPickerItem> items)
    {
        _thumbCts ??= new CancellationTokenSource();
        if (_thumbCts.IsCancellationRequested)
            _thumbCts = new CancellationTokenSource();
        CancellationToken token = _thumbCts.Token;
        _ = Task.Run(async () =>
        {
            foreach (ScreenshotPickerItem item in items)
            {
                if (token.IsCancellationRequested)
                    return;
                Bitmap? bmp = null;
                try
                {
                    await using FileStream fs = new(item.File.Path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                    bmp = Bitmap.DecodeToWidth(fs, ThumbWidth, BitmapInterpolationMode.MediumQuality);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException or NotSupportedException)
                {
                    bmp = null;
                }
                catch (Exception)
                {
                    bmp = null; // a corrupt image never takes the picker down
                }
                Bitmap? decoded = bmp;
                await Dispatcher.UIThread.InvokeAsync(() =>
                {
                    if (decoded is null)
                        item.ThumbnailFailed = true;
                    else
                        item.Thumbnail = decoded;
                });
            }
        }, token);
    }
}

/// <summary>Brushes the picker binds to: the selected tile's teal border, and the warning colour for over-limit / error text.</summary>
public static class PickerBrushes
{
    static readonly Avalonia.Media.IBrush Teal = new Avalonia.Media.SolidColorBrush(Avalonia.Media.Color.Parse("#2FE0D4"));
    static readonly Avalonia.Media.IBrush Edge = new Avalonia.Media.SolidColorBrush(Avalonia.Media.Color.Parse("#24424F"));
    static readonly Avalonia.Media.IBrush Warn = new Avalonia.Media.SolidColorBrush(Avalonia.Media.Color.Parse("#FF8A5F"));
    static readonly Avalonia.Media.IBrush Plain = new Avalonia.Media.SolidColorBrush(Avalonia.Media.Color.Parse("#9DB3BF"));

    public static readonly Avalonia.Data.Converters.IValueConverter SelectionBorder =
        new Avalonia.Data.Converters.FuncValueConverter<bool, Avalonia.Media.IBrush>(selected => selected ? Teal : Edge);

    public static readonly Avalonia.Data.Converters.IValueConverter Warning =
        new Avalonia.Data.Converters.FuncValueConverter<bool, Avalonia.Media.IBrush>(warn => warn ? Warn : Plain);
}
