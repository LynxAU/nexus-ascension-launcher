using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Core;

/// <summary>The launcher feed, schema version 1 (docs/launcher-feed.md).</summary>
public sealed record LauncherFeed
{
    [JsonPropertyName("v")] public int Version { get; init; }
    [JsonPropertyName("status")] public FeedStatus? Status { get; init; }
    [JsonPropertyName("news")] public List<FeedItem> News { get; init; } = [];
    [JsonPropertyName("patchNotes")] public List<FeedPatchNote> PatchNotes { get; init; } = [];
    [JsonPropertyName("milestones")] public List<FeedMilestoneDay> Milestones { get; init; } = [];
    [JsonPropertyName("phase1")] public FeedPhase1? Phase1 { get; init; }
}

public sealed record FeedStatus
{
    /// <summary>online, degraded, maintenance or offline.</summary>
    [JsonPropertyName("state")] public string State { get; init; } = "";
    [JsonPropertyName("message")] public string? Message { get; init; }
    [JsonPropertyName("rawMessage")] public string? RawMessage { get; init; }
    [JsonPropertyName("startsAt")] public DateTimeOffset? StartsAt { get; init; }
    [JsonPropertyName("endsAt")] public DateTimeOffset? EndsAt { get; init; }
    [JsonPropertyName("updated")] public DateTimeOffset? Updated { get; init; }
}

public sealed record FeedItem
{
    [JsonPropertyName("title")] public string Title { get; init; } = "";
    /// <summary>A calendar date, YYYY-MM-DD.</summary>
    [JsonPropertyName("date")] public string? Date { get; init; }
    /// <summary>UTC instant when published (for local timezone display).</summary>
    [JsonPropertyName("publishedAt")] public DateTimeOffset? PublishedAt { get; init; }
    [JsonPropertyName("tag")] public string? Tag { get; init; }
    [JsonPropertyName("summary")] public string? Summary { get; init; }
    /// <summary>Opened in the browser on click; https only (or http on loopback / a private LAN address).</summary>
    [JsonPropertyName("url")] public string? Url { get; init; }
    /// <summary>A thumbnail shipped with the launcher, "scene-01" .. "scene-24"; anything else is ignored.</summary>
    [JsonPropertyName("image")] public string? Image { get; init; }
}

public sealed record FeedPatchNote
{
    [JsonPropertyName("id")] public string Id { get; init; } = "";
    [JsonPropertyName("version")] public string Version { get; init; } = "";
    [JsonPropertyName("title")] public string Title { get; init; } = "";
    [JsonPropertyName("date")] public string? Date { get; init; }
    [JsonPropertyName("publishedAt")] public DateTimeOffset? PublishedAt { get; init; }
    [JsonPropertyName("status")] public string? Status { get; init; }
    [JsonPropertyName("summary")] public string? Summary { get; init; }
    [JsonPropertyName("url")] public string? Url { get; init; }
    [JsonPropertyName("new")] public List<string> New { get; init; } = [];
    [JsonPropertyName("fixed")] public List<string> Fixed { get; init; } = [];
    [JsonPropertyName("changed")] public List<string> Changed { get; init; } = [];
}

public sealed record FeedMilestoneDay
{
    [JsonPropertyName("date")] public string Date { get; init; } = "";
    [JsonPropertyName("publishedAt")] public DateTimeOffset? PublishedAt { get; init; }
    [JsonPropertyName("url")] public string? Url { get; init; }
    [JsonPropertyName("items")] public List<FeedMilestoneItem> Items { get; init; } = [];
}

public sealed record FeedMilestoneItem
{
    [JsonPropertyName("title")] public string Title { get; init; } = "";
    /// <summary>"client", "bots", or empty.</summary>
    [JsonPropertyName("badgeKind")] public string? BadgeKind { get; init; }
    [JsonPropertyName("badgeText")] public string? BadgeText { get; init; }
    [JsonPropertyName("summary")] public string? Summary { get; init; }
}

public sealed record FeedPhase1
{
    [JsonPropertyName("updated")] public string? Updated { get; init; }
    [JsonPropertyName("updatedLabel")] public string? UpdatedLabel { get; init; }
    [JsonPropertyName("updatedAt")] public DateTimeOffset? UpdatedAt { get; init; }
    [JsonPropertyName("url")] public string? Url { get; init; }
    [JsonPropertyName("groups")] public List<FeedProgressGroup> Groups { get; init; } = [];
    [JsonPropertyName("sections")] public List<FeedPhase1Section> Sections { get; init; } = [];
}

public sealed record FeedProgressGroup
{
    [JsonPropertyName("label")] public string Label { get; init; } = "";
    [JsonPropertyName("done")] public int Done { get; init; }
    [JsonPropertyName("progress")] public int Progress { get; init; }
    [JsonPropertyName("todo")] public int Todo { get; init; }
}

