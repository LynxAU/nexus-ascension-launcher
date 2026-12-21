using System.Text.Json;
using System.Text.Json.Nodes;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// Loads and saves config.json in the launcher's folder. On first run (no config.json yet) it imports the previous
/// launcher's config, but only one written for the Nexus Ascension backend (<c>"Backend": "nexus-ascension"</c>); a
/// config without that, or for another server, is ignored. The import takes the game folder, the Proton settings and
/// the endpoints (as a profile); it never reads a credential file, so no stored password or device secret comes
/// along: the player signs in once more.
/// </summary>
public sealed class ConfigStore(LauncherHome home, string? previousConfigPath = null)
{
    static readonly JsonSerializerOptions Indented = new() { WriteIndented = true };

    /// <summary>Set by Load when the config came from the previous launcher, for the status line.</summary>
    public string? Notice { get; private set; }

    public LauncherConfig Load()
    {
        Notice = null;
        try
        {
            if (File.Exists(home.ConfigPath))
                return Normalize(JsonSerializer.Deserialize<LauncherConfig>(File.ReadAllText(home.ConfigPath)) ?? new());
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            Notice = $"Couldn't read {home.ConfigPath} ({ex.Message}); using defaults.";
            return new LauncherConfig();
        }

        if (previousConfigPath is not null && TryImport(previousConfigPath) is { } imported)
        {
            try
            {
                Save(imported);
                Notice = "Imported the game folder and server settings from the previous launcher. Sign in again.";
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                Notice = $"Imported the previous launcher's settings but couldn't save them ({ex.Message}).";
            }
            return imported;
        }
        return new LauncherConfig();
    }

    public void Save(LauncherConfig config)
    {
        home.Ensure();
        string tmp = home.ConfigPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(config, Indented));
        File.Move(tmp, home.ConfigPath, overwrite: true);
    }

    static LauncherConfig Normalize(LauncherConfig c)
    {
        c.Profiles ??= [];
        c.ProtonEnvironment ??= new();
        c.DisabledAddons ??= [];
        c.Gamepad ??= new();
        c.Gamepad.Normalize();
        if (ServerProfiles.Find(c.AllProfiles, c.Profile) is null)
            c.Profile = ServerProfiles.DefaultId;
        return c;
    }

    /// <summary>The previous launcher's config as a new one, or null when it must not be imported.</summary>
    public static LauncherConfig? TryImport(string path)
    {
        JsonObject? old;
        try
        {
            if (!File.Exists(path))
                return null;
            old = JsonNode.Parse(File.ReadAllText(path)) as JsonObject;
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            return null;
        }
        if (old is null || !string.Equals(Str(old, "Backend"), "nexus-ascension", StringComparison.OrdinalIgnoreCase))
            return null;

        var config = new LauncherConfig();
        string? gamePath = Str(old, "GamePath");
        if (string.IsNullOrWhiteSpace(gamePath))
            gamePath = Str(old, "ShimPath");
        config.GamePath = GameInstall.Normalize(gamePath);
        if (Str(old, "UmuRunPath") is { Length: > 0 } umu) config.UmuRunPath = umu;
        if (Str(old, "ProtonPath") is { Length: > 0 } proton) config.ProtonPath = proton;
        if (Str(old, "WinePrefix") is { Length: > 0 } prefix) config.WinePrefix = prefix;
        if (old["ProtonEnvironment"] is JsonObject env)
            foreach (var (k, v) in env)
                if (v is JsonValue jv && jv.TryGetValue(out string? s))
                    config.ProtonEnvironment[k] = s;

        // The endpoints: a built-in profile when they match one, else an "imported" profile.
        string host = Str(old, "ServerHost") ?? "127.0.0.1";
        var imported = new ServerProfile
        {
            Id = "imported",
            Name = "Imported",
            AuthApiUrl = Str(old, "AuthApiUrl") ?? $"http://{host}:{ServerProfiles.AuthApiPort}/",
            StsHost = host,
            StsPort = Int(old, "StsPort") ?? ServerProfiles.StsPort,
            LoginHost = host,
            LoginPort = Int(old, "AuthPort") ?? ServerProfiles.LoginPort,
            RealmHost = host,
            RealmPort = Int(old, "WorldPort") ?? ServerProfiles.RealmPort,
            FeedUrl = ServerProfiles.DefaultFeedUrl,
        };
        ServerProfile? same = ServerProfiles.BuiltIn.FirstOrDefault(b => b with { Id = "imported", Name = "Imported" } == imported);
        if (same is not null)
            config.Profile = same.Id;
        else if (imported.Problem() is null)
        {
            config.Profiles.Add(imported);
            config.Profile = imported.Id;
        }
        return config;
    }

    static string? Str(JsonObject o, string key) =>
        o[key] is JsonValue v && v.TryGetValue(out string? s) ? s : null;

    static int? Int(JsonObject o, string key) =>
        o[key] is JsonValue v && v.TryGetValue(out int i) ? i : null;
}
