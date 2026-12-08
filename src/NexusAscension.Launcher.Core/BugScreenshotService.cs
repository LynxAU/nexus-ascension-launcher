using System.Collections.Concurrent;
using System.Security.Cryptography;
using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Core;

/// <summary>Minimal API contract used by <see cref="BugScreenshotService"/> (implemented by <see cref="AccountService"/> or test fakes).</summary>
public interface IBugScreenshotApi
{
    bool IsSignedIn { get; }
    Task<AscensionResult<LauncherBugList>> GetLatestBugsAsync(int limit = 5, CancellationToken ct = default);
    Task<AscensionResult<BugAttachmentUploaded>> UploadBugAttachmentAsync(string bugRef, byte[] imageBytes, string contentType, CancellationToken ct = default);
}

/// <summary>Adapts the launcher's current <see cref="AccountService"/> (which may swap on profile change) to <see cref="IBugScreenshotApi"/>.</summary>
public sealed class AccountBugScreenshotApi(Func<AccountService> getAccount) : IBugScreenshotApi
{
    public bool IsSignedIn => getAccount().IsSignedIn;

    public Task<AscensionResult<LauncherBugList>> GetLatestBugsAsync(int limit = 5, CancellationToken ct = default) =>
        getAccount().GetLatestBugsAsync(limit, ct);

    public Task<AscensionResult<BugAttachmentUploaded>> UploadBugAttachmentAsync(string bugRef, byte[] imageBytes, string contentType, CancellationToken ct = default) =>
        getAccount().UploadBugAttachmentAsync(bugRef, imageBytes, contentType, ct);
}

/// <summary>Outcome of a manual or automatic screenshot attach attempt.</summary>
public sealed record BugScreenshotAttachResult(
    bool Success,
    string? BugRef,
    string? FileName,
    long? AttachmentId,
    string Message,
    bool Skipped = false);

/// <summary>
/// Locates WildStar screenshots (Windows and Linux/Wine), converts BMP screenshots to PNG within the server's
/// size cap, watches for screenshots captured around an in-game <c>/bugreport</c>, and exposes a one-click
/// fallback to attach the newest screenshot to the latest open bug report.
/// </summary>
public sealed class BugScreenshotService : IDisposable
{
    /// <summary>Required explicit opt-in marker added by NexusBugReport when the player checks "Attach Screenshot".</summary>
    public const string AttachMarker = "[attach-screenshot]";

    /// <summary>Screenshots captured up to 60 s BEFORE a report's created_at correlate (addon captures before chunked !bugp send).</summary>
    public static readonly TimeSpan DefaultPreSubmitWindow = TimeSpan.FromSeconds(60);

    /// <summary>Screenshots captured up to 120 s AFTER a report's created_at correlate (player hits PrintScreen right after submitting).</summary>
    public static readonly TimeSpan DefaultPostSubmitWindow = TimeSpan.FromSeconds(120);

