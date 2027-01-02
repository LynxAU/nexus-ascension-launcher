using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public sealed class SteamInstallTests : IDisposable
{
    readonly TempDir dir = new();
    readonly string game;
    readonly string wrapper;
    readonly ConfigStore store;

    public SteamInstallTests()
    {
        game = dir.Sub(Path.Combine("Steam Library", "steamapps", "common", "WildStar"));
        wrapper = Path.Combine(game, "Steam_WildStar.exe");
        File.WriteAllText(wrapper, "");
        File.WriteAllText(Path.Combine(game, "SteamInstallScript.vdf"), "");
        Directory.CreateDirectory(Path.Combine(game, "Patch"));
        File.WriteAllText(Path.Combine(game, "Patch", "CoreData.archive"), "");
        store = new ConfigStore(new LauncherHome(dir.Sub("home")));
    }

    public void Dispose() => dir.Dispose();

    SettingsViewModel Open() => new(store.Load(), store, ServerProfiles.Local, null, "", _ => Task.CompletedTask, null);

    static string Complete(string folder)
    {
        string exe = Path.Combine(Directory.CreateDirectory(Path.Combine(folder, "Client64")).FullName, "WildStar64.exe");
        File.WriteAllText(exe, "");
        File.WriteAllText(Path.Combine(folder, GameInstall.ShimExe), "");
        Directory.CreateDirectory(Path.Combine(folder, "Patch"));
        foreach (string name in new[] { "ClientData", "ClientDataEN" })
        foreach (string extension in new[] { "index", "archive" })
            File.WriteAllText(Path.Combine(folder, "Patch", $"{name}.{extension}"), "");
        return exe;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Depot_only_explains_missing_files_and_preserves_previous_selection(bool pickExe)
    {
        string previous = dir.Sub("previous");
        Complete(previous);
        store.Save(new LauncherConfig { GamePath = previous });
        var settings = Open();
        settings.GamePath = pickExe ? wrapper : game;
        Assert.False(settings.CustomClient);
        Assert.True(settings.PathBad);
        Assert.Contains("Steam", settings.PathStatus);
        Assert.Contains("16042", settings.PathStatus);
        Assert.Contains("WildStar64.exe", settings.PathStatus);
        Assert.False(settings.CanRepair);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.NotNull(settings.SaveError);
        Assert.Equal(previous, store.Load().GamePath);
    }

    [Fact]
    public async Task Previously_saved_wrapper_cannot_run_as_a_custom_client()
    {
        store.Save(new LauncherConfig { GamePath = game, CustomClientExe = wrapper });
        var service = new GameLauncherService(store.Load(), (_, _) => throw new Exception("Started Steam wrapper"));
        var result = await service.LaunchAsync(null!);
        Assert.False(result.Started);
        Assert.Contains("Steam", result.Warning);
        Assert.False(Directory.Exists(Path.Combine(game, "Addons")));
    }

    [Theory]
    [InlineData("Steam_WildStar.exe")]
    [InlineData("WildStar.exe")]
    public async Task Choosing_wrapper_beside_complete_install_launches_stock_client_with_server_arguments(string file)
    {
        string exe = Complete(game);
        var settings = Open();
        string selected = Path.Combine(game, file);
        File.WriteAllText(selected, "");
        settings.GamePath = selected;
        Assert.True(settings.PathOk, settings.PathStatus);
        Assert.False(settings.CustomClient);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(settings.SaveError);
        Assert.Null(store.Load().CustomClientExe);
        Assert.Equal(game, store.Load().GamePath);

        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ServerProfiles.Local, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        var starts = new List<(string Exe, string Args)>();
        var launcher = new GameLauncherService(store.Load(), (file, args) => { starts.Add((file, args)); return null; })
            { UserAddonDirsOverride = [] };
        Assert.True((await launcher.LaunchAsync(account)).Started);
        var start = Assert.Single(starts);
        Assert.Equal(exe, start.Exe);
        Assert.StartsWith("/auth ", start.Args);
    }

    [Theory]
    [InlineData("ClientData.index")]
    [InlineData("ClientData.archive")]
    [InlineData("ClientDataEN.index")]
    [InlineData("ClientDataEN.archive")]
    public async Task Partial_copy_fails_before_login_or_process_start(string missing)
    {
        Complete(game);
        File.Delete(Path.Combine(game, "Patch", missing));
        var service = new GameLauncherService(new LauncherConfig { GamePath = game },
            (_, _) => throw new Exception("Launched incomplete install"));
        Assert.False((await service.LaunchAsync(null!)).Started);
        Assert.Contains("Incomplete Steam", service.InstallProblem);
    }

    [Fact]
    public void Scan_finds_complete_secondary_library_ahead_of_a_bootstrap()
    {
        string root = dir.Sub("Steam Library");
        Assert.Equal(game, GameInstall.FindClient(SteamInstall.Libraries(root)));
        string other = dir.Sub("Other Drive");
        string complete = Path.Combine(other, "steamapps", "common", "WildStar");
        Complete(complete);
        string encoded = other.Replace(@"\", @"\\");
        File.WriteAllLines(Path.Combine(root, "steamapps", "libraryfolders.vdf"), [
            "\"libraryfolders\"", "{", "\"0\"", "{", "\"path\" \"relative\"", "}",
            "\"1\"", "{", "\"path\" \"//remote/share\"", "}",
            "\"2\"", "{", $"\t\"path\"\t\t\"{encoded}\"", "}", "}"]);
        Assert.Equal(new[] { game, complete }, SteamInstall.Libraries(root));
        Assert.Equal(complete, GameInstall.FindClient(SteamInstall.Libraries(root)));
    }

    [Fact]
    public void Scan_skips_an_abandoned_client_without_languages_for_a_full_steam_install()
    {
        string abandoned = dir.Sub("unpacked");
        Complete(abandoned);
        File.Delete(Path.Combine(abandoned, "Patch", "ClientDataEN.index"));
        Complete(game);
        Assert.Equal(game, GameInstall.FindClient([abandoned, game]));
    }

    [Fact]
    public async Task Previously_saved_steam_selection_needs_confirmation_before_automatic_login()
    {
        Complete(game);
        store.Save(new LauncherConfig { GamePath = game, CustomClientExe = wrapper });
        var service = new GameLauncherService(store.Load(), (_, _) => throw new Exception("Unexpected start"));
        Assert.False((await service.LaunchAsync(null!)).Started);
        var settings = Open();
        Assert.True(settings.PathOk);
        await settings.SaveCommand.ExecuteAsync(null);
        Assert.Null(settings.SaveError);
        Assert.Null(store.Load().CustomClientExe);
        Assert.Null(new GameLauncherService(store.Load()).InstallProblem);
    }

    [Fact]
    public void An_explicit_custom_client_can_still_use_the_same_folder()
    {
        string alternate = Path.Combine(game, "OtherClient.exe");
        File.WriteAllText(alternate, "");
        var settings = Open();
        settings.GamePath = alternate;
        Assert.True(settings.CustomClient);
        Assert.True(settings.PathOk, settings.PathStatus);
    }

    [Theory]
    [InlineData("Client64.index")]
    [InlineData("Patch.index")]
    public void Obsolete_manifest_is_reported_and_skipped_by_scan(string file)
    {
        Complete(game);
        string index = Path.Combine(game, "Patch", file);
        File.WriteAllBytes(index, PatchIndexTimestampsTests.BuildIndex([], [], 15999));
        Assert.Contains("15999", GameInstall.Problem(game));
        string other = dir.Sub("Good copy");
        Complete(other);
        Assert.Equal(other, GameInstall.FindClient([game, other]));
        File.WriteAllBytes(index, PatchIndexTimestampsTests.BuildIndex([], [], 16042));
        Assert.Null(GameInstall.Problem(game));
    }

    [Fact]
    public void Malformed_client_manifest_falls_back_to_patch_index()
    {
        Complete(game);
        File.WriteAllBytes(Path.Combine(game, "Patch", "Client64.index"), [1, 2, 3]);
        File.WriteAllBytes(Path.Combine(game, "Patch", "Patch.index"), PatchIndexTimestampsTests.BuildIndex([], [], 15901));
        Assert.Contains("15901", GameInstall.Problem(game));
    }

    [Fact]
    public void Version_resource_must_have_fixed_info_and_a_complete_value()
    {
        byte[] resource = new byte[92];
        resource[2] = 52;
        System.Text.Encoding.Unicode.GetBytes("VS_VERSION_INFO\0").CopyTo(resource, 6);
        Assert.Null(ClientBuild.ResourceBuild(resource));
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(resource.AsSpan(40), 0xFEEF04BD);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(resource.AsSpan(52), 16042);
        Assert.Equal(16042u, ClientBuild.ResourceBuild(resource));
        Assert.Null(ClientBuild.ResourceBuild(resource.AsSpan(0, 91)));
    }

    [Fact]
    public void Proton_library_uses_host_drive_only_outside_the_prefix()
    {
        Assert.Equal(@"Z:\Games\Steam Library\steamapps\common\WildStar",
            LaunchIni.WindowsPath("/Games/Steam Library/steamapps/common/WildStar"));
        Assert.Equal(@"C:\Steam\steamapps\common\WildStar",
            LaunchIni.WindowsPath("/p/drive_c/Steam/steamapps/common/WildStar"));
        Assert.Null(LaunchIni.WindowsPath("/Games\n/steamapps/common/WildStar"));
    }

    [Fact]
    public void Remove_stale_steam_switches_without_changing_other_arguments()
    {
        string args = ClientCommandLine.Build(ServerProfiles.Local, null, "/STEAM /auth old -steam /authNc old /lang de /steamExtra /steam");
        Assert.StartsWith("/auth ", args);
        Assert.EndsWith(" /lang de /steamExtra", args);
        Assert.DoesNotContain("-steam", args);
        Assert.Equal(ClientCommandLine.Default(ServerProfiles.Local),
            ClientCommandLine.Build(ServerProfiles.Local, null, "/steam"));
    }
}
