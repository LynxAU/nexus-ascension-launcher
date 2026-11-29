using System.Text.Json;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

public class FeedTests
{
    static LauncherFeed Parse(string json) => JsonSerializer.Deserialize<LauncherFeed>(json)!;

    [Fact]
    public void Clean_Trims_And_Filters()
    {
        string items = string.Join(",", Enumerable.Range(1, 9).Select(i =>
            $$"""{"title":"T{{i}}","date":"2026-11-{{i:00}}","image":"{{(i == 1 ? "https://evil.example/x.png" : "scene-0" + i)}}","url":"{{(i == 2 ? "http://example.com/" : "https://example.com/" + i)}}"}"""));
        var r = LauncherFeedClient.Clean(Parse($$"""{"v":1,"status":{"state":"MAINTENANCE"},"news":[{"title":"  "}, {{items}}, {"title":"{{new string('x', 200)}}"}]}"""));
        Assert.Null(r.Error);
        var f = r.Feed!;
        Assert.Equal(6, f.News.Count);
        Assert.Equal("T1", f.News[0].Title);
        Assert.Null(f.News[0].Image);       // only bundled thumbnails
        Assert.Equal("scene-02", f.News[1].Image);
        Assert.Null(f.News[1].Url);         // plain http off the LAN
        Assert.Equal("https://example.com/3", f.News[2].Url);
        Assert.Equal("maintenance", f.Status!.State);
    }

    [Fact]
    public void Long_Text_And_Bad_Dates()
    {
        var f = LauncherFeedClient.Clean(Parse($$"""{"v":1,"status":{"state":"weird","message":"m"},"news":[{"title":"{{new string('x', 200)}}","date":"16 Nov","summary":"a\u0007b"}]}""")).Feed!;
        Assert.Equal(80, f.News[0].Title.Length);
        Assert.EndsWith("…", f.News[0].Title);
        Assert.Null(f.News[0].Date);
        Assert.Equal("ab", f.News[0].Summary);
        Assert.Null(f.Status);
    }

    [Fact]
    public void Other_Versions_Are_Ignored()
    {
        var r = LauncherFeedClient.Clean(Parse("""{"v":2,"news":[{"title":"t"}]}"""));
        Assert.Null(r.Feed);
        Assert.Contains("version 2", r.Error);
    }

    [Fact]
    public async Task Fetch_From_A_Server()
    {
        using var srv = new FakeAuthd();
        srv.Files["/launcher/feed.json"] = File.ReadAllText(Path.Combine(RepoRoot(), "tests", "NexusAscension.Launcher.Tests", "launcher-feed.example.json"));
        var r = await LauncherFeedClient.FetchAsync(srv.Url + "launcher/feed.json");
        Assert.Null(r.Error);
        Assert.Equal(3, r.Feed!.News.Count);
        Assert.Equal("maintenance", r.Feed.Status!.State);
    }

    [Fact]
    public async Task Offline_Missing_Slow_And_Refused()
    {
        Assert.Equal("The news feed is unreachable.", (await LauncherFeedClient.FetchAsync($"http://127.0.0.1:{FakeAuthd.FreePort()}/feed.json")).Error);
        using var srv = new FakeAuthd();
        Assert.Equal("The news feed answered 404.", (await LauncherFeedClient.FetchAsync(srv.Url + "nothing.json")).Error);
        srv.Files["/bad.json"] = "{not json";
        Assert.Equal("The news feed isn't valid JSON.", (await LauncherFeedClient.FetchAsync(srv.Url + "bad.json")).Error);
        srv.Delay = TimeSpan.FromSeconds(3);
        srv.Files["/slow.json"] = """{"v":1,"news":[]}""";
        Assert.Equal("The news feed is unreachable.", (await LauncherFeedClient.FetchAsync(srv.Url + "slow.json", timeout: TimeSpan.FromMilliseconds(300))).Error);
        Assert.Contains("https", (await LauncherFeedClient.FetchAsync("http://example.com/feed.json")).Error);
        Assert.NotNull((await LauncherFeedClient.FetchAsync("")).Error);
    }

    static string RepoRoot()
    {
        string? d = AppContext.BaseDirectory;
        while (d is not null && !File.Exists(Path.Combine(d, "NexusAscension.Launcher.slnx")))
            d = Path.GetDirectoryName(d);
        return d ?? throw new InvalidOperationException("repo root not found");
    }
}
