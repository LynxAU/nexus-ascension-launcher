using System;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Views;

public partial class LoginDialog : Window
{
    public LoginDialog()
    {
        InitializeComponent();
    }

    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        if (DataContext is LoginViewModel vm)
            vm.SignUpRequested += ShowSignUp;
        LoginBox.Focus();
    }

    async void ShowSignUp(SignUpViewModel signUp)
    {
        SignUpDialog? dialog = null;
        signUp.Done += () => dialog?.Close();
        dialog = new SignUpDialog { DataContext = signUp };
        await dialog.ShowDialog(this);
    }

    protected override void OnClosed(EventArgs e)
    {
        // closing the dialog abandons a sign-in that is waiting for the browser
        (DataContext as LoginViewModel)?.CancelBrowser();
        base.OnClosed(e);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            Close();
            e.Handled = true;
            return;
        }
        base.OnKeyDown(e);
    }

    void OnDragPressed(object? sender, PointerPressedEventArgs e)
    {
        if (e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
            BeginMoveDrag(e);
    }

    void OnCloseClick(object? sender, RoutedEventArgs e) => Close();

    void OnForgotPasswordClick(object? sender, RoutedEventArgs e)
    {
        if (DataContext is LoginViewModel { PasswordResetAvailable: true, Busy: false } vm
            && !SystemBrowser.Open(LoginViewModel.PasswordResetUri))
            vm.Error = $"Open {LoginViewModel.PasswordResetUri} in your browser to reset your password.";
    }

    void OnPasswordKeyDown(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && DataContext is LoginViewModel vm)
            _ = vm.SignInCommand.ExecuteAsync(null);
    }
}
