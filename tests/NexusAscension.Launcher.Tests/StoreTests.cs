using System.Text.Json;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>Config import rule, profiles, and the secret stores.</summary>
public class StoreTests
{
    [Fact]
    public void Defaults_Are_The_Engine_Ports()
    {
        ServerProfile lan = TestProfiles.Lan, local = ServerProfiles.Local;
        Assert.Equal("http://10.20.30.40:23180/", lan.AuthApiUrl);
        Assert.Equal(("10.20.30.40", 6600, "10.20.30.40", 23115, "10.20.30.40", 24100),
            (lan.StsHost, lan.StsPort, lan.LoginHost, lan.LoginPort, lan.RealmHost, lan.RealmPort));
        Assert.Equal("http://127.0.0.1:23180/", local.AuthApiUrl);
        Assert.Null(lan.Problem());
        Assert.Null(local.Problem());
        Assert.Equal("public", new LauncherConfig().ActiveProfile().Id);
        Assert.Equal("local", new LauncherConfig().ActiveProfile("LOCAL").Id);
        Assert.Equal("public", new LauncherConfig().ActiveProfile("no-such").Id);
        Assert.Equal(["public", "local"], ServerProfiles.BuiltIn.Select(b => b.Id));
        Assert.Equal("public", ServerProfiles.DefaultId);
    }

    [Fact]
    public void Public_Profile_Is_Https_With_Google()
    {
        ServerProfile p = ServerProfiles.Public;
        Assert.Equal("Nexus Ascension (public test)", p.Name);
        Assert.Equal("https://login.nexusascension.com:23180/", p.AuthApiUrl);
        Assert.Equal(("login.nexusascension.com", 6600, "login.nexusascension.com", 23115, "login.nexusascension.com", 24100),
            (p.StsHost, p.StsPort, p.LoginHost, p.LoginPort, p.RealmHost, p.RealmPort));
        Assert.Equal(ServerProfiles.DefaultFeedUrl, p.FeedUrl);
        Assert.Equal(ServerProfiles.PublicGoogleClientId, p.GoogleClientId);
        Assert.Null(p.Problem());
        Assert.Null(p.Problem());
        Assert.Null(UrlPolicy.Problem(p.AuthApiUrl, "x"));
    }

    [Fact]
    public void Config_Profiles_Add_Or_Replace()
    {
        var c = new LauncherConfig
        {
            Profiles =
            [
                ServerProfiles.OnHost("local", "Mine", "127.0.0.1") with { LoginPort = 24115 },
                ServerProfiles.OnHost("eu", "", "203.0.113.5") with { AuthApiUrl = "https://auth.example.com/" },
            ],
            Profile = "eu",
        };
        Assert.Equal(3, c.AllProfiles.Count);
        Assert.Equal(24115, c.ActiveProfile("local").LoginPort);
        Assert.Equal("eu", c.ActiveProfile().Name);
        Assert.Null(c.ActiveProfile().Problem());
        Assert.Contains("https", (ServerProfiles.OnHost("x", "x", "203.0.113.5")).Problem());
        Assert.NotNull((TestProfiles.Lan with { LoginHost = "-bad" }).Problem());
        Assert.NotNull((TestProfiles.Lan with { RealmPort = 0 }).Problem());
        Assert.NotNull((TestProfiles.Lan with { FeedUrl = "http://example.com/feed.json" }).Problem());
    }

    static string WriteOld(TempDir dir, object config, object? credentials = null)
    {
        string old = dir.Sub("old");
        File.WriteAllText(Path.Combine(old, "config.json"), JsonSerializer.Serialize(config));
        if (credentials is not null)
            File.WriteAllText(Path.Combine(old, "credentials.json"), JsonSerializer.Serialize(credentials));
        return Path.Combine(old, "config.json");
    }

