using NexusAscension.Launcher.Api;

namespace NexusAscension.Launcher.Core;

public sealed record SignInResult(bool Ok, string? Error, string? Notice = null);

/// <summary>A one-time game login for Play, or why the game's login screen will show instead.</summary>
public sealed record GameLogin(string? Login, string? Password, string? Warning)
{
    public bool Ok => Login is not null && Password is not null;

    public static GameLogin LoginScreen(string? warning) => new(null, null, warning);

    // Never print the one-time password.
    public override string ToString() => Ok ? $"GameLogin {{ Login = {Login}, Password = (redacted) }}" : $"GameLogin {{ {Warning} }}";
}

/// <summary>
/// The launcher's sign-in to one server profile's authd. Sign-in sends
/// the password once, over the launcher API, and keeps only the device credential it gets back: in memory for this
/// run, and (with "remember me") its secret in the OS credential store. Play trades the device credential for a
/// one-time game login, which the standard client takes as <c>/account</c> + <c>/password</c>.
/// </summary>
public sealed class AccountService(ServerProfile profile, SignInStore store, TimeSpan? timeout = null)
{
    sealed record Session(StoredSignIn SignIn, string Secret, bool Remembered)
    {
        public string Name { get; set; } = string.IsNullOrWhiteSpace(SignIn.AccountName) ? "Player" : SignIn.AccountName;
    }

    Session? _current;

    public ServerProfile Profile => profile;

    public bool IsSignedIn => _current is not null;

    /// <summary>The account name to show, or null when signed out.</summary>
    public string? AccountName => _current?.Name;

    public async Task<string?> RefreshAccountNameAsync(CancellationToken ct = default)
    {
        if (_current is not { } session) return null;
        try
        {
            using var client = NewClient();
            string? name = await client.GetAccountNameAsync(session.SignIn.DeviceId, session.Secret, ct);
            if (name is null || !ReferenceEquals(session, _current)) return null;
            if (session.Name != name)
            {
                session.Name = name;
                if (session.Remembered) store.UpdateAccountName(session.SignIn, name);
            }
            return name;
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException) { return null; }
    }

    /// <summary>The last login typed, to pre-fill the sign-in form.</summary>
    public string LastLogin => store.LastLogin;

    /// <summary>Where device secrets are kept, for Settings.</summary>
    public string SecretStoreKind => store.Secrets.Kind;

    AscensionAuthClient NewClient() => new(new Uri(profile.AuthApiUrl), timeout);

    /// <summary>At launcher start: the remembered sign-in for this server, without a request (it is checked at Play).</summary>
    public string? Restore()
    {
        if (store.Load(profile.AuthApiUrl) is not { } remembered)
            return null;
        _current = new Session(remembered.SignIn, remembered.Secret, true);
        return AccountName;
    }

