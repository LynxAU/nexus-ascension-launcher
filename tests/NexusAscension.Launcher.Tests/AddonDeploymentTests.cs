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

    [Theory]
    [InlineData("NexusHousing")]
    [InlineData("NexusUIFixes")]
    public void Retired_Addons_Are_Parked_Once_And_Never_Recopied(string name)
    {
        Bundle(source, "NexusBugReport");
        Bundle(source, name); // old launcher files left in place
        string toc = $"<Addon Author='Nexus Ascension' Name='{name}'><Script Name='{name}.lua'/></Addon>";
        foreach (string root in new[] { service.GameAddonsDir, roaming })
        {
            Bundle(root, name);
            File.WriteAllText(Path.Combine(root, name, "toc.xml"), toc);
        }
        File.WriteAllText(Path.Combine(roaming, name, "toc.xml.nexus-disabled"), "prior backup");
        for (int i = 0; i < 2; i++)
        {
            var result = service.DeployAddons();
            Assert.Null(result.Warning);
            Assert.Equal(["NexusBugReport"], result.Addons);
            foreach (string root in new[] { service.GameAddonsDir, roaming })
            {
                Assert.False(File.Exists(Path.Combine(root, name, "toc.xml")));
                Assert.Equal("original", File.ReadAllText(Path.Combine(root, name, name + ".lua")));
            }
            Assert.Equal(toc, File.ReadAllText(Path.Combine(service.GameAddonsDir, name, "toc.xml.nexus-disabled")));
            Assert.Equal("prior backup", File.ReadAllText(Path.Combine(roaming, name, "toc.xml.nexus-disabled")));
            Assert.Equal(toc, File.ReadAllText(Path.Combine(roaming, name, "toc.xml.nexus-retired")));
        }
    }

    [Fact]
    public void In_Place_Upgrade_Parks_The_Old_Manifest_With_No_Fresh_Bundle()
    {
        const string name = "NexusHousing";
        string root = service.GameAddonsDir;
        Bundle(root, name);
        File.WriteAllText(Path.Combine(root, name, "toc.xml"),
            "<Addon Author='Nexus Ascension' Name='NexusHousing'><Script Name='NexusHousing.lua'/></Addon>");
        var result = Launcher(root).DeployAddons();
        Assert.Empty(result.Addons);
        Assert.False(File.Exists(Path.Combine(root, name, "toc.xml")));
        Assert.True(File.Exists(Path.Combine(root, name, "toc.xml.nexus-disabled")));
        Assert.False(Directory.Exists(Path.Combine(roaming, name)));
    }

    [Fact]
    public void Retirement_Leaves_Unrelated_Or_Unreadable_Manifests_Alone()
    {
        Bundle(source, "NexusGuide");
        Bundle(service.GameAddonsDir, "NexusHousing");
        Bundle(roaming, "NexusUIFixes");
        string broken = Path.Combine(roaming, "NexusUIFixes", "toc.xml");
        File.WriteAllText(broken, "<broken");
        Assert.Null(service.DeployAddons().Warning);
        Assert.Equal("<Addon/>", File.ReadAllText(Path.Combine(service.GameAddonsDir, "NexusHousing", "toc.xml")));
        Assert.Equal("<broken", File.ReadAllText(broken));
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
        Assert.True(Directory.Exists(Path.Combine(source, "addons")));
        Assert.True(File.Exists(Path.Combine(source, "addons", "AutoEnter", "toc.xml")));
        foreach (string root in new[] { service.GameAddonsDir, roaming })
        {
            Assert.True(File.Exists(Path.Combine(root, "AutoEnter", "AutoEnter.lua")));
            Assert.False(Directory.Exists(Path.Combine(root, "addons")));
        }
    }

    [Fact]
    public void Duplicate_Nested_Addons_Wrapper_Is_Cleaned_Up_While_Preserving_Real_Addons()
    {
        Bundle(source, "AutoEnter");
        Bundle(source, "NexusBugReport");
        Bundle(Path.Combine(source, "addons"), "AutoEnter");
        Bundle(Path.Combine(source, "addons"), "NexusBugReport");

        var result = service.DeployAddons();

        Assert.Null(result.Warning);
        Assert.False(Directory.Exists(Path.Combine(source, "addons")));
        Assert.True(File.Exists(Path.Combine(source, "AutoEnter", "toc.xml")));
        Assert.True(File.Exists(Path.Combine(source, "NexusBugReport", "toc.xml")));
        foreach (string root in new[] { service.GameAddonsDir, roaming })
        {
            Assert.True(File.Exists(Path.Combine(root, "AutoEnter", "AutoEnter.lua")));
            Assert.True(File.Exists(Path.Combine(root, "NexusBugReport", "NexusBugReport.lua")));
            Assert.False(Directory.Exists(Path.Combine(root, "addons")));
        }
    }

    [Fact]
    public void Unrelated_Or_Real_Addon_Named_Addons_Is_Not_Deleted()
    {
        Bundle(source, "AutoEnter");
        string nested = Directory.CreateDirectory(Path.Combine(source, "addons")).FullName;
        string userFile = Path.Combine(nested, "notes.txt");
        File.WriteAllText(userFile, "keep");

        Assert.Null(service.DeployAddons().Warning);
        Assert.True(File.Exists(userFile));

        // Even if an AutoEnter subfolder exists inside, a folder with its own toc.xml is treated as a real addon.
        Bundle(nested, "AutoEnter");
        File.WriteAllText(Path.Combine(nested, "toc.xml"), "<Addon/>");

        Assert.Null(service.DeployAddons().Warning);
        Assert.True(Directory.Exists(nested));
        Assert.True(File.Exists(userFile));
    }

    [Fact]
    public void Duplicate_Nested_Addons_Symlink_Is_Not_Deleted()
    {
        if (OperatingSystem.IsWindows())
            return;

        Bundle(source, "AutoEnter");
        string external = dir.Sub("external-addons");
        string targetFile = Bundle(external, "AutoEnter");
        Directory.CreateSymbolicLink(Path.Combine(source, "addons"), external);

        Assert.Null(service.DeployAddons().Warning);
        Assert.True(Directory.Exists(Path.Combine(source, "addons")));
        Assert.True(File.Exists(targetFile));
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

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void Switches_Survive_Repeated_Deploys_And_Restore_Without_Losing_User_Files(bool inPlace)
    {
        string root = inPlace ? service.GameAddonsDir : source;
        var launcher = Launcher(root);
        foreach (var name in GameLauncherService.SwitchableAddons)
            Bundle(root, name);
        Bundle(root, "NexusGamepad");
        Assert.Null(launcher.DeployAddons().Warning);
        var custom = Path.Combine(roaming, "NexusGuide", "custom.txt");
        File.WriteAllText(custom, "keep");
        config.DisabledAddons = [.. GameLauncherService.SwitchableAddons];
        for (int run = 0; run < 2; run++)
        {
            var result = launcher.DeployAddons();
            Assert.Null(result.Warning);
            Assert.Empty(result.Addons);
            foreach (var folder in new[] { service.GameAddonsDir, roaming })
                foreach (var name in config.DisabledAddons)
                    Assert.False(File.Exists(Path.Combine(folder, name, "toc.xml")));
        }
        if (!inPlace) Assert.True(File.Exists(Path.Combine(source, "AutoEnter", "toc.xml")));
        config.DisabledAddons.Clear();
        Assert.Equal(3, launcher.DeployAddons().Addons.Length);
        foreach (var folder in new[] { service.GameAddonsDir, roaming })
            foreach (var name in GameLauncherService.SwitchableAddons)
                Assert.True(File.Exists(Path.Combine(folder, name, "toc.xml")));
        Assert.Equal("keep", File.ReadAllText(custom));
    }

    [Fact]
    public void Only_Explicit_Bundle_Names_Are_Managed()
    {
        Bundle(source, "NexusGuide");
        Bundle(source, "AutoEnter");
        Bundle(roaming, "UserAddon");
        Assert.Null(service.DeployAddons().Warning);
        config.DisabledAddons = ["nexusguide", "UserAddon"];
        Assert.Equal(["AutoEnter"], service.DeployAddons().Addons);
        Assert.False(File.Exists(Path.Combine(roaming, "NexusGuide", "toc.xml")));
        Assert.True(File.Exists(Path.Combine(roaming, "UserAddon", "toc.xml")));
    }

    [Fact]
    public async Task Addon_Changes_Roundtrip_And_Preserve_Other_Settings()
    {
        var store = new ConfigStore(new LauncherHome(dir.Sub("prefs")));
        config.AutoAttachBugScreenshots = false;
        var prefs = new SettingsViewModel(config, store, config.ActiveProfile(), null, "test", _ => Task.CompletedTask, null);
        Assert.Equal(3, prefs.EnabledCount);
        prefs.GamepadEnabled = true;
        prefs.NexusGuide = prefs.AutoEnter = false;
        Assert.Equal(2, prefs.EnabledCount);
        Assert.True(prefs.Modified);
        await prefs.SaveCommand.ExecuteAsync(null);
        Assert.Null(prefs.SaveError);
        Assert.False(prefs.Modified);
        LauncherConfig restored = store.Load();
        Assert.Equal(["AutoEnter", "NexusGuide"], restored.DisabledAddons);
        Assert.True(restored.Gamepad.Enabled);
        Assert.False(restored.AutoAttachBugScreenshots);
    }

    [Fact]
    public async Task Inline_Preferences_Share_A_Draft_And_Can_Be_Discarded()
    {
        var vm = MainViewModel.CreatePreview(dir.Sub("view"));
        vm.SelectTabCommand.Execute("addons");
        Assert.True(vm.IsAddonsTab);
        var prefs = vm.Preferences!;
        prefs.GamepadEnabled = true;
        prefs.NexusGuide = false;
        vm.OpenSettings();
        Assert.True(vm.IsSettingsTab);
        Assert.Same(prefs, vm.Preferences);
        Assert.True(vm.Preferences!.GamepadEnabled);
        prefs.ChooseSectionCommand.Execute("controls");
        vm.ResetPreferencesCommand.Execute(null);
        Assert.True(vm.Preferences!.IsControls);
        Assert.True(vm.Preferences.NexusGuide);
        Assert.False(vm.Preferences!.GamepadEnabled);
        vm.Preferences.AutoEnter = false;
        await vm.Preferences.SaveCommand.ExecuteAsync(null);
        Assert.Equal(["AutoEnter"], vm.Config.DisabledAddons);
    }

    [Fact]
    public void Gamepad_Off_On_Retains_Local_Files()
    {
        Bundle(source, "NexusGamepad");
        config.Gamepad.Enabled = true;
        Assert.Null(service.DeployAddons().Warning);
        var custom = Path.Combine(roaming, "NexusGamepad", "custom.txt");
        File.WriteAllText(custom, "keep");
        config.Gamepad.Enabled = false;
        Assert.Null(service.DeployAddons().Warning);
        Assert.Empty(Directory.GetFiles(roaming, "toc.xml", SearchOption.AllDirectories));
        config.Gamepad.Enabled = true;
        Assert.Null(service.DeployAddons().Warning);
        Assert.True(File.Exists(Path.Combine(roaming, "NexusGamepad", "toc.xml")));
        Assert.Equal("keep", File.ReadAllText(custom));
    }

    public void Dispose() => dir.Dispose();
}
