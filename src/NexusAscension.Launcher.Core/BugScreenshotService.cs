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

/// <summary>A screenshot file the launcher's picker offers, newest first.</summary>
public sealed record ScreenshotFileInfo(string Path, string FileName, DateTimeOffset TakenUtc, long Size);

/// <summary>Progress of a multi-screenshot upload: <paramref name="Index"/> is 1-based.</summary>
public sealed record BugScreenshotBatchProgress(int Index, int Total, string FileName);

/// <summary>Outcome of attaching several screenshots to one bug report.</summary>
public sealed record BugScreenshotBatchResult(
    int Attached,
    int AlreadyAttached,
    int OverLimit,
    int Failed,
    string? BugRef,
    string Message,
    IReadOnlyList<BugScreenshotAttachResult> Items)
{
    public bool AnyAttached => Attached > 0;
}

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
    // Protected by _uploadGate. One capture request can consume at most one file.
    readonly HashSet<long> _usedReplyShots = [];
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

    /// <summary>Most screenshots the picker lists (the newest across every candidate folder).</summary>
    public const int DefaultPickerLimit = 48;

    /// <summary>The newest supported screenshots across all existing candidate directories, newest first, one entry per file.</summary>
    public IReadOnlyList<ScreenshotFileInfo> ListRecentScreenshots(int max = DefaultPickerLimit)
    {
        var seen = new HashSet<string>(OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        var found = new List<ScreenshotFileInfo>();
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
                    if (DescribeFile(file) is { } info && seen.Add(info.Path))
                        found.Add(info);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Ignore inaccessible candidate folders and list the remaining ones.
            }
        }
        return found.OrderByDescending(f => f.TakenUtc).ThenBy(f => f.FileName, StringComparer.Ordinal).Take(Math.Max(0, max)).ToList();
    }

    /// <summary>Describes one supported, non-empty screenshot file (for "Browse…" picks too); null when it is missing or unsupported.</summary>
    public static ScreenshotFileInfo? DescribeFile(string path)
    {
        if (!IsSupportedScreenshotPath(path))
            return null;
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.Length == 0)
                return null;
            return new(Path.GetFullPath(path), info.Name, new DateTimeOffset(info.LastWriteTimeUtc, TimeSpan.Zero), info.Length);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }

    /// <summary>The signed-in account's recent bug reports (up to the server's 20) and attachment limits, for the picker.</summary>
    public Task<AscensionResult<LauncherBugList>> GetRecentReportsAsync(CancellationToken ct = default) =>
        _api.IsSignedIn
            ? _api.GetLatestBugsAsync(limit: 20, ct)
            : Task.FromResult(new AscensionResult<LauncherBugList>(null, "Sign in to attach screenshots to your bug reports."));

    /// <summary>Screenshots a report can still take: the server's per-report cap less what it already holds.</summary>
    public static int RemainingSlots(LauncherBugReport report, LauncherBugList list) =>
        !report.CanAttach || list.AttachmentMaxPerReport is not { } max ? 0 : Math.Max(0, max - report.Attachments);

    /// <summary>
    /// Attaches the chosen screenshots, in order, to bug report <paramref name="bugRef"/>: one at a time (BMP converted
    /// to PNG within the server's size cap), never more than the report's remaining slots, skipping files already
    /// attached. A failed file does not stop the rest; a sign-out or cancellation does, and the result says how far it got.
    /// </summary>
    public async Task<BugScreenshotBatchResult> AttachScreenshotsAsync(
        string bugRef,
        IReadOnlyList<string> files,
        IProgress<BugScreenshotBatchProgress>? progress = null,
        CancellationToken ct = default)
    {
        if (!_api.IsSignedIn)
            return new(0, 0, 0, 0, null, "Sign in to attach screenshots to your bug reports.", []);

        var comparer = OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;
        var unique = new HashSet<string>(comparer);
        var chosen = new List<string>();
        int missing = 0;
        foreach (string f in files)
        {
            if (DescribeFile(f) is not { } info)
                missing++;
            else if (unique.Add(info.Path))
                chosen.Add(info.Path); // the same file picked twice goes once
        }
        if (chosen.Count == 0)
            return new(0, 0, 0, missing, bugRef, missing > 0 ? "The selected screenshots couldn't be read." : "No screenshots selected.", []);

        await _uploadGate.WaitAsync(ct);
        try
        {
            AscensionResult<LauncherBugList> latest = await _api.GetLatestBugsAsync(limit: 20, ct);
            if (latest.Value is not { } list)
                return new(0, 0, 0, 0, bugRef, latest.Error ?? "Couldn't check your bug reports.", []);
            if (list.AttachmentMaxBytes is null || list.AttachmentMaxPerReport is null)
                return new(0, 0, 0, 0, bugRef, "Screenshot attachments aren't enabled on this server yet.", []);
            LauncherBugReport? report = list.Reports.FirstOrDefault(r => r.Ref == bugRef);
            if (report is null)
                return new(0, 0, 0, 0, bugRef, $"Bug #{bugRef} isn't one of your recent reports.", []);
            if (!report.CanAttach)
                return new(0, 0, 0, 0, bugRef, $"Bug #{bugRef} can't take more screenshots (closed, too old, or at the attachment limit).", []);

            int slots = RemainingSlots(report, list);
            List<string> batch = chosen.Take(slots).ToList();
            int overLimit = chosen.Count - batch.Count;

            var items = new List<BugScreenshotAttachResult>();
            int attached = 0, already = 0, failed = missing;
            string? firstError = null;
            bool stopped = false;
            for (int i = 0; i < batch.Count; i++)
            {
                if (ct.IsCancellationRequested)
                {
                    stopped = true;
                    break;
                }
                progress?.Report(new(i + 1, batch.Count, Path.GetFileName(batch[i])));
                BugScreenshotAttachResult r;
                try
                {
                    r = await PrepareAndUploadLockedAsync(batch[i], bugRef, list.AttachmentMaxBytes.Value, isAuto: false, ct);
                }
                catch (OperationCanceledException)
                {
                    stopped = true;
                    break;
                }
                items.Add(r);
                if (r.Success)
                    attached++;
                else if (r.Skipped)
                    already++;
                else
                {
                    failed++;
                    firstError ??= r.Message;
                    if (!_api.IsSignedIn)
                    {
                        stopped = true;
                        break;
                    }
                }
            }
            int notTried = batch.Count - items.Count;
            return new(attached, already, overLimit, failed + notTried, bugRef,
                BatchMessage(bugRef, attached, already, overLimit, failed, notTried, stopped, list.AttachmentMaxPerReport.Value, firstError), items);
        }
        finally
        {
            _uploadGate.Release();
        }
    }

    static string BatchMessage(string bugRef, int attached, int already, int overLimit, int failed, int notTried, bool stopped, int maxPerReport, string? firstError)
    {
        static string N(int n) => n == 1 ? "1 screenshot" : $"{n} screenshots";
        var parts = new List<string>();
        parts.Add(attached > 0 ? $"Attached {N(attached)} to bug #{bugRef}." : $"No new screenshots attached to bug #{bugRef}.");
        if (already > 0)
            parts.Add($"{(already == 1 ? "1 was" : $"{already} were")} already attached.");
        if (overLimit > 0)
            parts.Add($"{N(overLimit)} left out: a report holds at most {maxPerReport}.");
        if (failed > 0)
            parts.Add(firstError is { } e && failed == 1 ? e : $"{N(failed)} failed{(firstError is { } e2 ? $" ({e2})" : "")}.");
        if (stopped && notTried > 0)
            parts.Add($"Stopped before the last {N(notTried)}.");
        return string.Join(" ", parts);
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

        // The reply can arrive after the file watcher fires. Do not let the wide
        // window of a previously filed report win while the reply is in transit.
        var latest = await _api.GetLatestBugsAsync(limit: 5, ct);
        long second = fileTimeUtc.ToUnixTimeSeconds();
        if (latest.Value is { } initial && ReportArrivalDelay > TimeSpan.Zero && !ReplyMatches(initial, second).Any())
        {
            await Task.Delay(ReportArrivalDelay, ct);
            latest = await _api.GetLatestBugsAsync(limit: 5, ct);
        }
        if (latest.Value is not { } list || !_api.IsSignedIn)
            return new(false, null, Path.GetFileName(filePath), null, latest.Error ?? "Could not check screenshot requests.", Skipped: true);

        await _uploadGate.WaitAsync(ct);
        try
        {
            if (list.AttachmentMaxBytes is null || list.AttachmentMaxPerReport is null)
                return new(false, null, Path.GetFileName(filePath), null, "Screenshot attachments aren't enabled on this server.", Skipped: true);

            var updates = ReplyMatches(list, second).ToArray();
            string? target;
            if (updates.Length > 0)
            {
                if (updates.Length != 1 || !_usedReplyShots.Add(updates[0].CapturedAt))
                    return new(false, null, Path.GetFileName(filePath), null, "Check the ticket and attach this screenshot manually.", Skipped: true);
                target = updates[0].Ref;
            }
            else
                target = MatchReportForAutoAttach(list.Reports, fileTimeUtc, PreSubmitWindow, PostSubmitWindow)?.Ref;

            if (string.IsNullOrWhiteSpace(target))
                return new(false, null, Path.GetFileName(filePath), null, "No recent bug report matched this screenshot.", Skipped: true);
            BugScreenshotAttachResult res = await PrepareAndUploadLockedAsync(filePath, target, list.AttachmentMaxBytes.Value, isAuto: true, ct);
            if (res.Success || !res.Skipped)
                StatusChanged?.Invoke(res.Message);
            return res;
        }
        finally
        {
            _uploadGate.Release();
        }
    }

    // The game and file share the PC clock. Allow one second for capture, or
    // five for the user to press Print Screen on clients without capture APIs.
    static IEnumerable<TicketScreenshot> ReplyMatches(LauncherBugList list, long second) =>
        (list.TicketScreenshots ?? []).Where(s => s.CapturedAt <= second && second - s.CapturedAt <= (s.Manual ? 5 : 1));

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
