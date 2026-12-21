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

// Presentation state for the main window: realm summary, account chip, news, patch notes, milestones and phase 1 tracker.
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
    public bool IsMilestonesTab => ActiveTab == "milestones";
    public bool IsProgressTab => ActiveTab == "progress";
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
        OnPropertyChanged(nameof(IsMilestonesTab));
        OnPropertyChanged(nameof(IsProgressTab));
        OnPropertyChanged(nameof(IsSubTab));
        OnPropertyChanged(nameof(IsTemplatesTab));
    }

    [RelayCommand]
    void SelectTab(string? tab)
    {
        if (tab is "addons" or "settings" or "play" or "updates" or "milestones" or "progress" || (tab == "templates" && HasTemplates))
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

    // ── Milestones ──
    readonly List<MilestoneDayGroup> _allMilestoneDays = [];
    public ObservableCollection<MilestoneDayGroup> FilteredMilestoneDays { get; } = [];

    [ObservableProperty]
    string milestoneFilter = "all";

    [ObservableProperty]
    bool hasMilestones;

    [ObservableProperty]
    string milestoneCountText = "";

    public bool IsMilestoneAll => MilestoneFilter == "all";
    public bool IsMilestoneClient => MilestoneFilter == "client";
    public bool IsMilestoneBots => MilestoneFilter == "bots";

    partial void OnMilestoneFilterChanged(string value)
    {
        OnPropertyChanged(nameof(IsMilestoneAll));
        OnPropertyChanged(nameof(IsMilestoneClient));
        OnPropertyChanged(nameof(IsMilestoneBots));
        RebuildMilestoneFilter();
    }

    [RelayCommand]
    void SetMilestoneFilter(string? filter)
    {
        if (filter is "all" or "client" or "bots")
            MilestoneFilter = filter;
    }

    // ── Phase 1 Progress ──
    readonly List<Phase1SectionVm> _allPhase1Sections = [];
    public ObservableCollection<Phase1SectionVm> FilteredPhase1Sections { get; } = [];
    public ObservableCollection<Phase1GroupVm> Phase1Groups { get; } = [];

    [ObservableProperty]
    bool hasPhase1;

    [ObservableProperty]
    string phase1UpdatedText = "";

    [ObservableProperty]
    string phase1SummaryText = "";

    [ObservableProperty]
    string phase1PercentText = "";

    [ObservableProperty]
    double phase1DoneRatio;

    [ObservableProperty]
    string? phase1Url;

    public bool HasPhase1Url => !string.IsNullOrEmpty(Phase1Url);

    partial void OnPhase1UrlChanged(string? value) => OnPropertyChanged(nameof(HasPhase1Url));

    [ObservableProperty]
    string progressFilter = "all";

    public bool IsProgressAll => ProgressFilter == "all";
    public bool IsProgressDone => ProgressFilter == "done";
    public bool IsProgressInProgress => ProgressFilter == "progress";
    public bool IsProgressTodo => ProgressFilter == "todo";

    partial void OnProgressFilterChanged(string value)
    {
        OnPropertyChanged(nameof(IsProgressAll));
        OnPropertyChanged(nameof(IsProgressDone));
        OnPropertyChanged(nameof(IsProgressInProgress));
        OnPropertyChanged(nameof(IsProgressTodo));
        RebuildProgressFilter();
    }

    [RelayCommand]
    void SetProgressFilter(string? filter)
    {
        if (filter is "all" or "done" or "progress" or "todo")
            ProgressFilter = filter;
    }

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

    /// <summary>Fetches the profile's news, status, patch notes, milestones and phase 1 feed.</summary>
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
        _allMilestoneDays.Clear();
        FilteredMilestoneDays.Clear();
        HasMilestones = false;
        MilestoneCountText = "";
        _allPhase1Sections.Clear();
        FilteredPhase1Sections.Clear();
        Phase1Groups.Clear();
        HasPhase1 = false;
        Phase1UpdatedText = "";
        Phase1SummaryText = "";
        Phase1PercentText = "";
        Phase1DoneRatio = 0;
        Phase1Url = null;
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

        foreach (FeedMilestoneDay day in feed.Milestones)
            _allMilestoneDays.Add(new MilestoneDayGroup(day));
        RebuildMilestoneFilter();

        if (feed.Phase1 is { } ph)
            ApplyPhase1(ph);
    }

    void RebuildMilestoneFilter()
    {
        FilteredMilestoneDays.Clear();
        int shown = 0;
        int total = 0;
        foreach (MilestoneDayGroup day in _allMilestoneDays)
        {
            total += day.Items.Count;
            List<MilestoneEntryItem> items = MilestoneFilter == "all"
                ? day.Items
                : day.Items.Where(it => string.Equals(it.BadgeKind, MilestoneFilter, StringComparison.OrdinalIgnoreCase)).ToList();
            if (items.Count > 0)
            {
                shown += items.Count;
                FilteredMilestoneDays.Add(new MilestoneDayGroup(day.Date, day.Url, items));
            }
        }
        HasMilestones = FilteredMilestoneDays.Count > 0;
        MilestoneCountText = total == 0 ? "" : MilestoneFilter == "all"
            ? $"{total} milestones across {_allMilestoneDays.Count} days"
            : $"{shown} of {total} milestones";
    }

    void ApplyPhase1(FeedPhase1 ph)
    {
        foreach (FeedProgressGroup g in ph.Groups)
            Phase1Groups.Add(new Phase1GroupVm(g));

        int totalDone = 0;
        int totalProg = 0;
        int totalAll = 0;
        foreach (FeedPhase1Section sec in ph.Sections)
        {
            var vm = new Phase1SectionVm(sec);
            _allPhase1Sections.Add(vm);
            totalDone += vm.DoneCount;
            totalProg += vm.ProgressCount;
            totalAll += vm.AllCount;
        }

        if (totalAll > 0)
        {
            double pct = 100.0 * totalDone / totalAll;
            Phase1DoneRatio = pct;
            Phase1PercentText = $"{Math.Round(pct)}%";
            Phase1SummaryText = $"{totalDone} of {totalAll} parts working and tested · {totalProg} in progress";
        }
        Phase1UpdatedText = LocalDateTimeFormat.ToLocal(ph.UpdatedAt, ph.Updated ?? ph.UpdatedLabel) is { } p1Local
            ? $"Updated {LocalDateTimeFormat.MediumDate(DateOnly.FromDateTime(p1Local.DateTime))}"
            : ph.UpdatedLabel ?? ph.Updated ?? "";
        Phase1Url = ph.Url;
        HasPhase1 = _allPhase1Sections.Count > 0;
        RebuildProgressFilter();
    }

    void RebuildProgressFilter()
    {
        FilteredPhase1Sections.Clear();
        foreach (Phase1SectionVm sec in _allPhase1Sections)
        {
            List<Phase1RowVm> items = ProgressFilter == "all"
                ? sec.Items
                : sec.Items.Where(it => it.Status == ProgressFilter).ToList();
            if (items.Count > 0)
                FilteredPhase1Sections.Add(new Phase1SectionVm(sec.Title, sec.DoneCount, sec.AllCount, items));
        }
    }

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

