using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace NexusAscension.Launcher.Tests;

/// <summary>
/// An in-process stand-in for authd's launcher API: the three
/// endpoints with authd's bodies, status codes and error codes, on a loopback port. It records every request so tests
/// can check what the launcher sent.
/// </summary>
public sealed class FakeAuthd : IDisposable
{
    readonly HttpListener _listener = new();
    readonly CancellationTokenSource _stop = new();
    readonly Task _loop;
    readonly Dictionary<string, (string Name, string Password)> _accounts = new(StringComparer.OrdinalIgnoreCase);
    readonly ConcurrentDictionary<string, Device> _devices = new();

    public sealed class Device
    {
        public required string Account { get; init; }
        public required string Secret { get; init; }
        public bool Revoked { get; set; }
        public bool Expired { get; set; }
    }

    public string Url { get; }
    public int Port { get; }
    public ConcurrentQueue<(string Path, string Body)> Requests { get; } = new();
    public TimeSpan Delay { get; set; } = TimeSpan.Zero;
    public string? LockedAccount { get; set; }
    /// <summary>An account that signs in but may not enter the game (authd [game_access]): launch answers 403 closed_testing.</summary>
    public string? ClosedTestingAccount { get; set; }
    public int? RateLimitSeconds { get; set; }
    public bool RedirectEverything { get; set; }
    public IReadOnlyDictionary<string, Device> Devices => _devices;

    /// <summary>
    /// Google sign-in: the codes the "browser" was given, with what authd must see with each (the PKCE
    /// challenge, the redirect and the nonce of the authorization request). A code works once.
    /// </summary>
    public ConcurrentDictionary<string, (string Challenge, string Redirect, string Nonce)> GoogleCodes { get; } = new();
    public string? GoogleErrorCode { get; set; }
    public int GoogleErrorStatus { get; set; } = 401;

    /// <summary>Extra GET routes (path → JSON body), for the news feed tests.</summary>
    public ConcurrentDictionary<string, string> Files { get; } = new();

    public FakeAuthd()
    {
        Port = FreePort();
        Url = $"http://127.0.0.1:{Port}/";
        _listener.Prefixes.Add(Url);
        _listener.Start();
        _loop = Task.Run(Loop);
    }

    public FakeAuthd WithAccount(string name, string email, string password)
    {
        _accounts[name] = (name, password);
        _accounts[email] = (name, password);
        return this;
    }

