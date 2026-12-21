using System.Net;
using System.Net.Sockets;
using System.Web;
using System.Text.Json.Nodes;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>"Sign in with Google": PKCE, state, the loopback listener, and the exchange through AccountService.</summary>
public class GoogleSignInTests
{
    const string ClientId = "1234567890-testclient.apps.googleusercontent.com";

    // -- PKCE and the random values ------------------------------------------------------------------------------------

    [Fact]
    public void Pkce_Challenge_Matches_The_RFC7636_Appendix_B_Vector()
    {
        const string verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", Pkce.Challenge(verifier));
    }

    [Fact]
    public void Verifiers_Are_RFC7636_Shaped_And_Never_Repeat()
    {
        var seen = new HashSet<string>();
        for (int i = 0; i < 200; i++)
        {
            string v = Pkce.NewVerifier();
            Assert.InRange(v.Length, 43, 128);
            Assert.All(v, c => Assert.True(char.IsAsciiLetterOrDigit(c) || c is '-' or '.' or '_' or '~', $"'{c}'"));
            Assert.True(seen.Add(v), "a verifier repeated");
        }
        Assert.NotEqual(Pkce.NewToken(24), Pkce.NewToken(24));
        Assert.True(Pkce.NewToken(24).Length >= 32, "state and nonce carry at least 192 bits");
    }

    [Fact]
    public void Authorization_Uri_Carries_Pkce_State_Nonce_And_The_Loopback_Redirect()
    {
        Uri u = GoogleLoopbackFlow.BuildAuthorizationUri(GoogleLoopbackFlow.AuthorizationEndpoint, ClientId, "http://127.0.0.1:50123/cb", "st&te", "nonce+1", "chal");
        Assert.Equal("accounts.google.com", u.Host);
        var q = HttpUtility.ParseQueryString(u.Query);
        Assert.Equal(ClientId, q["client_id"]);
        Assert.Equal("http://127.0.0.1:50123/cb", q["redirect_uri"]);
        Assert.Equal("code", q["response_type"]);
        Assert.Equal("openid email", q["scope"]);
        Assert.Equal("st&te", q["state"]);
        Assert.Equal("nonce+1", q["nonce"]);
        Assert.Equal("chal", q["code_challenge"]);
        Assert.Equal("S256", q["code_challenge_method"]);
        Assert.Null(q["client_secret"]);
    }

    // -- the loopback flow ----------------------------------------------------------------------------------------------

    static readonly HttpClient Http = new(new SocketsHttpHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(5) };

    sealed record Auth(Uri Redirect, string State, string Nonce, string Challenge, string ClientId);

    static Auth Parse(Uri url)
    {
        var q = HttpUtility.ParseQueryString(url.Query);
        return new(new Uri(q["redirect_uri"]!), q["state"]!, q["nonce"]!, q["code_challenge"]!, q["client_id"]!);
    }

    /// <summary>Run the flow with a "browser" that does what <paramref name="browser"/> says on its own task.</summary>
    static async Task<(BrowserFlowResult Result, Auth Auth)> RunAsync(Func<Auth, Task> browser, TimeSpan? timeout = null, CancellationToken ct = default)
    {
        Auth? auth = null;
        Task? work = null;
        var flow = new GoogleLoopbackFlow(ClientId, url =>
        {
            auth = Parse(url);
            work = Task.Run(() => browser(auth));
            return true;
        }, timeout ?? TimeSpan.FromSeconds(10));
        BrowserFlowResult r = await flow.RunAsync(ct);
        if (work is not null)
            await work;
        return (r, auth!);
    }

    static Task<HttpResponseMessage> Get(Uri redirect, string query, string path = "/cb") =>
        Http.GetAsync($"http://127.0.0.1:{redirect.Port}{path}{query}");

