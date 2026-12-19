using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public sealed class AddonDeploymentTests : IDisposable
{
    readonly TempDir dir = new();
    readonly LauncherConfig config;
    readonly string roaming;
    readonly string source;
    readonly GameLauncherService service;

    public AddonDeploymentTests()
    {
        config = new() { GamePath = dir.Sub("game") };
        File.WriteAllText(Path.Combine(dir.Sub("game/Client64"), "WildStar64.exe"), "");
        roaming = dir.Sub("user");
        source = dir.Sub("launcher/addons");
        service = Launcher(source);
    }

    GameLauncherService Launcher(string root) => new(config)
    {
        AddonSourceOverride = root, UserAddonDirsOverride = [roaming],
    };

    static string Bundle(string root, string name)
    {
        string folder = Directory.CreateDirectory(Path.Combine(root, name)).FullName;
        File.WriteAllText(Path.Combine(folder, "toc.xml"), "<Addon/>");
        string file = Path.Combine(folder, name + ".lua");
        File.WriteAllText(file, "original");
        return file;
    }

    [Fact]
    public void Reconnect_Leaves_Matching_Files_And_Generated_Settings_Untouched()
    {
        Bundle(source, "AutoEnter");
        Bundle(source, "NexusGamepad");
        File.WriteAllText(Path.Combine(source, "NexusGamepad", "NexusGamepadSettings.lua"), "shipped default");
        config.Gamepad.Enabled = true;
        Assert.Null(service.DeployAddons().Warning);
        string file = Path.Combine(service.GameAddonsDir, "AutoEnter", "AutoEnter.lua");
        string settings = Path.Combine(roaming, "NexusGamepad", "NexusGamepadSettings.lua");
        File.SetLastWriteTimeUtc(file, DateTime.UnixEpoch);
        File.SetLastWriteTimeUtc(settings, DateTime.UnixEpoch);
        using var held = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read);
        using var generated = File.Open(settings, FileMode.Open, FileAccess.Read, FileShare.Read);
        var result = service.DeployAddons();
        Assert.Null(result.Warning);
        Assert.Equal(0, result.Files);
        Assert.Equal(DateTime.UnixEpoch, File.GetLastWriteTimeUtc(file));
        Assert.Equal(DateTime.UnixEpoch, File.GetLastWriteTimeUtc(settings));
    }

    [Fact]
    public void Exclusive_Lock_Defers_One_File_And_Retries_On_Next_Play()
    {
        string original = Bundle(source, "AutoEnter");
        Assert.Null(service.DeployAddons().Warning);
        string file = Path.Combine(service.GameAddonsDir, "AutoEnter", "AutoEnter.lua");
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.Null(service.DeployAddons().Warning);
            File.WriteAllText(original, "upgraded");
            Assert.Null(service.DeployAddons().Warning);
            Assert.Equal("upgraded", File.ReadAllText(Path.Combine(roaming, "AutoEnter", "AutoEnter.lua")));
        }
        Assert.Equal("original", File.ReadAllText(file));
        Assert.Null(service.DeployAddons().Warning);
        Assert.Equal("upgraded", File.ReadAllText(file));
    }

    [Fact]
    public void Wrapped_Bundle_Installs_Only_Addons_At_The_Normal_Level()
    {
        Bundle(Path.Combine(source, "addons"), "AutoEnter");
        Directory.CreateDirectory(Path.Combine(source, "other"));
        var result = service.DeployAddons();
        Assert.Null(result.Warning);
        Assert.Equal(["AutoEnter"], result.Addons);
        foreach (string root in new[] { service.GameAddonsDir, roaming })
        {
            Assert.True(File.Exists(Path.Combine(root, "AutoEnter", "AutoEnter.lua")));
            Assert.False(Directory.Exists(Path.Combine(root, "addons")));
        }
    }

    [Fact]
    public void Launcher_In_Game_Directory_Preserves_Its_Bundled_Gamepad()
    {
        string root = service.GameAddonsDir;
        string original = Bundle(root, "NexusGamepad");
        Bundle(root, "AutoEnter");
        var shared = Launcher(root);
        Assert.Null(shared.DeployAddons().Warning);
        Assert.True(File.Exists(original));
        Assert.False(Directory.Exists(Path.Combine(roaming, "NexusGamepad")));
        Assert.Contains("enabled = false", File.ReadAllText(Path.Combine(root, "NexusGamepad", "NexusGamepadSettings.lua")));
        config.Gamepad.Enabled = true;
        Assert.Null(shared.DeployAddons().Warning);
        Assert.Contains("enabled = true", File.ReadAllText(Path.Combine(roaming, "NexusGamepad", "NexusGamepadSettings.lua")));
    }

    [Fact]
    public void First_Install_Still_Reports_Real_Errors()
    {
        Bundle(source, "AutoEnter");
        File.WriteAllText(service.GameAddonsDir, "blocked");
        Assert.Contains("Addon install failed", service.DeployAddons().Warning);
    }

    [Fact]
    public void Footer_Uses_The_Running_Assembly_Version()
    {
        var vm = MainViewModel.CreatePreview(dir.Sub("preview"));
        Assert.Equal($"Launcher v{typeof(MainViewModel).Assembly.GetName().Version!.ToString(3)}", vm.LauncherVersion);
    }

    public void Dispose() => dir.Dispose();
}
