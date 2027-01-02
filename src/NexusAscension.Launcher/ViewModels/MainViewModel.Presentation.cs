using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

// Presentation state for the main window: realm summary, account chip, news, patch notes and phase 1 tracker.
public partial class MainViewModel
{
    [ObservableProperty]
    bool realmOnline;

    [ObservableProperty]
    string realmStatus = "Checking realm…";

    [ObservableProperty]
    string realmLatency = "";

    /// <summary>The feed's status message (maintenance, an outage), or null.</summary>
    [ObservableProperty]
    string? serverNotice;

    /// <summary>What the news column says when it has no items.</summary>
    [ObservableProperty]
    string newsEmptyText = "Loading news…";

    [ObservableProperty]
    bool hasNews;

    [ObservableProperty]
    string activeTab = "play";

    [ObservableProperty] SettingsViewModel? preferences;
    public bool IsSettingsTab => ActiveTab == "settings";
    public bool IsAddonsTab => ActiveTab == "addons";
    public bool IsPreferencesTab => IsSettingsTab || IsAddonsTab;

    [RelayCommand]
    void ResetPreferences()
    {
        Preferences = new SettingsViewModel(Config, IsPreview ? null : ConfigStore, Profile, IsLoggedIn ? AccountName : null,
            Account.SecretStoreKind, changed =>
            {
                if (!IsPreview) ApplySettings(changed);
                if (changed) ResetPreferences();
                return Task.CompletedTask;
            }, IsLoggedIn && !IsPreview ? SignOutAsync : null, Gamepad)
        {
            ShowAddons = IsAddonsTab, Section = Preferences?.Section ?? "game"
        };
    }

    public bool IsPlayTab => ActiveTab == "play";
    public bool IsUpdatesTab => ActiveTab == "updates";
    public bool IsSubTab => !IsPlayTab;

    partial void OnActiveTabChanged(string value)
    {
        if (IsPreferencesTab)
        {
            if (Preferences == null) ResetPreferences();
            else Preferences.ShowAddons = IsAddonsTab;
        }
        OnPropertyChanged(nameof(IsSettingsTab));
        OnPropertyChanged(nameof(IsAddonsTab));
        OnPropertyChanged(nameof(IsPreferencesTab));
        OnPropertyChanged(nameof(IsPlayTab));
        OnPropertyChanged(nameof(IsUpdatesTab));
        OnPropertyChanged(nameof(IsSubTab));
        OnPropertyChanged(nameof(IsTemplatesTab));
    }

    [RelayCommand]
    void SelectTab(string? tab)
    {
        if (tab is "addons" or "settings" or "play" or "updates" || (tab == "templates" && HasTemplates))
            ActiveTab = tab;
    }

    public string AccountInitial => string.IsNullOrEmpty(AccountName) ? "?" : AccountName[..1].ToUpperInvariant();

    public ObservableCollection<NewsItem> News { get; } = [];

    const int NewsPageSize = 3;
    int _newsPage;
    public IEnumerable<NewsItem> VisibleNews => News.Skip(_newsPage * NewsPageSize).Take(NewsPageSize);
    public bool HasMoreNews => News.Count > NewsPageSize;
    [RelayCommand]
    void CycleNews(string direction)
    {
        int pages = Math.Max(1, (News.Count + NewsPageSize - 1) / NewsPageSize);
        _newsPage = (_newsPage + (direction == "next" ? 1 : -1) + pages) % pages;
        OnPropertyChanged(nameof(VisibleNews));
    }

    // ── Patch Notes ──
    public ObservableCollection<PatchNoteItem> PatchNotes { get; } = [];

    [ObservableProperty]
    PatchNoteItem? selectedPatchNote;

    [ObservableProperty]
    bool hasPatchNotes;

    [RelayCommand]
    void SelectPatchNote(PatchNoteItem? item)
    {
        if (item is null)
            return;
        foreach (PatchNoteItem p in PatchNotes)
            p.IsSelected = ReferenceEquals(p, item);
        SelectedPatchNote = item;
    }

    [ObservableProperty]
    bool hasPhase1;

    [ObservableProperty]
    string phase1SummaryText = "";

