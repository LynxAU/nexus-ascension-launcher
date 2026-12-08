using System.Buffers.Binary;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>
/// Covers WildStar screenshot folder discovery (Windows + Linux/Wine), BMP->PNG conversion and size-cap
/// enforcement, correlation-window matching, deduplication, and HTTP upload + error handling.
/// </summary>
public class BugScreenshotTests
{
    const string Pw = "correct horse 1";

    static ServerProfile ProfileFor(FakeAuthd srv) =>
        ServerProfiles.OnHost("t", "Test", "127.0.0.1") with { AuthApiUrl = srv.Url };

    static (LauncherHome Home, SignInStore Store) Folder(TempDir dir)
    {
        var home = new LauncherHome(dir.Sub("home"));
        return (home, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
    }

    // ── Test image builders ──────────────────────────────────────────────────────────────

    static byte[] MakeValidPng(int w = 2, int h = 2)
    {
        byte[] rgb = new byte[w * h * 3];
        for (int i = 0; i < rgb.Length; i++)
            rgb[i] = (byte)((i * 37) & 0xFF);
        return ScreenshotImageConverter.EncodeRgbPng(rgb, w, h);
    }

    static byte[] MakeValidJpeg(int w = 4, int h = 3)
    {
        var ms = new MemoryStream();
        ms.Write([0xFF, 0xD8]); // SOI
        WriteSeg(ms, 0xE0, [.. "JFIF\0"u8, 1, 1, 0, 0, 1, 0, 1, 0, 0]);
        WriteSeg(ms, 0xDB, new byte[65]);
        WriteSeg(ms, 0xC0, [8, (byte)(h >> 8), (byte)h, (byte)(w >> 8), (byte)w, 1, 1, 0x11, 0]);
        WriteSeg(ms, 0xDA, [1, 1, 0, 0, 0x3F, 0]);
        ms.Write([0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD9]); // scan + EOI
        return ms.ToArray();

        static void WriteSeg(MemoryStream m, byte marker, byte[] body)
        {
            m.WriteByte(0xFF);
            m.WriteByte(marker);
            int len = body.Length + 2;
            m.WriteByte((byte)(len >> 8));
            m.WriteByte((byte)len);
            m.Write(body);
        }
    }

    static byte[] MakeBmp(int width, int height, int bpp = 24, bool topDown = false, bool noisy = false, bool bitfields = false)
    {
        int bytesPerPixel = bpp / 8;
        int stride = ((width * bytesPerPixel) + 3) & ~3;
        int dibSize = bitfields ? 52 : 40;
        int pixelOffset = 14 + dibSize;
        int pixelBytes = stride * height;
        byte[] data = new byte[pixelOffset + pixelBytes];

        data[0] = (byte)'B';
        data[1] = (byte)'M';
        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(2, 4), (uint)data.Length);
        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(10, 4), (uint)pixelOffset);

        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(14, 4), (uint)dibSize);
        BinaryPrimitives.WriteInt32LittleEndian(data.AsSpan(18, 4), width);
        BinaryPrimitives.WriteInt32LittleEndian(data.AsSpan(22, 4), topDown ? -height : height);
        BinaryPrimitives.WriteUInt16LittleEndian(data.AsSpan(26, 2), 1);
        BinaryPrimitives.WriteUInt16LittleEndian(data.AsSpan(28, 2), (ushort)bpp);
        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(30, 4), bitfields ? 3u : 0u);
        BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(34, 4), (uint)pixelBytes);

        if (bitfields)
        {
            // R, G, B masks in reversed channel layout (RGBX) to exercise non-default mask extraction.
            BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(54, 4), 0x000000FFu);
            BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(58, 4), 0x0000FF00u);
            BinaryPrimitives.WriteUInt32LittleEndian(data.AsSpan(62, 4), 0x00FF0000u);
        }

        uint state = 0x12345678u;
        for (int y = 0; y < height; y++)
        {
            int rowOff = pixelOffset + y * stride;
            for (int x = 0; x < width; x++)
            {
                int pxOff = rowOff + x * bytesPerPixel;
                byte r, g, b;
                if (noisy)
                {
                    state = state * 1664525u + 1013904223u;
                    r = (byte)(state >> 24);
                    g = (byte)(state >> 16);
                    b = (byte)(state >> 8);
                }
                else
                {
                    r = (byte)((x * 19 + y * 7) & 0xFF);
                    g = (byte)((x * 3 + y * 29) & 0xFF);
                    b = (byte)((x * 11 + y * 5) & 0xFF);
                }

                if (bpp == 24)
                {
                    data[pxOff] = b;
                    data[pxOff + 1] = g;
                    data[pxOff + 2] = r;
                }
                else if (bitfields)
                {
                    data[pxOff] = r;
                    data[pxOff + 1] = g;
                    data[pxOff + 2] = b;
                    data[pxOff + 3] = 255;
                }
                else
                {
                    data[pxOff] = b;
                    data[pxOff + 1] = g;
                    data[pxOff + 2] = r;
                    data[pxOff + 3] = 255;
                }
            }
        }
        return data;
    }

    // ── Folder resolution tests ──────────────────────────────────────────────────────────

    [Fact]
    public void Screenshot_Dirs_Windows_Includes_Documents_AppData_And_Custom_Override()
    {
        using var dir = new TempDir();
        string docs = dir.Sub("Documents");
        string appData = dir.Sub("AppData");
        string custom = dir.Sub("CustomShots");

        IReadOnlyList<string> dirs = GameSettings.WildStarScreenshotDirs(
            winePrefix: "",
            gamePath: null,
            isWindows: true,
            myDocumentsDir: docs,
            appDataDir: appData,
            customDir: custom);

        Assert.Equal(3, dirs.Count);
        Assert.Equal(Path.GetFullPath(custom), dirs[0]);
        Assert.Equal(Path.GetFullPath(Path.Combine(docs, "NCSOFT", "WildStar", "Screenshots")), dirs[1]);
        Assert.Equal(Path.GetFullPath(Path.Combine(appData, "NCSOFT", "WildStar", "Screenshots")), dirs[2]);
    }

    [Fact]
    public void Screenshot_Dirs_Linux_Wine_Resolves_Prefix_From_GamePath_And_Skips_Public()
    {
        using var dir = new TempDir();
        string prefix = dir.Sub("pfx");
        string game = dir.Sub(Path.Combine("pfx", "drive_c", "Program Files (x86)", "NCSOFT", "WildStar"));
        dir.Sub(Path.Combine("pfx", "drive_c", "users", "steamuser", "Documents"));
        dir.Sub(Path.Combine("pfx", "drive_c", "users", "steamuser", "My Documents"));
        dir.Sub(Path.Combine("pfx", "drive_c", "users", "steamuser", "AppData", "Roaming"));
        dir.Sub(Path.Combine("pfx", "drive_c", "users", "Public", "Documents"));

        IReadOnlyList<string> dirs = GameSettings.WildStarScreenshotDirs(
            winePrefix: "/unused/prefix",
            gamePath: game,
            isWindows: false,
            myDocumentsDir: null,
            appDataDir: null);

        Assert.Contains(Path.GetFullPath(Path.Combine(prefix, "drive_c", "users", "steamuser", "Documents", "NCSOFT", "WildStar", "Screenshots")), dirs);
        Assert.Contains(Path.GetFullPath(Path.Combine(prefix, "drive_c", "users", "steamuser", "My Documents", "NCSOFT", "WildStar", "Screenshots")), dirs);
        Assert.Contains(Path.GetFullPath(Path.Combine(prefix, "drive_c", "users", "steamuser", "AppData", "Roaming", "NCSOFT", "WildStar", "Screenshots")), dirs);
        Assert.DoesNotContain(dirs, d => d.Contains("Public", StringComparison.OrdinalIgnoreCase));
    }

    // ── Image conversion & validation tests ──────────────────────────────────────────────

    [Fact]
    public void Converter_Converts_24Bit_And_32Bit_Bmp_To_Valid_Png()
    {
        foreach (var (bpp, topDown, bitfields) in new[] { (24, false, false), (32, true, false), (32, false, true) })
        {
            byte[] bmp = MakeBmp(12, 8, bpp: bpp, topDown: topDown, bitfields: bitfields);
            PreparedScreenshot res = ScreenshotImageConverter.PrepareBytes(bmp);
            Assert.True(res.Success, res.Error);
            Assert.True(res.ConvertedFromBmp);
            Assert.Equal("image/png", res.ContentType);
            Assert.Equal(12, res.Width);
            Assert.Equal(8, res.Height);
            Assert.NotNull(res.Bytes);
            // Output itself passes strict PNG validation.
            PreparedScreenshot recheck = ScreenshotImageConverter.PrepareBytes(res.Bytes!);
            Assert.True(recheck.Success, recheck.Error);
            Assert.False(recheck.ConvertedFromBmp);
            Assert.Equal((12, 8), (recheck.Width, recheck.Height));
        }
    }

    [Fact]
    public void Converter_Downscales_Large_Noisy_Bmp_To_Fit_Size_Cap_And_Rejects_Impossible_Cap()
    {
        byte[] noisyBmp = MakeBmp(256, 256, bpp: 24, noisy: true);
        PreparedScreenshot full = ScreenshotImageConverter.PrepareBytes(noisyBmp, maxBytes: 8 * 1024 * 1024);
        Assert.True(full.Success, full.Error);
        Assert.Equal((256, 256), (full.Width, full.Height));

        // Force a tighter cap smaller than the full-res PNG so downscaling kicks in.
        long tightCap = Math.Max(4096, full.Bytes!.Length / 2);
        PreparedScreenshot downscaled = ScreenshotImageConverter.PrepareBytes(noisyBmp, maxBytes: tightCap);
        Assert.True(downscaled.Success, downscaled.Error);
        Assert.True(downscaled.Bytes!.Length <= tightCap);
        Assert.True(downscaled.Width < 256 && downscaled.Height < 256);

        // An impossibly tiny cap fails cleanly.
        PreparedScreenshot impossible = ScreenshotImageConverter.PrepareBytes(noisyBmp, maxBytes: 64);
        Assert.False(impossible.Success);
        Assert.Contains("upload limit", impossible.Error);
    }

    [Fact]
    public void Converter_Passes_Through_Valid_Png_And_Jpeg_And_Rejects_Invalid_Or_Oversized()
    {
        byte[] png = MakeValidPng(16, 10);
        PreparedScreenshot okPng = ScreenshotImageConverter.PrepareBytes(png);
        Assert.True(okPng.Success, okPng.Error);
        Assert.Equal("image/png", okPng.ContentType);
        Assert.Equal((16, 10), (okPng.Width, okPng.Height));
        Assert.False(okPng.ConvertedFromBmp);

        PreparedScreenshot bigPng = ScreenshotImageConverter.PrepareBytes(png, maxBytes: png.Length - 1);
        Assert.False(bigPng.Success);
        Assert.Contains("upload limit", bigPng.Error);

        byte[] jpg = MakeValidJpeg(20, 15);
        PreparedScreenshot okJpg = ScreenshotImageConverter.PrepareBytes(jpg);
        Assert.True(okJpg.Success, okJpg.Error);
        Assert.Equal("image/jpeg", okJpg.ContentType);
        Assert.Equal((20, 15), (okJpg.Width, okJpg.Height));

        Assert.False(ScreenshotImageConverter.PrepareBytes(png[..20]).Success);
        Assert.False(ScreenshotImageConverter.PrepareBytes(jpg[..10]).Success);
        Assert.False(ScreenshotImageConverter.PrepareBytes("GIF89a\x01\0\x01\0\0\0\0;"u8.ToArray()).Success);
        Assert.False(ScreenshotImageConverter.PrepareBytes("<html>nope</html>"u8.ToArray()).Success);
        Assert.False(ScreenshotImageConverter.PrepareBytes([]).Success);
    }

    // ── Correlation window tests ─────────────────────────────────────────────────────────

    [Fact]
    public void MatchReport_Strictly_Requires_OptIn_Marker_And_Respects_Windows_Attachments_And_CanAttach()
    {
        DateTimeOffset now = new(2026, 12, 8, 12, 0, 0, TimeSpan.Zero);
        var pre = TimeSpan.FromSeconds(60);
        var post = TimeSpan.FromSeconds(120);

        var closed = new LauncherBugReport("1-1", now.AddSeconds(-5), 5, "quest", "closed", "closed [attach-screenshot]", "fixed", CanAttach: false, Attachments: 0, []);
        var tooOld = new LauncherBugReport("1-2", now.AddMinutes(-10), 600, "quest", "old", "old [attach-screenshot]", "received", CanAttach: true, Attachments: 0, []);
        var unmarked = new LauncherBugReport("1-3", now.AddSeconds(-10), 10, "quest", "normal", "normal bug", "received", CanAttach: true, Attachments: 0, []);
        var markedWithAttachment = new LauncherBugReport("1-4", now.AddSeconds(-15), 15, "quest", "marked-used", "already has shot [ATTACH-SCREENSHOT]", "received", CanAttach: true, Attachments: 1, []);
        var markedZeroFarther = new LauncherBugReport("1-5", now.AddSeconds(-45), 45, "quest", "marked-far", "door stuck [attach-screenshot]", "received", CanAttach: true, Attachments: 0, []);
        var markedZeroCloser = new LauncherBugReport("1-6", now.AddSeconds(-25), 25, "quest", "marked-close", "wall clip [Attach-Screenshot]", "received", CanAttach: true, Attachments: 0, []);

        // Unmarked report inside the window is NEVER auto-matched (strict explicit opt-in privacy).
        Assert.Null(BugScreenshotService.MatchReportForAutoAttach([unmarked], now, pre, post));
        Assert.Null(BugScreenshotService.MatchReportForAutoAttach([closed, tooOld, unmarked], now, pre, post));

        // Among marked attachable reports, attachments == 0 beats closer marked report with existing attachments,
        // and ties on attachments == 0 prefer the closest timestamp.
        LauncherBugReport? pick = BugScreenshotService.MatchReportForAutoAttach(
            [closed, tooOld, unmarked, markedWithAttachment, markedZeroFarther, markedZeroCloser], now, pre, post);
        Assert.Equal("1-6", pick?.Ref);

        // Marked report with attachments == 0 still beats closer marked report with attachments > 0.
        LauncherBugReport? zeroWins = BugScreenshotService.MatchReportForAutoAttach(
            [markedWithAttachment, markedZeroFarther], now, pre, post);
        Assert.Equal("1-5", zeroWins?.Ref);

        // When only marked reports with existing attachments remain, the closest one matches.
        LauncherBugReport? fallbackToExistingMarked = BugScreenshotService.MatchReportForAutoAttach(
            [unmarked, markedWithAttachment], now, pre, post);
        Assert.Equal("1-4", fallbackToExistingMarked?.Ref);

        // Screenshot taken 30s BEFORE a marked report's created_at (addon captured before !bugp finished) matches pre-window.
        LauncherBugReport? preMatch = BugScreenshotService.MatchReportForAutoAttach(
            [markedZeroCloser], markedZeroCloser.CreatedAt!.Value.AddSeconds(-30), pre, post);
        Assert.Equal("1-6", preMatch?.Ref);

        // Screenshot taken 5 minutes later (scenic screenshot) does NOT match even a marked report.
        Assert.Null(BugScreenshotService.MatchReportForAutoAttach(
            [markedZeroCloser], markedZeroCloser.CreatedAt!.Value.AddMinutes(5), pre, post));

        // Closed report never matches even when marked.
        Assert.Null(BugScreenshotService.MatchReportForAutoAttach([closed], now, pre, post));
    }

    [Fact]
    public async Task AutoAttach_Skips_Unmarked_Report_While_Manual_Attach_Still_Works()
    {
        using var dir = new TempDir();
        string shotsDir = dir.Sub("Screenshots");
        string pngPath = Path.Combine(shotsDir, "scenic.png");
        File.WriteAllBytes(pngPath, MakeValidPng(6, 6));
        DateTimeOffset shotTime = new(File.GetLastWriteTimeUtc(pngPath), TimeSpan.Zero);

        var unmarkedReport = new LauncherBugReport(
            "1-55",
            shotTime.AddSeconds(-5),
            5,
            "ui",
            "Unmarked bug",
            "No opt-in marker here",
            "received",
            CanAttach: true,
            Attachments: 0,
            []);

        var api = new MockBugApi
        {
            ListResponses = new Queue<AscensionResult<LauncherBugList>>(
            [
                new(new LauncherBugList([unmarkedReport], 8 * 1024 * 1024, 5), null),
                new(new LauncherBugList([unmarkedReport], 8 * 1024 * 1024, 5), null),
            ]),
        };

        using var svc = new BugScreenshotService(api, () => [shotsDir])
        {
            FileSettleDelay = TimeSpan.Zero,
            ReportArrivalDelay = TimeSpan.Zero,
        };

        string? autoNotice = null;
        svc.StatusChanged += msg => autoNotice = msg;

        // Auto-watch MUST NOT upload to an unmarked report, even inside the correlation window.
        BugScreenshotAttachResult autoRes = await svc.TryAutoAttachFileAsync(pngPath);
        Assert.False(autoRes.Success);
        Assert.True(autoRes.Skipped);
        Assert.Empty(api.Uploads);
        Assert.Null(autoNotice);

        // Explicit manual ATTACH SCREENSHOT button MUST still attach to the latest unmarked attachable report.
        BugScreenshotAttachResult manualRes = await svc.AttachLatestScreenshotAsync();
        Assert.True(manualRes.Success, manualRes.Message);
        Assert.Equal("1-55", manualRes.BugRef);
        Assert.Single(api.Uploads);
        Assert.Equal("1-55", api.Uploads[0].BugRef);
    }

    // ── Service + Mock & HTTP end-to-end tests ───────────────────────────────────────────

    [Fact]
    public async Task OneClick_And_AutoAttach_Work_EndToEnd_Over_Http_With_Bmp_Conversion_And_Dedupe()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        string shotsDir = dir.Sub("Screenshots");
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Assert.True((await account.SignInAsync("Probe_One", Pw, remember: true)).Ok);

        DateTimeOffset now = DateTimeOffset.UtcNow;
        srv.BugReports.Add(new FakeAuthd.BugReportRecord
        {
            Account = "Probe_One",
            Ref = "1-42",
            CreatedAt = now.AddSeconds(-10),
            Description = "NPC floating above ramp [attach-screenshot]",
            CanAttach = true,
        });

        string bmpPath = Path.Combine(shotsDir, "WildStar.2026-12-08.bmp");
        File.WriteAllBytes(bmpPath, MakeBmp(16, 12, bpp: 24));
        File.SetLastWriteTimeUtc(bmpPath, now.UtcDateTime);

        using var svc = new BugScreenshotService(
            new AccountBugScreenshotApi(() => account),
            () => [shotsDir])
        {
            FileSettleDelay = TimeSpan.Zero,
            ReportArrivalDelay = TimeSpan.Zero,
        };

        string? autoNotice = null;
        svc.StatusChanged += msg => autoNotice = msg;

        // Auto-attach converts BMP -> PNG and uploads to 1-42.
        BugScreenshotAttachResult autoRes = await svc.TryAutoAttachFileAsync(bmpPath);
        Assert.True(autoRes.Success, autoRes.Message);
        Assert.Equal("1-42", autoRes.BugRef);
        Assert.Contains("converted to PNG", autoRes.Message);
        Assert.Equal(autoRes.Message, autoNotice);
        Assert.Single(srv.BugReports[0].Attachments);
        Assert.Equal("image/png", srv.BugReports[0].Attachments[0].ContentType);

        // Duplicate auto-attach event for the same file is cleanly skipped.
        BugScreenshotAttachResult dupAuto = await svc.TryAutoAttachFileAsync(bmpPath);
        Assert.True(dupAuto.Skipped);
        Assert.Single(srv.BugReports[0].Attachments);

        // One-click fallback with a newer PNG screenshot attaches as attachment #2.
        string pngPath = Path.Combine(shotsDir, "WildStar.2026-12-08-second.png");
        File.WriteAllBytes(pngPath, MakeValidPng(8, 8));
        File.SetLastWriteTimeUtc(pngPath, now.AddSeconds(2).UtcDateTime);

        BugScreenshotAttachResult manualRes = await svc.AttachLatestScreenshotAsync();
        Assert.True(manualRes.Success, manualRes.Message);
        Assert.Equal("1-42", manualRes.BugRef);
        Assert.Equal(2, srv.BugReports[0].Attachments.Count);
    }

    [Fact]
    public async Task AutoAttach_Waits_Once_For_Delayed_BugReport_Arrival()
    {
        using var dir = new TempDir();
        string shotsDir = dir.Sub("Screenshots");
        string pngPath = Path.Combine(shotsDir, "shot.png");
        File.WriteAllBytes(pngPath, MakeValidPng(4, 4));
        DateTimeOffset shotTime = new(File.GetLastWriteTimeUtc(pngPath), TimeSpan.Zero);

        var api = new MockBugApi
        {
            ListResponses = new Queue<AscensionResult<LauncherBugList>>(
            [
                // First poll: !bugp chunks still sending -> no reports yet.
                new(new LauncherBugList([], 8 * 1024 * 1024, 5), null),
                // Second poll after short delay: report arrived!
                new(new LauncherBugList(
                    [new LauncherBugReport("1-99", shotTime.AddSeconds(2), 1, "ui", "delayed", "delayed [attach-screenshot]", "received", true, 0, [])],
                    8 * 1024 * 1024,
                    5), null),
            ]),
        };

        using var svc = new BugScreenshotService(api, () => [shotsDir])
        {
            FileSettleDelay = TimeSpan.Zero,
            ReportArrivalDelay = TimeSpan.FromMilliseconds(20),
        };

        BugScreenshotAttachResult res = await svc.TryAutoAttachFileAsync(pngPath);
        Assert.True(res.Success, res.Message);
        Assert.Equal("1-99", res.BugRef);
        Assert.Equal(2, api.GetLatestCalls);
        Assert.Single(api.Uploads);
    }

    [Fact]
    public async Task Api_And_Service_Handle_Auth_Ownership_And_Limit_Errors_Cleanly()
    {
        using var srv = new FakeAuthd()
            .WithAccount("Alpha", "a@example.invalid", Pw)
            .WithAccount("Beta", "b@example.invalid", Pw);
        using var dir = new TempDir();
        string shotsDir = dir.Sub("Screenshots");
        string pngPath = Path.Combine(shotsDir, "shot.png");
        byte[] pngBytes = MakeValidPng(4, 4);
        File.WriteAllBytes(pngPath, pngBytes);

        var (_, store) = Folder(dir);
        var alpha = new AccountService(ProfileFor(srv), store);
        Assert.True((await alpha.SignInAsync("Alpha", Pw, remember: true)).Ok);

        // Beta owns report 1-7; Alpha tries to attach directly -> 404.
        srv.BugReports.Add(new FakeAuthd.BugReportRecord { Account = "Beta", Ref = "1-7", Description = "Beta's bug" });
        AscensionResult<BugAttachmentUploaded> wrongOwner = await alpha.UploadBugAttachmentAsync("1-7", pngBytes, "image/png");
        Assert.False(wrongOwner.Success);
        Assert.False(wrongOwner.Revoked);
        Assert.Contains("not found", wrongOwner.Error!, StringComparison.OrdinalIgnoreCase);

        // Client rejects malformed bugRef before sending anything.
        AscensionResult<BugAttachmentUploaded> badRef = await alpha.UploadBugAttachmentAsync("../1-7", pngBytes, "image/png");
        Assert.False(badRef.Success);
        Assert.Contains("Invalid bug report reference", badRef.Error!);

        // Daily limit error surfaces cleanly.
        srv.BugReports.Add(new FakeAuthd.BugReportRecord { Account = "Alpha", Ref = "1-8", Description = "Alpha's bug" });
        srv.BugUploadErrorCode = "daily_limit";
        srv.BugUploadErrorStatus = 429;
        using var svc = new BugScreenshotService(new AccountBugScreenshotApi(() => alpha), () => [shotsDir]);
        BugScreenshotAttachResult limitRes = await svc.AttachLatestScreenshotAsync();
        Assert.False(limitRes.Success);
        Assert.Contains("daily screenshot upload limit", limitRes.Message);
        srv.BugUploadErrorCode = null;

        // Revoked device clears AccountService session automatically.
        srv.Devices.Values.Single().Revoked = true;
        BugScreenshotAttachResult revokedRes = await svc.AttachLatestScreenshotAsync();
        Assert.False(revokedRes.Success);
        Assert.False(alpha.IsSignedIn);
        Assert.Contains("signed out", revokedRes.Message);
    }

    sealed class MockBugApi : IBugScreenshotApi
    {
        public bool IsSignedIn { get; set; } = true;
        public Queue<AscensionResult<LauncherBugList>> ListResponses { get; init; } = new();
        public List<(string BugRef, byte[] Bytes, string ContentType)> Uploads { get; } = [];
        public int GetLatestCalls { get; private set; }

        public Task<AscensionResult<LauncherBugList>> GetLatestBugsAsync(int limit = 5, CancellationToken ct = default)
        {
            GetLatestCalls++;
            return Task.FromResult(ListResponses.Count > 0
                ? ListResponses.Dequeue()
                : new AscensionResult<LauncherBugList>(new LauncherBugList([], 8 * 1024 * 1024, 5), null));
        }

        public Task<AscensionResult<BugAttachmentUploaded>> UploadBugAttachmentAsync(string bugRef, byte[] imageBytes, string contentType, CancellationToken ct = default)
        {
            Uploads.Add((bugRef, imageBytes, contentType));
            return Task.FromResult(new AscensionResult<BugAttachmentUploaded>(
                new BugAttachmentUploaded(Uploads.Count, contentType, imageBytes.Length, 4, 4), null));
        }
    }
}
