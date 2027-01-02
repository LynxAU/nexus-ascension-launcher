using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Core.Updater;
using NexusAscension.Launcher.Gamepad;

namespace NexusAscension.Launcher.ViewModels;

// The launcher's self-update (Core/Updater). Public builds only; never blocks the window.
public partial class MainViewModel
{
    /// <summary>The update line under the status line: "Checking for updates…", "Updating to 0.8.2…", "Up to date", or why it failed.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasUpdateStatus))]
    string updateStatus = "";

    public bool HasUpdateStatus => UpdateStatus.Length > 0;

    public void StopUpdates() => _updateCts.Cancel();

    /// <summary>
    /// Called once the window is open. Sweeps what an earlier update left, then (if updates are on) checks, downloads
    /// and verifies in the background; the swap waits until the game this launcher started has closed and no Play is
    /// in progress. Every failure ends in a short note and the launcher carries on as it is.
    /// </summary>
    public async Task CheckForUpdateAsync()
    {
        if (!UpdateService.IsPublicBuild || IsPreview || Environment.ProcessPath is not { } exe || !UpdateService.IsSelfContainedExe(exe))
            return;
        CancellationToken ct = _updateCts.Token;
        try
        {
            await Task.Run(() => UpdateInstaller.CleanLeftovers(exe), ct);
            if (!_config.AutoUpdate || StartupOptions.NoUpdate)
                return;

            UpdateStatus = "Checking for updates…";
            using var client = new UpdateClient();
            var service = new UpdateService(client, Version, exe, UpdateService.CurrentRid());
            UpdateResult r = await service.CheckAsync(v => UpdateStatus = v, ct);
            switch (r.Outcome)
            {
                case UpdateOutcome.UpToDate:
                    UpdateStatus = "Up to date";
                    break;
                case UpdateOutcome.Failed:
                    UpdateStatus = $"Update check failed: {r.Error}";
                    break;
                case UpdateOutcome.Staged:
                    await InstallWhenIdleAsync(r.Staged!, exe, ct);
                    break;
                default:
                    UpdateStatus = "";
                    break;
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            // whatever went wrong, the launcher in front of the player still works
            UpdateStatus = $"Update check failed: {ex.GetType().Name}";
        }
    }

    async Task InstallWhenIdleAsync(StagedUpdate staged, string exe, CancellationToken ct)
    {
        bool waiting = false;
        while (Busy || _launcher.GameRunning)
        {
            if (!waiting)
                UpdateStatus = "Update ready: restarts when you close the game";
            waiting = true;
            await Task.Delay(TimeSpan.FromSeconds(5), ct);
        }
        UpdateStatus = $"Updating to {staged.Version}…";
        string? problem = await Task.Run(() =>
        {
            // Preload post-swap assemblies while the current single-file bundle is still on disk at exe.
            UpdateInstaller.PrepareForSwap(typeof(MainViewModel).Assembly, typeof(GamepadBridgeService).Assembly);
            return UpdateInstaller.Install(staged, exe, OperatingSystem.IsWindows());
        }, ct);
        if (problem is not null)
        {
            UpdateStatus = $"Update check failed: {problem}";
            return;
        }
        await CompleteInstalledUpdateAsync(staged.Version, exe);
    }

    internal async Task CompleteInstalledUpdateAsync(
        string version,
        string exe,
        Func<Task>? shutdown = null,
        Func<string, string[], bool>? restart = null,
        Action<int>? exit = null)
    {
        // Once UpdateInstaller.Install succeeds, the new binary is already on disk: never misreport
        // "Update check failed" if shutdown or restart hits an error.
        try
        {
            // an unremembered sign-in is revoked before this process goes, as on close
            await (shutdown ?? ShutdownAsync)();
        }
        catch
        {
            // Best-effort cleanup before restarting into the installed update.
        }

        bool restarted;
        try
        {
            string[] args = Environment.GetCommandLineArgs().Skip(1).ToArray();
            restarted = (restart ?? UpdateInstaller.Restart)(exe, args);
        }
        catch
        {
            restarted = false;
        }

        if (restarted)
        {
            (exit ?? Environment.Exit)(0);
            return;
        }
        UpdateStatus = $"Updated to {version}: restart the launcher to use it";
    }
}
