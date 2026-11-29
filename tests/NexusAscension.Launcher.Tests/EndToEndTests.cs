using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>
/// The launcher's own sign-in path against a real authd launcher API. Runs only when NA_E2E_API_URL, NA_E2E_LOGIN and
/// NA_E2E_PASSWORD_FILE are set (the password is read from the file, never from the environment or the command line);
/// otherwise it passes without doing anything.
/// </summary>
public class EndToEndTests
{
    [Fact]
    public async Task Real_Authd_SignIn_Play_SignOut()
    {
        string? url = Environment.GetEnvironmentVariable("NA_E2E_API_URL");
        string? login = Environment.GetEnvironmentVariable("NA_E2E_LOGIN");
        string? pwFile = Environment.GetEnvironmentVariable("NA_E2E_PASSWORD_FILE");
        if (url is null || login is null || pwFile is null)
            return;
        string password = File.ReadAllText(pwFile).TrimEnd('\r', '\n');

        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var profile = ServerProfiles.OnHost("e2e", "E2E", "127.0.0.1") with { AuthApiUrl = url };
        var store = new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath));

        var account = new AccountService(profile, store);
        SignInResult wrong = await account.SignInAsync(login, password + "x", remember: true);
        Assert.Equal("Wrong account name or password.", wrong.Error);
        SignInResult unknown = await account.SignInAsync("no_such_account_e2e", password, remember: true);
        Assert.Equal(wrong.Error, unknown.Error);

        SignInResult ok = await account.SignInAsync(login, password, remember: true);
        Assert.True(ok.Ok, ok.Error);
        Assert.DoesNotContain(password, dir.AllText());

        // a fresh launcher run: restore, then Play's one-time game login and the client's command line
        var again = new AccountService(profile, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.NotNull(again.Restore());
        GameLogin g = await again.RequestGameLoginAsync();
        Assert.True(g.Ok, g.Warning);
        Assert.Matches("^[A-Za-z0-9][A-Za-z0-9_.-]*#l[a-z2-7]{16}$", g.Login!);
        Assert.Matches("^[a-z2-7]{32}$", g.Password!);
        string line = ClientCommandLine.Build(profile, g);
        Assert.EndsWith($"/account {g.Login} /password {g.Password}", line);
        Assert.DoesNotContain(g.Password!, ClientCommandLine.Redact(line));
        Console.WriteLine($"[e2e] game login {g.Login}; command line: {ClientCommandLine.Redact(line)}");

        await again.SignOutAsync();
        Assert.Null(new AccountService(profile, store).Restore());
        // the revoked device is refused by authd: sign in again and check the old secret no longer launches
        var stale = new NexusAscension.Launcher.Api.AscensionAuthClient(new Uri(url));
        var signedIn = (await stale.SignInAsync(login, password, "e2e")).Value!;
        Assert.True(await stale.SignOutAsync(signedIn.DeviceId, signedIn.DeviceSecret));
        var refused = await stale.RequestLaunchAsync(signedIn.DeviceId, signedIn.DeviceSecret);
        Assert.True(refused.Revoked, refused.Error);
        stale.Dispose();
    }
}
