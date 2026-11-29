using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using System.Text.Json;

namespace NexusAscension.Launcher.Core;

/// <summary>Where the device secret is kept. Keys are not secret; values are.</summary>
public interface ISecretStore
{
    /// <summary>For Settings: where secrets go ("Windows Credential Manager", "Secret Service", ...).</summary>
    string Kind { get; }

    /// <summary>False when the secret could not be stored (the caller then does not remember the sign-in).</summary>
    bool Set(string key, string secret);

    string? Get(string key);

    void Delete(string key);
}

public static class SecretStores
{
    /// <summary>
    /// Windows: the Credential Manager (per user, encrypted with the user's DPAPI key); nothing on disk if that fails.
    /// Linux: the Secret Service (libsecret, through <c>secret-tool</c>) when it is installed and answers, else a
    /// mode-600 file in the launcher's folder.
    /// </summary>
    public static ISecretStore ForPlatform(LauncherHome home)
    {
        if (OperatingSystem.IsWindows())
            return new WindowsCredentialStore();
        var file = new FileSecretStore(home.SecretsFallbackPath);
        return SecretToolStore.Find() is { } tool ? new FallbackSecretStore(new SecretToolStore(tool), file) : file;
    }
}

/// <summary>Tries the OS store first and falls back to a file only when the OS store refuses.</summary>
public sealed class FallbackSecretStore(ISecretStore primary, ISecretStore fallback) : ISecretStore
{
    string? _usedFallback;

    public string Kind => _usedFallback is null ? primary.Kind : fallback.Kind;

    public bool Set(string key, string secret)
    {
        if (primary.Set(key, secret))
        {
            fallback.Delete(key);
            return true;
        }
        _usedFallback = key;
        return fallback.Set(key, secret);
    }

    public string? Get(string key) => primary.Get(key) ?? fallback.Get(key);

    public void Delete(string key)
    {
        primary.Delete(key);
        fallback.Delete(key);
    }
}

/// <summary>
/// A JSON map of key to secret in one file that only this user can read (mode 600, in a mode-700 folder): the Linux
/// fallback when no Secret Service is available. Never used on Windows.
/// </summary>
public sealed class FileSecretStore(string path) : ISecretStore
{
    readonly object _lock = new();

    public string Kind => "a private file (" + path + ")";

    public bool Set(string key, string secret)
    {
        lock (_lock)
        {
            try
            {
                var all = Read();
                all[key] = secret;
                Write(all);
                return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                return false;
            }
        }
    }

    public string? Get(string key)
    {
        lock (_lock)
            return Read().TryGetValue(key, out string? s) ? s : null;
    }

