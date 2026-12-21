using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace NexusAscension.Launcher.Core;

/// <summary>PKCE (RFC 7636, method S256) and the random values of one sign-in attempt.</summary>
public static class Pkce
{
    /// <summary>A code verifier: 32 random bytes as base64url, 43 characters (RFC 7636 4.1 allows 43 to 128).</summary>
    public static string NewVerifier() => NewToken(32);

    /// <summary>The code challenge for a verifier: base64url(SHA-256(ASCII(verifier))), no padding (RFC 7636 4.2).</summary>
    public static string Challenge(string verifier) => Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));

    /// <summary>Random bytes as base64url, for a verifier, a <c>state</c> or a <c>nonce</c>. Fresh for every attempt.</summary>
    public static string NewToken(int bytes) => Base64Url(RandomNumberGenerator.GetBytes(bytes));

    public static string Base64Url(byte[] data) => Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}

/// <summary>What the browser leg hands to authd: the authorization code and the secrets that go with it.</summary>
/// <param name="Code">One-time authorization code.</param>
/// <param name="Verifier">The PKCE verifier whose challenge went in the authorization request.</param>
/// <param name="RedirectUri">The exact loopback redirect that was used (Google and authd both check it).</param>
/// <param name="Nonce">The nonce sent in the authorization request; used by Google only.</param>
public sealed record BrowserAuthCode(string Code, string Verifier, string RedirectUri, string Nonce)
{
    // Never print the code or the verifier.
    public override string ToString() => "BrowserAuthCode { (redacted) }";
}

public enum BrowserFlowOutcome { Ok, Cancelled, TimedOut, Denied, Failed }

public sealed record BrowserFlowResult(BrowserFlowOutcome Outcome, BrowserAuthCode? Code, string? Error)
{
    public bool Ok => Outcome == BrowserFlowOutcome.Ok && Code is not null;
}

/// <summary>
/// The browser half of "Sign in with Google": OAuth 2.0 authorization code with
/// PKCE and a loopback redirect (RFC 8252 7.3). It opens the system browser on Google's consent page, listens on
/// <c>http://127.0.0.1:&lt;random port&gt;/cb</c> for the redirect, checks the fresh <c>state</c> and hands back the code.
/// The launcher never sees a Google password, and exchanging the code is authd's job (it holds the client secret).
/// <para>
/// The listener takes exactly one valid callback: requests with a wrong or missing <c>state</c> are answered 400 and
/// ignored (a stray or forged request can neither complete nor abort the sign-in), and after the first valid one the
/// listener is closed, so a replayed callback finds nothing. It gives up after <c>timeout</c>, or when cancelled.
/// </para>
/// </summary>
public sealed class GoogleLoopbackFlow
{
    public const string AuthorizationEndpoint = "https://accounts.google.com/o/oauth2/v2/auth";
    public const string Scopes = "openid email";
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromMinutes(3);

    readonly string _clientId;
    readonly Func<Uri, bool> _openBrowser;
    readonly TimeSpan _timeout;
    readonly string _authEndpoint;

    /// <param name="clientId">The Google OAuth client id (public; from the server profile).</param>
    /// <param name="openBrowser">Opens a URL in the system browser; false when it could not.</param>
    /// <param name="timeout">How long to wait for the player to finish in the browser.</param>
    /// <param name="authorizationEndpoint">Only tests change it.</param>
    public GoogleLoopbackFlow(string clientId, Func<Uri, bool> openBrowser, TimeSpan? timeout = null, string authorizationEndpoint = AuthorizationEndpoint)
    {
        _clientId = clientId;
        _openBrowser = openBrowser;
        _timeout = timeout ?? DefaultTimeout;
        _authEndpoint = authorizationEndpoint;
    }

    /// <summary>The authorization request the browser is sent to.</summary>
    public static Uri BuildAuthorizationUri(string endpoint, string clientId, string redirectUri, string state, string nonce, string challenge)
    {
        string q = string.Join('&', new (string K, string V)[]
        {
            ("client_id", clientId), ("redirect_uri", redirectUri), ("response_type", "code"), ("scope", Scopes),
            ("state", state), ("nonce", nonce), ("code_challenge", challenge), ("code_challenge_method", "S256"),
            ("prompt", "select_account"),
        }.Select(p => $"{p.K}={Uri.EscapeDataString(p.V)}"));
        return new Uri($"{endpoint}?{q}");
    }

