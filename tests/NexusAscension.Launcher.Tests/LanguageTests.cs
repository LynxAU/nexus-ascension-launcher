using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>The game language setting: which languages an install holds, which one starts, and the /lang flag.</summary>
public class LanguageTests : IDisposable
{
    readonly string _game = Path.Combine(Path.GetTempPath(), "na-lang-" + Guid.NewGuid().ToString("N"));

    public LanguageTests() => Directory.CreateDirectory(Path.Combine(_game, "Patch"));

    public void Dispose()
    {
        try { Directory.Delete(_game, true); } catch (IOException) { }
    }

    void Pack(string name, bool index = true, bool archive = true)
    {
        if (index) File.WriteAllText(Path.Combine(_game, "Patch", name + ".index"), "i");
        if (archive) File.WriteAllText(Path.Combine(_game, "Patch", name + ".archive"), "a");
    }

    [Fact]
    public void Detects_Only_Languages_With_Index_And_Archive()
    {
        Pack("ClientDataEN");
        Pack("ClientDataDE", archive: false);   // a stray index is not an install
        Pack("ClientDataFR");
        Assert.Equal(["en", "fr"], GameLanguage.Installed(_game).Select(l => l.Code));
    }

    [Fact]
    public void Detection_Ignores_File_Name_Case_And_Missing_Folders()
    {
        File.WriteAllText(Path.Combine(_game, "Patch", "clientdatade.INDEX"), "i");
        File.WriteAllText(Path.Combine(_game, "Patch", "ClientDataDE.Archive"), "a");
        Assert.Equal(["de"], GameLanguage.Installed(_game).Select(l => l.Code));
        Assert.Empty(GameLanguage.Installed(Path.Combine(_game, "nope")));
        Assert.Empty(GameLanguage.Installed(""));
        Assert.Empty(GameLanguage.Installed(null));
    }

    [Fact]
    public void Resolve_Prefers_Saved_Then_English_Then_First()
    {
        IReadOnlyList<GameLanguage> all = [GameLanguage.English, GameLanguage.German, GameLanguage.French];
        Assert.Equal("de", GameLanguage.Resolve("de", all, out string? note).Code);
        Assert.Null(note);
        Assert.Equal("en", GameLanguage.Resolve(null, all, out note).Code);   // nothing saved: English, no note
        Assert.Null(note);
        Assert.Equal("en", GameLanguage.Resolve("xx", all, out note).Code);

        IReadOnlyList<GameLanguage> noEnglish = [GameLanguage.German, GameLanguage.French];
        Assert.Equal("de", GameLanguage.Resolve("en", noEnglish, out note).Code);
        Assert.Contains("English", note);
        Assert.Contains("Deutsch", note);
        Assert.Equal("fr", GameLanguage.Resolve("FR", noEnglish, out note).Code);
    }

    [Fact]
    public void Resolve_Falls_Back_With_A_Note_When_The_Saved_Language_Is_Gone()
    {
        IReadOnlyList<GameLanguage> onlyEnglish = [GameLanguage.English];
        Assert.Equal("en", GameLanguage.Resolve("fr", onlyEnglish, out string? note).Code);
        Assert.Equal("Français isn't installed any more, so the game will start in English.", note);
    }

    [Fact]
    public void Resolve_With_Nothing_Installed_Keeps_The_Saved_Choice()
    {
        Assert.Equal("de", GameLanguage.Resolve("de", [], out string? note).Code);
        Assert.Null(note);
        Assert.Equal("en", GameLanguage.Resolve(null, [], out _).Code);
    }

    [Fact]
    public void Service_Uses_The_Install_And_The_Config()
    {
        Pack("ClientDataDE");
        Pack("ClientDataFR");
        var service = new GameLauncherService(new LauncherConfig { GamePath = _game, GameLanguage = "en" });
        Assert.Equal("de", service.ResolveLanguage(out string? note).Code);   // English is not installed
        Assert.NotNull(note);
        Assert.Equal(["de", "fr"], service.InstalledLanguages.Select(l => l.Code));
    }

    [Fact]
    public void Default_Line_Carries_The_Language()
    {
        string a = ClientCommandLine.Build(ServerProfiles.Local, null, null, "de");
        Assert.Equal("/auth 127.0.0.1 /authNc 127.0.0.1 /lang de /patcher 127.0.0.1 /SettingsKey WildStar /realmDataCenterId 9", a);
        Assert.Contains("/lang en ", ClientCommandLine.Build(ServerProfiles.Local, null));   // no language given: English
    }

    [Fact]
    public void Language_Overrides_The_Launch_Ini_Line_And_Keeps_The_Rest()
    {
        string existing = "/auth old /authNc old /lang en /patcher p.example /SettingsKey WildStar -extra 1";
        string a = ClientCommandLine.Build(ServerProfiles.Local, null, existing, "fr");
        Assert.Equal("/auth 127.0.0.1 /authNc 127.0.0.1 /lang fr /patcher p.example /SettingsKey WildStar -extra 1", a);
        // dash form
        Assert.Equal("/auth 127.0.0.1 /authNc 127.0.0.1 -lang de", ClientCommandLine.Build(ServerProfiles.Local, null, "-lang en", "de"));
    }

