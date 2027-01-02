using System.Text.Json;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public class TemplateCharacterTests
{
    const string Endpoint = "/v1/launcher/template-characters";
    const string Catalog = """
        {"enabled":true,"access":"qa","default_realm_id":1,"zones":[
          {"slug":"algoroc","name":"Algoroc","level":6,"faction_id":167,"credits":10000,"grants_mount":false},
          {"slug":"illium","name":"Illium","level":15,"faction_id":166,"credits":50000,"grants_mount":true}]}
        """;
    static readonly TemplateRequest Request = new("Hara Algoroc", 1, 4, 3, "algoroc", 0);

    static async Task<AccountService> SignIn(FakeAuthd server, TempDir dir)
    {
        var profile = ServerProfiles.OnHost("local", "Local", "127.0.0.1") with { AuthApiUrl = server.Url };
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(profile, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        server.WithAccount("Tester", "tester@example.invalid", "correct horse 1");
        Assert.True((await account.SignInAsync("Tester", "correct horse 1", false)).Ok);
        return account;
    }

    [Theory]
    [InlineData(true, 10000, "1g", "0c")]
    [InlineData(true, 0, "0c", "0c")]
    [InlineData(false, 500000000, "50000g", "50000g")]
    public async Task Create_another_uses_the_committed_wallet_and_zone_policy(bool once, long paid, string receipt, string next)
    {
        using var server = new FakeAuthd();
        using var dir = new TempDir();
        var account = await SignIn(server, dir);
        var flag = once ? "true" : "false";
        server.TemplateCatalog = (200, Catalog.Replace("\"access\":\"qa\"", $"\"credits_once_per_zone\":{flag}"));
        server.TemplateCreation = (201, $$"""
            {"id":123,"name":"Hara Algoroc","level":6,"zone":"algoroc","credits":{{paid}},"credits_once_per_zone":{{flag}}}
            """);
        var catalog = await account.TemplateCatalogAsync();
        var vm = new TemplateCharacterViewModel(catalog.Value!, r => account.CreateTemplateAsync(r)) { Name = Request.Name };
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.Equal(once, vm.Hint.Contains("once per zone"));
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.True(vm.Created, vm.Error);
        Assert.EndsWith(receipt, vm.StartingGear);
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.EndsWith(next, vm.StartingGear);
        vm.Faction = vm.Factions.Single(f => f.Id == 166);
        Assert.Contains("5g", vm.StartingGear);
        vm.Faction = vm.Factions.Single(f => f.Id == 167);
        Assert.EndsWith(next, vm.StartingGear);
    }

    [Fact]
    public async Task Signed_in_tester_reviews_then_creates_on_the_authenticated_device()
    {
        using var server = new FakeAuthd();
        using var dir = new TempDir();
        var account = await SignIn(server, dir);
        server.TemplateCatalog = (200, Catalog);
        server.TemplateCreation = (201, """{"id":123,"name":"Hara Algoroc","level":6,"zone":"algoroc","realm_id":1}""");
        var catalog = await account.TemplateCatalogAsync();
        Assert.True(catalog.Success);
        var vm = new TemplateCharacterViewModel(catalog.Value!, r => account.CreateTemplateAsync(r));
        Assert.False(vm.SubmitCommand.CanExecute(null));
        vm.Name = Request.Name;
        vm.CharacterClass = vm.Classes.Single(c => c.Id == 4);
        vm.Path = vm.Paths.Single(p => p.Id == 3);
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.True(vm.Reviewing);
        Assert.False(vm.Editable);
        Assert.Single(server.Requests, r => r.Path == Endpoint && r.Body.Length == 0);
        vm.EditCommand.Execute(null);
        Assert.True(vm.Editable);
        await vm.SubmitCommand.ExecuteAsync(null);
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.True(vm.Created, vm.Error);
        var post = Assert.Single(server.Requests, r => r.Path == Endpoint && r.Body.Length > 0);
        var json = JsonDocument.Parse(post.Body).RootElement;
        Assert.Equal(6, json.EnumerateObject().Count());
        Assert.Equal("algoroc", json.GetProperty("zone").GetString());
        Assert.Equal("Hara Algoroc", json.GetProperty("name").GetString());
        Assert.Equal(1, json.GetProperty("race").GetInt32());
        Assert.Equal(4, json.GetProperty("class").GetInt32());
        Assert.Equal(3, json.GetProperty("path").GetInt32());
        Assert.Equal(0, json.GetProperty("sex").GetInt32());
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.False(vm.Created);
        Assert.Empty(vm.Name);
        Assert.Equal(2, server.Requests.Count(r => r.Path == Endpoint));
    }

    [Fact]
    public async Task Catalog_fails_closed_without_disturbing_normal_sign_in()
    {
        using var server = new FakeAuthd();
        using var dir = new TempDir();
        var account = await SignIn(server, dir);
        foreach (var response in new[] { (401, "{}"), (403, "{}"),
            (403, """{"error":"alpha_tester_required"}"""),
            (403, """{"error":"template_characters_qa_only"}"""),
            (403, """{"error":"template_characters_disabled"}"""),
            (404, "{}"), (200, "invalid"), (200, "{}"),
            (200, Catalog.Replace("\"enabled\":true", "\"enabled\":false")),
            (200, Catalog.Replace("\"enabled\":true", "\"enabled\":true,\"allowed\":false")),
            (200, Catalog.Replace("167", "0")) })
        {
            server.TemplateCatalog = response;
            Assert.False((await account.TemplateCatalogAsync()).Success);
            Assert.True(account.IsSignedIn);
        }
        server.Devices.Values.Single().Revoked = true;
        Assert.True((await account.TemplateCatalogAsync()).Revoked);
        Assert.False(account.IsSignedIn);
    }

    [Theory]
    [InlineData(409, "name_taken", "name is taken")]
    [InlineData(409, "character_limit", "slots are full")]
    [InlineData(403, "alpha_tester_required", "Alpha Pack")]
    [InlineData(403, "template_characters_qa_only", "unavailable")]
    [InlineData(403, "template_characters_disabled", "disabled")]
    [InlineData(400, "invalid_race_class", "combination")]
    [InlineData(429, "rate_limited", "Wait")]
    [InlineData(503, "unavailable", "Check character select")]
    [InlineData(201, "bad_reply", "Check character select")]
    public async Task Refusals_are_explained_and_never_retried(int status, string error, string hint)
    {
        using var server = new FakeAuthd();
        using var dir = new TempDir();
        var account = await SignIn(server, dir);
        server.TemplateCreation = (status, JsonSerializer.Serialize(new { error }));
        var result = await account.CreateTemplateAsync(Request);
        Assert.False(result.Success);
        Assert.Contains(hint, result.Error);
        Assert.Single(server.Requests, r => r.Path == Endpoint);
    }

    [Fact]
    public async Task Account_change_discards_an_in_flight_catalog()
    {
        using var server = new FakeAuthd();
        using var dir = new TempDir();
        var account = await SignIn(server, dir);
        server.TemplateCatalog = (200, Catalog);
        server.Delay = TimeSpan.FromMilliseconds(60);
        var pending = account.TemplateCatalogAsync();
        await account.SignOutAsync();
        Assert.False((await pending).Success);
        Assert.False((await account.CreateTemplateAsync(Request)).Success);
        Assert.Single(server.Requests, r => r.Path == Endpoint);
    }

    [Fact]
    public async Task Tab_requires_a_live_grant_and_sign_out_invalidates_pending_reviews()
    {
        using var dir = new TempDir();
        using var server = new FakeAuthd().WithAccount("Tester", "tester@example.invalid", "correct horse 1");
        var vm = MainViewModel.CreatePreview(dir.Sub("preview"));
        vm.Config.GamePath = dir.Sub("empty");
        vm.Config.Profiles.Add(ServerProfiles.OnHost("local", "Local", "127.0.0.1") with { AuthApiUrl = server.Url });
        vm.Config.Profile = "local";
        vm.ApplySettings(profileChanged: true);
        vm.SelectTabCommand.Execute("templates");
        Assert.True(vm.IsPlayTab);
        Assert.False(vm.HasTemplates);
        Assert.Equal(server.Url, vm.Account.Profile.AuthApiUrl);
        Assert.True((await vm.Account.SignInAsync("Tester", "correct horse 1", false)).Ok);
        var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        vm.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(vm.HasTemplates) && vm.HasTemplates) ready.TrySetResult();
        };
        server.TemplateCatalog = (200, Catalog);
        vm.OnSignedIn("Tester", null);
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(3));
        vm.SelectTabCommand.Execute("templates");
        Assert.True(vm.IsTemplatesTab);
        var form = vm.Templates!;
        form.Name = Request.Name;
        await form.SubmitCommand.ExecuteAsync(null);
        await vm.SignOutAsync();
        Assert.True(vm.IsPlayTab);
        Assert.False(vm.HasTemplates);
        await form.SubmitCommand.ExecuteAsync(null);
        Assert.False(form.Created);
        Assert.Single(server.Requests, r => r.Path == Endpoint);
    }

    [Fact]
    public async Task Public_account_403_hides_templates_without_error_status_and_mid_session_revoke_clears_tab()
    {
        using var dir = new TempDir();
        using var server = new FakeAuthd().WithAccount("PublicPlayer", "public@example.invalid", "correct horse 1");
        var vm = MainViewModel.CreatePreview(dir.Sub("preview"));
        vm.Config.GamePath = dir.Sub("empty");
        vm.Config.Profiles.Add(ServerProfiles.OnHost("local", "Local", "127.0.0.1") with { AuthApiUrl = server.Url });
        vm.Config.Profile = "local";
        vm.ApplySettings(profileChanged: true);
        Assert.True((await vm.Account.SignInAsync("PublicPlayer", "correct horse 1", false)).Ok);

        // Public account receives 403 alpha_tester_required on GET: tab stays hidden and PlayStatus stays clean.
        server.TemplateCatalog = (403, """{"error":"alpha_tester_required"}""");
        vm.OnSignedIn("PublicPlayer", null);
        for (int i = 0; i < 60 && server.Requests.Count(r => r.Path == Endpoint) == 0; i++)
            await Task.Delay(25);
        await Task.Delay(50);
        Assert.False(vm.HasTemplates);
        Assert.False(vm.IsTemplatesTab);
        vm.SelectTabCommand.Execute("templates");
        Assert.True(vm.IsPlayTab);
        Assert.DoesNotContain("error", vm.PlayStatus, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Alpha Pack", vm.PlayStatus, StringComparison.OrdinalIgnoreCase);

        // Alpha Pack account gets 200 catalog, then loses access (403 alpha_tester_required) on POST: tab clears cleanly.
        var ready = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        vm.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(vm.HasTemplates) && vm.HasTemplates) ready.TrySetResult();
        };
        server.TemplateCatalog = (200, Catalog);
        vm.OnSignedIn("PublicPlayer", null);
        await ready.Task.WaitAsync(TimeSpan.FromSeconds(3));
        vm.SelectTabCommand.Execute("templates");
        Assert.True(vm.IsTemplatesTab);

        server.TemplateCreation = (403, """{"error":"alpha_tester_required"}""");
        var form = vm.Templates!;
        form.Name = Request.Name;
        await form.SubmitCommand.ExecuteAsync(null);
        await form.SubmitCommand.ExecuteAsync(null);
        Assert.False(form.Created);
        Assert.False(vm.HasTemplates);
        Assert.True(vm.IsPlayTab);
        Assert.Contains("Alpha Pack", vm.PlayStatus);

        // Template tab stays visible (disabled when HasTemplates is false) so players can access it once beta access opens.
        string repoRoot = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", ".."));
        string mainWindow = File.ReadAllText(Path.Combine(repoRoot, "src", "NexusAscension.Launcher", "Views", "MainWindow.axaml"));
        Assert.Contains("Content=\"TEMPLATE\"", mainWindow);
        Assert.DoesNotContain("IsVisible=\"{Binding HasTemplates}\"", mainWindow);
        Assert.Contains("IsEnabled=\"{Binding HasTemplates}\"", mainWindow);
    }

    [Fact]
    public async Task Selection_changes_cancel_review_and_an_in_flight_request_cannot_repeat()
    {
        var reply = new TaskCompletionSource<AscensionResult<CreatedCharacter>>();
        int sent = 0;
        var vm = new TemplateCharacterViewModel(new(true, [new("illium", "Illium", 166, 15, 50000, true)]),
            _ => { sent++; return reply.Task; });
        foreach (string bad in new[] { "A", " Two", "Two ", "Two  Names", "Two2", "A\nB", new string('a', 33) })
        {
            vm.Name = bad;
            Assert.False(vm.SubmitCommand.CanExecute(null));
        }
        vm.Name = "Hara Illium";
        await vm.SubmitCommand.ExecuteAsync(null);
        vm.Path = vm.Paths[2];
        Assert.False(vm.Reviewing);
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.Equal(0, sent);
        var pending = vm.SubmitCommand.ExecuteAsync(null);
        Assert.False(vm.Editable);
        Assert.False(vm.SubmitCommand.CanExecute(null));
        await vm.SubmitCommand.ExecuteAsync(null);
        Assert.Equal(1, sent);
        reply.SetResult(new(null, "Name taken"));
        await pending;
        Assert.True(vm.Editable);
        Assert.Equal("Name taken", vm.Hint);
        vm.Name = "Hara New";
        Assert.Null(vm.Error);
    }

    [Fact]
    public async Task All_unrestricted_build_16042_combinations_match_their_zone()
    {
        var zones = new[] { "northern-wilds", "everstar-grove", "algoroc", "celestion", "galeras", "thayd",
            "crimson-isle", "levian-bay", "deradune", "ellevar", "auroria", "illium" };
        var catalog = new TemplateCatalog(true, zones.Select((z, i) =>
            new TemplateZone(z, z, i < 6 ? 167 : 166, new[] { 3, 3, 6, 6, 14, 15 }[i % 6], 5000, i % 6 == 5)).ToArray());
        var sent = new HashSet<TemplateRequest>();
        var vm = new TemplateCharacterViewModel(catalog, request =>
        {
            Assert.True(sent.Add(request));
            return Task.FromResult(new AscensionResult<CreatedCharacter>(null, "test"));
        }) { Name = "Test Character" };
        foreach (var faction in vm.Factions)
        {
            vm.Faction = faction;
            Assert.Equal(6, vm.Zones.Length);
            Assert.Equal(faction.Id == 167 ? "Human" : "Cassian", vm.Races[0].Label);
            foreach (var race in vm.Races)
            {
                vm.Race = race;
                Assert.Contains(vm.CharacterClass, vm.Classes);
                Assert.Contains(vm.Sex, vm.Sexes);
                Assert.DoesNotContain(vm.Classes, c => (race.Id, c.Id) is (4, 2) or (13, 1));
                foreach (var sex in vm.Sexes)
                foreach (var job in vm.Classes)
                foreach (var path in vm.Paths)
                foreach (var zone in vm.Zones)
                {
                    vm.Sex = sex;
                    vm.CharacterClass = job;
                    vm.Path = path;
                    vm.Zone = zone;
                    Assert.Equal(faction.Id, zone.FactionId);
                    Assert.True(vm.SubmitCommand.CanExecute(null));
                    await vm.SubmitCommand.ExecuteAsync(null);
                    await vm.SubmitCommand.ExecuteAsync(null);
                    Assert.Contains(new(vm.Name, race.Id, job.Id, path.Id, zone.Slug, sex.Id), sent);
                }
            }
        }
        Assert.Equal(1536, sent.Count);
    }
}