    [Fact]
    public void Import_Takes_An_Ascension_Config_But_No_Credentials()
    {
        using var dir = new TempDir();
        string oldPath = WriteOld(dir,
            new { Backend = "nexus-ascension", AuthApiUrl = "http://127.0.0.1:23180/", ServerHost = "127.0.0.1", StsPort = 6600,
                  AuthPort = 23115, WorldPort = 24100, GamePath = "/games/WildStar/Client64", WinePrefix = "/games/prefix",
                  ProtonEnvironment = new Dictionary<string, string> { ["PROTON_DXVK_SAREK"] = "1" } },
            new { Backend = "nexus-ascension", Email = "me", Password = "old-password-123", DeviceId = "d", DeviceSecret = "old-device-secret-456", Remember = true });
        var home = new LauncherHome(dir.Sub("new"));
        var store = new ConfigStore(home, oldPath);

        LauncherConfig c = store.Load();
        Assert.NotNull(store.Notice);
        Assert.Equal("/games/WildStar", c.GamePath);
        Assert.Equal("/games/prefix", c.WinePrefix);
        Assert.Equal("1", c.ProtonEnvironment["PROTON_DXVK_SAREK"]);
        Assert.Equal("local", c.Profile); // the old defaults are the local profile
        Assert.Empty(c.Profiles);
        Assert.True(File.Exists(home.ConfigPath));
        string everything = dir.AllText().Replace(File.ReadAllText(Path.Combine(dir.Path, "old", "credentials.json")), "");
        Assert.DoesNotContain("old-password-123", everything);
        Assert.DoesNotContain("old-device-secret-456", everything);
        Assert.False(File.Exists(home.SignInsPath));
        Assert.False(File.Exists(home.SecretsFallbackPath));

        // once there is a config, the old one is not read again
        var again = new ConfigStore(home, oldPath);
        again.Load();
        Assert.Null(again.Notice);
    }

    [Fact]
    public void Import_Maps_Other_Endpoints_To_An_Imported_Profile()
    {
        using var dir = new TempDir();
        string oldPath = WriteOld(dir, new { Backend = "nexus-ascension", AuthApiUrl = "http://10.0.0.5:23180/", ServerHost = "10.0.0.5", WorldPort = 24101 });
        LauncherConfig c = new ConfigStore(new LauncherHome(dir.Sub("new")), oldPath).Load();
        Assert.Equal("imported", c.Profile);
        ServerProfile p = c.ActiveProfile();
        Assert.Equal(("http://10.0.0.5:23180/", "10.0.0.5", 24101), (p.AuthApiUrl, p.LoginHost, p.RealmPort));
    }

    [Theory]
    [InlineData("""{"ServerHost":"10.20.30.40","GamePath":"/games/ws"}""")]
    [InlineData("""{"Backend":"another-server","GamePath":"/games/ws"}""")]
    [InlineData("""not json""")]
    public void Import_Ignores_Other_Configs(string oldJson)
    {
        using var dir = new TempDir();
        string old = Path.Combine(dir.Sub("old"), "config.json");
        File.WriteAllText(old, oldJson);
        var home = new LauncherHome(dir.Sub("new"));
        var store = new ConfigStore(home, old);
        LauncherConfig c = store.Load();
        Assert.Null(store.Notice);
        Assert.Equal("", c.GamePath);
        Assert.Equal(ServerProfiles.DefaultId, c.Profile);
        Assert.False(File.Exists(home.ConfigPath));
    }