    [ObservableProperty]
    string phase1PercentText = "";

    [ObservableProperty]
    double phase1DoneRatio;

    partial void OnAccountNameChanged(string? value) => OnPropertyChanged(nameof(AccountInitial));

    void InitPresentation()
    {
        Services.CollectionChanged += OnServicesChanged;
        News.CollectionChanged += (_, _) =>
        {
            HasNews = News.Count > 0;
            _newsPage = 0;
            OnPropertyChanged(nameof(VisibleNews));
            OnPropertyChanged(nameof(HasMoreNews));
        };
        PatchNotes.CollectionChanged += (_, _) => HasPatchNotes = PatchNotes.Count > 0;
    }

    void OnServicesChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        if (Services.Count == 0)
            return;
        int online = Services.Count(s => s.Status.Online);
        RealmOnline = online == Services.Count;
        RealmStatus = RealmOnline ? $"{ProfileName}: online" : online == 0 ? $"{ProfileName}: offline" : $"{ProfileName}: partly online";
        RealmLatency = online == 0 ? "" : $"{Services.Where(s => s.Status.Online).Max(s => s.Status.LatencyMs)} ms";
    }

    /// <summary>Fetches the profile's news, status, patch notes and phase 1 feed.</summary>
    [RelayCommand]
    public async Task RefreshFeed()
    {
        FeedResult r = await LauncherFeedClient.FetchAsync(Profile.FeedUrl);
        ApplyFeed(r);
    }

    public void ApplyFeed(FeedResult r)
    {
        News.Clear();
        PatchNotes.Clear();
        SelectedPatchNote = null;
        HasPhase1 = false;
        Phase1SummaryText = "";
        Phase1PercentText = "";
        Phase1DoneRatio = 0;
        ServerNotice = null;

        if (r.Feed is not { } feed)
        {
            NewsEmptyText = r.Error is null ? "No news right now." : $"No news: {r.Error}";
            return;
        }

        int i = 0;
        foreach (FeedItem item in feed.News)
            News.Add(new NewsItem(item, i++));
        NewsEmptyText = "No news right now.";

        ServerNotice = LocalDateTimeFormat.FormatStatusNotice(feed.Status);

        foreach (FeedPatchNote pn in feed.PatchNotes)
            PatchNotes.Add(new PatchNoteItem(pn));
        if (PatchNotes.Count > 0)
            SelectPatchNote(PatchNotes[0]);

        if (feed.Phase1 is { } ph)
            ApplyPhase1(ph);
    }

    void ApplyPhase1(FeedPhase1 ph)
    {
        var items = ph.Sections.SelectMany(section => section.Items).ToList();
        if (items.Count == 0) return;

        int done = items.Count(item => item.Status == "done");
        int ongoing = items.Count(item => item.Status == "progress");
        Phase1DoneRatio = 100.0 * done / items.Count;
        Phase1PercentText = $"{Math.Round(Phase1DoneRatio)}%";
        Phase1SummaryText = $"{done} of {items.Count} parts working and tested · {ongoing} in progress · Open on website ↗";
        HasPhase1 = true;
    }

    public string Phase1Url => "https://nexusascension.com/phase1";

    [RelayCommand]
    void OpenNews(NewsItem? item) => OpenExternalUrl(item?.Url);

    [RelayCommand]
    void OpenExternalUrl(string? url)
    {
        if (string.IsNullOrWhiteSpace(url) || UrlPolicy.Problem(url, "website link") is not null)
            return;
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            PlayStatus = $"Couldn't open the browser: {ex.Message}";
        }
    }

    /// <summary>A view model for design previews: no sign-in, network or files, with sample status.</summary>
    public static MainViewModel CreatePreview(string home, FeedResult? feed = null, string tab = "play")
    {
        var vm = new MainViewModel(new LauncherHome(home), null, startServices: false)
        {
            IsPreview = true,
            AccountName = "Harath",
            IsLoggedIn = true,
            PlayStatus = "Signed in and ready to play.",
        };
        ServerProfile p = vm.Profile;
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Sign-in", p.LoginHost, ServerProfiles.AuthApiPort, true, 1)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("STS", p.StsHost, p.StsPort, true, 33)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Login", p.LoginHost, p.LoginPort, true, 1)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Realm", p.RealmHost, p.RealmPort, true, 38)));
        vm.ApplyFeed(feed ?? new FeedResult(null, "The news feed is unreachable."));
        vm.SelectTab(tab);
        return vm;
    }
}