public sealed record FeedPhase1Section
{
    [JsonPropertyName("title")] public string Title { get; init; } = "";
    [JsonPropertyName("items")] public List<FeedPhase1Item> Items { get; init; } = [];
}

public sealed record FeedPhase1Item
{
    [JsonPropertyName("name")] public string Name { get; init; } = "";
    [JsonPropertyName("sub")] public string? Sub { get; init; }
    /// <summary>done, progress, or todo.</summary>
    [JsonPropertyName("status")] public string Status { get; init; } = "";
    [JsonPropertyName("fact")] public string? Fact { get; init; }
    [JsonPropertyName("quests")] public FeedQuestProgress? Quests { get; init; }
}

public sealed record FeedQuestProgress
{
    [JsonPropertyName("done")] public int Done { get; init; }
    [JsonPropertyName("total")] public int Total { get; init; }
    [JsonPropertyName("label")] public string? Label { get; init; }
}

public sealed record FeedResult(LauncherFeed? Feed, string? Error);

/// <summary>
/// Fetches the news, status, patch notes, milestones and phase-1 tracker feed: one GET with a timeout and a size limit,
/// no redirects, certificate validation by the platform. The result is checked and trimmed, so a broken or hostile feed
/// can't break the window. Offline or invalid: an error and no feed, and the window shows its empty state.
/// </summary>
public static partial class LauncherFeedClient
{
    public const int MaxItems = 6;
    public const int MaxPatchNotes = 16;
    public const int MaxPatchBullets = 40;
    public const int MaxMilestoneDays = 15;
    public const int MaxMilestonesPerDay = 25;
    public const int MaxPhase1Sections = 12;
    public const int MaxPhase1ItemsPerSection = 30;
    public const int MaxBytes = 512 * 1024;
    public static readonly TimeSpan Timeout = TimeSpan.FromSeconds(8);
    static readonly string[] States = ["online", "degraded", "maintenance", "offline"];
    static readonly string[] Phase1Statuses = ["done", "progress", "todo"];

    public static async Task<FeedResult> FetchAsync(string? url, CancellationToken ct = default, TimeSpan? timeout = null)
    {
        if (string.IsNullOrWhiteSpace(url))
            return new(null, "No news feed is configured for this server.");
        if (UrlPolicy.Problem(url, "news feed") is { } problem)
            return new(null, problem);
        try
        {
            using var handler = new SocketsHttpHandler { AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(5), UseCookies = false };
            using var http = new HttpClient(handler) { Timeout = timeout ?? Timeout, MaxResponseContentBufferSize = MaxBytes };
            http.DefaultRequestHeaders.UserAgent.ParseAdd(AscensionAuthClient.UserAgent);
            using HttpResponseMessage resp = await http.GetAsync(url, ct);
            if (!resp.IsSuccessStatusCode)
                return new(null, $"The news feed answered {(int)resp.StatusCode}.");
            LauncherFeed? feed = await resp.Content.ReadFromJsonAsync<LauncherFeed>(ct);
            return feed is null ? new(null, "The news feed is empty.") : Clean(feed);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException or NotSupportedException)
        {
            return new(null, ex is JsonException or NotSupportedException ? "The news feed isn't valid JSON." : "The news feed is unreachable.");
        }
    }

