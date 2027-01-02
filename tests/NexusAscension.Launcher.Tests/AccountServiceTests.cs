using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>AccountService and the stores it uses, against the stand-in authd and a scratch launcher folder.</summary>
public class AccountServiceTests
{
    const string Pw = "correct horse 1";

    static ServerProfile ProfileFor(FakeAuthd srv) => ServerProfiles.OnHost("t", "Test", "127.0.0.1") with { AuthApiUrl = srv.Url };

    static (LauncherHome Home, SignInStore Store) Folder(TempDir dir)
    {
        var home = new LauncherHome(dir.Sub("home"));
        return (home, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
    }

    [Fact]
    public async Task Restore_Refreshes_Renamed_Account_Without_Launching_Or_Replacing_Device()
    {
        using var srv = new FakeAuthd().WithAccount("Current_Name", "rename@example.invalid", Pw);
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var profile = ProfileFor(srv);
        var account = new AccountService(profile, store);
        Assert.True((await account.SignInAsync("rename@example.invalid", Pw, remember: true)).Ok);
        var saved = store.Load(profile.AuthApiUrl)!.Value;
        Assert.True(store.Save(saved.SignIn with { AccountName = "Player_0123456789" }, saved.Secret));

        var restored = new AccountService(profile, store);
        Assert.Equal("Player_0123456789", restored.Restore());
        Assert.Equal("Current_Name", await restored.RefreshAccountNameAsync());
        Assert.Equal("Current_Name", restored.AccountName);
        Assert.Equal("Current_Name", new AccountService(profile, store).Restore());
        Assert.Equal(saved, store.Load(profile.AuthApiUrl)!.Value);
        Assert.Equal("rename@example.invalid", store.LastLogin);
        Assert.DoesNotContain(srv.Requests, r => r.Path == "/v1/launcher/launch");

        srv.Devices.Values.Single().Revoked = true;
        Assert.Null(await restored.RefreshAccountNameAsync());
        Assert.Equal("Current_Name", restored.AccountName);
    }

    [Theory]
    [InlineData("not json")]
    [InlineData("{}")]
    [InlineData("""{"account_name":"private@example.invalid"}""")]
    public async Task Invalid_Name_Refresh_Leaves_Cached_Name_Alone(string body)
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Assert.True((await account.SignInAsync("Probe_One", Pw, remember: true)).Ok);
        srv.Files["/v1/launcher/me"] = body;
        Assert.Null(await account.RefreshAccountNameAsync());
        Assert.Equal("Probe_One", account.AccountName);
    }

    [Fact]
    public async Task Remembered_SignIn_Stores_No_Password_And_Restores()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (home, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);

        SignInResult r = await account.SignInAsync("one@example.invalid", Pw, remember: true);
        Assert.True(r.Ok, r.Error);
        Assert.Null(r.Notice);
        Assert.Equal("Probe_One", account.AccountName);

