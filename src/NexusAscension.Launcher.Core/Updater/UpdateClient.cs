using System.Net;
using System.Security.Cryptography;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Core.Updater;

/// <summary>A release.json whose signature checked out. <paramref name="Published"/> is false when the release has none (not an update).</summary>
public sealed record ManifestFetch(UpdateManifest? Manifest, string? Error, bool Published = true);

/// <summary>
/// Fetches the signed manifest and the update zip from the public releases repo. Same care as the news feed: https
/// only, timeouts, size caps, certificate validation by the platform. Redirects are followed by hand and only to
/// GitHub's own hosts (<see cref="UpdateTrust.HostProblem"/>). A failed download never leaves a file behind.
/// </summary>
public sealed class UpdateClient : IDisposable
{
    public const string ReleasesUrl = "https://github.com/LynxAU/nexus-ascension-launcher/releases/";
    public const int MaxRedirects = 5;
    public static readonly TimeSpan ManifestTimeout = TimeSpan.FromSeconds(15);
    public static readonly TimeSpan DownloadTimeout = TimeSpan.FromMinutes(15);

    readonly HttpClient _http;
    readonly string _baseUrl;
    readonly string _publicKeyPem;

    /// <param name="handler">Tests pass a fake; null is a plain handler with redirects off.</param>
    public UpdateClient(HttpMessageHandler? handler = null, string baseUrl = ReleasesUrl, string publicKeyPem = UpdateTrust.PublicKeyPem)
    {
        handler ??= new SocketsHttpHandler { AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(5), UseCookies = false };
        _http = new HttpClient(handler, disposeHandler: true) { Timeout = Timeout.InfiniteTimeSpan };
        _http.DefaultRequestHeaders.UserAgent.ParseAdd(AscensionAuthClient.UserAgent);
        _baseUrl = baseUrl;
        _publicKeyPem = publicKeyPem;
    }

    public void Dispose() => _http.Dispose();

    /// <summary>The latest release's manifest, only if its signature is valid. A release without release.json or its .sig isn't an update.</summary>
    public async Task<ManifestFetch> FetchManifestAsync(CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(ManifestTimeout);
        try
        {
            byte[]? json = await GetSmallAsync("latest/download/release.json", cts.Token);
            byte[]? sig = json is null ? null : await GetSmallAsync("latest/download/release.json.sig", cts.Token);
            if (json is null || sig is null)
                return new(null, null, Published: false);
            if (!UpdateTrust.Verify(json, sig, _publicKeyPem))
                return new(null, "the release manifest's signature is not valid");
            ManifestResult r = UpdateManifestReader.Parse(json);
            return new(r.Manifest, r.Error);
        }
        catch (Exception ex) when (IsNetworkOrIo(ex))
        {
            return new(null, Reason(ex));
        }
    }

    /// <summary>
    /// Downloads <paramref name="asset"/> of release <paramref name="version"/> to <paramref name="destination"/> and
    /// checks its size and SHA-256 against the signed manifest. Null on success; otherwise why not, and the file is gone.
    /// </summary>
    public async Task<string?> DownloadAsync(UpdateAsset asset, string version, string destination, CancellationToken ct = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(DownloadTimeout);
        try
        {
            using HttpResponseMessage resp = await SendAsync($"download/v{version}/{asset.Name}", cts.Token);
            if (!resp.IsSuccessStatusCode)
                return $"the update download answered {(int)resp.StatusCode}";
            if (resp.Content.Headers.ContentLength is { } len && len != asset.Size)
                return "the update download has the wrong size";

            using var sha = SHA256.Create();
            long total = 0;
            await using (Stream src = await resp.Content.ReadAsStreamAsync(cts.Token))
            await using (var dst = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                var buffer = new byte[81920];
                int n;
                while ((n = await src.ReadAsync(buffer, cts.Token)) > 0)
                {
                    total += n;
                    if (total > asset.Size)
                        break;
                    sha.TransformBlock(buffer, 0, n, null, 0);
                    await dst.WriteAsync(buffer.AsMemory(0, n), cts.Token);
                }
            }
            if (total != asset.Size)
                return Discard(destination, "the update download has the wrong size");
            sha.TransformFinalBlock([], 0, 0);
            if (!string.Equals(Convert.ToHexString(sha.Hash!), asset.Sha256, StringComparison.OrdinalIgnoreCase))
                return Discard(destination, "the update download doesn't match its checksum");
            return null;
        }
        catch (Exception ex) when (IsNetworkOrIo(ex))
        {
            return Discard(destination, Reason(ex));
        }
    }

    static string Discard(string path, string why)
    {
        try { File.Delete(path); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return why;
    }

    static bool IsNetworkOrIo(Exception ex) =>
        ex is HttpRequestException or OperationCanceledException or IOException or UnauthorizedAccessException or InvalidDataException;

    static string Reason(Exception ex) => ex switch
    {
        UnauthorizedAccessException => "the launcher's folder isn't writable",
        InvalidDataException => ex.Message,
        OperationCanceledException => "the update server didn't answer in time",
        IOException => "the update couldn't be written to disk",
        _ => "the update server is unreachable",
    };

    // release.json and its signature: small, capped, and null when the release doesn't have the file.
    async Task<byte[]?> GetSmallAsync(string relative, CancellationToken ct)
    {
        using HttpResponseMessage resp = await SendAsync(relative, ct);
        if (resp.StatusCode == HttpStatusCode.NotFound)
            return null;
        if (!resp.IsSuccessStatusCode)
            throw new InvalidDataException($"the update server answered {(int)resp.StatusCode}");
        if (resp.Content.Headers.ContentLength > UpdateManifestReader.MaxManifestBytes)
            throw new InvalidDataException("the release manifest is too large");
        await using Stream s = await resp.Content.ReadAsStreamAsync(ct);
        using var ms = new MemoryStream();
        var buffer = new byte[8192];
        int n;
        while ((n = await s.ReadAsync(buffer, ct)) > 0)
        {
            ms.Write(buffer, 0, n);
            if (ms.Length > UpdateManifestReader.MaxManifestBytes)
                throw new InvalidDataException("the release manifest is too large");
        }
        return ms.ToArray();
    }

    // GET with redirects followed by hand, each hop checked against the host allow-list.
    async Task<HttpResponseMessage> SendAsync(string relative, CancellationToken ct)
    {
        var uri = new Uri(_baseUrl + relative);
        for (int hop = 0; ; hop++)
        {
            if (UpdateTrust.HostProblem(uri) is { } problem)
                throw new InvalidDataException(problem);
            HttpResponseMessage resp = await _http.SendAsync(new HttpRequestMessage(HttpMethod.Get, uri), HttpCompletionOption.ResponseHeadersRead, ct);
            if (resp.StatusCode is not (HttpStatusCode.MovedPermanently or HttpStatusCode.Found or HttpStatusCode.SeeOther
                or HttpStatusCode.TemporaryRedirect or HttpStatusCode.PermanentRedirect))
                return resp;
            Uri? next = resp.Headers.Location;
            resp.Dispose();
            if (next is null || hop >= MaxRedirects)
                throw new InvalidDataException("the update server redirected too often");
            uri = next.IsAbsoluteUri ? next : new Uri(uri, next);
        }
    }
}
