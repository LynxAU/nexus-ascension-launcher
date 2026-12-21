using System;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

public partial class LoginViewModel : ObservableObject, IBrowserSignIn
{
    readonly AccountService? _account;
    readonly Func<string, string?, Task> _onSuccess;

    [ObservableProperty]
    string login = "";

    [ObservableProperty]
    string password = "";

    [ObservableProperty]
    bool remember = true;

    [ObservableProperty]
    string? error;

    [ObservableProperty]
    bool busy;

    [ObservableProperty]
    bool waitingForBrowser;

    [ObservableProperty]
    string browserPrompt = "";

    CancellationTokenSource? _browser;
    public bool DiscordAvailable => _account is null ? PreviewGoogle : _account.Profile == ServerProfiles.Public;
    public string DiscordLabel => "Sign in with Discord";
    public string GoogleLabel => "Sign in with Google";

    /// <summary>Whether this server's profile has a Google client id (otherwise the button is hidden).</summary>
    public bool GoogleAvailable => PreviewGoogle || _account?.Profile.GoogleClientId.Length > 0;

    // The public portal can only reset passwords for accounts on the public server.
    public static readonly Uri PasswordResetUri = new("https://nexusascension.com/account#account/forgot");
    public bool PasswordResetAvailable => _account is null ? PreviewGoogle : _account.Profile == ServerProfiles.Public;

    /// <summary>Design preview only: show the Google button without a profile.</summary>
    public bool PreviewGoogle { get; init; }

    /// <summary>Which server this signs in to, under the heading.</summary>
    public string ServerLine { get; }

    /// <param name="account">Null only in the design preview.</param>
    /// <param name="onSuccess">The account name and any notice.</param>
    public LoginViewModel(AccountService? account, Func<string, string?, Task> onSuccess)
    {
        _account = account;
        _onSuccess = onSuccess;
        login = account?.LastLogin ?? "";
        ServerLine = account is null ? "" : $"Server: {account.Profile.Name}";
    }

    [RelayCommand]
    public async Task SignIn()
    {
        if (Busy || _account is null)
            return;
        Busy = true;
        Error = null;
        try
        {
            // the password goes to the login server once and is not kept: only a revocable device credential is
            SignInResult r = await _account.SignInAsync(Login, Password, Remember);
            Password = "";
            if (r.Ok)
                await _onSuccess(_account.AccountName ?? Login.Trim(), r.Notice);
            else
                Error = r.Error ?? "Sign-in failed.";
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>The "Create account" button: the dialog shows the sign-up form.</summary>
    public event Action<SignUpViewModel>? SignUpRequested;

    [RelayCommand]
    public void OpenSignUp()
    {
        if (!Busy)
            SignUpRequested?.Invoke(new SignUpViewModel(_account, _onSuccess, Remember));
    }

    [RelayCommand]
    public Task GoogleSignIn() => BrowserSignIn(discord: false);

    [RelayCommand]
    public Task DiscordSignIn() => BrowserSignIn(discord: true);

    async Task BrowserSignIn(bool discord)
    {
        if (Busy || _account is null || !(discord ? DiscordAvailable : GoogleAvailable))
            return;
        BrowserPrompt = discord ? "Approve Discord in your browser…" : "Continue with Google in your browser…";
        Busy = true;
        WaitingForBrowser = true;
        Error = null;
        var cts = _browser = new CancellationTokenSource();
        try
        {
            SignInResult r = discord
                ? await _account.SignInWithDiscordAsync(Remember, ct: cts.Token)
                : await _account.SignInWithGoogleAsync(Remember, ct: cts.Token);
            if (r.Ok)
                await _onSuccess(_account.AccountName ?? "", r.Notice);
            else if (!cts.IsCancellationRequested)
                Error = r.Error ?? "Sign-in failed.";
        }
        catch (OperationCanceledException) when (cts.IsCancellationRequested)
        {
            // The dialog may close while the server is exchanging the browser code.
        }
        finally
        {
            _browser = null;
            cts.Dispose();
            WaitingForBrowser = false;
            Busy = false;
        }
    }

    /// <summary>Stops waiting for the browser (the Cancel button, or the dialog closing).</summary>
    [RelayCommand]
    public void CancelBrowser()
    {
        try { _browser?.Cancel(); }
        catch (ObjectDisposedException) { }
    }
}
