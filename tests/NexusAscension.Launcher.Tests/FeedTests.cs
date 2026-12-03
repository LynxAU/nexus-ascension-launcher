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

    [Fact]
    public void Rich_Sections_Clean_And_Bound()
    {
        string json = """
        {
          "v": 1,
          "status": { "state": "online" },
          "news": [],
          "patchNotes": [
            {
              "id": "b12d",
              "version": "Batch 12d",
              "title": "Fixes",
              "date": "2026-12-03",
              "status": "live",
              "summary": "Summary\u0007",
              "url": "http://evil.example/u",
              "new": ["One", ""],
              "fixed": ["Two"],
              "changed": []
            },
            { "title": "  " }
          ],
          "milestones": [
            {
              "date": "3 December 2026",
              "url": "https://nexusascension.com/milestones#day-0",
              "items": [
                { "title": "M1", "badgeKind": "CLIENT", "badgeText": "Real game client", "summary": "Tested" },
                { "title": "M2", "badgeKind": "bogus", "badgeText": "Ignored", "summary": "Ok" }
              ]
            }
          ],
          "phase1": {
            "updated": "2026-12-03",
            "updatedLabel": "3 December 2026",
            "url": "https://nexusascension.com/phase1",
            "groups": [{ "label": "Zones", "done": 5, "progress": 7, "todo": -2 }],
            "sections": [
              {
                "title": "Exile zones",
                "items": [
                  {
                    "name": "Algoroc",
                    "sub": "levels 3-13",
                    "status": "PROGRESS",
                    "fact": "68 quests",
                    "quests": { "done": 150, "total": 120, "label": "completed" }
                  },
                  { "name": "BadStatus", "status": "unknown" }
                ]
              }
            ]
          }
        }
        """;
        var r = LauncherFeedClient.Clean(Parse(json));
        Assert.Null(r.Error);
        var f = r.Feed!;
        Assert.Single(f.PatchNotes);
        Assert.Null(f.PatchNotes[0].Url);
        Assert.Equal("Summary", f.PatchNotes[0].Summary);
        Assert.Single(f.PatchNotes[0].New);

        Assert.Single(f.Milestones);
        Assert.Equal(2, f.Milestones[0].Items.Count);
        Assert.Equal("client", f.Milestones[0].Items[0].BadgeKind);
        Assert.Null(f.Milestones[0].Items[1].BadgeKind);
        Assert.Null(f.Milestones[0].Items[1].BadgeText);

        Assert.NotNull(f.Phase1);
        Assert.Equal(0, f.Phase1!.Groups[0].Todo);
        Assert.Equal("progress", f.Phase1.Sections[0].Items[0].Status);
        Assert.Equal(120, f.Phase1.Sections[0].Items[0].Quests!.Done);
        Assert.Equal("todo", f.Phase1.Sections[0].Items[1].Status);
    }

    static string RepoRoot()
    {
        string? d = AppContext.BaseDirectory;
        while (d is not null && !File.Exists(Path.Combine(d, "NexusAscension.Launcher.slnx")))
            d = Path.GetDirectoryName(d);
        return d ?? throw new InvalidOperationException("repo root not found");
    }
}
