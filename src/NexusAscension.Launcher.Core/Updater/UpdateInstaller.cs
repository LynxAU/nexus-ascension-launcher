using System.Diagnostics;

namespace NexusAscension.Launcher.Core.Updater;

/// <summary>An update that is downloaded, verified and unpacked, waiting to be swapped in.</summary>
public sealed record StagedUpdate(string Version, string StagingDir);

/// <summary>
/// Swaps a staged update in. Windows lets a running exe be renamed, so the old one becomes <c>&lt;exe&gt;.old</c> (swept
/// on the next start) and the new one takes its name. Linux renames the new file over the old one, atomically. The
/// shim (Linux) and the <c>addons</c> folder go the same way. Any failure puts the launcher back as it was.
/// </summary>
public static class UpdateInstaller
{
    public const string OldSuffix = ".old";
    public const string AddonsDir = "addons";
    public const string WindowsExe = "NexusAscension.Launcher.exe";
    public const string LinuxExe = "NexusAscension.Launcher";

    /// <summary>The launcher file inside a staged zip.</summary>
    public static string StagedLauncherName(bool windows) => windows ? WindowsExe : LinuxExe;

    /// <summary>Null when installed; otherwise why not (the launcher is untouched or restored).</summary>
    public static string? Install(StagedUpdate staged, string exePath, bool windows)
    {
        string dir = Path.GetDirectoryName(Path.GetFullPath(exePath))!;
        string newExe = Path.Combine(staged.StagingDir, StagedLauncherName(windows));
        string newShim = Path.Combine(staged.StagingDir, GameInstall.ShimExe);
        if (!File.Exists(newExe))
            return "the update has no launcher in it";
        if (!windows && !File.Exists(newShim))
            return "the update has no shim in it";
        try
        {
            if (windows)
                SwapWindows(exePath, newExe);
            else
            {
                // the shim first: if the launcher then fails, a newer shim does no harm
                string shim = Path.Combine(dir, GameInstall.ShimExe);
                MakeExecutable(newShim);
                File.Move(newShim, shim, overwrite: true);
                MakeExecutable(newExe);
                File.Move(newExe, exePath, overwrite: true);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return ex is UnauthorizedAccessException ? "the launcher's folder isn't writable" : $"couldn't replace the launcher ({ex.Message})";
        }

        // addons are best-effort: the launcher itself is already new
        try
        {
            string newAddons = Path.Combine(staged.StagingDir, AddonsDir);
            if (Directory.Exists(newAddons))
            {
                string addons = Path.Combine(dir, AddonsDir), old = addons + OldSuffix;
                if (Directory.Exists(old))
                    Directory.Delete(old, recursive: true);
                if (Directory.Exists(addons))
                    Directory.Move(addons, old);
                Directory.Move(newAddons, addons);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }

        try { Directory.Delete(staged.StagingDir, recursive: true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return null;
    }

    static void SwapWindows(string exePath, string newExe)
    {
        string old = exePath + OldSuffix;
        if (File.Exists(old))
            File.Delete(old);
        File.Move(exePath, old);
        try
        {
            File.Move(newExe, exePath);
        }
        catch
        {
            File.Move(old, exePath, overwrite: true);
            throw;
        }
    }

    static void MakeExecutable(string path)
    {
        if (!OperatingSystem.IsWindows())
            File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute
                | UnixFileMode.GroupRead | UnixFileMode.GroupExecute | UnixFileMode.OtherRead | UnixFileMode.OtherExecute);
    }

    /// <summary>
    /// Start of every run: removes what a previous update left beside the exe (<c>&lt;exe&gt;.old</c>, <c>addons.old</c>,
    /// unfinished <c>.update-*</c> downloads and folders). Failures are ignored.
    /// </summary>
    public static void CleanLeftovers(string exePath)
    {
        string dir = Path.GetDirectoryName(Path.GetFullPath(exePath))!;
        TryDelete(() => File.Delete(exePath + OldSuffix));
        TryDelete(() => { if (Directory.Exists(Path.Combine(dir, AddonsDir + OldSuffix))) Directory.Delete(Path.Combine(dir, AddonsDir + OldSuffix), true); });
        TryDelete(() =>
        {
            foreach (string f in Directory.EnumerateFileSystemEntries(dir, UpdateStaging.Prefix + "*"))
            {
                if (Directory.Exists(f))
                    Directory.Delete(f, true);
                else
                    File.Delete(f);
            }
        });
    }

    static void TryDelete(Action a)
    {
        try { a(); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Starts the (new) launcher with the same arguments, plus <c>--no-update</c> so a bad release can't restart-loop. False if it didn't start.</summary>
    public static bool Restart(string exePath, IEnumerable<string> args)
    {
        var info = new ProcessStartInfo(exePath) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(exePath)! };
        foreach (string a in args)
            info.ArgumentList.Add(a);
        info.ArgumentList.Add("--no-update");
        try
        {
            Process.Start(info)?.Dispose();
            return true;
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            return false;
        }
    }
}