    [Fact]
    public void Line_Without_A_Lang_Flag_Gets_One_And_Auth_Stays_First()
    {
        string a = ClientCommandLine.Build(ServerProfiles.Local, null, "/patcher p.example", "de");
        Assert.StartsWith("/auth 127.0.0.1 ", a);
        Assert.Contains("/lang de", a);
        Assert.Single(System.Text.RegularExpressions.Regex.Matches(a, "/lang "));
    }

    [Fact]
    public void Launch_Ini_Is_Written_With_The_Language()
    {
        string game = Path.Combine(_game, "prefix", "drive_c", "Program Files (x86)", "NCSOFT", "WildStar");
        Directory.CreateDirectory(game);
        Assert.Null(LaunchIni.Write(game, "WildStar64.exe", existing => ClientCommandLine.Build(ServerProfiles.Local, null, existing, "fr")));
        string ini = File.ReadAllText(Path.Combine(game, "launch.ini"));
        Assert.Contains("/lang fr", ini);
        // a second launch with another language replaces it
        Assert.Null(LaunchIni.Write(game, "WildStar64.exe", existing => ClientCommandLine.Build(ServerProfiles.Local, null, existing, "de")));
        ini = File.ReadAllText(Path.Combine(game, "launch.ini"));
        Assert.Contains("/lang de", ini);
        Assert.DoesNotContain("/lang fr", ini);
    }

    [Fact]
    public async Task Launch_Is_Refused_When_No_Language_Archive_Exists()
    {
        Directory.CreateDirectory(Path.Combine(_game, "Client64"));
        File.WriteAllText(Path.Combine(_game, "Client64", "WildStar64.exe"), "x");
        File.WriteAllText(Path.Combine(_game, GameInstall.ShimExe), "x");
        Pack("ClientDataEN", archive: false);
        var r = await new GameLauncherService(new LauncherConfig { GamePath = _game }).LaunchAsync(null!);
        Assert.False(r.Started);
        Assert.Contains("language files", r.Warning);
    }

    [Fact]
    public void Config_Defaults_To_English()
    {
        Assert.Equal("en", new LauncherConfig().GameLanguage);
    }
}

/// <summary>The addons folder the launcher ships: each addon is complete, and the bug report addon stays within its rules.</summary>
public class AddonTests
{
    static string AddonsRoot()
    {
        for (string? d = AppContext.BaseDirectory; d is not null; d = Path.GetDirectoryName(d))
            if (Directory.Exists(Path.Combine(d, "addons", "NexusBugReport")))
                return Path.Combine(d, "addons");
        throw new DirectoryNotFoundException("addons/");
    }

    [Fact]
    public void Bug_Report_Addon_Is_Complete()
    {
        string dir = Path.Combine(AddonsRoot(), "NexusBugReport");
        foreach (string f in new[] { "toc.xml", "MouseLook.lua", "NexusBugReport.lua", "NexusBugReport.xml" })
            Assert.True(File.Exists(Path.Combine(dir, f)), f);
        string toc = File.ReadAllText(Path.Combine(dir, "toc.xml"));
        Assert.Contains("APIVersion=\"16\"", toc);
        Assert.Contains("Name=\"NexusBugReport\"", toc);
        Assert.Contains("MouseLook.lua", toc);
        Assert.Contains("NexusBugReport.lua", toc);
        Assert.Contains("NexusBugReport.xml", toc);
        System.Xml.Linq.XDocument.Load(Path.Combine(dir, "NexusBugReport.xml"));   // well-formed
    }

    [Fact]
    public void WildStar_Addon_Dirs_Resolves_Windows_And_Wine_Prefix_Skipping_Public()
    {
        string tmp = Path.Combine(Path.GetTempPath(), "na-addons-dirs-" + Guid.NewGuid().ToString("N"));
        try
        {
            string winDir = Assert.Single(GameSettings.WildStarAddonDirs(tmp, isWindows: true, @"C:\Users\Hara\AppData\Roaming"));
            Assert.Equal(Path.Combine(@"C:\Users\Hara\AppData\Roaming", "NCSOFT", "WildStar", "Addons"), winDir);

            string publicRoaming = Path.Combine(tmp, "drive_c", "users", "Public", "AppData", "Roaming");
            string steamUserRoaming = Path.Combine(tmp, "drive_c", "users", "steamuser", "AppData", "Roaming");
            string noRoamingUser = Path.Combine(tmp, "drive_c", "users", "other");
            Directory.CreateDirectory(publicRoaming);
            Directory.CreateDirectory(steamUserRoaming);
            Directory.CreateDirectory(noRoamingUser);

            IReadOnlyList<string> wineDirs = GameSettings.WildStarAddonDirs(tmp, isWindows: false, appDataDir: null);
            string expected = Path.Combine(steamUserRoaming, "NCSOFT", "WildStar", "Addons");
            Assert.Equal([expected], wineDirs);
        }
        finally
        {
            try { Directory.Delete(tmp, true); } catch (IOException) { }
        }
    }

