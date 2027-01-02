using System.Text.Json;

namespace NexusAscension.Launcher.Core;

/// <summary>A remembered sign-in for one login server. No secret: the device secret is in the ISecretStore.</summary>
public sealed record StoredSignIn
{
    /// <summary>The launcher API it was issued by (normalized), so a sign-in never follows the player to another server.</summary>
    public string ApiUrl { get; init; } = "";

    /// <summary>What the player typed (account name or email), to pre-fill the sign-in form.</summary>
    public string Login { get; init; } = "";

    /// <summary>The account's name as the server reports it: what the game's own login form takes.</summary>
    public string AccountName { get; init; } = "";

    public string DeviceId { get; init; } = "";

    public DateTimeOffset? ExpiresAt { get; init; }
}

/// <summary>
/// sign-ins.json in the launcher's folder: one remembered sign-in per login server (so switching profiles keeps each
/// one), plus the last login typed. The device secret of each is in the secret store under <see cref="SecretKey"/>.
/// No password is stored anywhere.
/// </summary>
public sealed class SignInStore(LauncherHome home, ISecretStore secrets)
{
    readonly object _lock = new();

    public ISecretStore Secrets => secrets;

    sealed class FileShape
    {
        public string LastLogin { get; set; } = "";
        public List<StoredSignIn> SignIns { get; set; } = [];
    }

    public static string Normalize(string apiUrl) =>
        Uri.TryCreate(apiUrl.Trim(), UriKind.Absolute, out Uri? u) ? u.GetLeftPart(UriPartial.Path).TrimEnd('/').ToLowerInvariant() : apiUrl.Trim();

    public static string SecretKey(string apiUrl, string deviceId) => $"device {Normalize(apiUrl)} {deviceId}";

    public string LastLogin
    {
        get { lock (_lock) return Read().LastLogin; }
    }

    /// <summary>The remembered sign-in for this login server with its secret, or null.</summary>
    public (StoredSignIn SignIn, string Secret)? Load(string apiUrl)
    {
        lock (_lock)
        {
            string key = Normalize(apiUrl);
            StoredSignIn? s = Read().SignIns.FirstOrDefault(x => x.ApiUrl == key);
            if (s is null || string.IsNullOrEmpty(s.DeviceId))
                return null;
            string? secret = secrets.Get(SecretKey(key, s.DeviceId));
            return secret is null ? null : (s, secret);
        }
    }

    /// <summary>Remembers a sign-in. False when the secret store refused (nothing is remembered then).</summary>
    public bool Save(StoredSignIn signIn, string deviceSecret)
    {
        lock (_lock)
        {
            string key = Normalize(signIn.ApiUrl);
            signIn = signIn with { ApiUrl = key };
            FileShape f = Read();
            foreach (StoredSignIn old in f.SignIns.Where(x => x.ApiUrl == key && x.DeviceId != signIn.DeviceId))
                secrets.Delete(SecretKey(key, old.DeviceId));
            if (!secrets.Set(SecretKey(key, signIn.DeviceId), deviceSecret))
            {
                f.SignIns.RemoveAll(x => x.ApiUrl == key);
                f.LastLogin = signIn.Login;
                Write(f);
                return false;
            }
            f.SignIns.RemoveAll(x => x.ApiUrl == key);
            f.SignIns.Add(signIn);
            f.LastLogin = signIn.Login;
            Write(f);
            return true;
        }
    }

    // A late refresh must never recreate a forgotten device or overwrite a replacement sign-in.
    internal void UpdateAccountName(StoredSignIn signIn, string name)
    {
        lock (_lock)
        {
            FileShape f = Read();
            int i = f.SignIns.FindIndex(s => s.ApiUrl == Normalize(signIn.ApiUrl) && s.DeviceId == signIn.DeviceId);
            if (i < 0 || f.SignIns[i].AccountName == name) return;
            f.SignIns[i] = f.SignIns[i] with { AccountName = name };
            Write(f);
        }
    }

    /// <summary>Keeps the last login for the form without remembering a sign-in.</summary>
    public void SaveLastLogin(string login)
    {
        lock (_lock)
        {
            FileShape f = Read();
            f.LastLogin = login;
            Write(f);
        }
    }

    /// <summary>Forgets the sign-in for this login server and deletes its secret.</summary>
    public void Forget(string apiUrl)
    {
        lock (_lock)
        {
            string key = Normalize(apiUrl);
            FileShape f = Read();
            foreach (StoredSignIn s in f.SignIns.Where(x => x.ApiUrl == key))
                secrets.Delete(SecretKey(key, s.DeviceId));
            if (f.SignIns.RemoveAll(x => x.ApiUrl == key) > 0)
                Write(f);
        }
    }

    FileShape Read()
    {
        try
        {
            if (File.Exists(home.SignInsPath))
                return JsonSerializer.Deserialize<FileShape>(File.ReadAllText(home.SignInsPath)) ?? new();
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException) { }
        return new();
    }

    void Write(FileShape f)
    {
        try
        {
            home.Ensure();
            string tmp = home.SignInsPath + ".tmp";
            var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows())
                options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var fs = new FileStream(tmp, options))
            {
                if (!OperatingSystem.IsWindows())
                    File.SetUnixFileMode(tmp, UnixFileMode.UserRead | UnixFileMode.UserWrite);
                JsonSerializer.Serialize(fs, f, new JsonSerializerOptions { WriteIndented = true });
            }
            File.Move(tmp, home.SignInsPath, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}
