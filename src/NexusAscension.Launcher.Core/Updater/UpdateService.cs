namespace NexusAscension.Launcher.Core.Updater;

public enum UpdateOutcome
{
    /// <summary>Updates are off for this build or run.</summary>
    Disabled,
    /// <summary>The latest release has no signed manifest (or none for this platform): not an update, say nothing.</summary>
    NotPublished,
    UpToDate,
    /// <summary>Downloaded, verified and unpacked: <see cref="UpdateResult.Staged"/> is ready to install.</summary>
    Staged,
    Failed,
}

public sealed record UpdateResult(UpdateOutcome Outcome, string? Version = null, StagedUpdate? Staged = null, string? Error = null);

/// <summary>
/// The launcher's self-update: fetch and verify the signed manifest, and if it names a newer version, download that
/// platform's zip, check its size and SHA-256 and unpack it beside the exe. Installing is separate
/// (<see cref="UpdateInstaller"/>) so the caller can wait for the game to close. Any failure leaves the running
/// launcher untouched.
/// </summary>
public sealed class UpdateService(UpdateClient client, string runningVersion, string exePath, string? rid)
{
    /// <summary>Every build from this repository is a public build, so it keeps itself up to date.</summary>
    public static bool IsPublicBuild => true;

    /// <summary>The release platform this process is: win-x64 or linux-x64, else null (no updates).</summary>
    public static string? CurrentRid() =>
        System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture != System.Runtime.InteropServices.Architecture.X64 ? null
        : OperatingSystem.IsWindows() ? "win-x64"
        : OperatingSystem.IsLinux() ? "linux-x64"
        : null;

    /// <summary>False when this process is a dev run (<c>dotnet</c> hosting a dll), which must never be replaced.</summary>
    public static bool IsSelfContainedExe(string? processPath) =>
        !string.IsNullOrEmpty(processPath)
        && !string.Equals(Path.GetFileNameWithoutExtension(processPath), "dotnet", StringComparison.OrdinalIgnoreCase);

    /// <param name="status">Told "Updating to X…" once a newer signed release is found.</param>
    public async Task<UpdateResult> CheckAsync(Action<string>? status = null, CancellationToken ct = default)
    {
        if (rid is null)
            return new(UpdateOutcome.Disabled);
        ManifestFetch fetch = await client.FetchManifestAsync(ct);
        if (!fetch.Published)
            return new(UpdateOutcome.NotPublished);
        if (fetch.Manifest is not { } m)
            return new(UpdateOutcome.Failed, Error: fetch.Error);
        if (!UpdateVersion.IsNewer(m.Version, runningVersion))
            return new(UpdateOutcome.UpToDate, m.Version);
        if (m.AssetFor(rid) is not { } asset)
            return new(UpdateOutcome.NotPublished, m.Version);

        status?.Invoke($"Updating to {m.Version}…");
        string dir = Path.GetDirectoryName(Path.GetFullPath(exePath))!;
        string zip = Path.Combine(dir, $"{UpdateStaging.Prefix}{m.Version}.zip.part");
        try { File.Delete(zip); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        if (await client.DownloadAsync(asset, m.Version, zip, ct) is { } downloadProblem)
            return new(UpdateOutcome.Failed, m.Version, Error: downloadProblem);

        string staging = UpdateStaging.StagingDir(dir, m.Version);
        string? extractProblem = UpdateStaging.Extract(zip, staging);
        try { File.Delete(zip); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        if (extractProblem is not null)
            return new(UpdateOutcome.Failed, m.Version, Error: extractProblem);
        return new(UpdateOutcome.Staged, m.Version, new StagedUpdate(m.Version, staging));
    }
}
