using System.Collections.Concurrent;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;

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

    static readonly TimeSpan[] DefaultSwapRetryDelays =
    [
        TimeSpan.FromMilliseconds(100),
        TimeSpan.FromMilliseconds(200),
        TimeSpan.FromMilliseconds(350),
        TimeSpan.FromMilliseconds(500),
    ];

    static readonly TimeSpan[] DefaultRestartRetryDelays =
    [
        TimeSpan.FromMilliseconds(150),
        TimeSpan.FromMilliseconds(250),
        TimeSpan.FromMilliseconds(400),
        TimeSpan.FromMilliseconds(600),
    ];

    static readonly ConcurrentDictionary<string, byte> PreloadedAssemblies = new(StringComparer.OrdinalIgnoreCase);
    static int _restartPrepared;

    /// <summary>The launcher file inside a staged zip.</summary>
    public static string StagedLauncherName(bool windows) => windows ? WindowsExe : LinuxExe;

    /// <summary>
    /// Preloads the transitive assembly graph and JITs the restart path before replacing the running single-file
    /// executable on disk. In a .NET single-file bundle, CoreCLR's bundle probe reads unloaded assemblies from the
    /// original executable path using offsets recorded at startup; once the executable is renamed or replaced by a
    /// newer build, any first-time assembly load (such as <c>System.Diagnostics.Process</c> or its transitive
    /// dependencies like <c>System.IO.Pipes</c>, <c>System.ComponentModel.Primitives</c>, or
    /// <c>Microsoft.Win32.Registry</c>) fails with <see cref="FileNotFoundException"/>.
    /// </summary>
    public static void PrepareForSwap(params Assembly[] extraAssemblies)
    {
        var queue = new Queue<Assembly>();
        void Enqueue(Assembly? assembly)
        {
            string? name = assembly?.GetName().Name;
            if (assembly is not null && !string.IsNullOrEmpty(name) && PreloadedAssemblies.TryAdd(name, 0))
                queue.Enqueue(assembly);
        }

        Enqueue(typeof(Process).Assembly);
        Enqueue(typeof(UpdateInstaller).Assembly);
        foreach (Assembly extra in extraAssemblies)
            Enqueue(extra);

        while (queue.Count > 0)
        {
            Assembly current = queue.Dequeue();
            foreach (AssemblyName reference in current.GetReferencedAssemblies())
            {
                if (string.IsNullOrEmpty(reference.Name) || !PreloadedAssemblies.TryAdd(reference.Name, 0))
                    continue;
                try
                {
                    queue.Enqueue(Assembly.Load(reference));
                }
                catch (Exception ex) when (ex is IOException or BadImageFormatException or UnauthorizedAccessException or NotSupportedException)
                {
                    // Platform-specific optional references may not exist on the current OS.
                }
            }
        }

        if (Interlocked.Exchange(ref _restartPrepared, 1) == 0)
        {
            PrepareMethodQuietly(typeof(UpdateInstaller).GetMethod(nameof(Restart), BindingFlags.Public | BindingFlags.Static));
            PrepareMethodQuietly(typeof(UpdateInstaller).GetMethod(nameof(RestartCore), BindingFlags.NonPublic | BindingFlags.Static));
        }
    }

    static void PrepareMethodQuietly(MethodInfo? method)
    {
        if (method is null)
            return;
        try { RuntimeHelpers.PrepareMethod(method.MethodHandle); }
        catch (Exception ex) when (ex is IOException or BadImageFormatException or TypeLoadException or NotSupportedException) { }
    }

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

        // Load all post-swap assemblies from the current single-file bundle before replacing the binary on disk.
        PrepareForSwap();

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

    internal static void SwapWindows(
        string exePath,
        string newExe,
        Action<string, string, bool>? moveFile = null,
        Action<string>? deleteFile = null,
        Action<TimeSpan>? sleep = null,
        IReadOnlyList<TimeSpan>? retryDelays = null)
    {
        Action<string, string, bool> move = moveFile ?? File.Move;
        Action<string> delete = deleteFile ?? File.Delete;
        Action<TimeSpan> wait = sleep ?? Thread.Sleep;
        IReadOnlyList<TimeSpan> delays = retryDelays ?? DefaultSwapRetryDelays;

        string old = exePath + OldSuffix;
        if (File.Exists(old))
            RetryTransientLock(() => delete(old), wait, delays);
        RetryTransientLock(() => move(exePath, old, false), wait, delays);
        try
        {
            RetryTransientLock(() => move(newExe, exePath, false), wait, delays);
        }
        catch
        {
            try { RetryTransientLock(() => move(old, exePath, true), wait, delays); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            throw;
        }
    }

    static void RetryTransientLock(Action action, Action<TimeSpan> sleep, IReadOnlyList<TimeSpan> delays)
    {
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                action();
                return;
            }
            catch (Exception ex) when (IsTransientLock(ex) && attempt < delays.Count)
            {
                sleep(delays[attempt]);
            }
        }
    }

    static bool IsTransientLock(Exception ex) =>
        ex is UnauthorizedAccessException || (ex is IOException && ex is not FileNotFoundException and not DirectoryNotFoundException);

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
    public static bool Restart(string exePath, IEnumerable<string> args) =>
        RestartCore(exePath, args, static info => Process.Start(info)?.Dispose(), Thread.Sleep, DefaultRestartRetryDelays);

    internal static bool RestartCore(
        string exePath,
        IEnumerable<string> args,
        Action<ProcessStartInfo> startProcess,
        Action<TimeSpan>? sleep = null,
        IReadOnlyList<TimeSpan>? retryDelays = null)
    {
        var info = new ProcessStartInfo(exePath) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(exePath) ?? "" };
        foreach (string a in args)
            info.ArgumentList.Add(a);
        info.ArgumentList.Add("--no-update");

        Action<TimeSpan> wait = sleep ?? Thread.Sleep;
        IReadOnlyList<TimeSpan> delays = retryDelays ?? DefaultRestartRetryDelays;
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                startProcess(info);
                return true;
            }
            catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or IOException or UnauthorizedAccessException)
            {
                if (attempt >= delays.Count)
                    return false;
                wait(delays[attempt]);
            }
            catch (InvalidOperationException)
            {
                return false;
            }
        }
    }
}
