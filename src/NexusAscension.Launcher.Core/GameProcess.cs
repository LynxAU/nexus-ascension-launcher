using System.Diagnostics;

namespace NexusAscension.Launcher.Core;

/// <summary>The game process the launcher started, as far as Reconnect and input bridging need it (a fake in the tests).</summary>
public interface IGameProcess
{
    bool HasExited { get; }

    int? ProcessId => null;

    /// <summary>Asks the client to close the way its own window's X does (WM_CLOSE). Does not wait.</summary>
    void RequestClose();

    /// <summary>Ends it now.</summary>
    void Kill();
}

public enum StopOutcome
{
    /// <summary>There was nothing running.</summary>
    NotRunning,
    /// <summary>It closed by itself after the close request.</summary>
    Closed,
    /// <summary>It was still running after the grace period and was killed.</summary>
    Killed,
    /// <summary>It would not end even after the kill.</summary>
    Stuck,
}

/// <summary>Reconnect's first half: close the game politely, then kill it if it ignores the request.</summary>
public static class GameStopper
{
    /// <summary>How long a close request may take before the process is killed.</summary>
    public static readonly TimeSpan Grace = TimeSpan.FromSeconds(5);

    public static readonly TimeSpan Poll = TimeSpan.FromMilliseconds(200);

    /// <param name="delay">Waits between checks; the tests pass a fake clock.</param>
    public static async Task<StopOutcome> StopAsync(IGameProcess? game, TimeSpan grace, TimeSpan poll,
        Func<TimeSpan, CancellationToken, Task>? delay = null, CancellationToken ct = default)
    {
        delay ??= Task.Delay;
        if (game is null || game.HasExited)
            return StopOutcome.NotRunning;
        Try(game.RequestClose);
        for (TimeSpan waited = TimeSpan.Zero; waited < grace; waited += poll)
        {
            await delay(poll, ct);
            if (game.HasExited)
                return StopOutcome.Closed;
        }
        Try(game.Kill);
        // a killed process is gone within moments
        for (int i = 0; i < 25; i++)
        {
            if (game.HasExited)
                return StopOutcome.Killed;
            await delay(poll, ct);
        }
        return game.HasExited ? StopOutcome.Killed : StopOutcome.Stuck;
    }

    static void Try(Action a)
    {
        try { a(); }
        catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException or IOException) { }
    }
}

/// <summary>A real process. The close and kill actions can be replaced (Linux: through the prefix, see GameLauncherService).</summary>
public sealed class ProcessGame(Process process, Action? close = null, Action? kill = null) : IGameProcess
{
    public int? ProcessId => close is null ? TryGetId(process) : null;

    public bool HasExited
    {
        get
        {
            try { return process.HasExited; }
            catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception) { return true; }
        }
    }

    static int? TryGetId(Process process)
    {
        try { return process.HasExited ? null : process.Id; }
        catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException) { return null; }
    }

    public void RequestClose()
    {
        if (close is not null) close();
        else process.CloseMainWindow();
    }

    public void Kill()
    {
        kill?.Invoke();
        if (!HasExited)
            process.Kill(entireProcessTree: true);
    }
}