    public static int FreePort()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        int port = ((IPEndPoint)l.LocalEndpoint).Port;
        l.Stop();
        return port;
    }

    async Task Loop()
    {
        while (!_stop.IsCancellationRequested)
        {
            HttpListenerContext ctx;
            try { ctx = await _listener.GetContextAsync(); }
            catch (Exception) when (_stop.IsCancellationRequested) { return; }
            catch (HttpListenerException) { return; }
            catch (ObjectDisposedException) { return; }
            _ = Task.Run(() => Handle(ctx));
        }
    }

    async Task Handle(HttpListenerContext ctx)
    {
        try
        {
            string path = ctx.Request.Url!.AbsolutePath;
            string body = await new StreamReader(ctx.Request.InputStream, Encoding.UTF8).ReadToEndAsync();
            Requests.Enqueue((path, body));
            if (Delay > TimeSpan.Zero)
                await Task.Delay(Delay, _stop.Token);
            if (RedirectEverything)
            {
                ctx.Response.StatusCode = 307;
                ctx.Response.Headers["Location"] = "http://127.0.0.1:1/elsewhere";
                ctx.Response.Close();
                return;
            }
            if (ctx.Request.HttpMethod == "GET" && Files.TryGetValue(path, out string? file))
            {
                Reply(ctx, 200, file);
                return;
            }
            if (RateLimitSeconds is { } wait)
            {
                Reply(ctx, 429, $"{{\"error\":\"rate_limited\",\"retry_seconds\":{wait}}}");
                return;
            }
            JsonObject? req = body.Length > 0 ? JsonNode.Parse(body) as JsonObject : null;
            switch (path)
            {
                case "/v1/launcher/sign-in":
                    SignIn(ctx, req!);
                    break;
                case "/v1/launcher/sign-up":
                    SignUp(ctx, req!);
                    break;
                case "/v1/launcher/sign-in/google":
                    GoogleSignIn(ctx, req!);
                    break;
                case "/v1/launcher/launch":
                    DeviceCall(ctx, req!, signOut: false);
                    break;
                case "/v1/launcher/sign-out":
                    DeviceCall(ctx, req!, signOut: true);
                    break;
                default:
                    Reply(ctx, 404, "{\"error\":\"not_found\"}");
                    break;
            }
        }
        catch (Exception) when (_stop.IsCancellationRequested) { }
        catch (HttpListenerException) { }
    }

    void SignIn(HttpListenerContext ctx, JsonObject req)
    {
        string login = (string?)req["login"] ?? "";
        string password = (string?)req["password"] ?? "";
        if (!_accounts.TryGetValue(login, out var acc) || acc.Password != password)
        {
            Reply(ctx, 401, "{\"error\":\"bad_credentials\"}");
            return;
        }
        if (string.Equals(acc.Name, LockedAccount, StringComparison.OrdinalIgnoreCase))
        {
            Reply(ctx, 423, "{\"error\":\"locked\"}");
            return;
        }
        string id = Base32(26), secret = Base32(52);
        _devices[id] = new Device { Account = acc.Name, Secret = secret };
        Reply(ctx, 200, JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["account_name"] = acc.Name, ["device_id"] = id, ["device_secret"] = secret,
            ["expires_at"] = DateTimeOffset.UtcNow.AddDays(90).ToString("yyyy-MM-ddTHH:mm:ssZ"),
        }));
    }

    /// <summary>Set to make sign-up answer with this error code (status 400, or <see cref="SignUpErrorStatus"/>).</summary>
    public string? SignUpErrorCode { get; set; }
    public int SignUpErrorStatus { get; set; } = 409;

    void SignUp(HttpListenerContext ctx, JsonObject req)
    {
        if (SignUpErrorCode is { } e)
        {
            Reply(ctx, SignUpErrorStatus, $"{{\"error\":\"{e}\"}}");
            return;
        }
        string name = (string?)req["name"] ?? "", email = (string?)req["email"] ?? "", password = (string?)req["password"] ?? "";
        if (_accounts.ContainsKey(name))
        {
            Reply(ctx, 409, "{\"error\":\"name_taken\"}");
            return;
        }
        if (_accounts.ContainsKey(email))
        {
            Reply(ctx, 409, "{\"error\":\"email_in_use\"}");
            return;
        }
        WithAccount(name, email, password);
        string id = Base32(26), secret = Base32(52);
        _devices[id] = new Device { Account = name, Secret = secret };
        Reply(ctx, 200, JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["account_name"] = name, ["device_id"] = id, ["device_secret"] = secret,
            ["expires_at"] = DateTimeOffset.UtcNow.AddDays(90).ToString("yyyy-MM-ddTHH:mm:ssZ"),
        }));
    }

    void GoogleSignIn(HttpListenerContext ctx, JsonObject req)
    {
        if (GoogleErrorCode is { } e)
        {
            Reply(ctx, GoogleErrorStatus, $"{{\"error\":\"{e}\"}}");
            return;
        }
        string code = (string?)req["code"] ?? "", verifier = (string?)req["code_verifier"] ?? "";
        if (!GoogleCodes.TryRemove(code, out var grant)
            || Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(Encoding.ASCII.GetBytes(verifier))).TrimEnd('=').Replace('+', '-').Replace('/', '_') != grant.Challenge
            || (string?)req["redirect_uri"] != grant.Redirect || (string?)req["nonce"] != grant.Nonce)
        {
            Reply(ctx, 401, "{\"error\":\"bad_credentials\"}");
            return;
        }
        string id = Base32(26), secret = Base32(52);
        _devices[id] = new Device { Account = "Player_google1", Secret = secret };
        Reply(ctx, 200, JsonSerializer.Serialize(new Dictionary<string, object>
        {
            ["account_name"] = "Player_google1", ["device_id"] = id, ["device_secret"] = secret, ["created"] = true,
            ["expires_at"] = DateTimeOffset.UtcNow.AddDays(90).ToString("yyyy-MM-ddTHH:mm:ssZ"),
        }));
    }

    void DeviceCall(HttpListenerContext ctx, JsonObject req, bool signOut)
    {
        string id = (string?)req["device_id"] ?? "", secret = (string?)req["device_secret"] ?? "";
        if (!_devices.TryGetValue(id, out Device? d) || d.Secret != secret)
        {
            Reply(ctx, 401, "{\"error\":\"device_revoked\"}");
            return;
        }
        if (signOut)
        {
            d.Revoked = true;
            ctx.Response.StatusCode = 204;
            ctx.Response.Close();
            return;
        }
        if (d.Revoked || d.Expired)
        {
            Reply(ctx, 401, d.Revoked ? "{\"error\":\"device_revoked\"}" : "{\"error\":\"device_expired\"}");
            return;
        }
        if (string.Equals(d.Account, ClosedTestingAccount, StringComparison.OrdinalIgnoreCase))
        {
            Reply(ctx, 403, "{\"error\":\"closed_testing\"}");
            return;
        }
        Reply(ctx, 200, JsonSerializer.Serialize(new Dictionary<string, object>
        {
            ["login"] = $"{d.Account}#l{Base32(16)}", ["password"] = Base32(32), ["expires_in"] = 60,
        }));
    }

    static void Reply(HttpListenerContext ctx, int status, string json)
    {
        byte[] b = Encoding.UTF8.GetBytes(json);
        ctx.Response.StatusCode = status;
        ctx.Response.ContentType = "application/json";
        ctx.Response.ContentLength64 = b.Length;
        ctx.Response.OutputStream.Write(b);
        ctx.Response.Close();
    }

    static string Base32(int n)
    {
        const string alphabet = "abcdefghijklmnopqrstuvwxyz234567";
        return new string(Enumerable.Range(0, n).Select(_ => alphabet[Random.Shared.Next(32)]).ToArray());
    }

    public void Dispose()
    {
        _stop.Cancel();
        try { _listener.Stop(); _listener.Close(); } catch { }
        try { _loop.Wait(TimeSpan.FromSeconds(2)); } catch { }
    }
}

/// <summary>A scratch launcher folder, deleted afterwards.</summary>
public sealed class TempDir : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "na-launcher-test-" + Guid.NewGuid().ToString("N"));

    public TempDir() => Directory.CreateDirectory(Path);

    public string Sub(string name)
    {
        string p = System.IO.Path.Combine(Path, name);
        Directory.CreateDirectory(p);
        return p;
    }

    /// <summary>Every byte of every file below this folder, as text, to look for leaked secrets.</summary>
    public string AllText() => string.Concat(Directory.EnumerateFiles(Path, "*", SearchOption.AllDirectories).Select(File.ReadAllText));

    public void Dispose()
    {
        try { Directory.Delete(Path, recursive: true); } catch { }
    }
}