    public async Task<SignInResult> SignInAsync(string login, string password, bool remember, CancellationToken ct = default)
    {
        login = login.Trim();
        if (login.Length == 0 || password.Length == 0)
            return new(false, "Enter your account name (or email) and password.");
        if (profile.Problem() is { } problem)
            return new(false, problem);
        AscensionResult<AscensionDevice> result;
        try
        {
            using AscensionAuthClient client = NewClient();
            result = await client.SignInAsync(login, password, DeviceName(), ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(false, ex.Message);
        }
        if (result.Value is not { } device)
            return new(false, result.Error ?? "Sign-in failed.");

        return await CompleteSignInAsync(device, login, remember, saveLastLogin: true, ct);
    }

    /// <summary>
    /// Creates a standard account and signs in with it (POST v1/launcher/sign-up). The fields are checked with
    /// <see cref="SignUpValidation"/> first; the server has the last word (name taken, weak password, ...). What is kept
    /// afterwards is exactly what a sign-in keeps: the device credential, in the secret store only with "keep me signed in".
    /// </summary>
    public async Task<SignInResult> SignUpAsync(string name, string email, string password, bool remember, CancellationToken ct = default)
    {
        name = name.Trim();
        email = email.Trim();
        if ((SignUpValidation.Name(name) ?? SignUpValidation.Email(email) ?? SignUpValidation.Password(password)) is { } invalid)
            return new(false, invalid);
        if (profile.Problem() is { } problem)
            return new(false, problem);
        AscensionResult<AscensionDevice> result;
        try
        {
            using AscensionAuthClient client = NewClient();
            result = await client.SignUpAsync(name, email, password, DeviceName(), ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(false, ex.Message);
        }
        if (result.Value is not { } device)
            return new(false, result.Error ?? "Sign-up failed.");
        return await CompleteSignInAsync(device, name, remember, saveLastLogin: true, ct);
    }

    /// <summary>
    /// Signs in with Google: the browser leg (<see cref="GoogleLoopbackFlow"/>), then authd trades the code
    /// for a device. The launcher never sees a Google password or an ID token, only the code, which only authd can
    /// redeem. <paramref name="openBrowser"/> and <paramref name="timeout"/> are for tests; the defaults are the system
    /// browser and three minutes.
    /// </summary>
    public async Task<SignInResult> SignInWithGoogleAsync(bool remember, Func<Uri, bool>? openBrowser = null, TimeSpan? timeout = null,
        string? authorizationEndpoint = null, CancellationToken ct = default)
    {
        if (profile.Problem() is { } problem)
            return new(false, problem);
        if (profile.GoogleClientId.Length == 0)
            return new(false, "This server doesn't offer Google sign-in.");
        var flow = new GoogleLoopbackFlow(profile.GoogleClientId, openBrowser ?? SystemBrowser.Open, timeout,
            authorizationEndpoint ?? GoogleLoopbackFlow.AuthorizationEndpoint);
        BrowserFlowResult browser = await flow.RunAsync(ct);
        if (browser.Code is not { } code)
            return new(false, browser.Error ?? "Google sign-in failed.");
        AscensionResult<AscensionDevice> result;
        try
        {
            using AscensionAuthClient client = NewClient();
            result = await client.SignInWithGoogleAsync(code.Code, code.Verifier, code.RedirectUri, code.Nonce, DeviceName(), ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(false, ex.Message);
        }
        if (result.Value is not { } device)
            return new(false, result.Error == AscensionAuthClient.BadCredentials
                ? "Google sign-in was refused by the login server. Try again."
                : result.Error ?? "Google sign-in failed.");
        return await CompleteSignInAsync(device, device.AccountName, remember, saveLastLogin: false, ct);
    }

    /// <summary>Discord uses the login server's configured web callback. The local listener only receives
    /// a one-use handoff code. The launcher keeps the proof verifier and never handles a Discord token.</summary>
    public async Task<SignInResult> SignInWithDiscordAsync(bool remember, DiscordRegistration? registration = null,
        Func<Uri, bool>? openBrowser = null, TimeSpan? timeout = null, CancellationToken ct = default)
    {
        if (profile.Problem() is { } problem)
            return new(false, problem);
        if (registration is { } r && (SignUpValidation.Name(r.Name) ?? SignUpValidation.Email(r.Email)
            ?? SignUpValidation.Password(r.Password)) is { } invalid)
            return new(false, invalid);
        using var client = NewClient();
        var mode = registration == null ? "login" : "signup";
        var flow = new BrowserLoopbackFlow("Discord", openBrowser ?? SystemBrowser.Open,
            timeout ?? GoogleLoopbackFlow.DefaultTimeout, (redirect, state, _, challenge) =>
                new Uri(client.BaseUri, $"v1/launcher/discord/start?mode={mode}&port={new Uri(redirect).Port}&state={state}&code_challenge={challenge}"));
        var browser = await flow.RunAsync(ct);
        if (browser.Code is not { } code || ct.IsCancellationRequested)
            return new(false, browser.Error ?? "Discord sign-in cancelled.");
        var result = await client.DiscordExchangeAsync(code.Code, code.Verifier, DeviceName(), registration, ct);
        if (result.Value is not { } device)
            return new(false, result.Error ?? "Discord sign-in failed.");
        return await CompleteSignInAsync(device, device.AccountName, remember, saveLastLogin: registration != null, ct);
    }

    async Task<SignInResult> CompleteSignInAsync(AscensionDevice device, string login, bool remember, bool saveLastLogin, CancellationToken ct)
    {
        // a new sign-in replaces the old device on the server too
        if (_current is { } previous && previous.SignIn.DeviceId != device.DeviceId)
            await RevokeQuietlyAsync(previous, ct);

        var signIn = new StoredSignIn
        {
            ApiUrl = profile.AuthApiUrl, Login = login, AccountName = device.AccountName,
            DeviceId = device.DeviceId, ExpiresAt = device.ExpiresAt,
        };
        string? notice = null;
        bool remembered = false;
        if (remember)
        {
            remembered = store.Save(signIn, device.DeviceSecret);
            if (!remembered)
                notice = $"Signed in, but {store.Secrets.Kind} refused to keep the sign-in, so you'll sign in again next time.";
        }
        else
        {
            store.Forget(profile.AuthApiUrl);
            if (saveLastLogin)
                store.SaveLastLogin(login);
        }
        _current = new Session(signIn, device.DeviceSecret, remembered);
        return new(true, null, notice);
    }

    /// <summary>For Play: a one-time game login, or why the client will show its login screen.</summary>
    public async Task<GameLogin> RequestGameLoginAsync(CancellationToken ct = default)
    {
        if (_current is not { } s)
            return GameLogin.LoginScreen(null);
        AscensionResult<AscensionLaunchLogin> result;
        try
        {
            using AscensionAuthClient client = NewClient();
            result = await client.RequestLaunchAsync(s.SignIn.DeviceId, s.Secret, ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return GameLogin.LoginScreen($"{ex.Message} Log in at the game's login screen.");
        }
        if (result.Value is not { } launch)
        {
            if (result.Revoked)
            {
                store.Forget(profile.AuthApiUrl);
                _current = null;
            }
            return GameLogin.LoginScreen($"Couldn't get a game login: {result.Error} Log in at the game's login screen.");
        }
        if (!ClientCommandLine.IsArgSafe(launch.Login) || !ClientCommandLine.IsArgSafe(launch.Password))
            return GameLogin.LoginScreen("The login server sent a game login the client can't take. Log in at the game's login screen.");
        return new GameLogin(launch.Login, launch.Password, null);
    }

    public Task<AscensionResult<TemplateCatalog>> TemplateCatalogAsync(CancellationToken ct = default) =>
        WithTemplateDevice((client, id, secret) => client.TemplateCatalogAsync(id, secret, ct));

    public Task<AscensionResult<CreatedCharacter>> CreateTemplateAsync(TemplateRequest input, CancellationToken ct = default) =>
        WithTemplateDevice((client, id, secret) => client.CreateTemplateAsync(id, secret, input, ct));

    async Task<AscensionResult<T>> WithTemplateDevice<T>(Func<AscensionAuthClient, string, string, Task<AscensionResult<T>>> send) where T : class
    {
        if (_current is not { } session)
            return new(null, "Sign in to use character templates.");
        try
        {
            using var client = NewClient();
            var result = await send(client, session.SignIn.DeviceId, session.Secret);
            if (!ReferenceEquals(session, _current))
                return new(null, "Your sign-in changed.");
            if (result.Revoked)
            {
                store.Forget(profile.AuthApiUrl);
                _current = null;
            }
            return result;
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(null, "Check your login server in Settings.");
        }
    }

    /// <summary>Fetches the signed-in account's most recent bug reports (GET v1/launcher/bugs/latest).</summary>
    public async Task<AscensionResult<LauncherBugList>> GetLatestBugsAsync(int limit = 5, CancellationToken ct = default)
    {
        if (_current is not { } s)
            return new(null, "Sign in to attach screenshots to your bug reports.");
        AscensionResult<LauncherBugList> result;
        try
        {
            using AscensionAuthClient client = NewClient();
            result = await client.GetLatestBugsAsync(s.SignIn.DeviceId, s.Secret, limit, ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(null, ex.Message);
        }
        if (result.Revoked)
        {
            store.Forget(profile.AuthApiUrl);
            _current = null;
        }
        return result;
    }

    /// <summary>Uploads a PNG or JPEG screenshot to one of the signed-in account's bug reports.</summary>
    public async Task<AscensionResult<BugAttachmentUploaded>> UploadBugAttachmentAsync(string bugRef, byte[] imageBytes,
        string contentType, CancellationToken ct = default)
    {
        if (_current is not { } s)
            return new(null, "Sign in to attach screenshots to your bug reports.");
        AscensionResult<BugAttachmentUploaded> result;
        try
        {
            TimeSpan uploadTimeout = timeout is { } t ? t : TimeSpan.FromSeconds(30);
            using var client = new AscensionAuthClient(new Uri(profile.AuthApiUrl), uploadTimeout);
            result = await client.UploadBugAttachmentAsync(s.SignIn.DeviceId, s.Secret, bugRef, imageBytes, contentType, ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException)
        {
            return new(null, ex.Message);
        }
        if (result.Revoked)
        {
            store.Forget(profile.AuthApiUrl);
            _current = null;
        }
        return result;
    }

    /// <summary>Signs this computer out: on the server (best effort) and here.</summary>
    public async Task SignOutAsync(CancellationToken ct = default)
    {
        Session? s = _current;
        _current = null;
        store.Forget(profile.AuthApiUrl);
        if (s is not null)
            await RevokeQuietlyAsync(s, ct);
    }

    /// <summary>
    /// At launcher exit: a sign-in that was not remembered is revoked on the server, so its device doesn't linger for
    /// 90 days. A remembered one stays.
    /// </summary>
    public async Task EndSessionAsync(CancellationToken ct = default)
    {
        if (_current is { Remembered: false } s)
        {
            _current = null;
            await RevokeQuietlyAsync(s, ct);
        }
    }

    async Task RevokeQuietlyAsync(Session s, CancellationToken ct)
    {
        try
        {
            using AscensionAuthClient client = NewClient();
            await client.SignOutAsync(s.SignIn.DeviceId, s.Secret, ct);
        }
        catch (Exception ex) when (ex is ArgumentException or UriFormatException or OperationCanceledException) { }
    }

    static string DeviceName() => $"{Environment.MachineName} ({(OperatingSystem.IsWindows() ? "Windows" : "Linux")})";
}