    [Fact]
    public void Deploy_Addons_Copies_AutoEnter_And_NexusBugReport_Into_Wine_AppData_And_Game_Addons()
    {
        string tmp = Path.Combine(Path.GetTempPath(), "na-deploy-addons-" + Guid.NewGuid().ToString("N"));
        try
        {
            string prefix = Path.Combine(tmp, "prefix");
            string game = Path.Combine(prefix, "drive_c", "Program Files (x86)", "NCSOFT", "WildStar");
            string roaming = Path.Combine(prefix, "drive_c", "users", "steamuser", "AppData", "Roaming");
            Directory.CreateDirectory(Path.Combine(game, "Client64"));
            File.WriteAllText(Path.Combine(game, "Client64", "WildStar64.exe"), "x");
            Directory.CreateDirectory(roaming);

            var svc = new GameLauncherService(new LauncherConfig { GamePath = game, WinePrefix = prefix });
            var res = svc.DeployAddons();

            Assert.Null(res.Warning);
            Assert.True(res.Files > 0);
            Assert.Contains("AutoEnter", res.Addons);
            Assert.Contains("NexusBugReport", res.Addons);
            Assert.Contains("NexusGuide", res.Addons);
            Assert.Contains("NexusHousing", res.Addons);
            Assert.Contains("NexusUIFixes", res.Addons);   // #620: the AbilityVendor close guard ships with the others

            string appDataAddons = Path.Combine(roaming, "NCSOFT", "WildStar", "Addons");
            foreach (string root in new[] { svc.GameAddonsDir, appDataAddons })
            {
                Assert.True(File.Exists(Path.Combine(root, "AutoEnter", "toc.xml")), root);
                Assert.True(File.Exists(Path.Combine(root, "NexusBugReport", "toc.xml")), root);
                string housing = Path.Combine(root, "NexusHousing");
                var housingToc = System.Xml.Linq.XDocument.Load(Path.Combine(housing, "toc.xml"));
                Assert.Equal(new[] { "NexusHousing.lua", "NexusHousing.xml" },
                    housingToc.Root!.Elements().Select(e => (string)e.Attribute("Name")!));
                Assert.True(File.Exists(Path.Combine(housing, "NexusHousing.lua")), root);
                var bar = System.Xml.Linq.XDocument.Load(Path.Combine(housing, "NexusHousing.xml"));
                Assert.Equal(new[] { "Landscape", "Remodel", "Crate", "Vendor", "List", "Edit" },
                    bar.Root!.Element("Form")!.Elements("Control").Select(e => (string)e.Attribute("Name")!));
                string guide = Path.Combine(root, "NexusGuide");
                var toc = System.Xml.Linq.XDocument.Load(Path.Combine(guide, "toc.xml"));
                Assert.Equal("16", (string?)toc.Root!.Attribute("APIVersion"));
                Assert.Equal(new[] { "Routes.lua", "Guide.lua", "NexusGuide.lua", "NexusGuide.xml" },
                    toc.Root.Elements().Select(e => (string)e.Attribute("Name")!));
                foreach (var entry in toc.Root.Elements())
                    Assert.True(File.Exists(Path.Combine(guide, (string)entry.Attribute("Name")!)), root);
                System.Xml.Linq.XDocument.Load(Path.Combine(guide, "NexusGuide.xml"));
                Assert.True(File.Exists(Path.Combine(root, "NexusUIFixes", "NexusUIFixes.lua")), root);
                Assert.True(File.Exists(Path.Combine(root, "NexusBugReport", "NexusBugReport.lua")), root);
                Assert.True(File.Exists(Path.Combine(root, "NexusBugReport", "NexusBugReport.xml")), root);
            }
        }
        finally
        {
            try { Directory.Delete(tmp, true); } catch (IOException) { }
        }
    }

    [Fact]
    public void Bug_Report_Addon_Never_Types_A_Tilde_Or_Backtick()
    {
        // the lua mentions both only to escape them in JSON, never as a literal character sent to chat
        string lua = File.ReadAllText(Path.Combine(AddonsRoot(), "NexusBugReport", "NexusBugReport.lua"));
        Assert.Contains("!bugp", lua);
        Assert.Contains("!bug %s#", lua);
        Assert.Contains("-notarget", lua);
        string xml = File.ReadAllText(Path.Combine(AddonsRoot(), "NexusBugReport", "NexusBugReport.xml"));
        Assert.DoesNotContain('~', xml);
        Assert.DoesNotContain('`', xml);
    }

    [Fact]
    public void Bug_Report_Addon_Sends_Full_Text_Flat_Telemetry_And_Live_Target_Updates()
    {
        string lua = File.ReadAllText(Path.Combine(AddonsRoot(), "NexusBugReport", "NexusBugReport.lua"));
        Assert.Contains("TargetUnitChanged", lua);
        Assert.Contains("nexusascension.com/account", lua);
        Assert.Contains("string.format(\"/s !bug %s#%s\", strOption, strKey)", lua);
        foreach (string key in new[] { "addon", "version", "resolution", "ui_scale", "language", "lua_errors" })
            Assert.Contains(key, lua);
    }
}
