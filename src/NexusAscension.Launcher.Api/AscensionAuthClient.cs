using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace NexusAscension.Launcher.Api;

/// <summary>A launcher device registered with Nexus Ascension's authd: the permanent sign-in.</summary>
/// <param name="AccountName">The account's login name, as the game client is given it.</param>
/// <param name="DeviceId">Public id of this device's credential.</param>
/// <param name="DeviceSecret">The secret that proves it. Stored instead of the password; never logged.</param>
/// <param name="ExpiresAt">When authd forgets the device unless it is used again.</param>
public sealed record AscensionDevice(string AccountName, string DeviceId, string DeviceSecret, DateTimeOffset? ExpiresAt);

/// <summary>
/// A one-time game login: the client starts with <c>/account Login /password Password</c> and logs in by itself
/// through its normal STS sign-in. authd accepts the pair once, within <see cref="ExpiresIn"/> seconds.
/// </summary>
public sealed record AscensionLaunchLogin(string Login, string Password, int ExpiresIn);

public sealed record AscensionResult<T>(T? Value, string? Error, bool Revoked = false)
{
    public bool Success => Value is not null;
}

/// <summary>
/// Client for authd's launcher API: JSON over HTTPS, plain HTTP only
/// on loopback or a private LAN address (<see cref="UrlPolicy"/>). The launcher never stores the password: sign-in
/// trades it for a device credential, and each Play trades that for a one-time game login.
/// Every request has a connect timeout and an overall timeout; certificates are validated by the platform (there is no
/// override); redirects are not followed, so a request carrying a secret can't be bounced to another address.
/// </summary>
public sealed class AscensionAuthClient : IDisposable
{
    /// <summary>The one message for an unknown account and a wrong password.</summary>
    public const string BadCredentials = "Wrong account name or password.";

    public const string UserAgent = "NexusAscensionLauncher/0.6";

    /// <summary>The whole request, from connect to the last byte of the reply.</summary>
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(15);

    readonly HttpClient _http;

    public Uri BaseUri { get; }

