using System.Net;
using System.Net.Sockets;

namespace NexusAscension.Launcher.Api;

/// <summary>
/// Which URLs the launcher may talk to. A password, a device secret and a one-time game login travel over the
/// launcher API, so it must be https, except on a loopback address (a server on this machine) or a private LAN
/// address (10/8, 172.16/12, 192.168/16, IPv6 fc00::/7), where a test server often has no certificate. A host name is
/// never treated as private, because what it resolves to can change. The same rule applies to the news feed.
/// </summary>
public static class UrlPolicy
{
    /// <summary>Null when <paramref name="url"/> may be used; otherwise why not, for the player.</summary>
    public static string? Problem(string? url, string what)
    {
        if (string.IsNullOrWhiteSpace(url) || !Uri.TryCreate(url.Trim(), UriKind.Absolute, out Uri? uri))
            return $"The {what} address is not a valid URL: {url}";
        return Problem(uri, what);
    }

    public static string? Problem(Uri uri, string what)
    {
        if (uri.Scheme == Uri.UriSchemeHttps)
            return null;
        if (uri.Scheme != Uri.UriSchemeHttp)
            return $"The {what} address must start with https:// ({uri}).";
        if (IsLoopbackOrPrivate(uri))
            return null;
        return $"The {what} address must use https:// (plain http only on this machine or a private LAN address): {uri}";
    }

    /// <summary>True for a loopback name or address, or a private LAN address given as an IP literal.</summary>
    public static bool IsLoopbackOrPrivate(Uri uri)
    {
        if (uri.IsLoopback)
            return true;
        if (!IPAddress.TryParse(uri.IdnHost, out IPAddress? ip))
            return false;
        if (ip.IsIPv4MappedToIPv6)
            ip = ip.MapToIPv4();
        if (ip.AddressFamily == AddressFamily.InterNetwork)
        {
            byte[] b = ip.GetAddressBytes();
            return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168);
        }
        if (ip.AddressFamily == AddressFamily.InterNetworkV6)
            return (ip.GetAddressBytes()[0] & 0xFE) == 0xFC;
        return false;
    }
}