    static readonly HashSet<string> SupportedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".png", ".jpg", ".jpeg", ".bmp",
    };

    readonly IBugScreenshotApi _api;
    readonly Func<IReadOnlyList<string>> _getDirectories;
    readonly Func<DateTimeOffset> _utcNow;
    readonly SemaphoreSlim _uploadGate = new(1, 1);
    readonly ConcurrentDictionary<string, byte> _seenFileKeys = new(StringComparer.OrdinalIgnoreCase);
    readonly ConcurrentDictionary<string, byte> _uploadedContentKeys = new(StringComparer.Ordinal);
    readonly object _watchLock = new();

    List<FileSystemWatcher> _watchers = [];
    CancellationTokenSource? _watchCts;
    Task? _pollLoop;
    DateTimeOffset _watchStartedUtc;
    bool _disposed;

    /// <summary>Fired with a concise, non-intrusive status message when an auto-attach succeeds or hits an actionable error.</summary>
    public event Action<string>? StatusChanged;

    public TimeSpan PreSubmitWindow { get; init; } = DefaultPreSubmitWindow;
    public TimeSpan PostSubmitWindow { get; init; } = DefaultPostSubmitWindow;
    public TimeSpan FileSettleDelay { get; init; } = TimeSpan.FromMilliseconds(350);
    public TimeSpan ReportArrivalDelay { get; init; } = TimeSpan.FromSeconds(4);
    public TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(10);

    public bool IsWatching
    {
        get { lock (_watchLock) return _watchCts is not null && !_watchCts.IsCancellationRequested; }
    }

    public BugScreenshotService(LauncherConfig config, IBugScreenshotApi api, Func<DateTimeOffset>? utcNow = null)
        : this(api, () => GameSettings.WildStarScreenshotDirs(config.WinePrefix, config.GamePath, config.ScreenshotsPath), utcNow)
    {
    }

    public BugScreenshotService(IBugScreenshotApi api, Func<IReadOnlyList<string>> getDirectories, Func<DateTimeOffset>? utcNow = null)
    {
        _api = api;
        _getDirectories = getDirectories;
        _utcNow = utcNow ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>Candidate WildStar screenshot directories for the current configuration.</summary>
    public IReadOnlyList<string> FindScreenshotDirectories() => _getDirectories();

    /// <summary>Finds the newest supported screenshot file across all existing candidate directories.</summary>
    public string? FindLatestScreenshotFile()
    {
        string? newestPath = null;
        DateTime newestUtc = DateTime.MinValue;

        foreach (string dir in FindScreenshotDirectories())
        {
            if (!Directory.Exists(dir))
                continue;
            try
            {
                foreach (string file in Directory.EnumerateFiles(dir))
                {
                    if (!IsSupportedScreenshotPath(file))
                        continue;
                    DateTime mtime = File.GetLastWriteTimeUtc(file);
                    if (mtime > newestUtc)
                    {
                        newestUtc = mtime;
                        newestPath = file;
                    }
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Ignore inaccessible candidate folders and check the remaining ones.
            }
        }
        return newestPath;
    }

    public static bool IsSupportedScreenshotPath(string? path) =>
        !string.IsNullOrWhiteSpace(path) && SupportedExtensions.Contains(Path.GetExtension(path));

    /// <summary>
    /// Selects the best attachable open bug report whose <c>CreatedAt</c> correlates with <paramref name="screenshotTimeUtc"/>.
    /// Strictly requires the explicit <see cref="AttachMarker"/> opt-in marker (case-insensitive) so unrelated
    /// screenshots taken near a report are never auto-uploaded. Among marked attachable reports within
    /// <c>[-preWindow, +postWindow]</c>, prefers <c>Attachments == 0</c> first, then the closest timestamp.
    /// </summary>
    public static LauncherBugReport? MatchReportForAutoAttach(
        IReadOnlyList<LauncherBugReport> reports,
        DateTimeOffset screenshotTimeUtc,
        TimeSpan preWindow,
        TimeSpan postWindow)
    {
        LauncherBugReport? best = null;
        int bestTier = int.MaxValue;
        double bestDelta = double.MaxValue;

        foreach (LauncherBugReport report in reports)
        {
            if (!report.CanAttach || report.CreatedAt is not { } createdAt)
                continue;

            TimeSpan delta = screenshotTimeUtc - createdAt;
            if (delta < -preWindow || delta > postWindow)
                continue;

            if (!HasAttachMarker(report))
                continue;

            int tier = report.Attachments == 0 ? 0 : 1;

            double absSeconds = Math.Abs(delta.TotalSeconds);
            if (tier < bestTier || (tier == bestTier && absSeconds < bestDelta))
            {
                best = report;
                bestTier = tier;
                bestDelta = absSeconds;
            }
        }

        return best;
    }

    static bool HasAttachMarker(LauncherBugReport report) =>
        report.Description.Contains(AttachMarker, StringComparison.OrdinalIgnoreCase)
        || report.Summary.Contains(AttachMarker, StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// One-click fallback: attaches the newest WildStar screenshot file to the signed-in account's latest open bug report.
    /// </summary>
    public async Task<BugScreenshotAttachResult> AttachLatestScreenshotAsync(CancellationToken ct = default)
    {
        if (!_api.IsSignedIn)
            return new(false, null, null, null, "Sign in to attach screenshots to your bug reports.");

        string? file = FindLatestScreenshotFile();
        if (file is null)
            return new(false, null, null, null, "No WildStar screenshots found yet. Take a screenshot in-game (PrintScreen) first.");

        await _uploadGate.WaitAsync(ct);
        try
        {
            AscensionResult<LauncherBugList> latest = await _api.GetLatestBugsAsync(limit: 5, ct);
            if (latest.Value is not { } bugList)
                return new(false, null, Path.GetFileName(file), null, latest.Error ?? "Couldn't check your latest bug reports.");

            if (bugList.AttachmentMaxBytes is null || bugList.AttachmentMaxPerReport is null)
                return new(false, null, Path.GetFileName(file), null, "Screenshot attachments aren't enabled on this server yet.");

            LauncherBugReport? target = bugList.Reports.FirstOrDefault(r => r.CanAttach);
            if (target is null)
            {
                string msg = bugList.Reports.Count == 0
                    ? "No bug reports found for this account. Submit a /bugreport in-game first."
                    : "Your latest bug report can't take more screenshots (closed, too old, or at the attachment limit).";
                return new(false, null, Path.GetFileName(file), null, msg);
            }

            return await PrepareAndUploadLockedAsync(file, target.Ref, bugList.AttachmentMaxBytes.Value, isAuto: false, ct);
        }
        finally
        {
            _uploadGate.Release();
        }
    }

    /// <summary>
    /// Starts watching WildStar's screenshot directories (plus a conservative poll fallback) for new screenshots
    /// captured around a <c>/bugreport</c>. Safe to call repeatedly.
    /// </summary>
    public void StartWatching()
    {
        lock (_watchLock)
        {
            if (_disposed || _watchCts is not null)
                return;
            _watchStartedUtc = _utcNow();
            _watchCts = new CancellationTokenSource();
            CancellationToken token = _watchCts.Token;

            SeedExistingFilesLocked();
            AttachWatchersLocked(token);
            _pollLoop = Task.Run(() => PollLoopAsync(token), token);
        }
    }

    /// <summary>Stops active filesystem watchers and background polling.</summary>
    public void StopWatching()
    {
        CancellationTokenSource? cts;
        List<FileSystemWatcher> watchers;
        lock (_watchLock)
        {
            cts = _watchCts;
            _watchCts = null;
            watchers = _watchers;
            _watchers = [];
            _pollLoop = null;
        }
        foreach (FileSystemWatcher w in watchers)
        {
            try { w.EnableRaisingEvents = false; w.Dispose(); } catch { }
        }
        if (cts is not null)
        {
            try { cts.Cancel(); } catch { }
            cts.Dispose();
        }
    }

    /// <summary>
    /// Evaluates a single newly captured screenshot file for auto-attach against recent bug reports.
    /// Exposed for direct deterministic testing as well as watcher/poll callbacks.
    /// </summary>
    public async Task<BugScreenshotAttachResult> TryAutoAttachFileAsync(string filePath, CancellationToken ct = default)
    {
        if (!_api.IsSignedIn || !IsSupportedScreenshotPath(filePath) || !File.Exists(filePath))
            return new(false, null, Path.GetFileName(filePath), null, "Skipped.", Skipped: true);

        if (FileSettleDelay > TimeSpan.Zero)
            await Task.Delay(FileSettleDelay, ct);

        if (!File.Exists(filePath))
            return new(false, null, Path.GetFileName(filePath), null, "Screenshot file disappeared.", Skipped: true);

        string fileKey = BuildFileKey(filePath, out DateTimeOffset fileTimeUtc);
        if (fileKey.Length == 0 || !_seenFileKeys.TryAdd(fileKey, 0))
            return new(false, null, Path.GetFileName(filePath), null, "Already processed.", Skipped: true);

        await _uploadGate.WaitAsync(ct);
        try
        {
            (LauncherBugList? bugList, LauncherBugReport? matched, string? fetchError) =
                await FindCorrelatedReportAsync(fileTimeUtc, ct);

            if (matched is null && fetchError is null && ReportArrivalDelay > TimeSpan.Zero)
            {
                // The addon may capture the screenshot a couple of seconds before chunked !bugp submission lands in DB.
                _uploadGate.Release();
                try
                {
                    await Task.Delay(ReportArrivalDelay, ct);
                }
                finally
                {
                    await _uploadGate.WaitAsync(ct);
                }
                (bugList, matched, fetchError) = await FindCorrelatedReportAsync(fileTimeUtc, ct);
            }

            if (fetchError is not null || bugList is null || matched is null)
                return new(false, null, Path.GetFileName(filePath), null, fetchError ?? "No recent bug report matched this screenshot.", Skipped: true);

            if (bugList.AttachmentMaxBytes is null || bugList.AttachmentMaxPerReport is null)
                return new(false, matched.Ref, Path.GetFileName(filePath), null, "Screenshot attachments aren't enabled on this server.", Skipped: true);

            BugScreenshotAttachResult res = await PrepareAndUploadLockedAsync(filePath, matched.Ref, bugList.AttachmentMaxBytes.Value, isAuto: true, ct);
            if (res.Success || !res.Skipped)
                StatusChanged?.Invoke(res.Message);
            return res;
        }
        finally
        {
            _uploadGate.Release();
        }
    }

    async Task<(LauncherBugList? List, LauncherBugReport? Match, string? Error)> FindCorrelatedReportAsync(DateTimeOffset fileTimeUtc, CancellationToken ct)
    {
        AscensionResult<LauncherBugList> latest = await _api.GetLatestBugsAsync(limit: 5, ct);
        if (latest.Value is not { } bugList)
            return (null, null, latest.Error);
        LauncherBugReport? matched = MatchReportForAutoAttach(bugList.Reports, fileTimeUtc, PreSubmitWindow, PostSubmitWindow);
        return (bugList, matched, null);
    }

    async Task<BugScreenshotAttachResult> PrepareAndUploadLockedAsync(
        string filePath,
        string bugRef,
        long maxBytes,
        bool isAuto,
        CancellationToken ct)
    {
        string fileName = Path.GetFileName(filePath);
        PreparedScreenshot prepared = await Task.Run(() => ScreenshotImageConverter.PrepareFile(filePath, maxBytes), ct);
        if (!prepared.Success)
            return new(false, bugRef, fileName, null, prepared.Error ?? "Couldn't prepare screenshot for upload.");

        string contentKey = $"{bugRef}:{Convert.ToHexString(SHA256.HashData(prepared.Bytes!))}";
        if (_uploadedContentKeys.ContainsKey(contentKey))
            return new(false, bugRef, fileName, null, $"Screenshot {fileName} is already attached to bug #{bugRef}.", Skipped: true);

        AscensionResult<BugAttachmentUploaded> uploaded = await _api.UploadBugAttachmentAsync(bugRef, prepared.Bytes!, prepared.ContentType!, ct);
        if (uploaded.Value is not { } info)
            return new(false, bugRef, fileName, null, $"Couldn't attach screenshot to bug #{bugRef}: {uploaded.Error ?? "upload failed."}");

        _uploadedContentKeys.TryAdd(contentKey, 0);
        string fileKey = BuildFileKey(filePath, out _);
        if (fileKey.Length > 0)
            _seenFileKeys.TryAdd(fileKey, 0);

        string prefix = isAuto ? "Auto-attached" : "Attached";
        string convNote = prepared.ConvertedFromBmp ? " (converted to PNG)" : "";
        return new(true, bugRef, fileName, info.Id, $"{prefix} screenshot {fileName}{convNote} to bug #{bugRef}.");
    }

    void SeedExistingFilesLocked()
    {
        foreach (string dir in FindScreenshotDirectories())
        {
            if (!Directory.Exists(dir))
                continue;
            try
            {
                foreach (string file in Directory.EnumerateFiles(dir))
                {
                    if (!IsSupportedScreenshotPath(file))
                        continue;
                    string key = BuildFileKey(file, out _);
                    if (key.Length > 0)
                        _seenFileKeys.TryAdd(key, 0);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    void AttachWatchersLocked(CancellationToken token)
    {
        var watchedDirs = new HashSet<string>(_watchers.Select(w => w.Path),
            OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);

        foreach (string dir in FindScreenshotDirectories())
        {
            if (!Directory.Exists(dir) || !watchedDirs.Add(dir))
                continue;
            try
            {
                var watcher = new FileSystemWatcher(dir)
                {
                    IncludeSubdirectories = false,
                    NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.CreationTime,
                    EnableRaisingEvents = true,
                };
                void OnEvent(object _, FileSystemEventArgs e)
                {
                    if (token.IsCancellationRequested || !IsSupportedScreenshotPath(e.FullPath))
                        return;
                    _ = Task.Run(async () =>
                    {
                        try { await TryAutoAttachFileAsync(e.FullPath, token); }
                        catch (OperationCanceledException) { }
                        catch { /* never crash background watcher */ }
                    }, token);
                }
                watcher.Created += OnEvent;
                watcher.Renamed += (s, e) => OnEvent(s, e);
                _watchers.Add(watcher);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException) { }
        }
    }

    async Task PollLoopAsync(CancellationToken token)
    {
        try
        {
            while (!token.IsCancellationRequested)
            {
                await Task.Delay(PollInterval, token);
                lock (_watchLock)
                {
                    if (!token.IsCancellationRequested)
                        AttachWatchersLocked(token);
                }
                await ScanForNewScreenshotsAsync(token);
            }
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>Scans candidate directories for newly written screenshots since watching began.</summary>
    internal async Task ScanForNewScreenshotsAsync(CancellationToken ct)
    {
        if (!_api.IsSignedIn)
            return;

        DateTimeOffset cutoff = _watchStartedUtc - TimeSpan.FromSeconds(5);
        foreach (string dir in FindScreenshotDirectories())
        {
            if (!Directory.Exists(dir))
                continue;
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(dir).ToList(); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { continue; }

            foreach (string file in files)
            {
                if (ct.IsCancellationRequested || !IsSupportedScreenshotPath(file))
                    continue;
                string key = BuildFileKey(file, out DateTimeOffset mtimeUtc);
                if (key.Length == 0 || mtimeUtc < cutoff || _seenFileKeys.ContainsKey(key))
                    continue;
                try { await TryAutoAttachFileAsync(file, ct); }
                catch (OperationCanceledException) { return; }
                catch { }
            }
        }
    }

    static string BuildFileKey(string filePath, out DateTimeOffset lastWriteUtc)
    {
        try
        {
            var info = new FileInfo(filePath);
            if (!info.Exists || info.Length == 0)
            {
                lastWriteUtc = DateTimeOffset.MinValue;
                return "";
            }
            lastWriteUtc = new DateTimeOffset(info.LastWriteTimeUtc, TimeSpan.Zero);
            return $"{Path.GetFullPath(filePath)}|{info.Length}|{info.LastWriteTimeUtc.Ticks}";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            lastWriteUtc = DateTimeOffset.MinValue;
            return "";
        }
    }

    public void Dispose()
    {
        lock (_watchLock)
        {
            if (_disposed)
                return;
            _disposed = true;
        }
        StopWatching();
        _uploadGate.Dispose();
    }
}
