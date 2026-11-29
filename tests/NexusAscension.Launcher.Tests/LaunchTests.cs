using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>The client's command line, its redaction, and launch.ini.</summary>
public class LaunchTests
{
    static readonly GameLogin Login = new("Probe_One#labcdefghijklmnop", "abcdefghijklmnopqrstuvwxyz234567", null);

    [Fact]
    public void Default_Line_On_The_Profile()
    {
        string a = ClientCommandLine.Build(TestProfiles.Lan, null);
        Assert.Equal("/auth 10.20.30.40 /authNc 10.20.30.40 /lang en /patcher 10.20.30.40 /SettingsKey WildStar /realmDataCenterId 9", a);
        Assert.StartsWith("/auth ", a); // argv[0]-shifted: the first token is a flag
    }

    [Fact]
    public void Login_Is_Appended_And_Redacted()
    {
        string a = ClientCommandLine.Build(ServerProfiles.Local, Login);
        Assert.EndsWith(" /account Probe_One#labcdefghijklmnop /password abcdefghijklmnopqrstuvwxyz234567", a);
        string shown = ClientCommandLine.Redact(a);
        Assert.DoesNotContain(Login.Password!, shown);
        Assert.Contains("/password (redacted)", shown);
        Assert.Contains("/auth 127.0.0.1", shown);
        Assert.Equal("x /authtoken (redacted) -PASSWORD (redacted)", ClientCommandLine.Redact("x /authtoken t0k3n -PASSWORD pw"));
    }

    [Fact]
    public void Existing_Line_Keeps_Extra_Flags_And_Loses_Old_Logins()
    {
        string existing = "/auth old.example /authNc old.example /lang de /patcher p.example /SettingsKey WildStar /realmDataCenterId 9 /account old#l1 /password oldpw /authtoken tok";
        string a = ClientCommandLine.Build(ServerProfiles.Local, Login, existing);
        Assert.Equal("/auth 127.0.0.1 /authNc 127.0.0.1 /lang de /patcher p.example /SettingsKey WildStar /realmDataCenterId 9 " +
                     "/account Probe_One#labcdefghijklmnop /password abcdefghijklmnopqrstuvwxyz234567", a);
        string none = ClientCommandLine.Build(ServerProfiles.Local, GameLogin.LoginScreen("x"), existing);
        Assert.DoesNotContain("/account", none);
        Assert.DoesNotContain("oldpw", none);
        Assert.DoesNotContain("tok", none);
    }

    [Fact]
    public void Separate_Login_And_Sts_Hosts()
    {
        var p = ServerProfiles.Local with { LoginHost = "login.example", StsHost = "sts.example" };
        Assert.StartsWith("/auth login.example /authNc sts.example /lang en /patcher login.example ", ClientCommandLine.Build(p, null));
        Assert.Equal("/auth login.example /authNc sts.example -lang en", ClientCommandLine.Build(p, null, "-lang en"));
    }

    [Theory]
    [InlineData("Probe_One#labc", true)]
    [InlineData("abcdefghijklmnopqrstuvwxyz234567", true)]
    [InlineData("-password", false)]
    [InlineData("/account", false)]
    [InlineData("a b", false)]
    [InlineData("a\"b", false)]
    [InlineData("", false)]
    public void Arg_Safety(string value, bool safe) => Assert.Equal(safe, ClientCommandLine.IsArgSafe(value));

    [Fact]
    public void LaunchIni_Is_Created_Private_And_Scrubbed()
    {
        using var dir = new TempDir();
        string game = dir.Sub(Path.Combine("prefix", "drive_c", "Program Files (x86)", "NCSOFT", "WildStar"));
        Assert.Null(LaunchIni.Write(game, "WildStar64.exe", existing => ClientCommandLine.Build(ServerProfiles.Local, Login, existing)));
        string ini = Path.Combine(game, "launch.ini");
        string[] lines = File.ReadAllLines(ini);
        Assert.Equal("[launch]", lines[0]);
        Assert.Equal(@"exe=C:\Program Files (x86)\NCSOFT\WildStar\Client64\WildStar64.exe", lines[1]);
        Assert.Contains(Login.Password!, lines[2]);
        if (!OperatingSystem.IsWindows())
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(ini));

        LaunchIni.Scrub(game);
        string after = File.ReadAllText(ini);
        Assert.DoesNotContain(Login.Password!, after);
        Assert.DoesNotContain("/account", after);
        Assert.Contains("args=/auth 127.0.0.1 /authNc 127.0.0.1 /lang en", after);

        // the next launch keeps the player's own flags
        File.WriteAllText(ini, after.Replace("/lang en", "/lang fr"));
        Assert.Null(LaunchIni.Write(game, "WildStar64.exe", existing => ClientCommandLine.Build(TestProfiles.Lan, null, existing)));
        Assert.Contains("args=/auth 10.20.30.40 /authNc 10.20.30.40 /lang fr", File.ReadAllText(ini));
    }

    [Fact]
    public void LaunchIni_Outside_A_Prefix_Needs_The_File()
    {
        using var dir = new TempDir();
        Assert.NotNull(LaunchIni.Write(dir.Path, "WildStar64.exe", _ => "x"));
        Assert.Null(LaunchIni.WindowsPath("/home/u/WildStar"));
        Assert.Equal(@"C:\Games\WildStar", LaunchIni.WindowsPath("/p/drive_c/Games/WildStar/"));
    }

    [Fact]
    public void Game_Folder_Detection()
    {
        using var dir = new TempDir();
        Assert.Contains("No game folder", GameInstall.Problem(""));
        Assert.Contains("doesn't exist", GameInstall.Problem(Path.Combine(dir.Path, "nope")));
        Assert.Contains("WildStar64.exe isn't in", GameInstall.Problem(dir.Path));
        string client = dir.Sub("Client64");
        File.WriteAllText(Path.Combine(client, "WildStar64.exe"), "");
        Assert.True(GameInstall.IsInstall(dir.Path));
        Assert.Equal(dir.Path, GameInstall.Normalize(Path.Combine(client, "WildStar64.exe")));
        Assert.Equal(dir.Path, GameInstall.Normalize("\"" + client + "\""));
        if (OperatingSystem.IsWindows())
            Assert.Null(GameInstall.Problem(dir.Path));
        else
        {
            // the shim must be there or beside the launcher (the test host has none)
            Assert.Contains(GameInstall.ShimExe, GameInstall.Problem(dir.Path));
            File.WriteAllText(Path.Combine(dir.Path, GameInstall.ShimExe), "");
            Assert.Null(GameInstall.Problem(dir.Path));
        }
    }
}