    /// <summary>Checks the version and trims everything to what the window can show.</summary>
    public static FeedResult Clean(LauncherFeed feed)
    {
        if (feed.Version != 1)
            return new(null, $"The news feed has schema version {feed.Version}; this launcher reads version 1.");

        FeedStatus? status = feed.Status is { } s && States.Contains(s.State.ToLowerInvariant())
            ? s with
            {
                State = s.State.ToLowerInvariant(),
                Message = Text(s.Message, 140),
                RawMessage = Text(s.RawMessage, 140),
            }
            : null;

        var items = (feed.News ?? [])
            .Where(n => !string.IsNullOrWhiteSpace(n.Title))
            .Take(MaxItems)
            .Select(n => new FeedItem
            {
                Title = Text(n.Title, 80)!,
                Date = ValidDate(n.Date),
                PublishedAt = n.PublishedAt,
                Tag = Text(n.Tag, 24),
                Summary = Text(n.Summary, 240),
                Url = SafeUrl(n.Url, "news link"),
                Image = n.Image is { } i && SceneId().IsMatch(i) ? i : null,
            })
            .ToList();

        var patchNotes = (feed.PatchNotes ?? [])
            .Where(p => !string.IsNullOrWhiteSpace(p.Title))
            .Take(MaxPatchNotes)
            .Select(p => new FeedPatchNote
            {
                Id = Text(p.Id, 48) ?? "",
                Version = Text(p.Version, 40) ?? "Update",
                Title = Text(p.Title, 120)!,
                Date = ValidDate(p.Date),
                PublishedAt = p.PublishedAt,
                Status = p.Status?.ToLowerInvariant() is "live" or "soon" ? p.Status.ToLowerInvariant() : "live",
                Summary = Text(p.Summary, 480),
                Url = SafeUrl(p.Url, "patch note link"),
                New = CleanBullets(p.New),
                Fixed = CleanBullets(p.Fixed),
                Changed = CleanBullets(p.Changed),
            })
            .ToList();

        var milestones = (feed.Milestones ?? [])
            .Where(d => !string.IsNullOrWhiteSpace(d.Date) && d.Items is { Count: > 0 })
            .Take(MaxMilestoneDays)
            .Select(d => new FeedMilestoneDay
            {
                Date = Text(d.Date, 40)!,
                PublishedAt = d.PublishedAt,
                Url = SafeUrl(d.Url, "milestone link"),
                Items = (d.Items ?? [])
                    .Where(m => !string.IsNullOrWhiteSpace(m.Title))
                    .Take(MaxMilestonesPerDay)
                    .Select(m =>
                    {
                        string? kind = m.BadgeKind?.ToLowerInvariant() is "client" or "bots" ? m.BadgeKind.ToLowerInvariant() : null;
                        return new FeedMilestoneItem
                        {
                            Title = Text(m.Title, 140)!,
                            BadgeKind = kind,
                            BadgeText = kind is null ? null : Text(m.BadgeText, 32),
                            Summary = Text(m.Summary, 600),
                        };
                    })
                    .ToList(),
            })
            .Where(d => d.Items.Count > 0)
            .ToList();

        FeedPhase1? phase1 = feed.Phase1 is { } ph && ph.Sections is { Count: > 0 }
            ? CleanPhase1(ph)
            : null;

        return new(new LauncherFeed
        {
            Version = 1,
            Status = status,
            News = items,
            PatchNotes = patchNotes,
            Milestones = milestones,
            Phase1 = phase1,
        }, null);
    }

    static FeedPhase1 CleanPhase1(FeedPhase1 ph)
    {
        var groups = (ph.Groups ?? [])
            .Where(g => !string.IsNullOrWhiteSpace(g.Label))
            .Take(6)
            .Select(g => new FeedProgressGroup
            {
                Label = Text(g.Label, 32)!,
                Done = Math.Max(0, g.Done),
                Progress = Math.Max(0, g.Progress),
                Todo = Math.Max(0, g.Todo),
            })
            .ToList();

        var sections = (ph.Sections ?? [])
            .Where(s => !string.IsNullOrWhiteSpace(s.Title) && s.Items is { Count: > 0 })
            .Take(MaxPhase1Sections)
            .Select(s => new FeedPhase1Section
            {
                Title = Text(s.Title, 64)!,
                Items = (s.Items ?? [])
                    .Where(it => !string.IsNullOrWhiteSpace(it.Name))
                    .Take(MaxPhase1ItemsPerSection)
                    .Select(it =>
                    {
                        string st = it.Status?.ToLowerInvariant() ?? "";
                        if (!Phase1Statuses.Contains(st))
                            st = "todo";
                        FeedQuestProgress? q = it.Quests is { Total: > 0 } qp
                            ? new FeedQuestProgress
                            {
                                Done = Math.Clamp(qp.Done, 0, qp.Total),
                                Total = qp.Total,
                                Label = Text(qp.Label, 120),
                            }
                            : null;
                        return new FeedPhase1Item
                        {
                            Name = Text(it.Name, 80)!,
                            Sub = Text(it.Sub, 60),
                            Status = st,
                            Fact = Text(it.Fact, 1200),
                            Quests = q,
                        };
                    })
                    .ToList(),
            })
            .Where(s => s.Items.Count > 0)
            .ToList();

        return new FeedPhase1
        {
            Updated = ValidDate(ph.Updated),
            UpdatedLabel = Text(ph.UpdatedLabel, 40),
            UpdatedAt = ph.UpdatedAt,
            Url = SafeUrl(ph.Url, "phase 1 tracker link"),
            Groups = groups,
            Sections = sections,
        };
    }

    static List<string> CleanBullets(List<string>? list) =>
        (list ?? [])
            .Select(x => Text(x, 400))
            .Where(x => x is not null)
            .Take(MaxPatchBullets)
            .Cast<string>()
            .ToList();

    static string? ValidDate(string? d) => DateOnly.TryParseExact(d, "yyyy-MM-dd", out _) ? d : null;

    static string? SafeUrl(string? url, string what) =>
        url is { } u && Uri.TryCreate(u, UriKind.Absolute, out _) && UrlPolicy.Problem(u, what) is null ? u : null;

    static string? Text(string? s, int max)
    {
        if (string.IsNullOrWhiteSpace(s))
            return null;
        string clean = new string(s.Where(c => !char.IsControl(c)).ToArray()).Trim();
        return clean.Length <= max ? clean : clean[..(max - 1)].TrimEnd() + "…";
    }

    [GeneratedRegex(@"^scene-(0[1-9]|1[0-9]|2[0-4])$")]
    private static partial Regex SceneId();
}
