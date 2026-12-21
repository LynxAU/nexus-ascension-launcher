using System.Text.Json.Nodes;
using NexusAscension.Launcher.Api;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

/// <summary>Standard sign-up: the API client (against the stand-in authd), AccountService, the form's validation.</summary>
public class SignUpTests
{
    const string Pw = "correct horse 1";

    static ServerProfile ProfileFor(FakeAuthd srv) => ServerProfiles.OnHost("t", "Test", "127.0.0.1") with { AuthApiUrl = srv.Url };

    // ---- API client ----

    [Fact]
    public async Task Client_Posts_The_Spec_Body_And_Maps_The_Device_Reply()
    {
        using var srv = new FakeAuthd();
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var r = await api.SignUpAsync("New_Player", "new@example.com", Pw, "test (Linux)");
        Assert.True(r.Success, r.Error);
        Assert.Equal("New_Player", r.Value!.AccountName);
        Assert.Equal(26, r.Value.DeviceId.Length);
        Assert.Equal(52, r.Value.DeviceSecret.Length);
        Assert.NotNull(r.Value.ExpiresAt);

        var req = srv.Requests.Single();
        Assert.Equal("/v1/launcher/sign-up", req.Path);
        var body = JsonNode.Parse(req.Body)!.AsObject();
        Assert.Equal(["device_name", "email", "name", "password"], body.Select(p => p.Key).Order().ToArray());
        Assert.Equal("New_Player", (string?)body["name"]);
        Assert.Equal("new@example.com", (string?)body["email"]);
        Assert.Equal(Pw, (string?)body["password"]);
        Assert.Equal("test (Linux)", (string?)body["device_name"]);

        // the new device works like a signed-in one
        Assert.True((await api.RequestLaunchAsync(r.Value.DeviceId, r.Value.DeviceSecret)).Success);
    }

    [Theory]
    [InlineData("name_taken", 409, "That account name is taken. Try another.")]
    [InlineData("name_invalid", 400, "That account name isn't allowed. Use letters and numbers, without spaces, and try again.")]
    [InlineData("email_in_use", 409, "That email address is already registered. Sign in instead, or use a different email.")]
    [InlineData("email_invalid", 400, "That doesn't look like a valid email address.")]
    [InlineData("password_weak", 400, "That password is too easy to guess. Use at least 10 characters that aren't a common password.")]
    [InlineData("signup_closed", 403, "New accounts aren't being created on this server right now.")]
    [InlineData("unavailable", 503, "The login server is busy or down; try again shortly.")]
    public async Task Client_Maps_Each_Error_Code(string code, int status, string message)
    {
        using var srv = new FakeAuthd { SignUpErrorCode = code, SignUpErrorStatus = status };
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var r = await api.SignUpAsync("New_Player", "new@example.com", Pw, "t");
        Assert.False(r.Success);
        Assert.False(r.Revoked);
        Assert.Equal(message, r.Error);
    }

    [Fact]
    public async Task Client_Maps_RateLimited_And_Missing_Endpoint()
    {
        using var srv = new FakeAuthd { RateLimitSeconds = 30 };
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        Assert.Equal("Too many attempts; try again in 30 s.", (await api.SignUpAsync("N", "n@example.com", Pw, "t")).Error);

        srv.RateLimitSeconds = null;
        srv.SignUpErrorCode = "not_found";
        srv.SignUpErrorStatus = 404;
        Assert.Equal("This server doesn't offer account sign-up yet.", (await api.SignUpAsync("N", "n@example.com", Pw, "t")).Error);
    }

    [Fact]
    public async Task Client_Refuses_Redirects_And_Plain_Http_Off_Lan()
    {
        using var srv = new FakeAuthd { RedirectEverything = true };
        using var api = new AscensionAuthClient(new Uri(srv.Url));
        var r = await api.SignUpAsync("N", "n@example.com", Pw, "t");
        Assert.False(r.Success);
        Assert.Contains("redirect", r.Error);
        Assert.Throws<ArgumentException>(() => new AscensionAuthClient(new Uri("http://example.com/")));
    }

