using System.Security.Cryptography;

namespace NexusAscension.Launcher.Core.Updater;

/// <summary>What the launcher trusts for updates: one public key, and GitHub's own hosts.</summary>
public static class UpdateTrust
{
    /// <summary>
    /// The release signing key (ECDSA P-256, SPKI). The private half is the maintainer's and never in CI; a release
    /// whose release.json isn't signed with it is not an update.
    /// </summary>
    public const string PublicKeyPem = """
        -----BEGIN PUBLIC KEY-----
        MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENL1FQafF1Aitpfu2TpDX75Td03Dj
        o1KS0eBQK8wFaK9CYito0lI1MzURTWfRY35GSN7+zWwx5MPJ7+zrfVt1jA==
        -----END PUBLIC KEY-----
        """;

    /// <summary>
    /// True when <paramref name="signature"/> (DER, what <c>openssl dgst -sha256 -sign</c> writes) is a valid signature
    /// of exactly <paramref name="data"/> under <paramref name="publicKeyPem"/>. Any malformed input is just false.
    /// </summary>
    public static bool Verify(byte[] data, byte[] signature, string publicKeyPem = PublicKeyPem)
    {
        try
        {
            using var key = ECDsa.Create();
            key.ImportFromPem(publicKeyPem);
            return key.VerifyData(data, signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
        }
        catch (Exception ex) when (ex is CryptographicException or ArgumentException or FormatException)
        {
            return false;
        }
    }

    /// <summary>Null when a download or redirect may go to <paramref name="uri"/>: https, on github.com or githubusercontent.com.</summary>
    public static string? HostProblem(Uri uri)
    {
        if (uri.Scheme != Uri.UriSchemeHttps)
            return "The update server sent the launcher somewhere that isn't https.";
        string host = uri.IdnHost.ToLowerInvariant();
        bool ok = host is "github.com" or "githubusercontent.com"
            || host.EndsWith(".github.com", StringComparison.Ordinal) || host.EndsWith(".githubusercontent.com", StringComparison.Ordinal);
        return ok && uri.IsDefaultPort ? null : "The update server sent the launcher to an address it doesn't trust.";
    }
}
