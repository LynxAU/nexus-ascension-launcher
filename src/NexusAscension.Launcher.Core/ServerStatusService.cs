using System.Diagnostics;
using System.Net.Sockets;

namespace NexusAscension.Launcher.Core;

public record ServiceStatus(string Name, string Host, int Port, bool Online, int LatencyMs);

/// <summary>
/// Probes the profile's services with plain TCP connects (3 s each), which cost the server one accepted and
/// immediately closed connection: the launcher API, the STS listener, the login connection and the realm connection.
/// </summary>
public class ServerStatusService(ServerProfile profile)
{
    public static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(3);

    public async Task<IReadOnlyList<ServiceStatus>> ProbeAllAsync(CancellationToken ct = default)
    {
        var services = new List<(string, string, int)>();
        if (Uri.TryCreate(profile.AuthApiUrl, UriKind.Absolute, out Uri? api))
            services.Add(("Sign-in", api.IdnHost, api.Port));
        services.Add(("STS", profile.StsHost, profile.StsPort));
        services.Add(("Login", profile.LoginHost, profile.LoginPort));
        services.Add(("Realm", profile.RealmHost, profile.RealmPort));
        return await Task.WhenAll(services.Select(s => ProbeAsync(s.Item1, s.Item2, s.Item3, ct)));
    }

    static async Task<ServiceStatus> ProbeAsync(string name, string host, int port, CancellationToken ct)
    {
        var sw = Stopwatch.StartNew();
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(ConnectTimeout);
            using var tcp = new TcpClient();
            await tcp.ConnectAsync(host, port, timeout.Token);
            return new ServiceStatus(name, host, port, true, (int)sw.ElapsedMilliseconds);
        }
        catch (Exception ex) when (ex is SocketException or OperationCanceledException or ArgumentException)
        {
            return new ServiceStatus(name, host, port, false, -1);
        }
    }
}
