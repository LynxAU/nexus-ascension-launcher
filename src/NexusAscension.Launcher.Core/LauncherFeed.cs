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
}

public sealed record FeedStatus
{
    /// <summary>online, degraded, maintenance or offline.</summary>
    [JsonPropertyName("state")] public string State { get; init; } = "";
    [JsonPropertyName("message")] public string? Message { get; init; }
    [JsonPropertyName("updated")] public DateTimeOffset? Updated { get; init; }
}

public sealed record FeedItem
{
    [JsonPropertyName("title")] public string Title { get; init; } = "";
    /// <summary>A calendar date, YYYY-MM-DD.</summary>
    [JsonPropertyName("date")] public string? Date { get; init; }
    [JsonPropertyName("tag")] public string? Tag { get; init; }
    [JsonPropertyName("summary")] public string? Summary { get; init; }
    /// <summary>Opened in the browser on click; https only (or http on loopback / a private LAN address).</summary>
    [JsonPropertyName("url")] public string? Url { get; init; }
    /// <summary>A thumbnail shipped with the launcher, "scene-01" .. "scene-24"; anything else is ignored.</summary>
    [JsonPropertyName("image")] public string? Image { get; init; }
}

public sealed record FeedResult(LauncherFeed? Feed, string? Error);

/// <summary>
/// Fetches the news and status feed: one GET with a timeout and a size limit, no redirects, certificate validation by
/// the platform. The result is checked and trimmed (at most <see cref="MaxItems"/> items, bounded text, only known
/// states, only safe links and bundled images), so a broken or hostile feed can't break the window. Offline or
/// invalid: an error and no feed, and the window shows its empty state.
/// </summary>
public static partial class LauncherFeedClient
{
    public const int MaxItems = 6;
    public const int MaxBytes = 256 * 1024;
    public static readonly TimeSpan Timeout = TimeSpan.FromSeconds(8);
    static readonly string[] States = ["online", "degraded", "maintenance", "offline"];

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
            ? s with { State = s.State.ToLowerInvariant(), Message = Text(s.Message, 140) }
            : null;
        var items = (feed.News ?? [])
            .Where(n => !string.IsNullOrWhiteSpace(n.Title))
            .Take(MaxItems)
            .Select(n => new FeedItem
            {
                Title = Text(n.Title, 80)!,
                Date = DateOnly.TryParseExact(n.Date, "yyyy-MM-dd", out _) ? n.Date : null,
                Tag = Text(n.Tag, 24),
                Summary = Text(n.Summary, 240),
                Url = n.Url is { } u && Uri.TryCreate(u, UriKind.Absolute, out _) && UrlPolicy.Problem(u, "news link") is null ? u : null,
                Image = n.Image is { } i && SceneId().IsMatch(i) ? i : null,
            })
            .ToList();
        return new(new LauncherFeed { Version = 1, Status = status, News = items }, null);
    }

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