    public AscensionAuthClient(Uri baseUri, TimeSpan? timeout = null)
    {
        if (UrlPolicy.Problem(baseUri, "login server") is { } problem)
            throw new ArgumentException(problem);
        if (!baseUri.AbsolutePath.EndsWith('/'))
            baseUri = new Uri(baseUri.AbsoluteUri + "/");
        BaseUri = baseUri;
        TimeSpan total = timeout ?? DefaultTimeout;
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            ConnectTimeout = total < TimeSpan.FromSeconds(10) ? total : TimeSpan.FromSeconds(10),
            UseCookies = false,
            UseProxy = true,
            PooledConnectionLifetime = TimeSpan.FromMinutes(2),
        };
        // replies are a few hundred bytes; anything far larger is not authd
        _http = new HttpClient(handler) { BaseAddress = baseUri, Timeout = total, MaxResponseContentBufferSize = 64 * 1024 };
        _http.DefaultRequestHeaders.UserAgent.ParseAdd(UserAgent);
    }

    /// <summary>Checks the password and registers this device. POST v1/launcher/sign-in.</summary>
    public async Task<AscensionResult<AscensionDevice>> SignInAsync(string login, string password, string deviceName,
        CancellationToken ct = default)
    {
        var (reply, error, revoked) = await PostAsync<SignInReply>("v1/launcher/sign-in",
            new SignInRequest(login, password, deviceName), ct);
        if (reply is null)
            return new(null, error, revoked);
        if (string.IsNullOrEmpty(reply.DeviceId) || string.IsNullOrEmpty(reply.DeviceSecret))
            return new(null, "The login server's sign-in reply is missing the device credential.");
        return new(new AscensionDevice(reply.AccountName ?? login, reply.DeviceId, reply.DeviceSecret, reply.ExpiresAt), null);
    }

    /// <summary>
    /// Creates a standard account (name, email, password) and registers this device, so the launcher is signed in at once:
    /// the reply is the same as a sign-in's. POST v1/launcher/sign-up. The password goes out once, over TLS.
    /// </summary>
    public async Task<AscensionResult<AscensionDevice>> SignUpAsync(string name, string email, string password, string deviceName,
        CancellationToken ct = default)
    {
        var (reply, error, revoked) = await PostAsync<SignInReply>("v1/launcher/sign-up",
            new SignUpRequest(name, email, password, deviceName), ct, signUp: true);
        if (reply is null)
            return new(null, error, revoked);
        if (string.IsNullOrEmpty(reply.DeviceId) || string.IsNullOrEmpty(reply.DeviceSecret))
            return new(null, "The login server's sign-up reply is missing the device credential.");
        return new(new AscensionDevice(reply.AccountName ?? name, reply.DeviceId, reply.DeviceSecret, reply.ExpiresAt), null);
    }

    /// <summary>
    /// Trades a Google authorization code for a device. authd exchanges the code with Google, checks the ID
    /// token and keys the account on Google's <c>sub</c>; the first sign-in creates the account. POST
    /// v1/launcher/sign-in/google. <paramref name="created"/> reports whether this made the account.
    /// </summary>
    public async Task<AscensionResult<AscensionDevice>> SignInWithGoogleAsync(string code, string codeVerifier, string redirectUri,
        string nonce, string deviceName, CancellationToken ct = default)
    {
        var (reply, error, revoked) = await PostAsync<SignInReply>("v1/launcher/sign-in/google",
            new GoogleSignInRequest(code, codeVerifier, redirectUri, nonce, deviceName), ct);
        if (reply is null)
            return new(null, error, revoked);
        if (string.IsNullOrEmpty(reply.DeviceId) || string.IsNullOrEmpty(reply.DeviceSecret) || string.IsNullOrEmpty(reply.AccountName))
            return new(null, "The login server's sign-in reply is missing the device credential.");
        return new(new AscensionDevice(reply.AccountName, reply.DeviceId, reply.DeviceSecret, reply.ExpiresAt), null);
    }

    /// <summary>A one-time game login for this device. POST v1/launcher/launch.</summary>
    public async Task<AscensionResult<AscensionLaunchLogin>> RequestLaunchAsync(string deviceId, string deviceSecret,
        CancellationToken ct = default)
    {
        var (reply, error, revoked) = await PostAsync<LaunchReply>("v1/launcher/launch",
            new DeviceRequest(deviceId, deviceSecret), ct);
        if (reply is null)
            return new(null, error, revoked);
        if (string.IsNullOrEmpty(reply.Login) || string.IsNullOrEmpty(reply.Password))
            return new(null, "The login server's launch reply is missing the game login.");
        return new(new AscensionLaunchLogin(reply.Login, reply.Password, reply.ExpiresIn), null);
    }

    /// <summary>Forgets this device on the server. POST v1/launcher/sign-out. Best effort.</summary>
    public async Task<bool> SignOutAsync(string deviceId, string deviceSecret, CancellationToken ct = default)
    {
        var (_, error, _) = await PostAsync<Empty>("v1/launcher/sign-out", new DeviceRequest(deviceId, deviceSecret), ct);
        return error is null;
    }

    async Task<(T? Reply, string? Error, bool Revoked)> PostAsync<T>(string path, object body, CancellationToken ct, bool signUp = false)
        where T : class
    {
        try
        {
            // a buffered body (Content-Length, not chunked), so a minimal HTTP server can read it
            using var content = new StringContent(JsonSerializer.Serialize(body, body.GetType()), Encoding.UTF8, "application/json");
            using HttpResponseMessage resp = await _http.PostAsync(path, content, ct);
            if (resp.IsSuccessStatusCode)
            {
                if (typeof(T) == typeof(Empty))
                    return ((T)(object)Empty.Value, null, false);
                T? reply = await resp.Content.ReadFromJsonAsync<T>(ct);
                return reply is null ? (null, "The login server sent an empty reply.", false) : (reply, null, false);
            }

            ErrorReply? err = null;
            try { err = await resp.Content.ReadFromJsonAsync<ErrorReply>(ct); }
            catch { /* not JSON: describe by status */ }
            return (null, Describe((int)resp.StatusCode, err, signUp), err?.Error is "device_revoked" or "device_expired");
        }
        catch (TaskCanceledException) when (!ct.IsCancellationRequested)
        {
            return (null, "The login server did not answer in time. Check your connection and try again.", false);
        }
        catch (HttpRequestException ex) when (ex.InnerException is System.Security.Authentication.AuthenticationException)
        {
            return (null, "The login server's certificate could not be verified, so the launcher did not send anything.", false);
        }
        catch (HttpRequestException)
        {
            return (null, $"Couldn't reach the login server at {BaseUri.Host}. Check your connection and the server profile in Settings.", false);
        }
        catch (JsonException)
        {
            return (null, "The login server sent a reply the launcher doesn't understand.", false);
        }
    }

    // One message for an unknown account and a wrong password: authd answers both with bad_credentials, and the
    // launcher must not tell them apart either.
    static string Describe(int status, ErrorReply? err, bool signUp = false) => err?.Error switch
    {
        "bad_credentials" => BadCredentials,
        "locked" => "This account is locked or not confirmed yet.",
        "closed" => "This account is closed.",
        "closed_testing" => "Your account is ready, but the game is in closed testing and isn't open to play yet. Follow our Discord for news.",
        "rate_limited" => err.RetrySeconds is > 0
            ? $"Too many attempts; try again in {err.RetrySeconds} s."
            : "Too many attempts; try again later.",
        "device_revoked" or "device_expired" => "This computer was signed out; sign in again.",
        "unavailable" => "The login server is busy or down; try again shortly.",
        "upstream_unavailable" => "The login server couldn't reach Google just now; try again shortly.",
        "email_in_use" => signUp
            ? "That email address is already registered. Sign in instead, or use a different email."
            : "This email already has an account. Sign in with its password, or contact support.",
        "name_taken" => "That account name is taken. Try another.",
        "name_invalid" => "That account name isn't allowed. Use letters and numbers, without spaces, and try again.",
        "email_invalid" => "That doesn't look like a valid email address.",
        "password_weak" => "That password is too easy to guess. Use at least 10 characters that aren't a common password.",
        "signup_closed" => "New accounts aren't being created on this server right now.",
        "not_found" when signUp && status == 404 => "This server doesn't offer account sign-up yet.",
        "not_found" when status == 404 => "This server doesn't offer Google sign-in.",
        _ when status is >= 300 and < 400 => $"The login server answered with a redirect ({status}), which the launcher doesn't follow.",
        { } code => $"Login server error: {code} ({status}).",
        null => $"Login server error ({status}).",
    };

    public void Dispose() => _http.Dispose();

    sealed record SignInRequest(
        [property: JsonPropertyName("login")] string Login,
        [property: JsonPropertyName("password")] string Password,
        [property: JsonPropertyName("device_name")] string DeviceName);

    sealed record SignUpRequest(
        [property: JsonPropertyName("name")] string Name,
        [property: JsonPropertyName("email")] string Email,
        [property: JsonPropertyName("password")] string Password,
        [property: JsonPropertyName("device_name")] string DeviceName);

    sealed record GoogleSignInRequest(
        [property: JsonPropertyName("code")] string Code,
        [property: JsonPropertyName("code_verifier")] string CodeVerifier,
        [property: JsonPropertyName("redirect_uri")] string RedirectUri,
        [property: JsonPropertyName("nonce")] string Nonce,
        [property: JsonPropertyName("device_name")] string DeviceName);

    sealed record DeviceRequest(
        [property: JsonPropertyName("device_id")] string DeviceId,
        [property: JsonPropertyName("device_secret")] string DeviceSecret);

    sealed record SignInReply(
        [property: JsonPropertyName("account_name")] string? AccountName,
        [property: JsonPropertyName("device_id")] string? DeviceId,
        [property: JsonPropertyName("device_secret")] string? DeviceSecret,
        [property: JsonPropertyName("expires_at")] DateTimeOffset? ExpiresAt);

    sealed record LaunchReply(
        [property: JsonPropertyName("login")] string? Login,
        [property: JsonPropertyName("password")] string? Password,
        [property: JsonPropertyName("expires_in")] int ExpiresIn);

    sealed record ErrorReply(
        [property: JsonPropertyName("error")] string? Error,
        [property: JsonPropertyName("retry_seconds")] int? RetrySeconds);

    sealed class Empty
    {
        public static readonly Empty Value = new();
    }
}
