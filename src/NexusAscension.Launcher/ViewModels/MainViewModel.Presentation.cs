using System;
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

// Presentation state for the main window: realm summary, account chip, server notice and news.
// Kept apart from MainViewModel.cs so launcher logic and UI can change independently.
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

    public string AccountInitial => string.IsNullOrEmpty(AccountName) ? "?" : AccountName[..1].ToUpperInvariant();

    public ObservableCollection<NewsItem> News { get; } = [];

    partial void OnAccountNameChanged(string? value) => OnPropertyChanged(nameof(AccountInitial));

    void InitPresentation()
    {
        Services.CollectionChanged += OnServicesChanged;
        News.CollectionChanged += (_, _) => HasNews = News.Count > 0;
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

    /// <summary>Fetches the profile's news and status feed; offline or invalid leaves the empty state.</summary>
    [RelayCommand]
    public async Task RefreshFeed()
    {
        FeedResult r = await LauncherFeedClient.FetchAsync(Profile.FeedUrl);
        ApplyFeed(r);
    }

    public void ApplyFeed(FeedResult r)
    {
        News.Clear();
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
        if (feed.Status is { } s && (s.State != "online" || s.Message is not null))
            ServerNotice = s.Message ?? s.State switch
            {
                "maintenance" => "The server is down for maintenance.",
                "offline" => "The server is offline.",
                "degraded" => "The server is having problems.",
                _ => null,
            };
    }

    [RelayCommand]
    void OpenNews(NewsItem? item)
    {
        if (item?.Url is not { } url || UrlPolicy.Problem(url, "news link") is not null)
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
    public static MainViewModel CreatePreview(string home, FeedResult? feed = null)
    {
        var vm = new MainViewModel(new LauncherHome(home), null, startServices: false)
        {
            IsPreview = true,
            AccountName = "ProbeUser",
            IsLoggedIn = true,
            PlayStatus = "Signed in. Play starts the game signed in.",
        };
        ServerProfile p = vm.Profile;
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Sign-in", p.LoginHost, ServerProfiles.AuthApiPort, true, 1)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("STS", p.StsHost, p.StsPort, false, -1)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Login", p.LoginHost, p.LoginPort, true, 1)));
        vm.Services.Add(new ServiceStatusRow(new ServiceStatus("Realm", p.RealmHost, p.RealmPort, true, 2)));
        vm.ApplyFeed(feed ?? new FeedResult(null, "The news feed is unreachable."));
        return vm;
    }
}

public sealed class NewsItem(FeedItem item, int index)
{
    public string Title { get; } = item.Title;

    public string Meta { get; } = string.Join(" · ", new[]
    {
        DateOnly.TryParseExact(item.Date, "yyyy-MM-dd", out DateOnly d) ? d.ToString("d MMM").ToUpperInvariant() : null,
        item.Tag?.ToUpperInvariant(),
    }.Where(s => !string.IsNullOrEmpty(s)));

    public string Summary { get; } = item.Summary ?? "";

    public string? Url { get; } = item.Url;

    public bool HasUrl => Url is not null;

    // Thumbnails are bundled with the launcher; the feed only picks one.
    public Bitmap Thumbnail { get; } = new(AssetLoader.Open(
        new Uri($"avares://NexusAscension.Launcher/Assets/News/{item.Image ?? $"scene-{index % 24 + 1:00}"}.webp")));
}
