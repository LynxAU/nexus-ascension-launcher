using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace NexusAscension.Launcher.Core.Updater;

/// <summary>One downloadable file of a release: the launcher's zip for one platform.</summary>
public sealed record UpdateAsset
{
    /// <summary>"win-x64" or "linux-x64".</summary>
    [JsonPropertyName("rid")] public string Rid { get; init; } = "";
    [JsonPropertyName("name")] public string Name { get; init; } = "";
    [JsonPropertyName("size")] public long Size { get; init; }
    [JsonPropertyName("sha256")] public string Sha256 { get; init; } = "";
}

/// <summary>
/// release.json, schema version 1. The maintainer signs its exact bytes (release.json.sig), so a manifest is only
/// read after <see cref="UpdateTrust.Verify"/> accepted it.
/// </summary>
public sealed record UpdateManifest
{
    [JsonPropertyName("v")] public int V { get; init; }
    [JsonPropertyName("version")] public string Version { get; init; } = "";
    [JsonPropertyName("published")] public string? Published { get; init; }
    [JsonPropertyName("notes")] public string? Notes { get; init; }
    [JsonPropertyName("assets")] public List<UpdateAsset> Assets { get; init; } = [];

    public UpdateAsset? AssetFor(string rid) => Assets.FirstOrDefault(a => a.Rid == rid);
}

public sealed record ManifestResult(UpdateManifest? Manifest, string? Error);

public static partial class UpdateManifestReader
{
    public const int MaxManifestBytes = 64 * 1024;
    public const long MaxAssetBytes = 400L * 1024 * 1024;
    public static readonly string[] Rids = ["win-x64", "linux-x64"];

    /// <summary>The zip a release carries for <paramref name="rid"/> (the public repo's release workflow names it).</summary>
    public static string AssetName(string version, string rid) => $"nexus-ascension-launcher-v{version}-{rid}.zip";

    public static ManifestResult Parse(ReadOnlySpan<byte> json)
    {
        if (json.Length is 0 or > MaxManifestBytes)
            return new(null, "The release manifest has an unexpected size.");
        UpdateManifest? m;
        try
        {
            m = JsonSerializer.Deserialize<UpdateManifest>(json);
        }
        catch (Exception ex) when (ex is JsonException or NotSupportedException)
        {
            return new(null, "The release manifest isn't valid JSON.");
        }
        if (m is null)
            return new(null, "The release manifest is empty.");
        if (m.V != 1)
            return new(null, $"The release manifest has schema version {m.V}; this launcher reads version 1.");
        if (!UpdateVersion.TryParse(m.Version, strict: true, out _))
            return new(null, "The release manifest has no valid version.");
        var seen = new HashSet<string>();
        foreach (UpdateAsset a in m.Assets ?? [])
        {
            if (!Rids.Contains(a.Rid) || !seen.Add(a.Rid))
                return new(null, "The release manifest lists an unknown or repeated platform.");
            if (a.Name != AssetName(m.Version, a.Rid))
                return new(null, $"The release manifest names an unexpected file for {a.Rid}.");
            if (a.Size is <= 0 or > MaxAssetBytes)
                return new(null, $"The release manifest gives a bad size for {a.Rid}.");
            if (!Sha256Text().IsMatch(a.Sha256))
                return new(null, $"The release manifest gives a bad checksum for {a.Rid}.");
        }
        return new(m with { Assets = m.Assets ?? [], Notes = m.Notes is { Length: > 500 } n ? n[..500] : m.Notes }, null);
    }

    [GeneratedRegex("^[0-9a-fA-F]{64}$")]
    private static partial Regex Sha256Text();
}

/// <summary>Major.Minor.Patch versions: the assembly's informational version (without its +sha) against the manifest's.</summary>
public static partial class UpdateVersion
{
    /// <summary>
    /// <paramref name="strict"/> wants exactly "1.2.3" (what a manifest and a tag carry); otherwise a "+sha" or
    /// "-pre" suffix is ignored (the running assembly's informational version).
    /// </summary>
    public static bool TryParse(string? text, bool strict, out Version version)
    {
        version = new Version(0, 0, 0);
        if (string.IsNullOrWhiteSpace(text))
            return false;
        string core = strict ? text : text.Split('+')[0].Split('-')[0];
        Match m = Triple().Match(core);
        if (!m.Success || !int.TryParse(m.Groups[1].Value, out int a) || !int.TryParse(m.Groups[2].Value, out int b)
            || !int.TryParse(m.Groups[3].Value, out int c))
            return false;
        version = new Version(a, b, c);
        return true;
    }

    /// <summary>True when <paramref name="candidate"/> is a newer version than <paramref name="running"/>; false when either doesn't parse.</summary>
    public static bool IsNewer(string? candidate, string? running) =>
        TryParse(candidate, strict: true, out Version c) && TryParse(running, strict: false, out Version r) && c > r;

    [GeneratedRegex(@"^(\d{1,5})\.(\d{1,5})\.(\d{1,5})$")]
    private static partial Regex Triple();
}