    [Fact]
    public async Task A_Valid_Callback_Returns_The_Code_With_The_Verifier_Behind_The_Challenge()
    {
        var (r, auth) = await RunAsync(async a =>
        {
            using HttpResponseMessage resp = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code=4%2F0Acode-1");
            Assert.Equal(HttpStatusCode.OK, resp.StatusCode);
            string page = await resp.Content.ReadAsStringAsync();
            Assert.DoesNotContain("4/0Acode-1", page);
            Assert.DoesNotContain(a.State, page);
        });
        Assert.True(r.Ok, r.Error);
        Assert.Equal("4/0Acode-1", r.Code!.Code);
        Assert.Equal(auth.Redirect.AbsoluteUri, r.Code.RedirectUri);
        Assert.Equal(auth.Nonce, r.Code.Nonce);
        Assert.Equal(auth.Challenge, Pkce.Challenge(r.Code.Verifier));
        Assert.Equal("127.0.0.1", auth.Redirect.Host);
        Assert.Equal("/cb", auth.Redirect.AbsolutePath);
        Assert.Equal(ClientId, auth.ClientId);
        Assert.DoesNotContain("4/0Acode-1", r.Code.ToString());
        Assert.DoesNotContain(r.Code.Verifier, r.Code.ToString());
    }

    [Fact]
    public async Task Each_Attempt_Uses_A_Fresh_Port_State_Nonce_And_Verifier()
    {
        var seen = new List<(Auth, BrowserFlowResult)>();
        for (int i = 0; i < 3; i++)
        {
            var (r, a) = await RunAsync(async a =>
            {
                using var _ = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code=c");
            });
            seen.Add((a, r));
        }
        Assert.Equal(3, seen.Select(s => s.Item1.State).Distinct().Count());
        Assert.Equal(3, seen.Select(s => s.Item1.Nonce).Distinct().Count());
        Assert.Equal(3, seen.Select(s => s.Item1.Challenge).Distinct().Count());
        Assert.Equal(3, seen.Select(s => s.Item2.Code!.Verifier).Distinct().Count());
    }

    [Fact]
    public async Task A_Wrong_Or_Missing_State_Is_Refused_And_Does_Not_End_The_Wait()
    {
        var (r, _) = await RunAsync(async a =>
        {
            foreach (string q in new[] { "?code=stolen&state=wrong", "?code=stolen", $"?code=stolen&state={Uri.EscapeDataString(a.State)}x", "?error=access_denied&state=wrong" })
            {
                using HttpResponseMessage bad = await Get(a.Redirect, q);
                Assert.Equal(HttpStatusCode.BadRequest, bad.StatusCode);
            }
            using HttpResponseMessage ok = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code=the-real-one");
            Assert.Equal(HttpStatusCode.OK, ok.StatusCode);
        });
        Assert.True(r.Ok, r.Error);
        Assert.Equal("the-real-one", r.Code!.Code);
    }

    [Fact]
    public async Task A_Replayed_Callback_Finds_The_Listener_Closed()
    {
        Uri? redirect = null;
        var (r, _) = await RunAsync(async a =>
        {
            redirect = a.Redirect;
            using var _ = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code=once");
        });
        Assert.True(r.Ok);
        await Assert.ThrowsAsync<HttpRequestException>(() => Get(redirect!, "?state=anything&code=twice"));
    }