    [Fact]
    public void Login_Reset_Opens_The_Public_Form_Only_For_The_Public_Server()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var store = new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath));
        LoginViewModel Login(ServerProfile profile) =>
            new(new AccountService(profile, store), (_, _) => Task.CompletedTask);

        Assert.True(Login(ServerProfiles.Public).DiscordAvailable);
        Assert.False(Login(ServerProfiles.Local).DiscordAvailable);
        Assert.True(Login(ServerProfiles.Public).PasswordResetAvailable);
        Assert.False(Login(ServerProfiles.Local).PasswordResetAvailable);
        Assert.False(Login(ServerProfiles.Public with { AuthApiUrl = ServerProfiles.Local.AuthApiUrl }).PasswordResetAvailable);
        Assert.Equal("https://nexusascension.com/account#account/forgot", LoginViewModel.PasswordResetUri.AbsoluteUri);
    }

    [Fact]
    public async Task Discord_Requires_Valid_New_Account_Fields_Before_Opening_The_Browser()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ServerProfiles.Public, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        var vm = new SignUpViewModel(account, (_, _) => throw new InvalidOperationException());
        Assert.True(vm.DiscordAvailable);
        Assert.False(vm.ShowOnLeaderboard);
        await vm.DiscordSignInCommand.ExecuteAsync(null);
        Assert.True(vm.Submitted);
        Assert.NotNull(vm.NameError);
        Assert.NotNull(vm.EmailError);
        Assert.NotNull(vm.PasswordError);
        Assert.False(vm.Busy);
        Assert.False(vm.WaitingForBrowser);
    }

    // ---- "Sign up with Google" in the Create account dialog ----

    static SignUpViewModel GoogleVm(string clientId, Func<string, string?, Task>? onSuccess = null)
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var profile = ProfileFor(srv) with { GoogleClientId = clientId };
        var account = new AccountService(profile, new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        return new SignUpViewModel(account, onSuccess ?? ((_, _) => Task.CompletedTask));
    }

    [Fact]
    public void Google_Button_Shows_Only_When_The_Profile_Has_A_Client_Id()
    {
        Assert.True(GoogleVm("1234567890-testclient.apps.googleusercontent.com").GoogleAvailable);
        Assert.False(GoogleVm("").GoogleAvailable);
        Assert.False(new SignUpViewModel(null, (_, _) => Task.CompletedTask).GoogleAvailable);
        Assert.True(new SignUpViewModel(null, (_, _) => Task.CompletedTask) { PreviewGoogle = true }.GoogleAvailable);
    }

    [Fact]
    public async Task Google_Command_Runs_AccountService_Google_Flow_And_Reports_Its_Error()
    {
        // a malformed client id makes AccountService refuse before any browser opens, so this proves the wiring offline
        bool signedIn = false;
        SignUpViewModel vm = GoogleVm("has space.apps.googleusercontent.com", (_, _) => { signedIn = true; return Task.CompletedTask; });
        Assert.NotNull(vm.GoogleSignInCommand);
        Assert.True(vm.GoogleSignInCommand.CanExecute(null));

        await vm.GoogleSignInCommand.ExecuteAsync(null);

        Assert.False(string.IsNullOrEmpty(vm.Error));
        Assert.False(vm.Busy);
        Assert.False(vm.WaitingForBrowser);
        Assert.False(signedIn);
        vm.CancelBrowserCommand.Execute(null); // nothing waiting: harmless
    }

    [Fact]
    public async Task Google_Command_Does_Nothing_When_The_Server_Has_No_Client_Id()
    {
        SignUpViewModel vm = GoogleVm("");
        await vm.GoogleSignInCommand.ExecuteAsync(null);
        Assert.Null(vm.Error);
        Assert.False(vm.Busy);
    }

    // ---- AccountService ----

    [Fact]
    public async Task Service_Remembered_Signup_Is_Signed_In_And_Stores_The_Device_Only()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));

        SignInResult r = await account.SignUpAsync("  New_Player ", " new@example.com ", Pw, remember: true);
        Assert.True(r.Ok, r.Error);
        Assert.True(account.IsSignedIn);
        Assert.Equal("New_Player", account.AccountName);

        string secret = srv.Devices.Values.Single().Secret;
        Assert.DoesNotContain(Pw, dir.AllText());
        Assert.Contains(secret, File.ReadAllText(home.SecretsFallbackPath));
        Assert.DoesNotContain(secret, File.ReadAllText(home.SignInsPath));

        // trimmed on the wire
        var body = JsonNode.Parse(srv.Requests.Single().Body)!;
        Assert.Equal("New_Player", (string?)body["name"]);
        Assert.Equal("new@example.com", (string?)body["email"]);

        // and a new run restores it, and Play works
        var again = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.Equal("New_Player", again.Restore());
        Assert.True((await again.RequestGameLoginAsync()).Ok);
    }

    [Fact]
    public async Task Service_Not_Remembered_Keeps_Nothing_On_Disk()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));

        Assert.True((await account.SignUpAsync("New_Player", "new@example.com", Pw, remember: false)).Ok);
        Assert.True(account.IsSignedIn);
        string secret = srv.Devices.Values.Single().Secret;
        Assert.DoesNotContain(secret, dir.AllText());
        Assert.DoesNotContain(Pw, dir.AllText());
        var fresh = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        Assert.Null(fresh.Restore());
    }

    [Fact]
    public async Task Service_Server_Errors_Come_Back_Friendly_And_Sign_Nobody_In()
    {
        using var srv = new FakeAuthd().WithAccount("Taken_Name", "taken@example.com", Pw);
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));

        SignInResult taken = await account.SignUpAsync("taken_name", "other@example.com", Pw, true);
        Assert.False(taken.Ok);
        Assert.Equal("That account name is taken. Try another.", taken.Error);
        SignInResult email = await account.SignUpAsync("Other_Name", "TAKEN@example.com", Pw, true);
        Assert.Equal("That email address is already registered. Sign in instead, or use a different email.", email.Error);
        Assert.False(account.IsSignedIn);
        Assert.Empty(srv.Devices);
    }

    [Fact]
    public async Task Service_Invalid_Input_Never_Reaches_The_Server()
    {
        using var srv = new FakeAuthd();
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));

        Assert.False((await account.SignUpAsync("", "a@example.com", Pw, true)).Ok);
        Assert.False((await account.SignUpAsync("N", "not-an-email", Pw, true)).Ok);
        Assert.Equal("Use at least 10 characters.", (await account.SignUpAsync("N", "a@example.com", "short", true)).Error);
        Assert.Empty(srv.Requests);
    }

    // ---- validation and the form ----

    [Theory]
    [InlineData("a@b.co", true)]
    [InlineData("first.last+tag@mail.example.com", true)]
    [InlineData("  padded@example.com ", true)]
    [InlineData("", false)]
    [InlineData("plain", false)]
    [InlineData("@example.com", false)]
    [InlineData("a@", false)]
    [InlineData("a@example", false)]
    [InlineData("a@@example.com", false)]
    [InlineData("a b@example.com", false)]
    [InlineData("a@.example.com", false)]
    [InlineData("a@example..com", false)]
    [InlineData("a@example.com.", false)]
    public void Email_Syntax(string email, bool ok) => Assert.Equal(ok, SignUpValidation.Email(email) is null);

    [Fact]
    public void Password_Length_And_Match()
    {
        Assert.NotNull(SignUpValidation.Password(""));
        Assert.NotNull(SignUpValidation.Password(new string('x', 9)));
        Assert.Null(SignUpValidation.Password(new string('x', 10)));
        Assert.Null(SignUpValidation.Password(new string('x', 128)));
        Assert.NotNull(SignUpValidation.Password(new string('x', 129)));
        Assert.Null(SignUpValidation.Confirm("abc", "abc"));
        Assert.Equal("The two passwords don't match.", SignUpValidation.Confirm("abc", "abd"));
        Assert.NotNull(SignUpValidation.Name("   "));
        Assert.Null(SignUpValidation.Name("Player_1"));
    }

    [Fact]
    public async Task Form_Shows_Errors_As_You_Type_And_Blocks_Create_Until_Valid()
    {
        var vm = new SignUpViewModel(null, (_, _) => Task.CompletedTask);
        // untouched fields are quiet
        Assert.Null(vm.NameError);
        Assert.Null(vm.EmailError);
        Assert.Null(vm.PasswordError);
        Assert.Null(vm.ConfirmError);

        vm.Email = "nope";
        vm.Password = "short";
        vm.Confirm = "shor";
        Assert.NotNull(vm.EmailError);
        Assert.NotNull(vm.PasswordError);
        Assert.Equal("The two passwords don't match.", vm.ConfirmError);
        Assert.Null(vm.NameError);

        await vm.CreateCommand.ExecuteAsync(null); // no account in the preview, and invalid anyway
        Assert.NotNull(vm.NameError);
        Assert.False(vm.IsValid);

        vm.Name = "Player_1";
        vm.Email = "p@example.com";
        vm.Password = "long enough pw";
        vm.Confirm = "long enough pw";
        Assert.True(vm.IsValid);
        Assert.Null(vm.EmailError);
        Assert.Null(vm.PasswordError);
        Assert.Null(vm.ConfirmError);
    }

    [Fact]
    public async Task Form_Create_Signs_In_Clears_Passwords_And_Reports_Server_Errors()
    {
        using var srv = new FakeAuthd().WithAccount("Taken_Name", "taken@example.com", Pw);
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var account = new AccountService(ProfileFor(srv), new SignInStore(home, new FileSecretStore(home.SecretsFallbackPath)));
        string? signedInAs = null;
        bool done = false;
        var vm = new SignUpViewModel(account, (name, _) => { signedInAs = name; return Task.CompletedTask; }, remember: false);
        vm.Done += () => done = true;

        vm.Name = "Taken_Name"; vm.Email = "x@example.com"; vm.Password = Pw; vm.Confirm = Pw;
        await vm.CreateCommand.ExecuteAsync(null);
        Assert.Equal("That account name is taken. Try another.", vm.Error);
        Assert.Null(signedInAs);
        Assert.False(done);
        Assert.Equal("", vm.Password);

        vm.Name = "Fresh_Name"; vm.Password = Pw; vm.Confirm = Pw;
        await vm.CreateCommand.ExecuteAsync(null);
        Assert.Null(vm.Error);
        Assert.Equal("Fresh_Name", signedInAs);
        Assert.True(done);
        Assert.False(vm.Busy);
    }
}
