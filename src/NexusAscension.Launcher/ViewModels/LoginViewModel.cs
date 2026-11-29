using System;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

public partial class LoginViewModel : ObservableObject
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

    /// <summary>The browser leg of "Sign in with Google" is running: the button turns into Cancel.</summary>
    [ObservableProperty]
    bool waitingForBrowser;

    CancellationTokenSource? _google;

    /// <summary>Whether this server's profile has a Google client id (otherwise the button is hidden).</summary>
    public bool GoogleAvailable => PreviewGoogle || _account?.Profile.GoogleClientId.Length > 0;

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

    /// <summary>Opens the system browser on Google's consent page and waits for the redirect.</summary>
    [RelayCommand]
    public async Task GoogleSignIn()
    {
        if (Busy || _account is null || !GoogleAvailable)
            return;
        Busy = true;
        WaitingForBrowser = true;
        Error = null;
        var cts = _google = new CancellationTokenSource();
        try
        {
            SignInResult r = await _account.SignInWithGoogleAsync(Remember, ct: cts.Token);
            if (r.Ok)
                await _onSuccess(_account.AccountName ?? "", r.Notice);
            else if (!cts.IsCancellationRequested)
                Error = r.Error ?? "Google sign-in failed.";
        }
        finally
        {
            _google = null;
            cts.Dispose();
            WaitingForBrowser = false;
            Busy = false;
        }
    }

    /// <summary>Stops waiting for the browser (the Cancel button, or the dialog closing).</summary>
    [RelayCommand]
    public void CancelGoogle()
    {
        try { _google?.Cancel(); }
        catch (ObjectDisposedException) { }
    }
}