    [Fact]
    public async Task Stray_Requests_Are_Not_The_Callback()
    {
        var (r, _) = await RunAsync(async a =>
        {
            using (HttpResponseMessage fav = await Get(a.Redirect, "", "/favicon.ico"))
                Assert.Equal(HttpStatusCode.NotFound, fav.StatusCode);
            using (HttpResponseMessage post = await Http.PostAsync($"http://127.0.0.1:{a.Redirect.Port}/cb?state={Uri.EscapeDataString(a.State)}&code=x", new StringContent("")))
                Assert.Equal(HttpStatusCode.MethodNotAllowed, post.StatusCode);
            // a request that names another Host (DNS rebinding style) is refused even with the right state
            using var req = new HttpRequestMessage(HttpMethod.Get, $"http://127.0.0.1:{a.Redirect.Port}/cb?state={Uri.EscapeDataString(a.State)}&code=x");
            req.Headers.Host = "evil.example";
            using (HttpResponseMessage rebinding = await Http.SendAsync(req))
                Assert.Equal(HttpStatusCode.BadRequest, rebinding.StatusCode);
            // another port on the loopback address is not this listener either
            using var other = new HttpRequestMessage(HttpMethod.Get, $"http://127.0.0.1:{a.Redirect.Port}/cb?state={Uri.EscapeDataString(a.State)}&code=x");
            other.Headers.Host = $"127.0.0.1:{a.Redirect.Port + 1}";
            using (HttpResponseMessage wrongPort = await Http.SendAsync(other))
                Assert.Equal(HttpStatusCode.BadRequest, wrongPort.StatusCode);
            using var suffix = new HttpRequestMessage(HttpMethod.Get, $"http://127.0.0.1:{a.Redirect.Port}/cb?state={Uri.EscapeDataString(a.State)}&code=x");
            suffix.Headers.Host = "127.0.0.1"; // no port
            using (HttpResponseMessage hostSuffix = await Http.SendAsync(suffix))
                Assert.Equal(HttpStatusCode.BadRequest, hostSuffix.StatusCode);
            // a connection that sends nothing doesn't block the next one
            using (var idle = new TcpClient()) { await idle.ConnectAsync(IPAddress.Loopback, a.Redirect.Port); }
            using HttpResponseMessage ok = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code=fine");
        });
        Assert.True(r.Ok, r.Error);
        Assert.Equal("fine", r.Code!.Code);
    }

    [Fact]
    public async Task Denying_Consent_Is_A_Cancel_Not_An_Error()
    {
        var (r, _) = await RunAsync(async a =>
        {
            using var _ = await Get(a.Redirect, $"?error=access_denied&state={Uri.EscapeDataString(a.State)}");
        });
        Assert.Equal(BrowserFlowOutcome.Denied, r.Outcome);
        Assert.Null(r.Code);
        Assert.Contains("cancelled", r.Error);
    }

    [Fact]
    public async Task Other_Google_Errors_Fail_Without_A_Code()
    {
        var (r, _) = await RunAsync(async a =>
        {
            using var _ = await Get(a.Redirect, $"?error=server_error&state={Uri.EscapeDataString(a.State)}");
        });
        Assert.Equal(BrowserFlowOutcome.Failed, r.Outcome);
        Assert.Null(r.Code);
    }

    [Fact]
    public async Task No_Answer_Times_Out_And_Frees_The_Port()
    {
        var (r, a) = await RunAsync(_ => Task.CompletedTask, timeout: TimeSpan.FromMilliseconds(400));
        Assert.Equal(BrowserFlowOutcome.TimedOut, r.Outcome);
        await Assert.ThrowsAsync<HttpRequestException>(() => Get(a.Redirect, "?state=x&code=late"));
    }

    [Fact]
    public async Task Cancelling_Stops_The_Wait()
    {
        using var cts = new CancellationTokenSource();
        var (r, _) = await RunAsync(async _ => { await Task.Delay(150); cts.Cancel(); }, ct: cts.Token);
        Assert.Equal(BrowserFlowOutcome.Cancelled, r.Outcome);
    }

    [Fact]
    public async Task A_Browser_That_Cannot_Open_Fails_At_Once()
    {
        var flow = new GoogleLoopbackFlow(ClientId, _ => false, TimeSpan.FromSeconds(10));
        BrowserFlowResult r = await flow.RunAsync();
        Assert.Equal(BrowserFlowOutcome.Failed, r.Outcome);
        Assert.Contains("browser", r.Error);
    }

    [Fact]
    public void System_Browser_Opens_Only_Https_Or_Loopback()
    {
        Assert.False(SystemBrowser.Open(new Uri("http://evil.example/x")));
        Assert.False(SystemBrowser.Open(new Uri("file:///etc/passwd")));
    }

    // -- AccountService + authd ------------------------------------------------------------------------------------------

    static ServerProfile ProfileFor(FakeAuthd srv, string clientId = ClientId) =>
        ServerProfiles.OnHost("t", "Test", "127.0.0.1") with { AuthApiUrl = srv.Url, GoogleClientId = clientId };

