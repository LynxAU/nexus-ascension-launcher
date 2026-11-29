using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Tests;

/// <summary>AscensionAuthClient against the in-process stand-in for authd's launcher API.</summary>
public class ApiClientTests
{
    const string Pw = "correct horse 1";

    static FakeAuthd Server() => new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);

    [Fact]
    public async Task SignIn_Launch_SignOut()
    {
        using var srv = Server();
        using var api = new AscensionAuthClient(new Uri(srv.Url));

        var signIn = await api.SignInAsync("probe_one", Pw, "test (Linux)");
        Assert.True(signIn.Success, signIn.Error);
        Assert.Equal("Probe_One", signIn.Value!.AccountName);
        Assert.Equal(26, signIn.Value.DeviceId.Length);
        Assert.Equal(52, signIn.Value.DeviceSecret.Length);
        Assert.NotNull(signIn.Value.ExpiresAt);

        var launch = await api.RequestLaunchAsync(signIn.Value.DeviceId, signIn.Value.DeviceSecret);
        Assert.True(launch.Success, launch.Error);
        Assert.StartsWith("Probe_One#l", launch.Value!.Login);
        Assert.Equal(32, launch.Value.Password.Length);
        Assert.Equal(60, launch.Value.ExpiresIn);

        Assert.True(await api.SignOutAsync(signIn.Value.DeviceId, signIn.Value.DeviceSecret));
        var after = await api.RequestLaunchAsync(signIn.Value.DeviceId, signIn.Value.DeviceSecret);
        Assert.False(after.Success);
        Assert.True(after.Revoked);
        Assert.Equal("This computer was signed out; sign in again.", after.Error);

        // the password went out once, on sign-in, and in nothing else
        var bodies = srv.Requests.ToArray();
        Assert.Single(bodies, r => r.Body.Contains(Pw));
        Assert.Equal("/v1/launcher/sign-in", bodies.Single(r => r.Body.Contains(Pw)).Path);
    }

    [Fact]
    public async Task SignIn_ByEmail()
    {
        using var srv = Server();
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var r = await api.SignInAsync("ONE@example.invalid", Pw, "t");
        Assert.True(r.Success, r.Error);
        Assert.Equal("Probe_One", r.Value!.AccountName);
    }

    [Fact]
    public async Task BadPassword_And_UnknownAccount_Look_The_Same()
    {
        using var srv = Server();
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var wrong = await api.SignInAsync("Probe_One", "nope", "t");
        var unknown = await api.SignInAsync("Nobody_Here", "nope", "t");
        Assert.False(wrong.Success);
        Assert.False(unknown.Success);
        Assert.Equal(wrong.Error, unknown.Error);
        Assert.Equal("Wrong account name or password.", wrong.Error);
        Assert.False(wrong.Revoked);
    }

    [Fact]
    public async Task RevokedAndExpiredDevices()
    {
        using var srv = Server();
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var d = (await api.SignInAsync("Probe_One", Pw, "t")).Value!;
        srv.Devices[d.DeviceId].Expired = true;
        var expired = await api.RequestLaunchAsync(d.DeviceId, d.DeviceSecret);
        Assert.True(expired.Revoked);

        var wrongSecret = await api.RequestLaunchAsync(d.DeviceId, new string('a', 52));
        Assert.True(wrongSecret.Revoked);
        Assert.Equal("This computer was signed out; sign in again.", wrongSecret.Error);
    }

    [Fact]
    public async Task Locked_And_RateLimited()
    {
        using var srv = Server();
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        srv.LockedAccount = "Probe_One";
        Assert.Equal("This account is locked or not confirmed yet.", (await api.SignInAsync("Probe_One", Pw, "t")).Error);
        srv.RateLimitSeconds = 42;
        Assert.Equal("Too many attempts; try again in 42 s.", (await api.SignInAsync("Probe_One", Pw, "t")).Error);
    }

    [Fact]
    public async Task Timeout_Is_Reported_Not_Thrown()
    {
        using var srv = Server();
        srv.Delay = TimeSpan.FromSeconds(3);
        using var api = new AscensionAuthClient(new Uri(srv.Url), TimeSpan.FromMilliseconds(400));
        var started = DateTime.UtcNow;
        var r = await api.SignInAsync("Probe_One", Pw, "t");
        Assert.False(r.Success);
        Assert.StartsWith("The login server did not answer in time.", r.Error);
        Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(2.5));
        var l = await api.RequestLaunchAsync("x", "y");
        Assert.StartsWith("The login server did not answer in time.", l.Error);
        Assert.False(await api.SignOutAsync("x", "y"));
    }

    [Fact]
    public async Task Closed_Testing_Signs_In_But_Does_Not_Launch()
    {
        using var srv = Server();
        srv.ClosedTestingAccount = "Probe_One";
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var signIn = await api.SignInAsync("Probe_One", Pw, "t");
        Assert.True(signIn.Success, signIn.Error);
        var launch = await api.RequestLaunchAsync(signIn.Value!.DeviceId, signIn.Value.DeviceSecret);
        Assert.False(launch.Success);
        Assert.False(launch.Revoked, "the device is fine; only the game is closed");
        Assert.Equal("Your account is ready, but the game is in closed testing and isn't open to play yet. Follow our Discord for news.", launch.Error);
    }

    [Fact]
    public async Task Unreachable_Server()
    {
        using var api = new AscensionAuthClient(new Uri($"http://127.0.0.1:{FakeAuthd.FreePort()}/"), TimeSpan.FromSeconds(3));
        var r = await api.SignInAsync("a", "b", "t");
        Assert.False(r.Success);
        Assert.StartsWith("Couldn't reach the login server at 127.0.0.1.", r.Error);
    }

    [Fact]
    public async Task Redirects_Are_Not_Followed()
    {
        using var srv = Server();
        srv.RedirectEverything = true;
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var r = await api.SignInAsync("Probe_One", Pw, "t");
        Assert.False(r.Success);
        Assert.Contains("redirect", r.Error);
        Assert.Single(srv.Requests);
    }

    [Theory]
    [InlineData("http://example.com/")]
    [InlineData("http://203.0.113.5:23180/")]
    [InlineData("http://192.169.1.70/")]
    [InlineData("http://lan-host.local:23180/")]
    [InlineData("ftp://127.0.0.1/")]
    public void Plain_Http_Off_Loopback_And_Lan_Is_Refused(string url) =>
        Assert.Throws<ArgumentException>(() => new AscensionAuthClient(new Uri(url)));

    [Theory]
    [InlineData("http://127.0.0.1:23180/")]
    [InlineData("http://localhost:23180/")]
    [InlineData("http://[::1]:23180/")]
    [InlineData("http://192.168.0.10:23180/")]
    [InlineData("http://10.1.2.3/")]
    [InlineData("http://172.20.0.1/")]
    [InlineData("http://[fd00::1]/")]
    [InlineData("https://auth.example.com/")]
    [InlineData("https://203.0.113.5/")]
    public void Allowed_Urls(string url)
    {
        Assert.Null(UrlPolicy.Problem(url, "x"));
        using var c = new AscensionAuthClient(new Uri(url));
        Assert.EndsWith("/", c.BaseUri.AbsoluteUri);
    }

    [Fact]
    public void Base_Url_Without_Trailing_Slash_Keeps_Its_Path()
    {
        using var c = new AscensionAuthClient(new Uri("https://example.com/auth"));
        Assert.Equal("https://example.com/auth/", c.BaseUri.AbsoluteUri);
    }
}