    [Fact]
    public void Config_Round_Trip_And_Unknown_Profile()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("h"));
        var store = new ConfigStore(home);
        var c = store.Load();
        c.GamePath = "/x";
        c.Profile = "local";
        store.Save(c);
        Assert.Equal(("/x", "local"), (store.Load().GamePath, store.Load().Profile));
        File.WriteAllText(home.ConfigPath, """{"Profile":"gone"}""");
        Assert.Equal(ServerProfiles.DefaultId, store.Load().Profile);
    }

    [Fact]
    public void FileSecretStore_Is_Private()
    {
        using var dir = new TempDir();
        string path = Path.Combine(dir.Path, "sub", "secrets.json");
        var s = new FileSecretStore(path);
        Assert.True(s.Set("k1", "v1"));
        Assert.True(s.Set("k2", "v2"));
        Assert.Equal("v1", s.Get("k1"));
        s.Delete("k1");
        Assert.Null(s.Get("k1"));
        Assert.Equal("v2", s.Get("k2"));
        if (!OperatingSystem.IsWindows())
        {
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(path));
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute,
                File.GetUnixFileMode(Path.GetDirectoryName(path)!));
        }
    }

    [Fact]
    public void SignInStore_File_Is_Created_Private()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var secrets = new FileSecretStore(Path.Combine(home.Dir, "secrets.json"));
        var store = new SignInStore(home, secrets);
        Assert.True(store.Save(new StoredSignIn
        {
            ApiUrl = "https://login.nexusascension.com:23180/",
            Login = "tester@example.invalid",
            AccountName = "Tester",
            DeviceId = "dev-1",
        }, "secret-value"));
        if (!OperatingSystem.IsWindows())
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(home.SignInsPath));
        Assert.False(File.Exists(home.SignInsPath + ".tmp"));
    }

    /// <summary>A stand-in secret-tool: a shell script keeping secrets in a folder, logging its argv.</summary>
    static string FakeSecretTool(TempDir dir, bool working)
    {
        string store = dir.Sub("keyring");
        string script = Path.Combine(dir.Path, "secret-tool");
        File.WriteAllText(script, $$"""
            #!/bin/sh
            echo "$@" >> "{{store}}/argv.log"
            {{(working ? "" : "exit 1")}}
            cmd="$1"; shift
            key=""
            while [ $# -gt 0 ]; do case "$1" in key) key="$2"; shift;; esac; shift; done
            f="{{store}}/$(printf %s "$key" | od -An -tx1 | tr -d ' \n')"
            case "$cmd" in
              store) cat > "$f";;
              lookup) [ -f "$f" ] && cat "$f" || exit 1;;
              clear) rm -f "$f";;
            esac
            """.Replace("\r", ""));
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return script;
    }

    [Fact]
    public void SecretTool_Gets_The_Secret_On_Stdin_Only()
    {
        if (OperatingSystem.IsWindows())
            return;
        using var dir = new TempDir();
        var tool = new SecretToolStore(FakeSecretTool(dir, working: true));
        Assert.True(tool.Set("device https://x abc", "s3cret-value"));
        Assert.Equal("s3cret-value", tool.Get("device https://x abc"));
        tool.Delete("device https://x abc");
        Assert.Null(tool.Get("device https://x abc"));
        Assert.DoesNotContain("s3cret-value", File.ReadAllText(Path.Combine(dir.Path, "keyring", "argv.log")));
    }

    [Fact]
    public void Broken_Secret_Service_Falls_Back_To_The_Private_File()
    {
        if (OperatingSystem.IsWindows())
            return;
        using var dir = new TempDir();
        var file = new FileSecretStore(Path.Combine(dir.Path, "secrets.json"));
        var store = new FallbackSecretStore(new SecretToolStore(FakeSecretTool(dir, working: false)), file);
        Assert.True(store.Set("k", "v"));
        Assert.Equal("v", store.Get("k"));
        Assert.Equal("v", file.Get("k"));
        store.Delete("k");
        Assert.Null(store.Get("k"));
    }

    [Fact]
    public void Working_Secret_Service_Leaves_No_File()
    {
        if (OperatingSystem.IsWindows())
            return;
        using var dir = new TempDir();
        string filePath = Path.Combine(dir.Path, "secrets.json");
        var store = new FallbackSecretStore(new SecretToolStore(FakeSecretTool(dir, working: true)), new FileSecretStore(filePath));
        Assert.True(store.Set("k", "v"));
        Assert.Equal("v", store.Get("k"));
        Assert.True(!File.Exists(filePath) || !File.ReadAllText(filePath).Contains("\"v\""));
    }

    [Fact]
    public void Hung_Secret_Tool_Times_Out()
    {
        if (OperatingSystem.IsWindows())
            return;
        using var dir = new TempDir();
        string script = Path.Combine(dir.Path, "secret-tool");
        File.WriteAllText(script, "#!/bin/sh\nsleep 30\n");
        File.SetUnixFileMode(script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var tool = new SecretToolStore(script, TimeSpan.FromMilliseconds(500));
        var started = DateTime.UtcNow;
        Assert.False(tool.Set("k", "v"));
        Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(5));
    }
}