    static (LauncherHome Home, SignInStore Store) Folder(TempDir dir)
    {
        var home = new LauncherHome(dir.Sub("home"));
        return (home, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
    }

    /// <summary>A browser that "approves" the consent and lets the redirect through, registering the code with the fake authd.</summary>
    static Func<Uri, bool> ApprovingBrowser(FakeAuthd srv, string code, Action<Auth>? seen = null) => url =>
    {
        Auth a = Parse(url);
        seen?.Invoke(a);
        srv.GoogleCodes[code] = (a.Challenge, a.Redirect.AbsoluteUri, a.Nonce);
        _ = Task.Run(async () => { using var _ = await Get(a.Redirect, $"?state={Uri.EscapeDataString(a.State)}&code={Uri.EscapeDataString(code)}"); });
        return true;
    };

    [Fact]
    public async Task Google_SignIn_Gets_A_Device_Keeps_No_Code_Or_Verifier_And_Play_Works()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var (home, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Auth? seen = null;

        SignInResult r = await account.SignInWithGoogleAsync(remember: true, ApprovingBrowser(srv, "4/0Acode-xyz", a => seen = a), TimeSpan.FromSeconds(10));
        Assert.True(r.Ok, r.Error);
        Assert.Equal("Player_google1", account.AccountName);

        // what authd was sent: the code, the verifier whose challenge the browser got, the same redirect and nonce
        var (path, body) = Assert.Single(srv.Requests, q => q.Path == "/v1/launcher/sign-in/google");
        Assert.Equal("/v1/launcher/sign-in/google", path);
        Assert.Contains("\"code\":\"4/0Acode-xyz\"", body);
        Assert.Contains(seen!.Redirect.AbsoluteUri, body.Replace("\\u002F", "/"));
        Assert.Contains("\"code_verifier\"", body);
        Assert.DoesNotContain("client_secret", body);

        // nothing of the exchange is stored; the device secret is (as for a password sign-in)
        string all = dir.AllText();
        Assert.DoesNotContain("4/0Acode-xyz", all);
        Assert.DoesNotContain(seen.Nonce, all);
        string secret = srv.Devices.Values.Single().Secret;
        Assert.DoesNotContain(secret, File.ReadAllText(home.SignInsPath));
        Assert.Contains(secret, File.ReadAllText(home.SecretsFallbackPath));

        GameLogin login = await account.RequestGameLoginAsync();
        Assert.True(login.Ok, login.Warning);
        Assert.StartsWith("Player_google1#l", login.Login);
    }

    [Fact]
    public async Task Without_A_Client_Id_There_Is_No_Google_Sign_In()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var account = new AccountService(ProfileFor(srv, clientId: ""), Folder(dir).Store);
        bool opened = false;
        SignInResult r = await account.SignInWithGoogleAsync(false, _ => opened = true);
        Assert.False(r.Ok);
        Assert.False(opened);
        Assert.Empty(srv.Requests);
    }