public sealed class MilestoneDayGroup
{
    public string Date { get; }
    public string? Url { get; }
    public bool HasUrl => Url is not null;
    public List<MilestoneEntryItem> Items { get; }
    public string CountText => $"{Items.Count} {(Items.Count == 1 ? "entry" : "entries")}";

    public MilestoneDayGroup(FeedMilestoneDay day)
        : this(FormatDayDate(day), day.Url, day.Items.Select(i => new MilestoneEntryItem(i)).ToList()) { }

    static string FormatDayDate(FeedMilestoneDay day) =>
        LocalDateTimeFormat.ToLocal(day.PublishedAt, day.Date) is { } local
            ? LocalDateTimeFormat.LongDate(DateOnly.FromDateTime(local.DateTime))
            : day.Date;

    public MilestoneDayGroup(string date, string? url, List<MilestoneEntryItem> items)
    {
        Date = date;
        Url = url;
        Items = items;
    }
}

public sealed class MilestoneEntryItem
{
    public string Title { get; }
    public string Summary { get; }
    public string? BadgeKind { get; }
    public string BadgeText { get; }
    public bool HasBadge { get; }
    public string BadgeBackground { get; }
    public string BadgeBorder { get; }
    public string BadgeForeground { get; }

    public MilestoneEntryItem(FeedMilestoneItem item)
    {
        Title = item.Title;
        Summary = item.Summary ?? "";
        BadgeKind = item.BadgeKind;
        BadgeText = (item.BadgeText ?? "").ToUpperInvariant();
        HasBadge = !string.IsNullOrEmpty(BadgeText);
        if (string.Equals(BadgeKind, "client", StringComparison.OrdinalIgnoreCase))
        {
            BadgeBackground = "#222FE0D4";
            BadgeBorder = "#662FE0D4";
            BadgeForeground = "#8DF5EE";
        }
        else
        {
            BadgeBackground = "#225AB8FF";
            BadgeBorder = "#665AB8FF";
            BadgeForeground = "#A8DCFF";
        }
    }
}

