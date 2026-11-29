using System;
using System.Threading;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.ViewModels;

/// <summary>The "Create account" form: name, email, password and confirm, checked inline before anything is sent.</summary>
public partial class SignUpViewModel : ObservableObject
{
    /// <summary>The page that says what we store (the project site's privacy note).</summary>
    public static readonly Uri PrivacyUri = new("https://nexusascension.com/privacy");

    readonly AccountService? _account;
    readonly Func<string, string?, Task> _onSuccess;

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(NameError))]
    string name = "";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(EmailError))]
    string email = "";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(PasswordError), nameof(ConfirmError))]
    string password = "";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ConfirmError))]
    string confirm = "";

    [ObservableProperty]
    bool remember = true;

    /// <summary>Set by the server's answer (name taken, ...) or a network problem.</summary>
    [ObservableProperty]
    string? error;

    [ObservableProperty]
    bool busy;

    // After the first Create press every field shows its problem; before that, a field only complains once it has text.
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(NameError), nameof(EmailError), nameof(PasswordError), nameof(ConfirmError))]
    bool submitted;

    /// <summary>The browser leg of "Sign up with Google" is running: the button turns into Cancel.</summary>
    [ObservableProperty]
    bool waitingForBrowser;

    CancellationTokenSource? _google;

    /// <summary>Whether this server's profile has a Google client id (otherwise the button is hidden).</summary>
    public bool GoogleAvailable => PreviewGoogle || _account?.Profile.GoogleClientId.Length > 0;

    /// <summary>Design preview only: show the Google button without a profile.</summary>
    public bool PreviewGoogle { get; init; }

    /// <summary>Raised on success, before the success callback, so the dialog closes itself.</summary>
    public event Action? Done;

    public string ServerLine { get; }

    public string? NameError => Submitted || Name.Length > 0 ? SignUpValidation.Name(Name) : null;

    public string? EmailError => Submitted || Email.Length > 0 ? SignUpValidation.Email(Email) : null;

    public string? PasswordError => Submitted || Password.Length > 0 ? SignUpValidation.Password(Password) : null;

    public string? ConfirmError => Submitted || Confirm.Length > 0 ? SignUpValidation.Confirm(Password, Confirm) : null;

    public bool IsValid => NameErrorNow is null && EmailErrorNow is null && PasswordErrorNow is null && ConfirmErrorNow is null;

    string? NameErrorNow => SignUpValidation.Name(Name);
    string? EmailErrorNow => SignUpValidation.Email(Email);
    string? PasswordErrorNow => SignUpValidation.Password(Password);
    string? ConfirmErrorNow => SignUpValidation.Confirm(Password, Confirm);

    /// <param name="account">Null only in the design preview.</param>
    /// <param name="onSuccess">The account name and any notice.</param>
    /// <param name="remember">The sign-in dialog's "keep me signed in" choice, carried over.</param>
    public SignUpViewModel(AccountService? account, Func<string, string?, Task> onSuccess, bool remember = true)
    {
        _account = account;
        _onSuccess = onSuccess;
        this.remember = remember;
        ServerLine = account is null ? "" : $"Server: {account.Profile.Name}";
    }

    [RelayCommand]
    public async Task Create()
    {
        if (Busy)
            return;
        Error = null;
        Submitted = true;
        if (!IsValid || _account is null)
            return;
        Busy = true;
        try
        {
            // the password goes to the login server once and is not kept: only a revocable device credential is
            SignInResult r = await _account.SignUpAsync(Name, Email, Password, Remember);
            Password = "";
            Confirm = "";
            if (r.Ok)
            {
                Done?.Invoke();
                await _onSuccess(_account.AccountName ?? Name.Trim(), r.Notice);
            }
            else
                Error = r.Error ?? "Sign-up failed.";
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>
    /// "Sign up with Google": the same browser flow as signing in; the login server creates the account on first
    /// use, so there is nothing to type here.
    /// </summary>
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
            {
                Done?.Invoke();
                await _onSuccess(_account.AccountName ?? "", r.Notice);
            }
            else if (!cts.IsCancellationRequested)
                Error = r.Error ?? "Google sign-up failed.";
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