    public void Delete(string key)
    {
        lock (_lock)
        {
            try
            {
                var all = Read();
                if (all.Remove(key))
                    Write(all);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    Dictionary<string, string> Read()
    {
        try
        {
            if (File.Exists(path))
                return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(path)) ?? new();
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException) { }
        return new();
    }

    void Write(Dictionary<string, string> all)
    {
        string dir = Path.GetDirectoryName(Path.GetFullPath(path))!;
        Directory.CreateDirectory(dir);
        string tmp = path + ".tmp";
        // Create the file with mode 600 before any secret is written into it.
        var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows())
        {
            File.SetUnixFileMode(dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        }
        using (var fs = new FileStream(tmp, options))
        {
            if (!OperatingSystem.IsWindows())
                File.SetUnixFileMode(tmp, UnixFileMode.UserRead | UnixFileMode.UserWrite);
            JsonSerializer.Serialize(fs, all);
        }
        File.Move(tmp, path, overwrite: true);
    }
}

/// <summary>
/// The freedesktop Secret Service (GNOME Keyring, KWallet) through libsecret's <c>secret-tool</c>. The secret goes
/// over stdin and comes back over stdout, never on a command line. Every call has a timeout: an unanswered unlock
/// prompt counts as "not available".
/// </summary>
public sealed class SecretToolStore(string toolPath, TimeSpan? timeout = null) : ISecretStore
{
    const string Service = "nexus-ascension-launcher";
    readonly TimeSpan _timeout = timeout ?? TimeSpan.FromSeconds(20);

    public string Kind => "the Secret Service (libsecret)";

    public static string? Find()
    {
        foreach (string dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            if (dir.Length == 0)
                continue;
            string candidate = Path.Combine(dir, "secret-tool");
            if (File.Exists(candidate))
                return candidate;
        }
        return null;
    }

    public bool Set(string key, string secret) =>
        Run(["store", "--label=Nexus Ascension launcher sign-in", "service", Service, "key", key], secret, out _) == 0;

    public string? Get(string key)
    {
        if (Run(["lookup", "service", Service, "key", key], null, out string output) != 0)
            return null;
        string s = output.TrimEnd('\r', '\n');
        return s.Length > 0 ? s : null;
    }

    public void Delete(string key) => Run(["clear", "service", Service, "key", key], null, out _);

    int Run(string[] args, string? stdin, out string stdout)
    {
        stdout = "";
        try
        {
            var psi = new ProcessStartInfo(toolPath)
            {
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
            };
            foreach (string a in args)
                psi.ArgumentList.Add(a);
            using Process p = Process.Start(psi)!;
            if (stdin is not null)
                p.StandardInput.Write(stdin);
            p.StandardInput.Close();
            Task<string> read = p.StandardOutput.ReadToEndAsync();
            _ = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(_timeout))
            {
                try { p.Kill(entireProcessTree: true); } catch { }
                return -1;
            }
            stdout = read.Wait(TimeSpan.FromSeconds(2)) ? read.Result : "";
            return p.ExitCode;
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or IOException or InvalidOperationException)
        {
            return -1;
        }
    }
}

/// <summary>
/// Windows Credential Manager (generic credentials, persisted per user on this machine). Credential Manager encrypts
/// the blob with the user's DPAPI key. Nothing is written to the launcher's folder.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsCredentialStore : ISecretStore
{
    const int CredTypeGeneric = 1;
    const int CredPersistLocalMachine = 2;

    public string Kind => "Windows Credential Manager";

    static string Target(string key) => "NexusAscension/" + key;

    public bool Set(string key, string secret)
    {
        byte[] blob = Encoding.Unicode.GetBytes(secret);
        IntPtr blobPtr = Marshal.AllocHGlobal(blob.Length);
        try
        {
            Marshal.Copy(blob, 0, blobPtr, blob.Length);
            var cred = new CREDENTIAL
            {
                Type = CredTypeGeneric,
                TargetName = Target(key),
                Comment = "Nexus Ascension launcher sign-in",
                CredentialBlobSize = blob.Length,
                CredentialBlob = blobPtr,
                Persist = CredPersistLocalMachine,
                UserName = "device",
            };
            return CredWriteW(ref cred, 0);
        }
        finally
        {
            Marshal.Copy(new byte[blob.Length], 0, blobPtr, blob.Length);
            Marshal.FreeHGlobal(blobPtr);
            Array.Clear(blob);
        }
    }

    public string? Get(string key)
    {
        if (!CredReadW(Target(key), CredTypeGeneric, 0, out IntPtr p))
            return null;
        try
        {
            var cred = Marshal.PtrToStructure<CREDENTIAL>(p);
            if (cred.CredentialBlob == IntPtr.Zero || cred.CredentialBlobSize == 0)
                return null;
            return Marshal.PtrToStringUni(cred.CredentialBlob, cred.CredentialBlobSize / 2);
        }
        finally
        {
            CredFree(p);
        }
    }

    public void Delete(string key) => CredDeleteW(Target(key), CredTypeGeneric, 0);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL
    {
        public int Flags;
        public int Type;
        public string TargetName;
        public string? Comment;
        public long LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist;
        public int AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string? UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWriteW(ref CREDENTIAL credential, int flags);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredReadW(string target, int type, int flags, out IntPtr credential);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredDeleteW(string target, int type, int flags);

    [DllImport("advapi32.dll")]
    static extern void CredFree(IntPtr buffer);
}
