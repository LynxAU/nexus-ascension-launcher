using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

/// <summary>Reconnect: Play becomes Reconnect while the game runs, the game is closed then killed, and the relaunch gets a new login.</summary>
public class ReconnectTests : IDisposable
{
    readonly TempDir _dir = new();

    public void Dispose() => _dir.Dispose();

    sealed class FakeGame(bool closesWhenAsked) : IGameProcess
    {
        public bool Exited { get; set; }
        public List<string> Calls { get; } = [];
        public bool HasExited => Exited;

        public void RequestClose()
        {
            Calls.Add("close");
            if (closesWhenAsked) Exited = true;
        }

        public void Kill()
        {
            Calls.Add("kill");
            Exited = true;
        }
    }

    string Install()
    {
        string game = _dir.Sub("game");
        Directory.CreateDirectory(Path.Combine(game, "Client64"));
        Directory.CreateDirectory(Path.Combine(game, "Patch"));
        File.WriteAllText(Path.Combine(game, "Client64", "WildStar64.exe"), "x");
        File.WriteAllText(Path.Combine(game, GameInstall.ShimExe), "x");
        File.WriteAllText(Path.Combine(game, "Patch", "ClientDataEN.index"), "i");
        File.WriteAllText(Path.Combine(game, "Patch", "ClientDataEN.archive"), "a");
        return game;
    }

    // ---- close, then kill ------------------------------------------------------------------------------------------

    [Fact]
    public async Task A_Game_That_Closes_Is_Not_Killed()
    {
        var g = new FakeGame(closesWhenAsked: true);
        var outcome = await GameStopper.StopAsync(g, TimeSpan.FromSeconds(5), TimeSpan.FromMilliseconds(200), (_, _) => Task.CompletedTask);
        Assert.Equal(StopOutcome.Closed, outcome);
        Assert.Equal(["close"], g.Calls);
    }

    [Fact]
    public async Task A_Game_That_Ignores_The_Close_Is_Killed_After_The_Grace_Period()
    {
        var g = new FakeGame(closesWhenAsked: false);
        TimeSpan waited = TimeSpan.Zero;
        int checksBeforeKill = -1;
        var outcome = await GameStopper.StopAsync(g, TimeSpan.FromSeconds(5), TimeSpan.FromMilliseconds(200), (t, _) =>
        {
            waited += t;
            if (g.Calls.Contains("kill") && checksBeforeKill < 0) checksBeforeKill = 0;
            return Task.CompletedTask;
        });
        Assert.Equal(StopOutcome.Killed, outcome);
        Assert.Equal(["close", "kill"], g.Calls);
        Assert.True(waited >= TimeSpan.FromSeconds(5), $"waited only {waited}");   // the kill came after the grace period
    }

    [Fact]
    public async Task Nothing_Running_Does_Nothing_And_A_Process_That_Will_Not_Die_Is_Reported()
    {
        Assert.Equal(StopOutcome.NotRunning, await GameStopper.StopAsync(null, GameStopper.Grace, GameStopper.Poll));
        var gone = new FakeGame(true) { Exited = true };
        Assert.Equal(StopOutcome.NotRunning, await GameStopper.StopAsync(gone, GameStopper.Grace, GameStopper.Poll));
        Assert.Empty(gone.Calls);

        var stuck = new StuckGame();
        Assert.Equal(StopOutcome.Stuck, await GameStopper.StopAsync(stuck, TimeSpan.FromSeconds(1), TimeSpan.FromMilliseconds(200), (_, _) => Task.CompletedTask));
    }

    sealed class StuckGame : IGameProcess
    {
        public bool HasExited => false;
        public void RequestClose() { }
        public void Kill() => throw new InvalidOperationException("access denied");
    }

    // ---- the button -------------------------------------------------------------------------------------------------

