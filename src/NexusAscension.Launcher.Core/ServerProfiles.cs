using System.Text.Json.Serialization;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// One Nexus Ascension deployment the launcher can talk to. The client's command line carries host names only
/// (<c>/auth</c> = the login host, <c>/authNc</c> = the STS host); the ports here are what the launcher's status probes
/// use and what the engine listens on by default.
/// </summary>
public sealed record ServerProfile
{
    /// <summary>Short id for config files and <c>--profile</c>.</summary>
    public string Id { get; init; } = "";

    /// <summary>What Settings shows.</summary>
    public string Name { get; init; } = "";

    /// <summary>authd's launcher API (sign-in, one-time game logins, sign-out). See <see cref="UrlPolicy"/>.</summary>
    public string AuthApiUrl { get; init; } = "";

    /// <summary>authd's STS listener: the game client's own sign-in (passed as <c>/authNc</c>).</summary>
    public string StsHost { get; init; } = "";
    public int StsPort { get; init; } = ServerProfiles.StsPort;

    /// <summary>authd's login connection (passed as <c>/auth</c>; the client connects on 23115).</summary>
    public string LoginHost { get; init; } = "";
    public int LoginPort { get; init; } = ServerProfiles.LoginPort;

    /// <summary>
    /// The realm connection (realm 1). The client is sent there by the login server, so this is
    /// only probed for the status panel.
    /// </summary>
    public string RealmHost { get; init; } = "";
    public int RealmPort { get; init; } = ServerProfiles.RealmPort;

    /// <summary>The news and status feed (docs/launcher-feed.md). Empty: no feed.</summary>
    public string FeedUrl { get; init; } = "";

    /// <summary>
    /// The Google OAuth client id for "Sign in with Google" (public, not a secret; the same id authd's <c>[google]</c>
    /// section has). Empty: this server offers no Google sign-in and the button is hidden.
    /// </summary>
    public string GoogleClientId { get; init; } = "";

    /// <summary>Null when the profile can be used; otherwise what is wrong with it.</summary>
    public string? Problem()
    {
        if (string.IsNullOrWhiteSpace(Id))
            return "A server profile has no Id.";
        if (UrlPolicy.Problem(AuthApiUrl, "login server") is { } api)
            return api;
        if (!ValidHost(StsHost) || !ValidHost(LoginHost) || !ValidHost(RealmHost))
            return $"Server profile '{Id}' has an empty or invalid host name.";
        if (!ValidPort(StsPort) || !ValidPort(LoginPort) || !ValidPort(RealmPort))
            return $"Server profile '{Id}' has a port outside 1-65535.";
        if (GoogleClientId.Length > 0 && (GoogleClientId.Length > 256 || GoogleClientId.Any(c => !(char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or '_'))))
            return $"Server profile '{Id}' has an invalid Google client id.";
        if (!string.IsNullOrWhiteSpace(FeedUrl) && UrlPolicy.Problem(FeedUrl, "news feed") is { } feed)
            return feed;
        return null;
    }

    // The client splits its command line on whitespace, and a value must not look like a flag.
    static bool ValidHost(string h) => h.Length is > 0 and <= 253 && (char.IsAsciiLetterOrDigit(h[0]) || h[0] == '[')
        && h.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '-' or ':' or '[' or ']');

    static bool ValidPort(int p) => p is > 0 and <= 65535;

    [JsonIgnore]
    public string Summary => $"{AuthApiUrl.TrimEnd('/')} · login {LoginHost}:{LoginPort} · realm {RealmHost}:{RealmPort}";
}

/// <summary>
/// The endpoint defaults, all in one place. Ports are the server's defaults: the launcher API 23180, the login
/// connection 23115, the STS listener 6600 and realm 1's realm connection 24100.
/// </summary>
public static class ServerProfiles
{
    public const string PublicId = "public";
    public const string LocalId = "local";

    public const int AuthApiPort = 23180;
    public const int StsPort = 6600;
    public const int LoginPort = 23115;
    public const int RealmPort = 24100;

    /// <summary>Where the project site will serve the launcher feed (docs/launcher-feed.md).</summary>
    public const string DefaultFeedUrl = "https://nexusascension.com/launcher/feed.json";

    /// <summary>The public test server.</summary>
    public const string PublicHost = "login.nexusascension.com";

    /// <summary>
    /// The public test server, with Sign in with Google (the "Desktop app" OAuth client of the project's Google Cloud
    /// project; a desktop client id is public by design, the server holds the secret).
    /// </summary>
    public static ServerProfile Public { get; } = new()
    {
        Id = PublicId,
        Name = "Nexus Ascension (public test)",
        AuthApiUrl = $"https://{PublicHost}:{AuthApiPort}/",
        StsHost = PublicHost,
        LoginHost = PublicHost,
        RealmHost = PublicHost,
        FeedUrl = DefaultFeedUrl,
        GoogleClientId = PublicGoogleClientId,
    };

    /// <summary>The public server's Google OAuth client (Desktop app type).</summary>
    public const string PublicGoogleClientId = "389039344789-ob3rhkppoj54tvi0m692ornjdmoqvas7.apps.googleusercontent.com";

    public static ServerProfile Local { get; } = OnHost(LocalId, "This computer", "127.0.0.1");

    public static IReadOnlyList<ServerProfile> BuiltIn { get; } = [Public, Local];

    public const string DefaultId = PublicId;

    /// <summary>Every service on one host with the engine's default ports.</summary>
    public static ServerProfile OnHost(string id, string name, string host) => new()
    {
        Id = id,
        Name = name,
        AuthApiUrl = $"http://{host}:{AuthApiPort}/",
        StsHost = host,
        LoginHost = host,
        RealmHost = host,
        FeedUrl = DefaultFeedUrl,
    };

    /// <summary>The built-in profiles, with the config's own profiles added or replacing a built-in of the same Id.</summary>
    public static IReadOnlyList<ServerProfile> All(IEnumerable<ServerProfile>? configured)
    {
        var list = BuiltIn.ToList();
        foreach (ServerProfile p in configured ?? [])
        {
            if (string.IsNullOrWhiteSpace(p.Id))
                continue;
            int i = list.FindIndex(b => string.Equals(b.Id, p.Id, StringComparison.OrdinalIgnoreCase));
            ServerProfile named = string.IsNullOrWhiteSpace(p.Name) ? p with { Name = p.Id } : p;
            if (i >= 0)
                list[i] = named;
            else
                list.Add(named);
        }
        return list;
    }

    public static ServerProfile? Find(IEnumerable<ServerProfile> profiles, string? id) =>
        profiles.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
}