    [Fact]
    public async Task Cancelled_Or_Timed_Out_Google_Sign_In_Sends_Nothing_To_authd()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var account = new AccountService(ProfileFor(srv), Folder(dir).Store);
        SignInResult timedOut = await account.SignInWithGoogleAsync(false, _ => true, TimeSpan.FromMilliseconds(300));
        Assert.False(timedOut.Ok);
        Assert.Contains("timed out", timedOut.Error);
        using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(200));
        SignInResult cancelled = await account.SignInWithGoogleAsync(false, _ => true, TimeSpan.FromSeconds(10), ct: cts.Token);
        Assert.False(cancelled.Ok);
        Assert.Contains("cancelled", cancelled.Error);
        Assert.Empty(srv.Requests);
        Assert.False(account.IsSignedIn);
    }

    [Theory]
    [InlineData(401, "bad_credentials", "refused")]
    [InlineData(409, "email_in_use", "already has an account")]
    [InlineData(502, "upstream_unavailable", "reach Google")]
    [InlineData(429, "rate_limited", "Too many")]
    public async Task Authd_Refusals_Are_Described_And_Leave_The_Launcher_Signed_Out(int status, string code, string expected)
    {
        using var srv = new FakeAuthd();
        srv.GoogleErrorCode = code;
        srv.GoogleErrorStatus = status;
        using var dir = new TempDir();
        var account = new AccountService(ProfileFor(srv), Folder(dir).Store);
        SignInResult r = await account.SignInWithGoogleAsync(false, ApprovingBrowser(srv, "c1"), TimeSpan.FromSeconds(10));
        Assert.False(r.Ok);
        Assert.Contains(expected, r.Error);
        Assert.False(account.IsSignedIn);
    }

    [Fact]
    public void Profile_Rejects_A_Malformed_Google_Client_Id()
    {
        ServerProfile p = ServerProfiles.Local;
        Assert.Null((p with { GoogleClientId = ClientId }).Problem());
        Assert.Null((p with { GoogleClientId = "" }).Problem());
        Assert.NotNull((p with { GoogleClientId = "has space.apps.googleusercontent.com" }).Problem());
        Assert.NotNull((p with { GoogleClientId = "x\"y" }).Problem());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Discord_Sends_Only_The_Challenge_To_The_Browser_And_Gets_A_Playable_Device(bool signup)
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv, ""), store);
        var registration = new DiscordRegistration("Orbit", "orbit@example.invalid", "PolarMoon43", false);
        var code = new string('c', 52);
        Task<HttpResponseMessage>? callback = null;
        var result = await account.SignInWithDiscordAsync(true, signup ? registration : null, url =>
        {
            var q = HttpUtility.ParseQueryString(url.Query);
            Assert.Equal(new Uri(srv.Url + "v1/launcher/discord/start"), new Uri(url.GetLeftPart(UriPartial.Path)));
            Assert.Equal(4, q.Count);
            Assert.Equal(signup ? "signup" : "login", q["mode"]);
            Assert.Equal(32, q["state"]!.Length);
            Assert.Equal(43, q["code_challenge"]!.Length);
            srv.DiscordCodes[code] = (q["code_challenge"]!, signup);
            callback = Get(new Uri($"http://127.0.0.1:{q["port"]}/cb"), $"?state={q["state"]}&code={code}");
            return true;
        }, TimeSpan.FromSeconds(6));
        Assert.True(result.Ok, result.Error);
        using var page = await callback!;
        Assert.Equal(HttpStatusCode.OK, page.StatusCode);
        Assert.Equal("Orbit", account.AccountName);
        var (path, body) = Assert.Single(srv.Requests);
        Assert.Equal("/v1/launcher/discord/exchange", path);
        var payload = JsonNode.Parse(body)!;
        Assert.Equal(signup ? registration.Password : null, (string?)payload["account"]?["password"]);
        Assert.Equal(signup ? false : (bool?)null, (bool?)payload["visible"]);
        Assert.Empty(srv.DiscordCodes);
        var saved = dir.AllText();
        Assert.DoesNotContain(code, saved);
        Assert.DoesNotContain((string)payload["code_verifier"]!, saved);
        Assert.DoesNotContain(registration.Password, saved);
        var login = await account.RequestGameLoginAsync();
        Assert.True(login.Ok, login.Warning);
        Assert.StartsWith("Orbit#l", login.Login);
    }

    [Fact]
    public async Task Discord_Denial_And_Invalid_Registration_Do_Not_Exchange_A_Code()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        var invalid = await account.SignInWithDiscordAsync(false, new DiscordRegistration("","","", false),
            _ => throw new InvalidOperationException());
        Assert.False(invalid.Ok);
        var denied = await account.SignInWithDiscordAsync(false, openBrowser: url =>
        {
            var q = HttpUtility.ParseQueryString(url.Query);
            _ = Get(new Uri($"http://127.0.0.1:{q["port"]}/cb"), $"?state={q["state"]}&error=access_denied");
            return true;
        }, timeout: TimeSpan.FromSeconds(6));
        Assert.False(denied.Ok);
        Assert.Contains("Discord", denied.Error);
        Assert.Empty(srv.Requests);
        Assert.Empty(srv.Devices);
    }
}
