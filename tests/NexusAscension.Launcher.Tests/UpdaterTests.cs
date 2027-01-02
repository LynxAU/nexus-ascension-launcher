using System.ComponentModel;
using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Core.Updater;
using NexusAscension.Launcher.Gamepad;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public class UpdaterTests : IDisposable
{
    readonly string _dir = Path.Combine(AppContext.BaseDirectory, "upd-" + Guid.NewGuid().ToString("N"));

    public UpdaterTests() => Directory.CreateDirectory(_dir);

    public void Dispose()
    {
        try { Directory.Delete(_dir, true); } catch (IOException) { }
    }

    // ---- helpers -------------------------------------------------------------------------------------------------

    sealed class Handler(Func<Uri, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<Uri> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Requests.Add(request.RequestUri!);
            return Task.FromResult(respond(request.RequestUri!));
        }
    }

    static HttpResponseMessage Ok(byte[] body) => new(HttpStatusCode.OK) { Content = new ByteArrayContent(body) };

    static HttpResponseMessage Redirect(string to) =>
        new(HttpStatusCode.Found) { Headers = { Location = new Uri(to) } };

    static (ECDsa Key, string Pem) NewKey()
    {
        var k = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        return (k, k.ExportSubjectPublicKeyInfoPem());
    }

    static byte[] Sign(ECDsa key, byte[] data) => key.SignData(data, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);

    static string Sha(byte[] b) => Convert.ToHexString(SHA256.HashData(b)).ToLowerInvariant();

    static byte[] Manifest(string version, byte[] zip, string rid = "linux-x64", string? name = null) => Encoding.UTF8.GetBytes(
        $$"""{"v":1,"version":"{{version}}","published":"2026-12-03T00:00:00Z","notes":"n","assets":[{"rid":"{{rid}}","name":"{{name ?? UpdateManifestReader.AssetName(version, rid)}}","size":{{zip.Length}},"sha256":"{{Sha(zip)}}"}]}""");

    static byte[] MakeZip(params (string Name, string Content)[] files)
    {
        using var ms = new MemoryStream();
        using (var z = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
            foreach (var (name, content) in files)
            {
                using var w = new StreamWriter(z.CreateEntry(name).Open());
                w.Write(content);
            }
        return ms.ToArray();
    }

    // ---- versions ------------------------------------------------------------------------------------------------

    [Theory]
    [InlineData("0.8.2", "0.8.1", true)]
    [InlineData("0.8.1", "0.8.1", false)]
    [InlineData("0.8.0", "0.8.1+abc123", false)]
    [InlineData("0.10.0", "0.9.9", true)]
    [InlineData("1.0.0", "0.99.99", true)]
    [InlineData("0.8.2", "0.8.1+deadbeef", true)]
    [InlineData("0.8.2", "garbage", false)]
    [InlineData("0.8.2+x", "0.8.1", false)]   // a manifest version is exactly Major.Minor.Patch
    [InlineData("", "0.8.1", false)]
    public void Version_Compare(string candidate, string running, bool newer) =>
        Assert.Equal(newer, UpdateVersion.IsNewer(candidate, running));

    // ---- manifest ------------------------------------------------------------------------------------------------

    [Fact]
    public void Manifest_Parses()
    {
        byte[] zip = [1, 2, 3];
        var r = UpdateManifestReader.Parse(Manifest("0.8.2", zip));
        Assert.Null(r.Error);
        Assert.Equal("0.8.2", r.Manifest!.Version);
        Assert.Equal(3, r.Manifest.AssetFor("linux-x64")!.Size);
        Assert.Null(r.Manifest.AssetFor("win-x64"));
    }

    [Theory]
    [InlineData("""{"v":2,"version":"0.8.2","assets":[]}""")]
    [InlineData("""{"v":1,"version":"0.8","assets":[]}""")]
    [InlineData("""{"v":1,"version":"0.8.2","assets":[{"rid":"osx","name":"x","size":1,"sha256":"00"}]}""")]
    [InlineData("""{"v":1,"version":"0.8.2","assets":[{"rid":"linux-x64","name":"../evil.zip","size":1,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}""")]
    [InlineData("""{"v":1,"version":"0.8.2","assets":[{"rid":"linux-x64","name":"nexus-ascension-launcher-v0.8.2-linux-x64.zip","size":500000000,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}""")]
    [InlineData("""{"v":1,"version":"0.8.2","assets":[{"rid":"linux-x64","name":"nexus-ascension-launcher-v0.8.2-linux-x64.zip","size":10,"sha256":"zz"}]}""")]
    [InlineData("not json")]
    [InlineData("")]
    public void Manifest_Rejects_Bad(string json) => Assert.NotNull(UpdateManifestReader.Parse(Encoding.UTF8.GetBytes(json)).Error);

    [Fact]
    public void Manifest_Rejects_Over_64KiB() =>
        Assert.NotNull(UpdateManifestReader.Parse(new byte[UpdateManifestReader.MaxManifestBytes + 1]).Error);

    // ---- signatures ----------------------------------------------------------------------------------------------

    [Fact]
    public void Signature_Good_Tampered_And_Wrong_Key()
    {
        var (key, pem) = NewKey();
        var (_, otherPem) = NewKey();
        byte[] data = Encoding.UTF8.GetBytes("""{"v":1}""");
        byte[] sig = Sign(key, data);
        Assert.True(UpdateTrust.Verify(data, sig, pem));
        byte[] tampered = [.. data];
        tampered[2] ^= 1;
        Assert.False(UpdateTrust.Verify(tampered, sig, pem));
        Assert.False(UpdateTrust.Verify(data, sig, otherPem));
        Assert.False(UpdateTrust.Verify(data, [1, 2, 3], pem));
        Assert.False(UpdateTrust.Verify(data, sig, "not a key"));
    }

    [Fact]
    public async Task Fetch_Rejects_Bad_Signature_And_Accepts_Good()
    {
        var (key, pem) = NewKey();
        byte[] zip = [9, 9];
        byte[] json = Manifest("0.8.2", zip);
        var good = new Handler(u => Ok(u.AbsolutePath.EndsWith(".sig") ? Sign(key, json) : json));
        using (var c = new UpdateClient(good, publicKeyPem: pem))
            Assert.Equal("0.8.2", (await c.FetchManifestAsync()).Manifest!.Version);

        var (wrong, _) = NewKey();
        var bad = new Handler(u => Ok(u.AbsolutePath.EndsWith(".sig") ? Sign(wrong, json) : json));
        using (var c = new UpdateClient(bad, publicKeyPem: pem))
        {
            var r = await c.FetchManifestAsync();
            Assert.Null(r.Manifest);
            Assert.Contains("signature", r.Error);
        }
    }

    [Fact]
    public async Task Release_Without_Manifest_Is_Silent_No_Update()
    {
        var h = new Handler(_ => new HttpResponseMessage(HttpStatusCode.NotFound));
        using var c = new UpdateClient(h);
        var r = await c.FetchManifestAsync();
        Assert.False(r.Published);
        Assert.Null(r.Error);
    }

    // ---- redirects -----------------------------------------------------------------------------------------------

    [Theory]
    [InlineData("https://github.com/a/b", true)]
    [InlineData("https://objects.githubusercontent.com/x", true)]
    [InlineData("https://release-assets.githubusercontent.com/x", true)]
    [InlineData("https://githubusercontent.com/x", true)]
    [InlineData("http://github.com/a", false)]
    [InlineData("https://evilgithub.com/a", false)]
    [InlineData("https://github.com.evil.example/a", false)]
    [InlineData("https://notgithubusercontent.com/a", false)]
    [InlineData("https://github.com:8443/a", false)]
    [InlineData("https://127.0.0.1/a", false)]
    public void Redirect_Host_Allow_List(string url, bool allowed) =>
        Assert.Equal(allowed, UpdateTrust.HostProblem(new Uri(url)) is null);

    [Fact]
    public async Task Redirect_To_Foreign_Host_Is_Refused_And_Not_Followed()
    {
        var (key, pem) = NewKey();
        var h = new Handler(u => u.Host == "github.com" ? Redirect("https://evil.example/release.json") : Ok([1]));
        using var c = new UpdateClient(h, publicKeyPem: pem);
        var r = await c.FetchManifestAsync();
        Assert.NotNull(r.Error);
        Assert.DoesNotContain(h.Requests, u => u.Host == "evil.example");
    }

    [Fact]
    public async Task Redirect_To_GitHub_Cdn_Is_Followed()
    {
        var (key, pem) = NewKey();
        byte[] json = Manifest("0.8.2", [1]);
        var h = new Handler(u => u.Host == "github.com" ? Redirect("https://objects.githubusercontent.com" + u.AbsolutePath)
            : Ok(u.AbsolutePath.EndsWith(".sig") ? Sign(key, json) : json));
        using var c = new UpdateClient(h, publicKeyPem: pem);
        Assert.Equal("0.8.2", (await c.FetchManifestAsync()).Manifest!.Version);
    }

    // ---- download ------------------------------------------------------------------------------------------------

    [Fact]
    public async Task Download_Verifies_Size_And_Hash_And_Deletes_On_Mismatch()
    {
        byte[] zip = MakeZip(("a.txt", "hello"));
        var asset = new UpdateAsset { Rid = "linux-x64", Name = UpdateManifestReader.AssetName("0.8.2", "linux-x64"), Size = zip.Length, Sha256 = Sha(zip) };

        string ok = Path.Combine(_dir, "ok.part");
        using (var c = new UpdateClient(new Handler(_ => Ok(zip))))
            Assert.Null(await c.DownloadAsync(asset, "0.8.2", ok));
        Assert.True(File.Exists(ok));

        byte[] flipped = [.. zip];
        flipped[^1] ^= 1;
        string badHash = Path.Combine(_dir, "bad-hash.part");
        using (var c = new UpdateClient(new Handler(_ => Ok(flipped))))
            Assert.Contains("checksum", await c.DownloadAsync(asset, "0.8.2", badHash));
        Assert.False(File.Exists(badHash));

        foreach (byte[] wrongSize in new[] { zip[..^1], [.. zip, 0] })
        {
            string p = Path.Combine(_dir, "bad-size-" + wrongSize.Length + ".part");
            using var c = new UpdateClient(new Handler(_ => Ok(wrongSize)));
            Assert.Contains("size", await c.DownloadAsync(asset, "0.8.2", p));
            Assert.False(File.Exists(p));
        }
    }

    // ---- staging (zip-slip, caps) ----------------------------------------------------------------------------------

    [Theory]
    [InlineData("../evil.txt")]
    [InlineData("a/../../evil.txt")]
    [InlineData("/etc/evil.txt")]
    [InlineData("..\\evil.txt")]
    [InlineData("C:/evil.txt")]
    public void Extract_Rejects_Unsafe_Paths(string entry)
    {
        string zip = Path.Combine(_dir, "bad.zip");
        File.WriteAllBytes(zip, MakeZip(("fine.txt", "x"), (entry, "x")));
        string staging = Path.Combine(_dir, "stage");
        Assert.NotNull(UpdateStaging.Extract(zip, staging));
        Assert.False(Directory.Exists(staging));
        Assert.False(File.Exists(Path.Combine(_dir, "evil.txt")));
    }

    [Fact]
    public void Extract_Caps_Total_Size_And_Unpacks_Good_Zip()
    {
        string zip = Path.Combine(_dir, "z.zip");
        File.WriteAllBytes(zip, MakeZip(("NexusAscension.Launcher", "exe"), ("addons/AutoEnter/toc.xml", "toc"),
            ("addons/NexusBugReport/toc.xml", "bugtoc"), ("addons/NexusBugReport/NexusBugReport.lua", "lua")));
        string staging = Path.Combine(_dir, "stage");
        Assert.Null(UpdateStaging.Extract(zip, staging));
        Assert.Equal("toc", File.ReadAllText(Path.Combine(staging, "addons", "AutoEnter", "toc.xml")));
        Assert.Equal("lua", File.ReadAllText(Path.Combine(staging, "addons", "NexusBugReport", "NexusBugReport.lua")));   // 0.8.2's new addon folder
        Assert.NotNull(UpdateStaging.Extract(zip, Path.Combine(_dir, "stage2"), maxBytes: 4));
    }

    // ---- install -------------------------------------------------------------------------------------------------

    StagedUpdate Stage(bool windows, bool withAddons = true)
    {
        string stage = Path.Combine(_dir, ".update-0.8.2");
        Directory.CreateDirectory(stage);
        File.WriteAllText(Path.Combine(stage, UpdateInstaller.StagedLauncherName(windows)), "NEW");
        File.WriteAllText(Path.Combine(stage, GameInstall.ShimExe), "NEWSHIM");
        if (withAddons)
        {
            Directory.CreateDirectory(Path.Combine(stage, "addons", "AutoEnter"));
            File.WriteAllText(Path.Combine(stage, "addons", "AutoEnter", "toc.xml"), "NEWADDON");
        }
        return new StagedUpdate("0.8.2", stage);
    }

    string Existing(string exeName)
    {
        string exe = Path.Combine(_dir, exeName);
        File.WriteAllText(exe, "OLD");
        Directory.CreateDirectory(Path.Combine(_dir, "addons", "AutoEnter"));
        File.WriteAllText(Path.Combine(_dir, "addons", "AutoEnter", "toc.xml"), "OLDADDON");
        return exe;
    }

    [Fact]
    public void Install_Windows_Renames_Old_And_Sweeps_It_On_Next_Start()
    {
        string exe = Existing("NexusAscension.Launcher.exe");
        Assert.Null(UpdateInstaller.Install(Stage(windows: true), exe, windows: true));
        Assert.Equal("NEW", File.ReadAllText(exe));
        Assert.Equal("OLD", File.ReadAllText(exe + ".old"));
        Assert.Equal("NEWADDON", File.ReadAllText(Path.Combine(_dir, "addons", "AutoEnter", "toc.xml")));
        Assert.True(Directory.Exists(Path.Combine(_dir, "addons.old")));
        Assert.False(Directory.Exists(Path.Combine(_dir, ".update-0.8.2")));

        File.WriteAllText(Path.Combine(_dir, ".update-0.9.0.zip.part"), "x");
        UpdateInstaller.CleanLeftovers(exe);
        Assert.False(File.Exists(exe + ".old"));
        Assert.False(Directory.Exists(Path.Combine(_dir, "addons.old")));
        Assert.False(File.Exists(Path.Combine(_dir, ".update-0.9.0.zip.part")));
        Assert.True(File.Exists(exe));
    }

    [Fact]
    public void Install_Windows_Restores_The_Old_Exe_When_The_Move_Fails()
    {
        string exe = Existing("NexusAscension.Launcher.exe");
        var staged = Stage(windows: true);
        // the staged exe vanishes between the check and the move
        File.Delete(Path.Combine(staged.StagingDir, UpdateInstaller.WindowsExe));
        Assert.NotNull(UpdateInstaller.Install(staged, exe, windows: true));
        Assert.Equal("OLD", File.ReadAllText(exe));
    }

    [Fact]
    public void PrepareForSwap_Preloads_Process_And_Transitive_Dependencies()
    {
        UpdateInstaller.PrepareForSwap(typeof(MainViewModel).Assembly, typeof(GamepadBridgeService).Assembly);
        HashSet<string> loaded = AppDomain.CurrentDomain.GetAssemblies()
            .Select(a => a.GetName().Name)
            .Where(n => !string.IsNullOrEmpty(n))
            .ToHashSet(StringComparer.OrdinalIgnoreCase)!;

        Assert.Contains("System.Diagnostics.Process", loaded);
        Assert.Contains("System.ComponentModel.Primitives", loaded);
        Assert.Contains("Microsoft.Win32.Primitives", loaded);
        if (OperatingSystem.IsLinux())
            Assert.Contains("System.IO.Pipes", loaded);
        if (OperatingSystem.IsWindows())
            Assert.Contains("Microsoft.Win32.Registry", loaded);
    }

    [Fact]
    public void SwapWindows_Retries_Transient_Lock_Before_Succeeding()
    {
        string exe = Existing("NexusAscension.Launcher.exe");
        var staged = Stage(windows: true);
        string newExe = Path.Combine(staged.StagingDir, UpdateInstaller.WindowsExe);
        int moveNewAttempts = 0;
        var waits = new List<TimeSpan>();

        UpdateInstaller.SwapWindows(
            exe,
            newExe,
            moveFile: (src, dst, overwrite) =>
            {
                if (src == newExe && ++moveNewAttempts <= 2)
                    throw moveNewAttempts == 1 ? new IOException("AV scan lock") : new UnauthorizedAccessException("AV access lock");
                File.Move(src, dst, overwrite);
            },
            sleep: waits.Add,
            retryDelays: [TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(20), TimeSpan.FromMilliseconds(30)]);

        Assert.Equal(3, moveNewAttempts);
        Assert.Equal([TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(20)], waits);
        Assert.Equal("NEW", File.ReadAllText(exe));
        Assert.Equal("OLD", File.ReadAllText(exe + UpdateInstaller.OldSuffix));
    }

    [Fact]
    public void SwapWindows_Rolls_Back_On_Persistent_Move_Failure_Even_With_Transient_Rollback_Lock()
    {
        string exe = Existing("NexusAscension.Launcher.exe");
        string old = exe + UpdateInstaller.OldSuffix;
        var staged = Stage(windows: true);
        string newExe = Path.Combine(staged.StagingDir, UpdateInstaller.WindowsExe);
        int rollbackAttempts = 0;
        var waits = new List<TimeSpan>();

        Assert.Throws<IOException>(() => UpdateInstaller.SwapWindows(
            exe,
            newExe,
            moveFile: (src, dst, overwrite) =>
            {
                if (src == newExe)
                    throw new IOException("sharing violation");
                if (src == old && dst == exe && ++rollbackAttempts == 1)
                    throw new IOException("transient rollback lock");
                File.Move(src, dst, overwrite);
            },
            sleep: waits.Add,
            retryDelays: [TimeSpan.FromMilliseconds(5), TimeSpan.FromMilliseconds(10)]));

        Assert.Equal(2, rollbackAttempts);
        Assert.Equal(3, waits.Count); // 2 retries for newExe + 1 retry for rollback
        Assert.Equal("OLD", File.ReadAllText(exe));
        Assert.False(File.Exists(old));
    }

    [Fact]
    public void SwapWindows_Does_Not_Retry_Missing_Staged_Exe_And_Restores_Old()
    {
        string exe = Existing("NexusAscension.Launcher.exe");
        string missingNewExe = Path.Combine(_dir, "missing.exe");
        var waits = new List<TimeSpan>();

        Assert.Throws<FileNotFoundException>(() => UpdateInstaller.SwapWindows(
            exe,
            missingNewExe,
            sleep: waits.Add,
            retryDelays: [TimeSpan.FromMilliseconds(50), TimeSpan.FromMilliseconds(100)]));

        Assert.Empty(waits);
        Assert.Equal("OLD", File.ReadAllText(exe));
        Assert.False(File.Exists(exe + UpdateInstaller.OldSuffix));
    }

    [Fact]
    public void Restart_Retries_Transient_Errors_And_Appends_NoUpdate()
    {
        string exe = Path.Combine(_dir, "NexusAscension.Launcher.exe");
        int attempts = 0;
        ProcessStartInfo? captured = null;
        var waits = new List<TimeSpan>();

        bool ok = UpdateInstaller.RestartCore(
            exe,
            ["--profile", "public"],
            startProcess: info =>
            {
                attempts++;
                if (attempts == 1)
                    throw new Win32Exception(32, "sharing violation");
                if (attempts == 2)
                    throw new IOException("transient scan lock");
                captured = info;
            },
            sleep: waits.Add,
            retryDelays: [TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(20), TimeSpan.FromMilliseconds(30)]);

        Assert.True(ok);
        Assert.Equal(3, attempts);
        Assert.Equal([TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(20)], waits);
        Assert.NotNull(captured);
        Assert.Equal(exe, captured!.FileName);
        Assert.Equal(_dir, captured.WorkingDirectory);
        Assert.Equal(["--profile", "public", "--no-update"], captured.ArgumentList.ToArray());
    }

    [Fact]
    public void Restart_Returns_False_Without_Throwing_On_Persistent_Failure()
    {
        string exe = Path.Combine(_dir, "NexusAscension.Launcher.exe");
        Exception[] errors =
        [
            new Win32Exception(5, "access denied"),
            new FileNotFoundException("quarantined"),
            new UnauthorizedAccessException("blocked"),
            new InvalidOperationException("invalid"),
        ];

        foreach (Exception err in errors)
        {
            var waits = new List<TimeSpan>();
            bool ok = UpdateInstaller.RestartCore(
                exe,
                [],
                startProcess: _ => throw err,
                sleep: waits.Add,
                retryDelays: [TimeSpan.FromMilliseconds(5)]);

            Assert.False(ok);
            Assert.Equal(err is InvalidOperationException ? 0 : 1, waits.Count);
        }
    }

    [Fact]
    public async Task CompleteInstalledUpdate_Never_Reports_Check_Failed_After_Install_Succeeds()
    {
        var vm = new MainViewModel(new LauncherHome(_dir), null, startServices: false);
        string exe = Path.Combine(_dir, "NexusAscension.Launcher.exe");
        int? exitCode = null;

        await vm.CompleteInstalledUpdateAsync(
            "0.9.16",
            exe,
            shutdown: () => Task.CompletedTask,
            restart: (_, _) => throw new FileNotFoundException("bundle mismatch"),
            exit: code => exitCode = code);

        Assert.Null(exitCode);
        Assert.Equal("Updated to 0.9.16: restart the launcher to use it", vm.UpdateStatus);

        await vm.CompleteInstalledUpdateAsync(
            "0.9.16",
            exe,
            shutdown: () => Task.CompletedTask,
            restart: (_, _) => false,
            exit: code => exitCode = code);

        Assert.Null(exitCode);
        Assert.Equal("Updated to 0.9.16: restart the launcher to use it", vm.UpdateStatus);
    }

    [Fact]
    public async Task CompleteInstalledUpdate_Still_Restarts_If_Shutdown_Throws()
    {
        var vm = new MainViewModel(new LauncherHome(_dir), null, startServices: false);
        string exe = Path.Combine(_dir, "NexusAscension.Launcher.exe");
        bool restartCalled = false;
        int? exitCode = null;

        await vm.CompleteInstalledUpdateAsync(
            "0.9.16",
            exe,
            shutdown: () => Task.FromException(new FileNotFoundException("late shutdown assembly")),
            restart: (path, _) => { restartCalled = path == exe; return true; },
            exit: code => exitCode = code);

        Assert.True(restartCalled);
        Assert.Equal(0, exitCode);
        Assert.DoesNotContain("failed", vm.UpdateStatus, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Install_Linux_Replaces_Launcher_And_Shim_And_Sets_Exec_Bit()
    {
        string exe = Existing("NexusAscension.Launcher");
        File.WriteAllText(Path.Combine(_dir, GameInstall.ShimExe), "OLDSHIM");
        Assert.Null(UpdateInstaller.Install(Stage(windows: false), exe, windows: false));
        Assert.Equal("NEW", File.ReadAllText(exe));
        Assert.Equal("NEWSHIM", File.ReadAllText(Path.Combine(_dir, GameInstall.ShimExe)));
        if (!OperatingSystem.IsWindows())
            Assert.True(File.GetUnixFileMode(exe).HasFlag(UnixFileMode.UserExecute | UnixFileMode.OtherExecute));
        Assert.False(File.Exists(exe + ".old"));
    }

    [Fact]
    public void Install_Refuses_A_Zip_Without_A_Launcher()
    {
        string exe = Existing("NexusAscension.Launcher");
        var staged = Stage(windows: false);
        File.Delete(Path.Combine(staged.StagingDir, UpdateInstaller.LinuxExe));
        Assert.NotNull(UpdateInstaller.Install(staged, exe, windows: false));
        Assert.Equal("OLD", File.ReadAllText(exe));
    }

    // ---- the whole check -----------------------------------------------------------------------------------------

    [Fact]
    public async Task Service_Stages_A_Newer_Release_And_Ignores_The_Same_Version()
    {
        var (key, pem) = NewKey();
        byte[] zip = MakeZip((UpdateInstaller.LinuxExe, "NEW"), (GameInstall.ShimExe, "S"));
        byte[] json = Manifest("0.8.2", zip);
        var handler = new Handler(u => Ok(u.AbsolutePath.EndsWith(".sig") ? Sign(key, json) : u.AbsolutePath.EndsWith(".zip") ? zip : json));
        string exe = Path.Combine(_dir, "NexusAscension.Launcher");
        File.WriteAllText(exe, "OLD");

        using var client = new UpdateClient(handler, publicKeyPem: pem);
        var said = new List<string>();
        var r = await new UpdateService(client, "0.8.1+abc", exe, "linux-x64").CheckAsync(said.Add);
        Assert.Equal(UpdateOutcome.Staged, r.Outcome);
        Assert.Equal(["Updating to 0.8.2…"], said);
        Assert.True(File.Exists(Path.Combine(r.Staged!.StagingDir, UpdateInstaller.LinuxExe)));
        Assert.Empty(Directory.GetFiles(_dir, "*.part"));
        Assert.Contains(handler.Requests, u => u.AbsolutePath.EndsWith("/download/v0.8.2/nexus-ascension-launcher-v0.8.2-linux-x64.zip"));

        Assert.Equal(UpdateOutcome.UpToDate, (await new UpdateService(client, "0.8.2", exe, "linux-x64").CheckAsync()).Outcome);
        // no asset for this platform: nothing to do
        Assert.Equal(UpdateOutcome.NotPublished, (await new UpdateService(client, "0.8.1", exe, "win-x64").CheckAsync()).Outcome);
    }

    [Fact]
    public async Task Service_Failure_Leaves_No_Download_Behind()
    {
        var (key, pem) = NewKey();
        byte[] zip = MakeZip(("x", "y"));
        byte[] json = Manifest("0.8.2", zip);
        byte[] wrong = MakeZip(("x", "z"));  // same length, different content
        var handler = new Handler(u => Ok(u.AbsolutePath.EndsWith(".sig") ? Sign(key, json) : u.AbsolutePath.EndsWith(".zip") ? wrong : json));
        string exe = Path.Combine(_dir, "NexusAscension.Launcher");
        using var client = new UpdateClient(handler, publicKeyPem: pem);
        var r = await new UpdateService(client, "0.8.1", exe, "linux-x64").CheckAsync();
        Assert.Equal(UpdateOutcome.Failed, r.Outcome);
        Assert.Empty(Directory.GetFileSystemEntries(_dir, ".update-*"));
    }

    // ---- build flavours --------------------------------------------------------------------------------------------

    [Fact]
    public void A_public_build_updates_itself_and_lists_the_public_and_local_profiles()
    {
        Assert.Equal(["public", "local"], ServerProfiles.BuiltIn.Select(p => p.Id).ToArray());
        Assert.True(UpdateService.IsPublicBuild);
    }

    [Fact]
    public void A_Users_Own_Profile_Still_Works_Without_The_Lan_Profile()
    {
        var mine = new ServerProfile { Id = "mine", Name = "Mine", AuthApiUrl = "https://example.com/", StsHost = "example.com", LoginHost = "example.com", RealmHost = "example.com" };
        Assert.Contains(ServerProfiles.All([mine]), p => p.Id == "mine");
    }
}