    public Task<BrowserFlowResult> RunAsync(CancellationToken ct = default) =>
        new BrowserLoopbackFlow("Google", _openBrowser, _timeout,
            (redirect, state, nonce, challenge) => BuildAuthorizationUri(_authEndpoint, _clientId, redirect, state, nonce, challenge))
            .RunAsync(ct);
}

/// <summary>Common single-use loopback listener. Providers choose only the outbound authorization URL.</summary>
internal sealed class BrowserLoopbackFlow(string provider, Func<Uri, bool> openBrowser, TimeSpan timeout,
    Func<string, string, string, string, Uri> authorize)
{
    public async Task<BrowserFlowResult> RunAsync(CancellationToken ct)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        try { listener.Start(1); }
        catch (SocketException) { return Fail(BrowserFlowOutcome.Failed, "Couldn't listen on this computer for the browser's answer."); }
        try
        {
            int port = ((IPEndPoint)listener.LocalEndpoint).Port;
            string redirect = $"http://127.0.0.1:{port}/cb";
            string verifier = Pkce.NewVerifier(), state = Pkce.NewToken(24), nonce = Pkce.NewToken(24);
            Uri url = authorize(redirect, state, nonce, Pkce.Challenge(verifier));

            using var timeoutCts = new CancellationTokenSource(timeout);
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, timeoutCts.Token);
            bool opened;
            try { opened = openBrowser(url); }
            catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or PlatformNotSupportedException) { opened = false; }
            if (!opened)
                return Fail(BrowserFlowOutcome.Failed, "Couldn't open your web browser.");

            try
            {
                while (true)
                {
                    using TcpClient client = await listener.AcceptTcpClientAsync(linked.Token);
                    CallbackOutcome o = await HandleAsync(client, state, port, linked.Token);
                    switch (o.Kind)
                    {
                        case CallbackKind.Code:
                            return new(BrowserFlowOutcome.Ok, new BrowserAuthCode(o.Value!, verifier, redirect, nonce), null);
                        case CallbackKind.Denied:
                            return Fail(BrowserFlowOutcome.Denied, $"{provider} sign-in was cancelled in the browser.");
                        case CallbackKind.Error when provider == "Discord" && o.Value == "signup_closed":
                            return Fail(BrowserFlowOutcome.Failed, "New accounts aren't being created on this server right now.");
                        case CallbackKind.Error:
                            return Fail(BrowserFlowOutcome.Failed, $"{provider} couldn't complete the sign-in. Try again.");
                        // Ignored: not ours (favicon, a wrong state, junk). Keep waiting.
                    }
                }
            }
            catch (OperationCanceledException)
            {
                return ct.IsCancellationRequested
                    ? Fail(BrowserFlowOutcome.Cancelled, $"{provider} sign-in was cancelled.")
                    : Fail(BrowserFlowOutcome.TimedOut, $"{provider} sign-in timed out waiting for the browser. Try again.");
            }
        }
        finally
        {
            listener.Stop();
        }
    }

    static BrowserFlowResult Fail(BrowserFlowOutcome outcome, string error) => new(outcome, null, error);

    enum CallbackKind { Ignored, Code, Denied, Error }

    readonly record struct CallbackOutcome(CallbackKind Kind, string? Value = null);

    /// <summary>Read one request, answer it, and say what it was. Never throws on a bad peer.</summary>
    static async Task<CallbackOutcome> HandleAsync(TcpClient client, string state, int port, CancellationToken ct)
    {
        try
        {
            using var read = CancellationTokenSource.CreateLinkedTokenSource(ct);
            read.CancelAfter(TimeSpan.FromSeconds(5));
            NetworkStream stream = client.GetStream();
            string? head = await ReadHeadAsync(stream, read.Token);
            if (head is null)
                return new(CallbackKind.Ignored);
            string[] lines = head.Split("\r\n");
            string[] first = lines[0].Split(' ');
            if (first.Length != 3)
            {
                await RespondAsync(stream, 400, Page("Bad request"), ct);
                return new(CallbackKind.Ignored);
            }
            var outcome = ParseCallback(first[0], first[1], lines.Skip(1), state, port);
            switch (outcome.Status)
            {
                case 200:
                    await RespondAsync(stream, 200, Page(outcome.Result.Kind == CallbackKind.Code
                        ? "Return to the launcher to finish signing in. You can close this tab."
                        : "Sign-in was not completed. You can close this tab and return to the launcher."), ct);
                    return outcome.Result;
                default:
                    await RespondAsync(stream, outcome.Status, Page(outcome.Status == 404 ? "Not found" : "This sign-in link isn't valid. Return to the launcher and try again."), ct);
                    return new(CallbackKind.Ignored);
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw; // the whole sign-in was cancelled or timed out: RunAsync reports it
        }
        catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException or OperationCanceledException)
        {
            return new(CallbackKind.Ignored); // a peer that hung up or sent nothing for 5 s
        }
    }

    /// <summary>Decide what a request means: (HTTP status to answer, what it was).</summary>
    static (int Status, CallbackOutcome Result) ParseCallback(string method, string target, IEnumerable<string> headerLines, string expectedState, int port)
    {
        if (method != "GET")
            return (405, new(CallbackKind.Ignored));
        int q = target.IndexOf('?');
        string path = q < 0 ? target : target[..q];
        if (path != "/cb")
            return (404, new(CallbackKind.Ignored));
        // Only a request addressed to this loopback listener (a browser sends exactly Host: 127.0.0.1:<this port>).
        string? host = headerLines.Select(l => l.Split(':', 2)).FirstOrDefault(p => p.Length == 2 && p[0].Equals("Host", StringComparison.OrdinalIgnoreCase))?[1].Trim();
        if (host != $"127.0.0.1:{port}")
            return (400, new(CallbackKind.Ignored));
        Dictionary<string, string> p = ParseQuery(q < 0 ? "" : target[(q + 1)..]);
        if (!p.TryGetValue("state", out string? got) || !FixedTimeEquals(got, expectedState))
            return (400, new(CallbackKind.Ignored));
        if (p.TryGetValue("error", out string? err))
            return (200, new(err == "access_denied" ? CallbackKind.Denied : CallbackKind.Error, err));
        if (!p.TryGetValue("code", out string? code) || code.Length is 0 or > 512 || code.Any(c => c < 0x21 || c > 0x7e))
            return (400, new(CallbackKind.Ignored));
        return (200, new(CallbackKind.Code, code));
    }

    static bool FixedTimeEquals(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(a), Encoding.UTF8.GetBytes(b));

    static Dictionary<string, string> ParseQuery(string query)
    {
        var d = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (string part in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            string[] kv = part.Split('=', 2);
            try { d.TryAdd(Uri.UnescapeDataString(kv[0].Replace('+', ' ')), kv.Length == 2 ? Uri.UnescapeDataString(kv[1].Replace('+', ' ')) : ""); }
            catch (UriFormatException) { }
        }
        return d;
    }

    static async Task<string?> ReadHeadAsync(NetworkStream s, CancellationToken ct)
    {
        var buf = new byte[8192];
        int n = 0;
        while (n < buf.Length)
        {
            int r = await s.ReadAsync(buf.AsMemory(n), ct);
            if (r == 0)
                return null;
            n += r;
            string text = Encoding.ASCII.GetString(buf, 0, n);
            int end = text.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            if (end >= 0)
                return text[..end];
        }
        return null;
    }

    static string Page(string message) =>
        $"<!doctype html><html><head><meta charset=\"utf-8\"><title>Nexus Ascension</title></head><body style=\"font-family:sans-serif;background:#070d15;color:#e6f1f5;text-align:center;padding-top:20vh\"><h2>Nexus Ascension</h2><p>{WebUtility.HtmlEncode(message)}</p></body></html>";

    static async Task RespondAsync(NetworkStream s, int status, string html, CancellationToken ct)
    {
        string reason = status switch { 200 => "OK", 400 => "Bad Request", 404 => "Not Found", _ => "Method Not Allowed" };
        byte[] body = Encoding.UTF8.GetBytes(html);
        string head = $"HTTP/1.1 {status} {reason}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.Length}\r\n" +
                      "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n";
        await s.WriteAsync(Encoding.ASCII.GetBytes(head), ct);
        await s.WriteAsync(body, ct);
        await s.FlushAsync(ct);
    }
}

/// <summary>Opens a URL in the system's default browser.</summary>
public static class SystemBrowser
{
    public static bool Open(Uri url)
    {
        // Only secure browser destinations or local test pages.
        if (url.Scheme != Uri.UriSchemeHttps && !(url.Scheme == Uri.UriSchemeHttp && url.IsLoopback))
            return false;
        try
        {
            Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true })?.Dispose();
            return true;
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or PlatformNotSupportedException)
        {
            return false;
        }
    }
}