public sealed class NewsItem(FeedItem item, int index)
{
    public string Title { get; } = item.Title;

    public string Meta { get; } = BuildMeta(item);

    static string BuildMeta(FeedItem item)
    {
        string? datePart = LocalDateTimeFormat.ToLocal(item.PublishedAt, item.Date) is { } local
            ? LocalDateTimeFormat.MonthDay(DateOnly.FromDateTime(local.DateTime)).ToUpper(System.Globalization.CultureInfo.CurrentCulture)
            : null;
        return string.Join(" · ", new[] { datePart, item.Tag?.ToUpperInvariant() }.Where(s => !string.IsNullOrEmpty(s)));
    }

    public string Summary { get; } = item.Summary ?? "";

    public string? Url { get; } = item.Url;

    public bool HasUrl => Url is not null;

    static readonly Lazy<Bitmap[]> Covers = new(() =>
        new[] { "world", "chua", "art" }.Select(name => new Bitmap(AssetLoader.Open(
            new Uri($"avares://NexusAscension.Launcher/Assets/Brand/{name}.webp")))).ToArray());
    public Bitmap Cover => Covers.Value[index % Covers.Value.Length];
    public string Details => $"{Title}\n{Summary}";

    // Thumbnails are bundled with the launcher; the feed only picks one.
    public Bitmap Thumbnail { get; } = new(AssetLoader.Open(
        new Uri($"avares://NexusAscension.Launcher/Assets/News/{item.Image ?? $"scene-{index % 24 + 1:00}"}.webp")));
}

public sealed partial class PatchNoteItem : ObservableObject
{
    [ObservableProperty]
    bool isSelected;

    public string Version { get; }
    public string ShortDateText { get; }
    public string DateText { get; }
    public string StatusText { get; }
    public string StatusColor { get; }
    public string Title { get; }
    public string Summary { get; }
    public string? Url { get; }
    public bool HasUrl => Url is not null;
    public List<string> NewItems { get; }
    public List<string> FixedItems { get; }
    public List<string> ChangedItems { get; }
    public bool HasNew => NewItems.Count > 0;
    public bool HasFixed => FixedItems.Count > 0;
    public bool HasChanged => ChangedItems.Count > 0;
    public string CountsText { get; }

    public PatchNoteItem(FeedPatchNote item)
    {
        Version = item.Version;
        if (LocalDateTimeFormat.ToLocal(item.PublishedAt, item.Date) is { } local)
        {
            var day = DateOnly.FromDateTime(local.DateTime);
            ShortDateText = LocalDateTimeFormat.MediumDate(day);
            DateText = LocalDateTimeFormat.HasExactClock(item.PublishedAt)
                ? LocalDateTimeFormat.DateTimeWithZone(item.PublishedAt!.Value)
                : LocalDateTimeFormat.LongDate(day);
        }
        else
        {
            ShortDateText = item.Date ?? "";
            DateText = item.Date ?? "";
        }
        bool soon = string.Equals(item.Status, "soon", StringComparison.OrdinalIgnoreCase);
        StatusText = soon ? "COMING SOON" : "LIVE";
        StatusColor = soon ? "#FF9F1C" : "#3DDC84";
        Title = item.Title;
        Summary = item.Summary ?? "";
        Url = item.Url;
        NewItems = item.New;
        FixedItems = item.Fixed;
        ChangedItems = item.Changed;

        var parts = new List<string>();
        if (NewItems.Count > 0) parts.Add($"{NewItems.Count} new");
        if (FixedItems.Count > 0) parts.Add($"{FixedItems.Count} fixed");
        if (ChangedItems.Count > 0) parts.Add($"{ChangedItems.Count} notes");
        CountsText = string.Join(" · ", parts);
    }
}