        string secret = srv.Devices.Values.Single().Secret;
        string all = dir.AllText();
        Assert.DoesNotContain(Pw, all);
        Assert.DoesNotContain(secret, File.ReadAllText(home.SignInsPath));
        Assert.Contains(secret, File.ReadAllText(home.SecretsFallbackPath));
        if (!OperatingSystem.IsWindows())
        {
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(home.SecretsFallbackPath));
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute, File.GetUnixFileMode(home.Dir));
        }

        // a new launcher run restores it without a request, and Play gets a one-time game login
        int before = srv.Requests.Count;
        var again = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.Equal("Probe_One", again.Restore());
        Assert.Equal(before, srv.Requests.Count);
        Assert.Equal("one@example.invalid", again.LastLogin);
        GameLogin login = await again.RequestGameLoginAsync();
        Assert.True(login.Ok, login.Warning);
        Assert.StartsWith("Probe_One#l", login.Login);
        Assert.DoesNotContain(login.Password!, login.ToString());
    }

    [Fact]
    public async Task Not_Remembered_Lives_In_Memory_And_Is_Revoked_At_Exit()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (home, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Assert.True((await account.SignInAsync("Probe_One", Pw, remember: false)).Ok);
        Assert.True((await account.RequestGameLoginAsync()).Ok);

        string secret = srv.Devices.Values.Single().Secret;
        Assert.DoesNotContain(secret, dir.AllText());
        Assert.Null(new AccountService(ProfileFor(srv), store).Restore());

        await account.EndSessionAsync();
        Assert.True(srv.Devices.Values.Single().Revoked);
        Assert.False(account.IsSignedIn);
    }

    [Fact]
    public async Task Revoked_Device_Is_Forgotten_At_Play()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (home, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Assert.True((await account.SignInAsync("Probe_One", Pw, remember: true)).Ok);
        srv.Devices.Values.Single().Revoked = true;

        GameLogin login = await account.RequestGameLoginAsync();
        Assert.False(login.Ok);
        Assert.Contains("This computer was signed out", login.Warning);
        Assert.False(account.IsSignedIn);
        Assert.Null(store.Load(srv.Url));
        Assert.DoesNotContain(srv.Devices.Values.Single().Secret, dir.AllText());
    }

    [Fact]
    public async Task SignOut_Revokes_On_The_Server_And_Forgets_Here()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        Assert.True((await account.SignInAsync("Probe_One", Pw, remember: true)).Ok);
        await account.SignOutAsync();
        Assert.True(srv.Devices.Values.Single().Revoked);
        Assert.False(account.IsSignedIn);
        Assert.Null(store.Load(srv.Url));
        Assert.Contains("/v1/launcher/sign-out", srv.Requests.Select(r => r.Path));
    }

    [Fact]
    public async Task Wrong_Password_Message_And_Nothing_Saved()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (home, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store);
        SignInResult r = await account.SignInAsync("Probe_One", "wrong", remember: true);
        Assert.False(r.Ok);
        Assert.Equal("Wrong account name or password.", r.Error);
        Assert.False(File.Exists(home.SecretsFallbackPath));
        Assert.Equal("Enter your account name (or email) and password.", (await account.SignInAsync("Probe_One", "", true)).Error);
    }

    [Fact]
    public async Task Each_Login_Server_Keeps_Its_Own_SignIn()
    {
        using var a = new FakeAuthd().WithAccount("Alpha", "a@example.invalid", Pw);
        using var b = new FakeAuthd().WithAccount("Beta", "b@example.invalid", Pw);
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        Assert.True((await new AccountService(ProfileFor(a), store).SignInAsync("Alpha", Pw, true)).Ok);
        Assert.True((await new AccountService(ProfileFor(b), store).SignInAsync("Beta", Pw, true)).Ok);
        Assert.Equal("Alpha", new AccountService(ProfileFor(a), store).Restore());
        Assert.Equal("Beta", new AccountService(ProfileFor(b), store).Restore());
        var alpha = new AccountService(ProfileFor(a), store);
        alpha.Restore();
        await alpha.SignOutAsync();
        Assert.Null(new AccountService(ProfileFor(a), store).Restore());
        Assert.Equal("Beta", new AccountService(ProfileFor(b), store).Restore());
    }

    [Fact]
    public async Task Refused_Secret_Store_Means_Not_Remembered()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var store = new SignInStore(home, new RefusingStore());
        var account = new AccountService(ProfileFor(srv), store);
        SignInResult r = await account.SignInAsync("Probe_One", Pw, remember: true);
        Assert.True(r.Ok);
        Assert.Contains("refused to keep the sign-in", r.Notice);
        Assert.True(account.IsSignedIn);
        Assert.Null(new AccountService(ProfileFor(srv), store).Restore());
        Assert.DoesNotContain(srv.Devices.Values.Single().Secret, dir.AllText());
    }

    [Fact]
    public async Task Timeout_On_Play_Falls_Back_To_The_Login_Screen()
    {
        using var srv = new FakeAuthd().WithAccount("Probe_One", "one@example.invalid", Pw);
        using var dir = new TempDir();
        var (_, store) = Folder(dir);
        var account = new AccountService(ProfileFor(srv), store, TimeSpan.FromMilliseconds(400));
        Assert.True((await account.SignInAsync("Probe_One", Pw, true)).Ok);
        srv.Delay = TimeSpan.FromSeconds(3);
        GameLogin login = await account.RequestGameLoginAsync();
        Assert.False(login.Ok);
        Assert.Contains("did not answer in time", login.Warning);
        Assert.True(account.IsSignedIn); // a timeout is not a revocation
    }

    sealed class RefusingStore : ISecretStore
    {
        public string Kind => "a refusing store";
        public bool Set(string key, string secret) => false;
        public string? Get(string key) => null;
        public void Delete(string key) { }
    }
}