    [Fact]
    public async Task Play_Becomes_Reconnect_While_The_Game_Runs_And_Back_On_Exit()
    {
        string game = Install();
        var started = new List<FakeGame>();
        var launcher = new GameLauncherService(new LauncherConfig { GamePath = game }, (_, _) =>
        {
            var g = new FakeGame(closesWhenAsked: true);
            started.Add(g);
            return g;
        });
        var vm = new MainViewModel(new LauncherHome(_dir.Sub("home")), null, startServices: false, launcher);
        var asked = new List<string>();
        vm.Confirm = q => { asked.Add(q); return Task.FromResult(true); };

        Assert.Equal("PLAY", vm.PlayLabel);
        Assert.False(vm.GameRunning);

        await vm.PlayCommand.ExecuteAsync(null);
        Assert.Single(started);
        Assert.True(vm.GameRunning);
        Assert.Equal("RECONNECT", vm.PlayLabel);
        Assert.Empty(asked);   // the first press just plays

        // the game exits by itself (a disconnect, a crash, the player closing it): Play is Play again
        started[0].Exited = true;
        vm.RefreshGameState();
        Assert.False(vm.GameRunning);
        Assert.Equal("PLAY", vm.PlayLabel);
        Assert.Contains("Play starts it again", vm.PlayStatus);
    }

    [Fact]
    public async Task Reconnect_Asks_Closes_The_Game_And_Starts_A_New_One()
    {
        string game = Install();
        var started = new List<FakeGame>();
        var lines = new List<string>();
        var launcher = new GameLauncherService(new LauncherConfig { GamePath = game }, (_, args) =>
        {
            lines.Add(args);
            var g = new FakeGame(closesWhenAsked: false);
            started.Add(g);
            return g;
        });
        var vm = new MainViewModel(new LauncherHome(_dir.Sub("home")), null, startServices: false, launcher);
        string? question = null;
        bool answer = true;
        vm.Confirm = q => { question = q; return Task.FromResult(answer); };

        await vm.PlayCommand.ExecuteAsync(null);

        // No: nothing is closed or started
        answer = false;
        await vm.PlayCommand.ExecuteAsync(null);
        Assert.Equal("Close the game and reconnect?", question);
        Assert.Empty(started[0].Calls);
        Assert.Single(started);

        // Yes: the old game is closed (it ignores that, so it is killed) and a new one starts
        answer = true;
        await vm.PlayCommand.ExecuteAsync(null);
        Assert.Equal(["close", "kill"], started[0].Calls);
        Assert.Equal(2, started.Count);
        Assert.False(started[1].Exited);
        Assert.True(vm.GameRunning);
    }

    // ---- the new login ----------------------------------------------------------------------------------------------

    [Fact]
    public async Task Every_Launch_Requests_A_New_One_Time_Login()
    {
        string game = Install();
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", "correct horse 1");
        var profile = ServerProfiles.OnHost("t", "Test", "127.0.0.1") with { AuthApiUrl = srv.Url };
        var home = new LauncherHome(_dir.Sub("home"));
        var account = new AccountService(profile, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.True((await account.SignInAsync("one@example.invalid", "correct horse 1", remember: false)).Ok);

        var lines = new List<string>();
        var games = new List<FakeGame>();
        var launcher = new GameLauncherService(new LauncherConfig { GamePath = game }, (_, args) =>
        {
            lines.Add(args);
            var g = new FakeGame(closesWhenAsked: true);
            games.Add(g);
            return g;
        });

        Assert.True((await launcher.LaunchAsync(account)).LoggedIn);
        Assert.True(launcher.GameRunning);
        int tokensBefore = srv.Requests.Count(r => r.Path.Contains("launch"));

        // Reconnect = stop, then the same launch as Play
        Assert.Equal(StopOutcome.Closed, await launcher.StopGameAsync());
        Assert.False(launcher.GameRunning);
        Assert.True((await launcher.LaunchAsync(account)).LoggedIn);
        Assert.True(srv.Requests.Count(r => r.Path.Contains("launch")) > tokensBefore);   // a fresh request, not a reused token

        string Password(string line) => System.Text.RegularExpressions.Regex.Match(line, @"/password (\S+)").Groups[1].Value;
        Assert.Equal(2, lines.Count);
        Assert.NotEqual(Password(lines[0]), Password(lines[1]));
        Assert.All(lines, l => Assert.Contains("/lang en", l));
    }
}