public sealed class Phase1GroupVm
{
    public string Label { get; }
    public string RatioText { get; }
    public string DetailText { get; }
    public double Percent { get; }

    public Phase1GroupVm(FeedProgressGroup g)
    {
        Label = g.Label;
        int total = g.Done + g.Progress + g.Todo;
        RatioText = $"{g.Done}/{total}";
        DetailText = $"{g.Done}/{total} done";
        Percent = total > 0 ? 100.0 * g.Done / total : 0;
    }
}

public sealed class Phase1SectionVm
{
    public string Title { get; }
    public int DoneCount { get; }
    public int ProgressCount { get; }
    public int AllCount { get; }
    public string CountText => $"{DoneCount} / {AllCount} done";
    public List<Phase1RowVm> Items { get; }

    public Phase1SectionVm(FeedPhase1Section sec)
    {
        Title = sec.Title;
        Items = sec.Items.Select(i => new Phase1RowVm(i)).ToList();
        DoneCount = Items.Count(i => i.Status == "done");
        ProgressCount = Items.Count(i => i.Status == "progress");
        AllCount = Items.Count;
    }

    public Phase1SectionVm(string title, int doneCount, int allCount, List<Phase1RowVm> items)
    {
        Title = title;
        DoneCount = doneCount;
        AllCount = allCount;
        Items = items;
    }
}

public sealed class Phase1RowVm
{
    public string Name { get; }
    public string Sub { get; }
    public bool HasSub => !string.IsNullOrEmpty(Sub);
    public string Status { get; }
    public string StatusLabel { get; }
    public string StatusBackground { get; }
    public string StatusBorder { get; }
    public string StatusForeground { get; }
    public string Fact { get; }
    public bool HasFact => !string.IsNullOrEmpty(Fact);
    public bool HasQuests { get; }
    public string QuestText { get; }
    public string QuestLabel { get; }
    public bool HasQuestLabel => !string.IsNullOrEmpty(QuestLabel);
    public double QuestPercent { get; }

    public Phase1RowVm(FeedPhase1Item item)
    {
        Name = item.Name;
        Sub = item.Sub ?? "";
        Status = item.Status;
        Fact = item.Fact ?? "";
        (StatusLabel, StatusBackground, StatusBorder, StatusForeground) = Status switch
        {
            "done" => ("DONE", "#1F3DDC84", "#663DDC84", "#7DF0B2"),
            "progress" => ("IN PROGRESS", "#24FF9F1C", "#70FF9F1C", "#FFD085"),
            _ => ("TO DO", "#1F62798A", "#4D62798A", "#9DB3BF"),
        };
        if (item.Quests is { Total: > 0 } q)
        {
            HasQuests = true;
            QuestText = $"{q.Done} / {q.Total} quests";
            QuestLabel = q.Label ?? "";
            QuestPercent = 100.0 * q.Done / q.Total;
        }
        else
        {
            QuestText = "";
            QuestLabel = "";
        }
    }
}
