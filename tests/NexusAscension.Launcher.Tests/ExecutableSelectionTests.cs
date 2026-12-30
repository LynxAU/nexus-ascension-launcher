using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public sealed class ExecutableSelectionTests : IDisposable
{
    readonly TempDir dir = new();
    readonly string game;
    readonly string stock;
    readonly ConfigStore store;

    public ExecutableSelectionTests()
    {
        game = dir.Sub(Path.Combine("prefix", "drive_c", "My Game"));
        stock = Path.Combine(Directory.CreateDirectory(Path.Combine(game, "Client64")).FullName, "WildStar64.exe");
        File.WriteAllText(stock, "");
        File.WriteAllText(Path.Combine(game, GameInstall.ShimExe), "");
        Directory.CreateDirectory(Path.Combine(game, "Patch"));
        foreach (string ext in new[] { "index", "archive" })
            File.WriteAllText(Path.Combine(game, "Patch", $"ClientDataEN.{ext}"), "");
        store = new ConfigStore(new LauncherHome(dir.Sub("home")));
        store.Save(new LauncherConfig { GamePath = game });
    }

    public void Dispose() => dir.Dispose();

    SettingsViewModel Open() => new(store.Load(), store, ServerProfiles.Local, null, "", _ => Task.CompletedTask, null);

    [Theory]
    [InlineData("Client64", "Custom Client.exe")]
    [InlineData("", "openstar.exe")]
    [InlineData("Dev build", "Custom Client.exe")]
    public async Task Explicit_exe_survives_save_and_play_without_a_login_and_folder_restores_stock(string subdir, string file)
    {
        string custom = Path.Combine(Directory.CreateDirectory(Path.Combine(game, subdir)).FullName, file);
        File.WriteAllText(custom, "");
        var settings = Open();
        settings.GamePath = custom;
        Assert.True(settings.PathOk, settings.PathStatus);
        Assert.Contains(file, settings.PathStatus);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(settings.SaveError);
        Assert.Equal(custom, Open().GamePath);
        Assert.Equal(game, store.Load().GamePath);

        using var auth = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", "test pass 123");
        var profile = ServerProfiles.Local with { AuthApiUrl = auth.Url };
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(profile, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.True((await account.SignInAsync("Probe_One", "test pass 123", remember: false)).Ok);
        int count = auth.Requests.Count;
        var starts = new List<(string Exe, string Args)>();
        GameLauncherService Launcher() => new(store.Load(), (exe, args) => { starts.Add((exe, args)); return null; })
        {
            UserAddonDirsOverride = []
        };
        LaunchResult result = await Launcher().LaunchAsync(account);
        Assert.True(result.Started, result.Warning);
        Assert.False(result.LoggedIn);
        Assert.Equal(count, auth.Requests.Count);
        var start = Assert.Single(starts);
        Assert.Equal(custom, start.Exe);
        Assert.Empty(start.Args);
        Assert.False(File.Exists(Path.Combine(game, LaunchIni.FileName)));
        Assert.False(Directory.Exists(Path.Combine(game, "Addons")));

        File.Delete(custom);
        Assert.False((await Launcher().LaunchAsync(account)).Started);
        Assert.Single(starts);
        Assert.Equal(count, auth.Requests.Count);
        settings = Open();
        Assert.True(settings.PathBad);
        settings.GamePath = game;
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Equal(game, Open().GamePath);
        Assert.True((await Launcher().LaunchAsync(account)).LoggedIn);
        Assert.Equal(stock, starts[1].Exe);
    }

    [Fact]
    public async Task Selection_works_without_a_stock_binary_and_picking_the_stock_file_resets_it()
    {
        string custom = Path.Combine(game, "Client64", "Development.EXE");
        File.Move(stock, custom);
        var settings = Open();
        settings.GamePath = $" \"{custom}\" ";
        Assert.True(settings.PathOk, settings.PathStatus);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Equal(custom, store.Load().CustomClientExe);
        Assert.False(settings.HasLanguages);
        File.Move(custom, stock);
        settings = Open();
        settings.GamePath = stock;
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(store.Load().CustomClientExe);
        Assert.Equal(game, Open().GamePath);
    }

    [Fact]
    public async Task Missing_selection_and_shim_are_rejected_even_next_to_a_working_install()
    {
        foreach (string file in new[] { "missing.exe", GameInstall.ShimExe })
        {
            var settings = Open();
            settings.GamePath = Path.Combine(game, file);
            Assert.True(settings.PathBad);
            await settings.SaveCommand.ExecuteAsync(null);
            Assert.NotNull(settings.SaveError);
            Assert.Null(store.Load().CustomClientExe);
        }
    }

    [Fact]
    public async Task Standalone_Openstar_uses_its_own_directory_and_configuration()
    {
        string folder = dir.Sub(Path.Combine("Other prefix", "drive_c", "Openstar Build"));
        string custom = Path.Combine(folder, "Openstar.EXE");
        File.WriteAllText(custom, "");
        string toml = Path.Combine(Directory.CreateDirectory(Path.Combine(folder, "config")).FullName, "client.toml");
        const string original = "host = \"localhost\"\n# user settings";
        File.WriteAllText(toml, original);
        var settings = Open();
        settings.GamePath = custom;
        Assert.True(settings.PathOk, settings.PathStatus);
        Assert.False(settings.CanRepair);
        Assert.True(settings.CustomClient);
        settings.SelectedProfile = ServerProfiles.Public;
        Assert.Contains("config/client.toml", settings.CustomHint);
        Assert.Contains($"host = \"{ServerProfiles.Public.LoginHost}\"\nport = 23115\nsts_port = 6600", settings.CustomHint);
        settings.SelectedProfile = ServerProfiles.Local with { LoginPort = 24321, StsPort = 7777 };
        Assert.Contains("port = 24321\nsts_port = 7777", settings.CustomHint);
        Assert.DoesNotContain(ServerProfiles.Public.LoginHost, settings.CustomHint);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(settings.SaveError);
        var config = store.Load();
        Assert.Equal(custom, config.CustomClientExe);
        Assert.Equal(game, config.GamePath);
        var service = new GameLauncherService(config);
        var windows = service.CustomStartInfo(custom, windows: true);
        Assert.Equal(custom, windows.FileName);
        Assert.Equal(folder, windows.WorkingDirectory);
        Assert.False(windows.UseShellExecute);
        Assert.Empty(windows.ArgumentList);
        Assert.Empty(windows.Arguments);
        var linux = service.CustomStartInfo(custom, windows: false);
        Assert.Equal("python3", linux.FileName);
        Assert.Equal(new[] { config.UmuRunPath, custom }, linux.ArgumentList);
        Assert.Equal(folder, linux.WorkingDirectory);
        if (!OperatingSystem.IsWindows())
            Assert.Equal(Path.Combine(dir.Path, "Other prefix"), linux.Environment["WINEPREFIX"]);
        Assert.Equal(original, File.ReadAllText(toml));
    }

    [Fact]
    public async Task Openstar_with_an_external_data_path_needs_no_stock_install_or_shim()
    {
        string custom = Path.Combine(dir.Sub("Standalone"), "openstar.exe");
        File.WriteAllText(custom, "");
        store.Save(new LauncherConfig());
        var settings = Open();
        settings.GamePath = custom;
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(settings.SaveError);
        Assert.Equal(custom, Open().GamePath);
        Assert.Null(new GameLauncherService(store.Load()).InstallProblem);
    }
}
